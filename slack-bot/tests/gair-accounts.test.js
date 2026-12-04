// node --test slack-bot/tests/gair-accounts.test.js
//
// giip-fde-agent/slack-bot 의 gair 경로가 운영본체(lowyworkenv/slack-bot)와 같은 정답 상태인지
// 고정하는 회귀 테스트 (giip #5858 · #7248).
//
// 왜 이 테스트가 필요한가:
//   5858 의 2축 괴리 —
//     축1(인증): 5858 시점에는 fde 사본이 AdminGetAK 로 AK 파생 + 함수 키 헤더를 썼고,
//       운영본체는 SK 단독이었다. 지금은 양쪽 모두 SK 단독이고, 아래 테스트가 그 상태를 고정한다.
//     축2(폴백): fde 사본은 gair → MiniMax → Claude 직접 폴백, 운영본체는 gair 단일 경로.
//   두 축이 되돌아오면(코드 복붙·리베이스 등) 사용자는 gair 장애가 아니라 "조용히 다른 경로"로
//   chats 를 처리하게 되고, 운영본체와 조용히 어긋난다(그게 5858 의 원래 실패 모드).
//   → 두 축을 **관측 가능한** 상태로 고정한다.
//
// 안전장치:
//   - 네트워크를 쓰지 않는다. gair-accounts 의 계정 해석은 giip-accounts 스텁으로 대체한다.
//   - 실제 비밀 파일(.secrets/giip-accounts.json)을 읽지 않는다 → 스텁이 로드를 가로챈다.
//   - 저장소 파일을 건드리지 않는다. claude-cli 테스트는 spawn 을 스텁으로 대체한다.
//   - CSN 숫자 99999/88888 은 실제 고객 CSN 이 아닌 테스트용 합성값이다(공개 저장소 규칙 54).
//
// 주의: `node --test slack-bot/tests/` 처럼 디렉터리 인자로 호출하면 Node 24 에서 거짓 FAIL 이 난다
//       (KNOW-037). 반드시 파일 경로 또는 글로브로 호출한다.
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const path = require('path');

const MODULE_DIR = path.join(__dirname, '..');

// ── 스텁 주입 헬퍼 ────────────────────────────────────────────────────────────
// require.cache 를 갈아끼워 네트워크·비밀 파일 접근을 막는다.
function stub(modulePath, exports) {
  const resolved = require.resolve(modulePath);
  require.cache[resolved] = { id: resolved, filename: resolved, loaded: true, exports };
  return resolved;
}

function freshRequire(modulePath) {
  const resolved = require.resolve(modulePath);
  delete require.cache[resolved];
  return require(resolved);
}

// ── 축1: gair 호출 토큰이 SK 그대로인가 ─────────────────────────────────────
test('축1: gair 토큰은 SK 그대로다 — AdminGetAK 를 부르지 않는다', async () => {
  stub(path.join(MODULE_DIR, 'giip-accounts'), {
    resolve: (ch) => (ch === 'C-OK'
      ? { login_id: 'a@example.com', sk: 'FAKE-SK-99999', csn: 99999, apiBase: 'x' }
      : null),
    resolveGairService: () => null,
  });
  const gair = freshRequire(path.join(MODULE_DIR, 'gair-accounts'));

  delete process.env.GAIR_CHAT;
  const acc = await gair.resolve('C-OK');
  assert.ok(acc, '계정 있는 채널은 해석된다');
  assert.strictEqual(acc.ak, 'FAKE-SK-99999', '토큰은 SK 그대로다(AK 파생이 아니다)');
  assert.strictEqual(acc.csn, 99999, 'CSN 은 계정 것을 그대로 쓴다');
  assert.strictEqual(acc.login_id, 'a@example.com');
});

