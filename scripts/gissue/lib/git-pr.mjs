#!/usr/bin/env node
// PR 조회를 GitHub API 없이 git 으로 답한다 (giip 7881). 인자와 출력은 쓰던 `gh pr ...` 와 같은 모양이다.
//   node git-pr.mjs pr list [--head B] [--search T] [--state open|merged|all] [--limit N] [--json f,..] [--repo o/r]
//   node git-pr.mjs pr view N --json f,.. | pr diff N
// 근거: 머지 커밋 "Merge pull request #N from .." / squash 제목 "(#N)" / refs/pull/N/head.
// git 에 없는 것: draft 여부, 본문 전체, 코멘트(빈 배열), CI 결과. 닫혔지만 브랜치가 남은 PR 은 OPEN 으로 보인다.
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

function run(cwd, args) {
  const r = spawnSync('git', args, { cwd, encoding: 'utf8', maxBuffer: 1 << 28, windowsHide: true, timeout: 120000 });
  if (r.status !== 0) throw new Error(`git ${args[0]}: ${(r.stderr || String(r.error)).trim().slice(0, 160)}`);
  return r.stdout;
}
const lines = (s) => s.split('\n').filter(Boolean);

function slugOf(url) {
  const m = url.trim().match(/github\.com[:/]([^/]+\/[^/]+?)(\.git)?$/);
  return m ? m[1] : '';
}

/** 로컬 clone 의 PR 목록. remote 는 ls-remote 1회로 읽는다(git 프로토콜). */
export function prsOf(cwd) {
  // 같은 레포를 이슈마다 다시 읽지 않도록 5분 캐시(.git 안).
  const cache = path.resolve(cwd, run(cwd, ['rev-parse', '--git-common-dir']).trim(), 'giip-pr-cache.json');
  try {
    if (Date.now() - fs.statSync(cache).mtimeMs < 300000) return JSON.parse(fs.readFileSync(cache, 'utf8'));
  } catch { /* 캐시 없음 */ }
  const list = readPrs(cwd);
  try { fs.writeFileSync(cache, JSON.stringify(list)); } catch { /* 쓰기 불가면 캐시 생략 */ }
  return list;
}

