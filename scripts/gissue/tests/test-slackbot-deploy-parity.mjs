// test-slackbot-deploy-parity.mjs — 배포 대조 검사기 회귀 테스트 (giip 6713)
// 실행: node scripts/gissue/tests/test-slackbot-deploy-parity.mjs
// 네트워크·실제 배포 트리를 건드리지 않는다 — 임시 합성 트리와 저장소 안의 참조 원본만 읽는다.
//
// 2026-11-30 (giip 6844): 이 파일은 giip #6713 세션이 만든 뒤 **커밋되지 않은 채 워킹 트리에만**
//   남아 있었고, 그대로 실행하면 `makeTree` 의 undefined 처리 결함으로 첫 '누락' 시나리오에서 죽는다
//   (ERR_INVALID_ARG_TYPE → exit 1). 정본 게이트 단계 3 은 파일시스템을 훑어 mjs 테스트를 실행하므로
//   미커밋 상태로는 그 자체가 CI 적색 원인이었다.
//   → 결함을 고치고 정본 게이트에 편입한다(기대 건수 mjs 11 → 12, scripts/gissue/run-repo-gates.ps1).
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const scriptDir = path.resolve(here, '..');
const repoRoot = path.resolve(scriptDir, '..', '..');
// Windows 절대 경로는 ESM 동적 import 에 그대로 넣을 수 없다(file:// URL 로 바꿔야 한다).
const { checkFeature, checkManifest } = await import(
  pathToFileURL(path.join(scriptDir, 'check-slackbot-deploy-parity.mjs')).href
);

let pass = 0;
let fail = 0;
function eq(actual, expected, name) {
  if (String(actual) === String(expected)) {
    pass++;
    console.log(`  PASS: ${name}`);
  } else {
    fail++;
    console.log(`  FAIL: ${name} (기대=${expected} 실제=${actual})`);
  }
}
function ok(cond, name) {
  eq(!!cond, true, name);
}

// ── 합성 feature/트리 ───────────────────────────────────────────────────────────
const FEATURE = {
  id: 'demo-feature',
  title: '데모 기능',
  issue: 'giip 0',
  files: ['slack-bot/mod-a.js', 'slack-bot/mod-b.js'],
  docs: ['slack-bot/docs/DEMO.md'],
  wiring: [
    { file: 'slack-bot/index.js', pattern: 'attachDemo', desc: '부착 호출' },
    { file: 'slack-bot/index.js', pattern: 'DEMO_INTERVAL_MS', desc: '주기 상수' },
  ],
};

function makeTree(files) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'deploy-parity-'));
  for (const [rel, content] of Object.entries(files)) {
    // content 가 undefined 인 항목은 "그 파일이 없다" 는 뜻이다 (누락 시뮬레이션).
    // (giip 6844 수리 — undefined 를 그대로 writeFileSync 에 넘기면
    //  ERR_INVALID_ARG_TYPE 로 죽어서 아래 '누락' 시나리오가 전부 검증되지 않았다.)
    if (content === undefined) continue;
    const abs = path.join(root, rel);
    fs.mkdirSync(path.dirname(abs), { recursive: true });
    fs.writeFileSync(abs, content, 'utf8');
  }
  return root;
}

const FULL = {
  'slack-bot/mod-a.js': '// a\n',
  'slack-bot/mod-b.js': '// b\n',
  'slack-bot/docs/DEMO.md': '# demo\n',
  'slack-bot/index.js': 'const x = attachDemo({ demo: true, DEMO_INTERVAL_MS: 5 });\n',
};

console.log('== 기능이 전부 반영된 트리 ==');
{
  const root = makeTree(FULL);
  const r = checkFeature(FEATURE, root);
  ok(r.ok, '전부 있으면 ok=true');
  eq(r.missingFiles.length, 0, '누락 파일 0건');
  eq(r.missingWiring.length, 0, '누락 배선 0건');
  eq(r.missingDocs.length, 0, '누락 권장 문서 0건');
  fs.rmSync(root, { recursive: true, force: true });
}

console.log('== 런타임 모듈이 없는 트리 ==');
{
  const root = makeTree({ ...FULL, 'slack-bot/mod-b.js': undefined });
  fs.rmSync(path.join(root, 'slack-bot/mod-b.js'), { force: true });
  const r = checkFeature(FEATURE, root);
  eq(r.ok, false, 'ok=false');
  eq(r.missingFiles.join(','), 'slack-bot/mod-b.js', '누락 파일 식별');
}

console.log('== 배선 패턴이 없는 트리 ==');
{
  const root = makeTree({ ...FULL, 'slack-bot/index.js': 'const x = 1;\n' });
  const r = checkFeature(FEATURE, root);
  eq(r.ok, false, 'ok=false');
  eq(r.missingWiring.length, 2, '누락 배선 2건');
  eq(r.missingWiring[0].reason, '패턴 미검출', '사유=패턴 미검출');
}

console.log('== 배선 대상 파일 자체가 없는 트리 ==');
{
  const root = makeTree({ 'slack-bot/mod-a.js': '// a\n' });
  const r = checkFeature(FEATURE, root);
  eq(r.ok, false, 'ok=false');
  const reasons = r.missingWiring.map((w) => w.reason);
  ok(reasons.includes('파일 없음'), '사유=파일 없음');
}

console.log('== 권장 문서만 없으면 FAIL 아님 ==');
{
  const root = makeTree({ ...FULL, 'slack-bot/docs/DEMO.md': undefined });
  fs.rmSync(path.join(root, 'slack-bot/docs/DEMO.md'), { force: true });
  const r = checkFeature(FEATURE, root);
  eq(r.ok, true, '문서 누락만으로는 ok=true 유지');
  eq(r.missingDocs.length, 1, '권장 문서 누락 1건 보고');
}

console.log('== 매니페스트 필터 ==');
{
  const manifest = { features: [FEATURE, { id: 'other', title: '다른 기능', files: ['x.js'], wiring: [] }] };
  const root = makeTree(FULL);
  eq(checkManifest(manifest, root, 'demo-feature').length, 1, 'feature 필터 1건만');
  eq(checkManifest(manifest, root, '').length, 2, '필터 없으면 전체');
  fs.rmSync(root, { recursive: true, force: true });
}

console.log('== 실제 매니페스트 × 참조 원본(저장소) ==');
{
  const manifestPath = path.join(scriptDir, 'slackbot-deploy-features.json');
  ok(fs.existsSync(manifestPath), '매니페스트 파일 존재');
  const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
  const results = checkManifest(manifest, repoRoot, '');
  ok(results.length >= 1, 'feature 1개 이상');
  for (const r of results) {
    ok(r.ok, `참조 원본에서 feature '${r.id}' 통과`);
  }
}

console.log('== 실제 매니페스트 × 빈 배포 트리(결함 재현) ==');
{
  const manifestPath = path.join(scriptDir, 'slackbot-deploy-features.json');
  const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
  const root = makeTree({ 'slack-bot/index.js': '// 배포본에 워치독 배선 없음\n' });
  const results = checkManifest(manifest, root, '');
  for (const r of results) {
    eq(r.ok, false, `빈 배포 트리에서 feature '${r.id}' FAIL`);
  }
  fs.rmSync(root, { recursive: true, force: true });
}

console.log(`\n결과: pass=${pass} fail=${fail}`);
process.exit(fail === 0 ? 0 : 1);
