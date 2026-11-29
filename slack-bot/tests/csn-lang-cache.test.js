// node --test slack-bot/tests/csn-lang-cache.test.js
//
// csn-lang-cache.js 의 "환경파일 영속화" 계약을 고정하는 회귀 테스트 (giip #1968 잔여 작업 / #6766).
//
// 왜 이 테스트가 필요한가:
//   giip #1968 은 2026-09-03 에 파일 영속화를 구현(c1048ae)하고 요구사항 4("직접 테스트")를
//   수동으로 확인했지만 **재현 가능한 자동 확인 수단**을 남기지 않았다. 그 결과 [G] 게이트는
//   "이 이슈의 최종 동작을 관측할 스텝"을 만들 수 없어 REVIEW 에 2.5개월 고착되었다.
//   → 여기서는 그 최종 동작(성공 write-through / 재시작 복원 / TTL 만료 / 실패 폴백 / 언어 우선순위)을
//     파일·프로세스 단위로 관측 가능하게 고정한다.
//
// 안전장치:
//   - 네트워크를 쓰지 않는다. giip-api 는 스텁으로 대체한다.
//   - 저장소 파일·실제 캐시 파일을 건드리지 않는다. 모듈 사본을 임시 디렉터리(샌드박스)에 복사해 그��만 쓴다.
//   - CSN 숫자 99999/88888 은 실제 고객 CSN 이 아닌 테스트용 합성값이다(공개 저장소 규칙 54).
//
// 주의: `node --test slack-bot/tests/` 처럼 디렉터리 인자로 호출하면 Node 24 에서 거짓 FAIL 이 난다
//       (KNOW-037). 반드시 파일 경로 또는 글로브로 호출한다.
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const os = require('os');
const path = require('path');

const MODULE_DIR = path.join(__dirname, '..');
const MODULE_FILE = path.join(MODULE_DIR, 'csn-lang-cache.js');
const CONFIG_FILE = path.join(MODULE_DIR, 'config.js');

const HOUR = 60 * 60 * 1000;
const DAY = 24 * HOUR;

// giip-api 스텁 — 네트워크를 쓰지 않는다. impl 을 갈아끼워 조회 성공/실패를 흉내낸다.
const STUB_API = `let impl = async () => ({ ok: false });
let calls = 0;
module.exports = {
  corpLangGet: (...args) => { calls++; return impl(...args); },
  __setImpl: (fn) => { impl = fn; },
  __callCount: () => calls,
};
`;

/** 모듈 사본 + (선택) config 사본 + 인위적 파일로 샌드박스를 만든다. */
function makeSandbox({ files = {}, withConfig = false } = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'csn-lang-cache-'));
  fs.copyFileSync(MODULE_FILE, path.join(root, 'csn-lang-cache.js'));
  fs.writeFileSync(path.join(root, 'giip-api.js'), STUB_API, 'utf8');
  if (withConfig) fs.copyFileSync(CONFIG_FILE, path.join(root, 'config.js'));
  for (const [name, content] of Object.entries(files)) {
    fs.writeFileSync(path.join(root, name), content, 'utf8');
  }
  return root;
}

/** 샌드박스에서 모듈(과 스텁)을 로드한다. */
function load(root) {
  const apiPath = path.join(root, 'giip-api.js');
  const modPath = path.join(root, 'csn-lang-cache.js');
  const api = require(apiPath);
  const mod = require(modPath);
  return { mod, api };
}

function cacheFile(root) {
  return path.join(root, '.csn-lang-cache.env');
}

function readCacheFile(root) {
  const p = cacheFile(root);
  return fs.existsSync(p) ? fs.readFileSync(p, 'utf8') : '';
}

function rm(root) {
  fs.rmSync(root, { recursive: true, force: true });
}

// ── 1) 성공 조회는 환경파일에 write-through 된다 ──────────────────────────────
test('성공 조회 결과가 환경파일에 write-through 된다 (CSN_<n>_LANG / CSN_<n>_LANG_AT)', async () => {
  const root = makeSandbox();
  try {
    const { mod, api } = load(root);
    api.__setImpl(async () => ({ ok: true, cLang: 'ja-JP' }));
    await mod.prefetch({ token: 'stub' }, 99999);
    const raw = readCacheFile(root);
    assert.match(raw, /^CSN_99999_LANG=ja$/m);
    assert.match(raw, /^CSN_99999_LANG_AT=\d+$/m);
    assert.strictEqual(mod.peekCachedLangCode(99999), 'ja');
  } finally {
    rm(root);
  }
});

// ── 2) 프로세스 재시작 후 환경파일에서 캐시가 복원된다 (네트워크 조회 0건) ─────
test('프로세스 재시작 후 환경파일에서 캐시가 복원된다 (네트워크 조회 0건)', () => {
  const root = makeSandbox({
    files: { '.csn-lang-cache.env': `CSN_99999_LANG=ko\nCSN_99999_LANG_AT=${Date.now() - HOUR}\n` },
  });
  try {
    const { mod, api } = load(root);
    assert.strictEqual(mod.peekCachedLangCode(99999), 'ko');
    assert.strictEqual(api.__callCount(), 0, '복원 경로에서 네트워크 조회가 일어나면 안 된다');
    assert.strictEqual(mod.peekCachedLangCode(88888), null, '미등록 csn 은 조용히 null');
  } finally {
    rm(root);
  }
});