function readPrs(cwd) {
  const slug = slugOf(run(cwd, ['remote', 'get-url', 'origin']));
  run(cwd, ['fetch', '-q', '--prune', 'origin']);
  const pullHead = new Map();
  const heads = new Map();
  for (const l of lines(run(cwd, ['ls-remote', 'origin', 'refs/pull/*/head', 'refs/heads/*']))) {
    const [sha, ref] = l.split('\t');
    const m = ref.match(/^refs\/pull\/(\d+)\/head$/);
    if (m) pullHead.set(Number(m[1]), sha);
    else heads.set(ref.slice('refs/heads/'.length), sha);
  }
  const prs = new Map();
  const add = (n, o) => {
    if (!prs.has(n)) prs.set(n, { number: n, url: `https://github.com/${slug}/pull/${n}`, body: '', comments: [], headRefName: '', mergedAt: null, mergeCommit: '', ...o });
  };
  const bases = ['origin/dev', 'origin/main', 'origin/master', 'origin/stg'].filter((b) => {
    try { run(cwd, ['rev-parse', '-q', '--verify', b]); return true; } catch { return false; }
  });
  if (bases.length) {
    for (const rec of run(cwd, ['log', '-n', '8000', '--format=%H%x1f%cI%x1f%s%x1f%b%x1e', ...bases]).split('\x1e')) {
      const [sha, date, subject = '', body = ''] = rec.replace(/^\n/, '').split('\x1f');
      let m = subject.match(/^Merge pull request #(\d+) from (\S+)/);
      if (m) {
        const from = m[2];
        const owner = slug.split('/')[0];
        add(Number(m[1]), { state: 'MERGED', mergedAt: date, mergeCommit: sha, headRefName: from.startsWith(`${owner}/`) ? from.slice(owner.length + 1) : from, title: body.split('\n')[0] || subject, body });
        continue;
      }
      m = subject.match(/\(#(\d+)\)$/);
      if (m && pullHead.has(Number(m[1]))) add(Number(m[1]), { state: 'MERGED', mergedAt: date, mergeCommit: sha, title: subject, body });
    }
  }
  const byTip = new Map([...heads].map(([name, sha]) => [sha, name]));
  for (const [n, sha] of pullHead) {
    if (prs.has(n)) {
      if (!prs.get(n).headRefName) prs.get(n).headRefName = byTip.get(sha) || '';
      continue;
    }
    const name = byTip.get(sha);
    if (!name || ['dev', 'main', 'master', 'stg'].includes(name)) continue;
    const [updatedAt, title] = run(cwd, ['log', '-1', '--format=%cI%x1f%s', sha]).trim().split('\x1f');
    add(n, { state: 'OPEN', headRefName: name, headRefOid: sha, updatedAt, title });
  }
  return [...prs.values()].sort((a, b) => b.number - a.number);
}

function range(cwd, pr, n) {
  if (pr && pr.mergeCommit) return [`${pr.mergeCommit}^1`, pr.mergeCommit];
  run(cwd, ['fetch', '-q', 'origin', `refs/pull/${n}/head`]);
  const tip = run(cwd, ['rev-parse', 'FETCH_HEAD']).trim();
  let base = 'origin/dev';
  try { run(cwd, ['rev-parse', '-q', '--verify', base]); } catch { base = 'origin/HEAD'; }
  return [run(cwd, ['merge-base', base, tip]).trim(), tip];
}

function filesOf(cwd, pr) {
  return lines(run(cwd, ['diff', '--numstat', ...range(cwd, pr, pr.number)])).map((l) => {
    const [a, d, p] = l.split('\t');
    return { path: p, additions: Number(a) || 0, deletions: Number(d) || 0 };
  });
}

function baseRef(cwd) {
  try { run(cwd, ['rev-parse', '-q', '--verify', 'origin/dev']); return 'origin/dev'; } catch { return 'origin/HEAD'; }
}

function mergeable(cwd, pr) {
  if (pr.state !== 'OPEN') return 'UNKNOWN';
  const r = spawnSync('git', ['merge-tree', '--write-tree', baseRef(cwd), pr.headRefOid], { cwd, windowsHide: true });
  return r.status === 0 ? 'MERGEABLE' : r.status === 1 ? 'CONFLICTING' : 'UNKNOWN';
}

function opt(args, name) {
  const i = args.indexOf(name);
  return i >= 0 ? args[i + 1] : '';
}

export function answer(args, cwd) {
  const [group, verb] = args;
  if (group !== 'pr') throw new Error(`git 으로 답할 수 없는 조회: ${args.slice(0, 2).join(' ')}`);
  const slug = opt(args, '--repo');
  if (slug && slugOf(run(cwd, ['remote', 'get-url', 'origin'])).toLowerCase() !== slug.toLowerCase()) {
    // 다른 레포: clone 이 없으면 PR 존재 여부만 ls-remote 로 확인할 수 있다.
    if (verb !== 'view') throw new Error(`로컬 clone 없음: ${slug}`);
    const n = Number(args[2]);
    if (!run(cwd, ['ls-remote', `https://github.com/${slug}.git`, `refs/pull/${n}/head`]).trim()) throw new Error('PR 없음');
    return { number: n, url: `https://github.com/${slug}/pull/${n}`, state: 'UNKNOWN', title: '', body: '', headRefName: '', comments: [], files: [], mergedAt: null };
  }
  const prs = prsOf(cwd);
  const fields = (opt(args, '--json') || 'number').split(',');
  const pick = (pr) => Object.fromEntries(fields.map((f) => [f, f === 'files' ? filesOf(cwd, pr) : f === 'mergeable' ? mergeable(cwd, pr) : f === 'statusCheckRollup' ? [] : pr[f] ?? null]));
  if (verb === 'list') {
    const state = (opt(args, '--state') || 'open').toUpperCase();
    const head = opt(args, '--head');
    const search = opt(args, '--search').toLowerCase();
    return prs.filter((p) => (state === 'ALL' || p.state === state)
      && (!head || p.headRefName === head)
      && (!search || `${p.title}\n${p.body}\n${p.headRefName}`.toLowerCase().includes(search)))
      .slice(0, Number(opt(args, '--limit')) || 30).map(pick);
  }
  const n = Number(args[2]);
  const pr = prs.find((p) => p.number === n);
  if (!pr) throw new Error(`PR #${n} 를 git 에서 찾지 못함`);
  if (verb === 'view') return pick(pr);
  if (verb === 'diff') return run(cwd, ['diff', ...range(cwd, pr, n)]);
  throw new Error(`지원하지 않는 조회: pr ${verb}`);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    const out = answer(process.argv.slice(2), process.cwd());
    process.stdout.write(typeof out === 'string' ? out : JSON.stringify(out));
  } catch (e) {
    process.stderr.write(e.message);
    process.exit(1);
  }
}