test('축1: gair 인증 헤더에 함수 키(x-functions-key)를 싣지 않는다', async () => {
  stub(path.join(MODULE_DIR, 'giip-accounts'), {
    resolve: () => ({ login_id: 'a@example.com', sk: 'FAKE-SK-99999', csn: 99999, apiBase: 'x' }),
    resolveGairService: () => null,
  });
  const gair = freshRequire(path.join(MODULE_DIR, 'gair-accounts'));

  // 호스트 env 에 함수 키가 남아 있어도 싣지 않는다(D-2026-11-24-001 · giip 6268).
  const prev = process.env.GAIR_FUNCTION_KEY;
  process.env.GAIR_FUNCTION_KEY = 'fk-dummy';
  try {
    const acc = await gair.resolve('C-OK');
    const env = gair.envFor(acc);
    assert.strictEqual(env.ANTHROPIC_API_KEY, 'FAKE-SK-99999', 'ANTHROPIC_API_KEY 는 SK');
    assert.strictEqual(env.ANTHROPIC_CUSTOM_HEADERS, undefined, '함수 키 커스텀 헤더를 싣지 않는다');
    assert.strictEqual(env.ANTHROPIC_MODEL, undefined, '모델을 고정하지 않는다(라우터가 정한다)');
    assert.ok(String(env.ANTHROPIC_BASE_URL).includes('/api/gair'), '베이스 URL 은 gair');
  } finally {
    if (prev === undefined) delete process.env.GAIR_FUNCTION_KEY;
    else process.env.GAIR_FUNCTION_KEY = prev;
  }
});

test('축1: 채널 계정이 없으면 gairService 전용 계정으로 한 번 더 시도한다', async () => {
  stub(path.join(MODULE_DIR, 'giip-accounts'), {
    resolve: () => null,
    resolveGairService: () => ({ login_id: 'svc@example.com', sk: 'FAKE-SK-SVC', csn: 88888, apiBase: 'x' }),
  });
  const gair = freshRequire(path.join(MODULE_DIR, 'gair-accounts'));

  delete process.env.GAIR_CHAT;
  const acc = await gair.resolve('C-NONE');
  assert.ok(acc, 'gairService 계정으로 해석된다');
  assert.strictEqual(acc.ak, 'FAKE-SK-SVC');
  assert.strictEqual(acc.csn, 88888);
});

test('축1: 계정이 전혀 없으면 null 이다(예외를 던지지 않는다)', async () => {
  stub(path.join(MODULE_DIR, 'giip-accounts'), {
    resolve: () => null,
    resolveGairService: () => null,
  });
  const gair = freshRequire(path.join(MODULE_DIR, 'gair-accounts'));

  delete process.env.GAIR_CHAT;
  assert.strictEqual(await gair.resolve('C-NONE'), null);
});

test('축1: GAIR_CHAT=0 킬스위치는 gair 를 끈다', async () => {
  stub(path.join(MODULE_DIR, 'giip-accounts'), {
    resolve: () => ({ login_id: 'a@example.com', sk: 'FAKE-SK-99999', csn: 99999, apiBase: 'x' }),
    resolveGairService: () => null,
  });
  const gair = freshRequire(path.join(MODULE_DIR, 'gair-accounts'));

  const prev = process.env.GAIR_CHAT;
  process.env.GAIR_CHAT = '0';
  try {
    assert.strictEqual(await gair.resolve('C-OK'), null);
  } finally {
    if (prev === undefined) delete process.env.GAIR_CHAT;
    else process.env.GAIR_CHAT = prev;
  }
});

// ── 축2: Q&A 는 gair 단일 경로 — 직접 MiniMax/Claude 폴백이 없다 ─────────────
test('축2: claude-cli 의 Q&A 경로에 직접 제공자 폴백이 남아 있지 않다', () => {
  const src = fs.readFileSync(path.join(MODULE_DIR, 'claude-cli.js'), 'utf8');
  assert.ok(src.includes('gair.resolve'), 'callClaude 는 gair.resolve 로 계정을 해석한다');
  assert.ok(src.includes('직접 폴백은 #6229로 제거됨'), 'gair 불가 시 오류로 표면화하는 단일 경로 가드가 있다');
  assert.ok(!src.includes('minimax-accounts'), 'MiniMax 직접 호출 모듈을 require 하지 않는다');
  assert.ok(!src.includes('minimax.'), 'MiniMax 직접 호출이 없다');
  assert.ok(!src.includes('pickAccount'), 'Claude 계정 풀 폴백(pickAccount)이 없다');
  assert.ok(!src.includes('폴백으로 전환'), '제공자 폴백 전환 로그가 없다');
});

