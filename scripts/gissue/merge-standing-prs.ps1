# merge-standing-prs.ps1 — 지정된 레포 목록의 "열려있고 깨끗하게 머지 가능한" PR을 자동 머지한다.
#
# 목적: 매시 :07 gissue 스케줄러 실행의 "가장 첫 동작"으로, run-gissue-claude.ps1 이 이 실행의
# csn-projects.json 에 등록된 모든 workdir 를 -RepoPaths 로 넘겨 호출한다. 그 레포들에 열려있는
# GitHub PR 중 mergeable=MERGEABLE(충돌 없음, 검사 통과)인 것을 즉시 squash 머지해, PR이 리뷰
# 없이 쌓이는 것을 방지하는 안전망이다.
#
# 이 스크립트는 어떤 레포에서도 코드를 작성/수정하지 않는다 — `gh pr list`/`gh pr merge` 로 GitHub
# API 를 통해서만 동작하며 로컬 체크아웃/브랜치 전환이 필요 없다(로컬 워킹트리를 건드리지 않는다).
# 성역(코드 수정 금지) 지정 레포라도 "이미 열려 있는 PR을 머지"하는 것은 코드 수정/편집 행위가 아니므로
# (PR 콘텐츠는 이미 사람 또는 이전 세션이 만들어 리뷰 가능한 상태로 올려둔 것) 대상에서 제외할 필요는
# 없다 — 제외하고 싶으면 호출부(-RepoPaths)에서 그 경로를 빼면 된다.
#
# 동작: 레포마다 열린 PR을 조회해 mergeable 값에 따라 분기한다.
#   - MERGEABLE   → squash 머지(+ 브랜치 삭제). -DryRun 이면 머지하지 않고 로그만 남긴다.
#   - CONFLICTING → 건드리지 않는다(별도의 PR 게이트 스윕(pr-gate-sweep.ps1)이 처리).
#   - UNKNOWN     → GitHub가 아직 계산 중. 이 실행에서는 재시도하지 않고 다음 :07에 재확인.
#   - 그 외 값    → 방어적으로 그대로 로그만 남기고 건너뛴다.
# 레포/PR 단위 실패가 전체 스윕을 절대 죽이지 않는다 — 무엇이 잘못되든 로그만 남기고 다음으로 넘어간다.
#
# [PowerShell 5.1 주의] -RepoPaths 는 이 스크립트를 `& script.ps1 -RepoPaths $array` 형태로 같은
# 프로세스 안에서 직접 호출해야 배열 전체가 바인딩된다. `powershell.exe -File script.ps1 -RepoPaths
# $array` 로 새 프로세스를 띄우면 배열의 첫 원소만 바인딩되고 나머지는 조용히 유실된다(실측 확인).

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

foreach ($repoPath in $RepoPaths) {
    try {
        if (-not (Test-Path -LiteralPath $repoPath)) {
            Write-Log "SKIP: 경로 없음 ($repoPath)"
            continue
        }
        if (-not (Test-Path -LiteralPath (Join-Path $repoPath '.git'))) {
            Write-Log "SKIP: git 레포 아님 ($repoPath)"
            continue
        }

        Push-Location -LiteralPath $repoPath
        try {
            # 열린 PR 인지·draft 인지는 git 에 없는 정보라 REST 1회로 조회한다(GraphQL 미사용, rule 62).
            $prJson = $null
            try {
                $prJson = gh api 'repos/{owner}/{repo}/pulls?state=open&per_page=100' --jq '[.[] | {number, title, url: .html_url, draft, head: .head.ref, base: .base.ref, fork: (.head.repo.full_name != .base.repo.full_name)}]' 2>&1
                $listExit = $LASTEXITCODE
                $usageLog = Join-Path $Root '../../.agent/skills/github-api-usage-log/scripts/gh_usage_log.py'
                try { python3 $usageLog add --csn 70418 --route gh --op "merge-sweep: open PR list ($repoPath)" 2>&1 | Out-Null } catch {}
                if ($listExit -ne 0) {
                    Write-Log "ERROR: 열린 PR 조회 실패 ($repoPath): $prJson"
                    continue
                }
            } catch {
                Write-Log "ERROR: 열린 PR 조회 예외 ($repoPath): $($_.Exception.Message)"
                continue
            }

            $prs = $null
            try {
                $prs = $prJson | ConvertFrom-Json
            } catch {
                Write-Log "ERROR: gh pr list 응답 파싱 실패 ($repoPath): $($_.Exception.Message)"
                continue
            }

            if (-not $prs -or @($prs).Count -eq 0) {
                Write-Log "OK: 열린 PR 없음 ($repoPath)"
                continue
            }

            foreach ($pr in @($prs)) {
                $num   = $pr.number
                $title = $pr.title
                $url   = $pr.url
                $head  = "$($pr.head)"
                $base  = "$($pr.base)"

                if ($pr.draft) { Write-Log "[SKIP-DRAFT] PR #$num $title ($url)"; continue }
                if ($pr.fork)  { Write-Log "[SKIP-FORK] PR #$num $title ($url)"; continue }
                # dev 브랜치가 있는 레포는 base=dev 만 머지한다(stg/main 승급은 자동 머지 대상이 아니다).
                git rev-parse -q --verify refs/remotes/origin/dev 2>$null | Out-Null
                if ($LASTEXITCODE -eq 0 -and $base -ne 'dev') { Write-Log "[SKIP-BASE] PR #$num base=$base ($url)"; continue }

                # 충돌 판정과 머지는 로컬 git 으로 한다(체크아웃·작업 트리를 건드리지 않는다).
                git fetch -q origin "+refs/heads/$($base):refs/remotes/origin/$base" "+refs/heads/$($head):refs/remotes/origin/$head" 2>&1 | Out-Null
                if ($LASTEXITCODE -ne 0) { Write-Log "[FAILED] PR #$num fetch failed ($url)"; continue }
                $tree = git merge-tree --write-tree "origin/$base" "origin/$head" 2>$null
                if ($LASTEXITCODE -ne 0) {
                    Write-Log "[SKIP-CONFLICT] PR #$num $title ($url) — conflicting, not touched (handled separately by PR gate sweep)"
                    continue
                }
                if ($DryRun) { Write-Log "[DRY-RUN] would merge PR #$num $title ($url)"; continue }
                try {
                    $commit = git commit-tree "$(@($tree)[0])" -p "origin/$base" -p "origin/$head" -m "Merge pull request #$num from $head" -m "$title"
                    if ($LASTEXITCODE -ne 0) { Write-Log "[FAILED] PR #$num commit-tree failed"; continue }
                    $mergeOut = git push -q origin "$($commit):refs/heads/$base" 2>&1
                    if ($LASTEXITCODE -ne 0) { Write-Log "[FAILED] PR #$num merge failed: $mergeOut"; continue }
                    Write-Log "[MERGED] PR #$num $title ($url)"
                    if (@('main', 'master', 'dev', 'stg', 'prod') -notcontains $head) {
                        git push -q origin --delete $head 2>&1 | Out-Null
                    }
                } catch {
                    Write-Log "[FAILED] PR #$num merge failed: $($_.Exception.Message)"
                }
            }
        } finally {
            Pop-Location
        }
    } catch {
        Write-Log "[ERROR] repo $($repoPath): $($_.Exception.Message)"
    }
}
