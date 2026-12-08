# gh -> git 전환 매핑 (2026-12-08)

사유: gh(GitHub CLI) 토큰이 무효라 gh 호출이 전부 실패한다. 코드에서 gh 실행을 제거하고 plain `git` 으로 번역한다.
git 으로 번역이 안 되는 것은 `UNAVAILABLE(no gh)` 로 명시하고 fail-closed(또는 기존 비치명 규약)로 둔다 — 조용히 통과시키지 않는다.

공통 한계: git 에는 **PR 번호·제목·본문·코멘트·CI 체크·draft/fork·열림/닫힘 상태가 없다.**
머지된 PR 의 번호만 머지 커밋 제목(`Merge pull request #N from o/B`)에서 복원한다. 미머지 브랜치는 `number=0, branchOnly=true`
로 내보내며 번호를 꾸며내지 않는다(번호가 필요한 경로는 그 행을 쓰지 않는다).

## 번역 어댑터
- Node: `scripts/gissue/lib/git-pr-shim.mjs` (`execGit`) — `lib/pr-lookup.mjs` 의 구 `execGh` 실서비스 경로를 대체. 테스트 주입점 `setGhSpawn` 은 유지.
- PowerShell: `scripts/gissue/gissue-audit-lib.ps1` 의 `Invoke-GhPrQuery`(이름 유지, 내부는 git).

## 매핑표

| 파일 | 구 gh 호출 | 대체 | 상태 |
|---|---|---|---|
| lib/pr-lookup.mjs (`findIssuePrsInRepo`) | `gh pr list --head B --state all` | `git ls-remote --heads <remote> B` + (로컬) `merge-base --is-ancestor` / 머지 커밋 제목에서 번호 | 대체(번호는 머지분만) |
| lib/pr-lookup.mjs | `gh pr list --search giip-N` | `git ls-remote --heads <remote> '*giip-N*'` (브랜치명만; 제목/본문 검색 불가) | 부분 대체 |
| lib/pr-lookup.mjs (`findIssuePrsByBranchInRepo`) | `gh api repos/S/branches` | `git ls-remote --heads https://github.com/S.git` | 대체 |
| lib/pr-lookup.mjs (`findIssuePrsInOrg`) | `gh search prs` x5, `gh search commits` x2, `gh api repos/S/commits/SHA/pulls` | - | UNAVAILABLE(no gh) — errors 로 기록, 조직 전 탐색은 결과 0 |
| gissue-audit-lib.ps1 `Invoke-GhPrQuery` | `gh pr list --head/--search`, `gh pr view N` | 위와 동일 / `git ls-remote <remote> refs/pull/N/head`(존재만) | 대체/부분 |
| gissue-audit-lib.ps1 `Get-PrDiffSummary` | `gh pr view --json files`, `gh pr diff` | 이미 있던 `git fetch refs/pull/N/head` + `git diff` 경로만 유지, clone 없을 때 gh 폴백 제거 | 대체(clone 필요), 없으면 UNAVAILABLE |
| merge-standing-prs.ps1 | `gh api repos/{owner}/{repo}/pulls?state=open` (+ gh_usage_log) | - (열린 PR/draft/fork 는 git 에 없음; 브랜치만으로 머지하면 PR 아닌 브랜치를 밀어 넣게 됨) | UNAVAILABLE — 레포별 자동 머지 생략(fail-closed). 머지 로직은 보존 |
| run-gissue-claude.ps1 `Get-GissueRepoMaintOpenPrs` | `gh pr list --state open --json number,mergeable,statusCheckRollup` | - | UNAVAILABLE — throw(기존 gh 실패 경로와 동일 규약) |
| run-gissue-claude.ps1 preflight | `Get-Command gh` 의존 점검 | 제거 | 제거 |
| run-gissue-claude.ps1 프롬프트 텍스트 | `gh pr view/list/checks/run view` 지시 | `git ls-remote`/`merge-base` 지시, CI·PR 생성은 UNAVAILABLE 명시 | 문구 대체 |
| pr-attribution-lib.ps1 `Get-CandidatePrs` | `gh pr list --json files` | - | UNAVAILABLE — 후보 0건(부작용 없음) |
| pr-attribution-lib.ps1 `Test-PrAlreadyAttributed` | `gh pr view --json comments` | - | UNAVAILABLE — "이미 귀속됨"으로 간주(중복 코멘트 방지, fail-closed) |
| pr-attribution-sweep.ps1 | `gh pr view/list --json`, `gh pr comment`, `gh pr close` | - | UNAVAILABLE — 조회 0건/코멘트·close 하지 않음 + 로그 |
| review-done-audit.ps1 `Get-PrUpdatedAtHours` | `gh pr list --state open --search giip-N --json updatedAt` | 미머지 원격 브랜치 `*giip-N*` tip 커밋 시각(`git log -1 --format=%cI`) | 근사 대체(코멘트 활동 미반영) |
| pr-gate-sweep.ps1 / run-gate-escalation-recheck.ps1 / review-merged-presweep.ps1 / review-done-audit.ps1 프롬프트 | `gh pr create/list/view/checks` 안내 문구 | `git ls-remote`, `git diff --name-only origin/<base>...origin/<head>`, `merge-base --is-ancestor` | 문구 대체 |
| slack-bot/task-manager.js `ensurePR` | `gh pr list --head`(기존 PR), `gh pr create` | PR 생성 불가 → compare URL `https://github.com/<o>/<r>/compare/<base>...<head>?expand=1` 반환(기존 폴백 규약: "PR 미생성, 수동 생성") | UNAVAILABLE(PR 생성) + compare URL |
| slack-bot/task-manager.js `findBlockingPRs` | `gh pr list --state open --json files` | - | UNAVAILABLE — 기존 비치명 규약대로 빈 배열(게이트 미적용) + 로그 |
| slack-bot/tools/test-live-pipeline.js | `gh auth status` | `git ls-remote --exit-code origin HEAD` (원격 접근만; PR 권한 확인 불가) | 부분 대체 |

## 이미 gh 무관(변경 없음)
- `worktree-safety.ps1`, `cleanup-worktrees.ps1`, `lib/gh-cache.ps1`, `lib/git-merged-branches.mjs`: 머지 판정이 이미 git(`git-merged-branches.mjs`) 기반이다. 남은 `gh` 언급은 주석/사유 문자열뿐이다.
- `gh auth setup-git`: 이 레포 어디에서도 사용하지 않았다 → 대체 없음(의존 없음).

## 알려진 영향 (불확실성)
- 번호 없는 미머지 PR: `Test-IssueHasPr`(번호 불요)는 브랜치가 있으면 "PR 있음"으로 인정한다(how=`exact-git`). `Get-IssuePrInfo`/Node `selectPrimaryPr`(번호 필수)는 그 PR 을 대표 PR 로 쓰지 못한다.
- 제목/본문에만 isn 이 있고 브랜치명엔 없는 PR, 조직 전 탐색, 커밋 검색 경로는 탐지되지 않는다 → "PR 없음" 판정이 늘 수 있다(되돌림은 기존 게이트 `UNFULFILLED` 규칙에 의존).
- 비공개 레포의 slug ls-remote 는 컨테이너의 git credential 설정에 의존한다(gh auth setup-git 없음).
