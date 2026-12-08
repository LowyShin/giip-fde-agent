#!/usr/bin/env node
// 머지된 로컬 브랜치를 GitHub API 없이 git 만으로 판정한다 (rule 62, giip 7881).
// 출력: [{"headRefName": "..."}] — 종전 `gh pr list --state merged --json headRefName` 와 같은 모양.
//
// 머지로 보는 근거는 둘뿐이다(애매하면 미머지 = 삭제하지 않는다):
//   a) 브랜치 끝이 base 머지 커밋의 2번째 이후 부모다 (merge commit)
//   b) 브랜치 끝이 base 의 조상이 아니고, 브랜치 전체 diff 의 patch-id 가 base 커밋 하나와 같다 (squash)
// 커밋이 없는 새 브랜치는 어느 쪽에도 해당하지 않는다.
import { spawn, spawnSync } from 'node:child_process';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const PROTECTED = new Set(['main', 'master', 'dev', 'stg', 'prod']);

function git(repo, args, input) {
  const r = spawnSync('git', ['-C', repo, ...args], { encoding: 'utf8', input, maxBuffer: 1 << 28, windowsHide: true });
  return { ok: r.status === 0, out: r.stdout || '', err: r.stderr || String(r.error || '') };
}

function must(repo, args, input) {
  const r = git(repo, args, input);
  if (!r.ok) throw new Error(`git ${args[0]} 실패: ${r.err.trim().slice(0, 160)}`);
  return r.out;
}

/** base 커밋들의 patch-id. 출력이 커서 `git log -p | git patch-id` 를 스트림으로 잇는다. */
function basePatchIds(repo, bases) {
  return new Promise((resolve, reject) => {
    const log = spawn('git', ['-C', repo, 'log', '-p', '--no-merges', '-n', '5000', ...bases], { windowsHide: true });
    const pid = spawn('git', ['-C', repo, 'patch-id', '--stable'], { windowsHide: true });
    let out = '';
    let logCode = null;
    log.stdout.pipe(pid.stdin);
    log.stderr.resume();
    pid.stdout.on('data', (d) => { out += d; });
    log.on('close', (c) => { logCode = c; });
    log.on('error', reject);
    pid.on('error', reject);
    pid.on('close', (c) => {
      if (c !== 0 || (logCode !== null && logCode !== 0)) return reject(new Error('base patch-id 계산 실패'));
      resolve(new Set(out.split('\n').filter(Boolean).map((l) => l.split(' ')[0])));
    });
  });
}

export async function mergedBranches(repo, { fetch = true } = {}) {
  if (fetch) must(repo, ['fetch', '-q', 'origin']);
  const bases = ['origin/HEAD', 'origin/dev', 'origin/main', 'origin/master']
    .filter((b) => git(repo, ['rev-parse', '-q', '--verify', `${b}^{commit}`]).ok);
  if (!bases.length) throw new Error('origin base 브랜치 없음');

  const mergeParents = new Set();
  for (const line of must(repo, ['log', '--merges', '--format=%P', ...bases]).split('\n')) {
    for (const p of line.split(' ').slice(1)) mergeParents.add(p);
  }

  const merged = [];
  const squashCandidates = [];
  for (const line of must(repo, ['for-each-ref', '--format=%(objectname) %(refname:short)', 'refs/heads']).split('\n').filter(Boolean)) {
    const [tip, name] = line.split(' ');
    if (PROTECTED.has(name)) continue;
    if (mergeParents.has(tip)) { merged.push(name); continue; }
    if (bases.some((b) => git(repo, ['merge-base', '--is-ancestor', tip, b]).ok)) continue;
    squashCandidates.push([tip, name]);
  }

  if (squashCandidates.length) {
    const ids = await basePatchIds(repo, bases);
    for (const [tip, name] of squashCandidates) {
      const mb = git(repo, ['merge-base', bases[bases.length > 1 ? 1 : 0], tip]);
      if (!mb.ok) continue;
      const diff = git(repo, ['diff', mb.out.trim(), tip]);
      if (!diff.ok || !diff.out) continue;
      const id = git(repo, ['patch-id', '--stable'], diff.out).out.split(' ')[0];
      if (id && ids.has(id)) merged.push(name);
    }
  }
  return merged.map((headRefName) => ({ headRefName }));
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  mergedBranches(process.argv[2] || '.')
    .then((rows) => process.stdout.write(JSON.stringify(rows)))
    .catch((e) => { process.stderr.write(e.message); process.exit(1); });
}