// ── 축2(동작): gair 를 못 쓰면 오류로 표면화하고, 쓰면 그 결과를 그대로 낸다 ───
// spawn 을 스텁으로 대체해 "직접 경로로 새지 않는지" 를 관측한다.
function stubClaudeCli({ gairAvailable, spawnStatus, stdoutText }) {
  stub(path.join(MODULE_DIR, 'giip-accounts'), {
    resolve: () => (gairAvailable
      ? { login_id: 'a@example.com', sk: 'FAKE-SK-99999', csn: 99999, apiBase: 'x' }
      : null),
    resolveGairService: () => null,
  });
  stub(path.join(MODULE_DIR, 'gair-accounts'), {
    resolve: async () => (gairAvailable
      ? { name: 'gair', provider: 'gair', ak: 'FAKE-SK-99999', csn: 99999, login_id: 'a@example.com' }
      : null),
    envFor: () => ({ PATH: process.env.PATH }),
    noteFailure: () => {},
    GAIR_BASE_URL: 'https://example.invalid/api/gair',
  });
  stub(path.join(MODULE_DIR, 'cost-tracker'), {
    record: () => {},
    parseUsageFromOutput: () => null,
  });
  stub(path.join(MODULE_DIR, 'batch-planner'), {
    planBatch: () => ({ batchable: false }),
  });

  const spawnCalls = [];
  stub('child_process', {
    spawn: (cmd, args, opts) => {
      spawnCalls.push({ cmd, args, opts });
      const handlers = {};
      const stdinHandlers = {};
      const stdoutHandlers = {};
      const stderrHandlers = {};
      const child = {
        pid: 424242,
        stdin: {
          on(ev, cb) { stdinHandlers[ev] = cb; return child.stdin; },
          write() {},
          end() {},
        },
        stdout: { on(ev, cb) { stdoutHandlers[ev] = cb; } },
        stderr: { on(ev, cb) { stderrHandlers[ev] = cb; } },
        on(ev, cb) { handlers[ev] = cb; return child; },
        kill() {},
      };
      setImmediate(() => {
        if (stdoutText != null && stdoutHandlers.data) stdoutHandlers.data(Buffer.from(stdoutText));
        if (handlers.close) handlers.close(spawnStatus);
      });
      return child;
    },
  });
  return { spawnCalls };
}

test('축2(동작): gair 를 못 쓰면 직접 경로로 새지 않고 오류를 던진다', async () => {
  const { spawnCalls } = stubClaudeCli({ gairAvailable: false, spawnStatus: 0 });
  const cli = freshRequire(path.join(MODULE_DIR, 'claude-cli'));
  await assert.rejects(
    () => cli.callClaude('안녕', process.cwd(), { channelId: 'C-OK' }),
    /gair 경로 사용 불가/,
    'gair 단일 경로 — MiniMax/Claude 로 새지 않는다',
  );
  assert.strictEqual(spawnCalls.length, 0, '어떤 제공자에도 호출하지 않는다');
});

test('축2(동작): gair 를 쓰면 그 결과를 그대로 반환한다(제공자 호출 1회뿐)', async () => {
  const { spawnCalls } = stubClaudeCli({ gairAvailable: true, spawnStatus: 0, stdoutText: 'gair 응답\n' });
  const cli = freshRequire(path.join(MODULE_DIR, 'claude-cli'));
  const out = await cli.callClaude('안녕', process.cwd(), { channelId: 'C-OK' });
  assert.strictEqual(out, 'gair 응답', 'gair 결과가 그대로 반환된다');
  assert.strictEqual(spawnCalls.length, 1, '제공자 호출은 gair 1회뿐이다');
  assert.ok(!spawnCalls[0].args.includes('--model'), '모델을 고정하지 않는다(라우터가 정한다)');
});

test('축2(동작): gair 호출이 실패하면 오류로 표면화한다(직접 폴백 없음)', async () => {
  const { spawnCalls } = stubClaudeCli({ gairAvailable: true, spawnStatus: 3, stdoutText: '' });
  const cli = freshRequire(path.join(MODULE_DIR, 'claude-cli'));
  await assert.rejects(
    () => cli.callClaude('안녕', process.cwd(), { channelId: 'C-OK' }),
    /gair 호출 실패 \(exit 3\)/,
    'gair 실패는 오류로 표면화된다',
  );
  assert.strictEqual(spawnCalls.length, 1, '실패해도 다른 제공자로 새로 시도하지 않는다');
});