// ── 3) TTL 만료 항목은 미스(폴백)다 ────────────────────────────────────────────
test('저장된 항목도 TTL 만료되면 미스로 처리된다 (만료 → 폴백)', () => {
  const root = makeSandbox({
    files: { '.csn-lang-cache.env': `CSN_99999_LANG=ko\nCSN_99999_LANG_AT=${Date.now() - 2 * DAY}\n` },
  });
  try {
    const { mod } = load(root);
    assert.strictEqual(mod.peekCachedLangCode(99999), null);
  } finally {
    rm(root);
  }
});

// ── 4) 깨진 타임스탬프는 만료로 취급한다 (TTL 이 영구히 무력화되지 않는다) ──────
test('저장된 타임스탬프가 숫자가 아니면 만료로 취급하고 다시 조회해 갱신한다', async () => {
  const root = makeSandbox({
    files: { '.csn-lang-cache.env': 'CSN_99999_LANG=ko\nCSN_99999_LANG_AT=not-a-number\n' },
  });
  try {
    const { mod, api } = load(root);
    api.__setImpl(async () => ({ ok: true, cLang: 'ja' }));
    // 깨진 타임스탬프 → 만료 → prefetch 가 다시 조회해 값을 갱신해야 한다.
    await mod.prefetch({ token: 'stub' }, 99999);
    assert.strictEqual(api.__callCount(), 1, '만료로 판정되어 다시 조회해야 한다');
    assert.strictEqual(mod.peekCachedLangCode(99999), 'ja');
    assert.match(readCacheFile(root), /^CSN_99999_LANG=ja$/m);
  } finally {
    rm(root);
  }
});

// ── 5) 조회 실패는 짧게만 캐시하고(폴백 유지), 마지막으로 알려진 언어는 지우지 않는다 ──
test('조회 실패는 인메모리에 짧게 캐시하고 환경파일의 마지막 성공 기록을 지우지 않는다', async () => {
  const root = makeSandbox({
    files: { '.csn-lang-cache.env': `CSN_99999_LANG=ko\nCSN_99999_LANG_AT=${Date.now() - 2 * DAY}\n` },
  });
  try {
    const { mod, api } = load(root);
    api.__setImpl(async () => { throw new Error('stub failure'); });
    await mod.prefetch({ token: 'stub' }, 99999);
    assert.strictEqual(mod.peekCachedLangCode(99999), null, '실패는 폴백(null)이어야 한다');
    const raw = readCacheFile(root);
    assert.match(raw, /^CSN_99999_LANG=ko$/m, '마지막으로 알려진 언어는 파일에서 지워지지 않아야 한다');
    assert.doesNotMatch(raw, /^CSN_99999_LANG=$/m, '실패(빈 값)를 파일에 기록하지 않는다');
  } finally {
    rm(root);
  }
});

// ── 6) 캐시 파일이 없으면 조용히 빈 캐시로 시작한다 (무throw, 파일 생성 없음) ──
test('캐시 파일이 없으면 조용히 빈 캐시로 시작한다 (무throw, 파일 만들지 않음)', () => {
  const root = makeSandbox();
  try {
    const { mod } = load(root);
    assert.strictEqual(mod.peekCachedLangCode(99999), null);
    assert.strictEqual(fs.existsSync(cacheFile(root)), false);
  } finally {
    rm(root);
  }
});

// ── 7) 깨진 캐시 파일은 무시하고 빈 캐시로 시작한다 (무throw) ──────────────────
test('깨진 캐시 파일은 무시하고 빈 캐시로 시작한다 (무throw)', () => {
  const root = makeSandbox({
    files: { '.csn-lang-cache.env': 'this is not a cache file\nCSN_x_LANG=?\n=broken\n' },
  });
  try {
    const { mod } = load(root);
    assert.strictEqual(mod.peekCachedLangCode(99999), null);
    assert.strictEqual(mod.peekCachedLangCode(null), null);
    assert.strictEqual(mod.peekCachedLangCode('not-a-number'), null);
  } finally {
    rm(root);
  }
});

// ── 8) 언어 우선순위: csn 실측 언어 > project-lang.json 수동맵 > DEFAULT_LANG ──
test('언어 우선순위: csn 실측 언어 > project-lang.json 수동맵 > DEFAULT_LANG', () => {
  const projectCsn = JSON.stringify({ map: { 'demo-proj': 99999 } });
  const projectLang = JSON.stringify({ map: { 'demo-proj': 'ja' } });

  // (a) 캐시(실측 언어)가 수동맵보다 우선한다
  {
    const root = makeSandbox({
      withConfig: true,
      files: {
        'project-csn.json': projectCsn,
        'project-lang.json': projectLang,
        '.csn-lang-cache.env': `CSN_99999_LANG=en\nCSN_99999_LANG_AT=${Date.now() - HOUR}\n`,
      },
    });
    try {
      const config = require(path.join(root, 'config.js'));
      assert.strictEqual(config.resolveLangForProject('demo-proj'), 'en');
    } finally {
      rm(root);
    }
  }

  // (b) 캐시 미스면 수동맵을 쓴다
  {
    const root = makeSandbox({
      withConfig: true,
      files: { 'project-csn.json': projectCsn, 'project-lang.json': projectLang },
    });
    try {
      const config = require(path.join(root, 'config.js'));
      assert.strictEqual(config.resolveLangForProject('demo-proj'), 'ja');
    } finally {
      rm(root);
    }
  }

  // (c) 둘 다 없으면 DEFAULT_LANG 으로 폴백한다
  {
    const root = makeSandbox({
      withConfig: true,
      files: {
        'project-csn.json': projectCsn,
        'project-lang.json': JSON.stringify({ map: {} }),
      },
    });
    try {
      const config = require(path.join(root, 'config.js'));
      assert.strictEqual(config.resolveLangForProject('demo-proj'), 'ko');
    } finally {
      rm(root);
    }
  }
});
