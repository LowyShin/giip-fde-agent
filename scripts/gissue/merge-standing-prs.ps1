# merge-standing-prs.ps1 — (비활성) 지정된 레포 목록의 "열려있고 깨끗하게 머지 가능한" PR 자동 머지 스윕
#
# [NO-GH] 사용자 지시 2026-12-08: 스케줄러 gh 제거 — 이 스크립트는 진입 즉시 로그만 남기고 종료한다(머지 0건).
#
# 용도(종전): 매시 :07 gissue 스케줄러 실행의 "가장 첫 동작"으로, run-gissue-claude.ps1 이 csn-projects.json 의 모든
#   workdir 를 -RepoPaths 로 넘겨 호출했다. 그 레포들에 열려있는 GitHub PR 중 충돌 없는 것을 squash 머지해 PR 이
#   리뷰 없이 쌓이는 것을 막는 안전망이었다.
# 처리(종전): 레포마다 `gh api repos/{owner}/{repo}/pulls?state=open` 으로 열린 PR 목록(번호·제목·draft·head/base·fork)을
#   얻고, draft/fork/base 가 dev 가 아닌 PR 은 건너뛴 뒤, `git fetch` + `git merge-tree --write-tree` 로 충돌을 판정해
#   `git commit-tree` + `git push origin <commit>:refs/heads/<base>` 로 머지하고 head 브랜치를 원격 삭제했다
#   (머지·충돌 판정은 giip 7881 / 커밋 9f62c5e 에서 이미 gh 없이 git 이었다).
# 저장처(종전): 로그 scripts/gissue/logs/gissue_merge_sweep.log, GitHub API 사용 이력 .agent/skills/github-api-usage-log.
# 소비처(종전): 사람(로그), run-gissue-claude.ps1 의 회차 시작 단계.
# 왜 안 쓰이게 됐나: 열린 PR 목록(draft 여부·base·fork)은 git 만으로는 알 수 없고, 이 정보를 얻는 `gh api` 호출이
#   GitHub API 한도 소진 반복 마비의 원인이었다(사용자 지시 2026-12-08: 스케줄러 gh 제거). 판정 불가 = 아무것도 하지 않는다.
# 종전 본문: git 커밋 c4aa58a 의 scripts/gissue/merge-standing-prs.ps1. 되살리려면 PR 목록을 얻는 gh 외 수단이 먼저 필요하다.
#
# 호출부 계약은 그대로다: `& script.ps1 -RepoPaths $array [-DryRun]` 로 같은 프로세스에서 호출되며, 이 스크립트는
#   `exit` 를 쓰지 않고 `return` 으로 끝난다(호출한 러너를 죽이지 않는다 — 종료 의미상 코드 0).

param(
    [string[]]$RepoPaths = @(),
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

$Root   = Split-Path -Parent $MyInvocation.MyCommand.Path
$LogDir = Join-Path $Root 'logs'
if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Force -Path $LogDir > $null }
$LogFile = Join-Path $LogDir 'gissue_merge_sweep.log'

function Write-Log($msg) {
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line = "[$ts] [merge-sweep] $msg"
    $line | Out-File -FilePath $LogFile -Append -Encoding UTF8
    Write-Output $line
}

Write-Log "[NO-GH] 사용자 지시 2026-12-08: 스케줄러 gh 제거 — 이 판정/작업은 수행하지 않음 (merge-standing-prs: 대상 레포 $(@($RepoPaths).Count)개, 머지 0건)"
return
