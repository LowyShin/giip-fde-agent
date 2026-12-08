/**
 * gh(GitHub CLI) 인자 모양을 plain git 으로 번역하는 어댑터 (2026-12-08: gh 토큰 무효 → gh 사용 중단).
 * 매핑 표: scripts/gissue/GH_TO_GIT.md
 *
 * 번역 가능:  `pr list --head B`, `pr list --search <term>`(브랜치명 필터로만), `api repos/S/branches`
 * UNAVAILABLE(no gh): `search prs`, `search commits`, `api repos/S/commits/SHA/pulls`, 그 외 전부.
 *
 * PR 번호는 git 에 없다 — 머지된 PR 은 머지 커밋 제목("Merge pull request #N from o/B")에서 복원하고,
 * 미머지 브랜치는 number=0 + branchOnly=true 로 내보낸다. 번호를 꾸며내지 않는다(호출부의 number>0 필터가
 * 이를 "번호 있는 PR" 로 세지 않는다).
 */
import { spawnSync } from 'node:child_process';

export const UNAVAILABLE = 'UNAVAILABLE(no gh)';

function git(args, cwd) {
  const r = spawnSync('git', args, {
    cwd, encoding: 'utf8', windowsHide: true, timeout: 60000,
    env: { ...process.env, GIT_TERMINAL_PROMPT: '0' },
  });
  return { status: r.status, out: r.stdout || '', err: (r.stderr || '').trim().slice(0, 160) };
}

function lsHeads(cwd, slug, pattern) {
  const a = ['ls-remote', '--heads', slug ? `https://github.com/${slug}.git` : 'origin'];
  if (pattern) a.push(pattern);
  const r = git(a, slug ? undefined : cwd);
  if (r.status !== 0) return { ok: false, err: r.err || 'ls-remote failed', heads: [] };
  const heads = r.out.split('\n').filter(Boolean).map((l) => {
    const [sha, ref] = l.split('\t');
    return { sha, name: (ref || '').replace(/^refs\/heads\//, '') };
  });
  return { ok: true, heads };
}

/** 로컬 clone 의 머지 커밋 제목에서 머지된 PR 번호 복원. */
function mergedInfo(cwd, branch) {
  if (!cwd) return { merged: false, number: 0 };
  const esc = branch.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const r = git(['log', 'origin/HEAD', '--merges', '-E', `--grep=from [^ ]*/${esc}$`, '--format=%s', '-n', '1'], cwd);
  const m = r.status === 0 && /#(\d+)/.exec(r.out);
  return m ? { merged: true, number: Number(m[1]) } : { merged: false, number: 0 };
}

function branchRow(cwd, slug, name) {
  const mi = slug ? { merged: false, number: 0 } : mergedInfo(cwd, name);
  let merged = mi.merged;
  if (!slug && !merged) merged = git(['merge-base', '--is-ancestor', `origin/${name}`, 'origin/HEAD'], cwd).status === 0;
  const url = slug ? `https://github.com/${slug}/tree/${name}` : '';
  return { number: mi.number, state: merged ? 'MERGED' : 'OPEN', url, title: '', body: '', headRefName: name, branchOnly: mi.number === 0 };
}

/** @returns {{ok:boolean, rows:any[], err?:string}} — execGh 와 같은 계약. */
export function execGit(args, cwd) {
  const a = [...args];
  let slug = '';
  const ri = a.indexOf('--repo');
  if (ri >= 0) { slug = String(a[ri + 1] || ''); a.splice(ri, 2); }
  if (a[0] === 'pr' && a[1] === 'list') {
    if (!slug && cwd) git(['fetch', '-q', 'origin'], cwd);
    const hi = a.indexOf('--head');
    if (hi >= 0) {
      const b = a[hi + 1];
      const ls = lsHeads(cwd, slug, b);
      if (!ls.ok) return { ok: false, rows: [], err: ls.err };
      const rows = ls.heads.filter((h) => h.name === b).map((h) => branchRow(cwd, slug, h.name));
      if (!rows.length && !slug) {   // 머지 후 브랜치가 삭제된 경우
        const mi = mergedInfo(cwd, b);
        if (mi.merged) rows.push({ number: mi.number, state: 'MERGED', url: '', title: '', body: '', headRefName: b });
      }
      return { ok: true, rows };
    }
    const si = a.indexOf('--search');
    if (si >= 0) {
      const ls = lsHeads(cwd, slug, `*${String(a[si + 1] || '')}*`);
      if (!ls.ok) return { ok: false, rows: [], err: ls.err };
      return { ok: true, rows: ls.heads.map((h) => branchRow(cwd, slug, h.name)) };
    }
    return { ok: false, rows: [], err: `${UNAVAILABLE}: pr list without --head/--search` };
  }
  if (a[0] === 'api' && /^repos\/[^/]+\/[^/]+\/branches/.test(a[1] || '')) {
    const sl = a[1].split('/').slice(1, 3).join('/');
    const ls = lsHeads(undefined, sl, null);
    return ls.ok ? { ok: true, rows: ls.heads.map((h) => ({ name: h.name })) } : { ok: false, rows: [], err: ls.err };
  }
  return { ok: false, rows: [], err: `${UNAVAILABLE}: ${a.slice(0, 2).join(' ')}` };
}
