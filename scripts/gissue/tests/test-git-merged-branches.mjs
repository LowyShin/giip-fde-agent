// git-merged-branches.mjs: 머지된 브랜치만 골라내는지 임시 저장소로 확인한다.
import { spawnSync } from 'node:child_process';
import assert from 'node:assert';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { mergedBranches } from '../lib/git-merged-branches.mjs';

const root = fs.mkdtempSync(path.join(os.tmpdir(), 'gmb-'));
const origin = path.join(root, 'origin.git');
const repo = path.join(root, 'repo');
const git = (...a) => {
  const r = spawnSync('git', ['-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', ...a], { encoding: 'utf8' });
  assert.strictEqual(r.status, 0, `git ${a.join(' ')}: ${r.stderr}`);
};
const commit = (file, text) => { fs.writeFileSync(path.join(repo, file), text); git('add', '-A'); git('commit', '-qm', file); };
const branch = (name, ...files) => { git('checkout', '-qb', name, 'main'); files.forEach((f) => commit(f, `${f}\n`)); git('checkout', '-q', 'main'); };

try {
  spawnSync('git', ['init', '-q', '--bare', '-b', 'main', origin]);
  spawnSync('git', ['clone', '-q', origin, repo]);
  git('checkout', '-qb', 'main');
  commit('base', 'base\n');
  branch('by-merge', 'm1');
  branch('by-squash', 's1', 's2');
  branch('open', 'o1');
  git('branch', 'fresh', 'main');
  git('merge', '-q', '--no-ff', '-m', 'merge', 'by-merge');
  git('merge', '-q', '--squash', 'by-squash');
  git('commit', '-qm', 'squash');
  commit('later', 'later\n');
  git('push', '-q', 'origin', 'main');

  const names = (await mergedBranches(repo)).map((r) => r.headRefName).sort();
  assert.deepStrictEqual(names, ['by-merge', 'by-squash']);
  console.log('PASS: merge/squash 는 머지됨, 열린 브랜치·새 브랜치는 미머지');
} finally {
  fs.rmSync(root, { recursive: true, force: true });
}
