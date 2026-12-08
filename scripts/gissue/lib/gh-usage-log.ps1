# gh-usage-log.ps1 — GitHub API 사용 이력 기록 (러너 프로세스 내장용, dot-source 전용)
#
# 표준: giipprj-hub wiki/specs/github-api-usage-tracking-spec.md v1.0 /
#       giip-fde-agent 스킬 github-api-usage-log.
# 엔진 세션은 정본 도구(gh_usage_log.py)가 기록하고, 러너 프로세스 자신이 부르는
# gh 호출은 이 헬퍼가 같은 형식으로 기록한다 — 기록이 없다는 이유로 가장 큰
# 상시 소비처(러너)가 합산에서 빠지지 않게 하기 위함이다 (giip 7862 조사).
#
# 기록 형식 (정본 도구와 동일): {"ts": "<yyyy-MM-dd HH:mm:ss> JST", "csn": "<문자열>",
#   "issue": <번호|null>, "route": "gh", "op": "<작업>", "snapshot": null}
# snapshot 은 null 로 둔다 — 이 헬퍼는 핫 패스(머지판정)에서 불리므로, 스냅샷 확보를
# 위한 추가 API 호출(gh api rate_limit)을 만들지 않는다. 스냅샷은 엔진 쪽 정본
# 도구와 VM 측 기록이 담당한다.
# 로그 위치: $env:GITHUB_API_USAGE_LOG 가 있으면 그곳, 없으면
#   $HOME/workspace/github-api-usage/log.jsonl (호스트 로컬 원본 — VM 원본과의
#   병합은 별도 수집 절차가 담당한다).
# CSN 귀속: -Csn 명시 → 호출자 스코프의 $csn → '33' (사양서의 폴백 순서).
# 실패해도 절대 던지지 않는다 — 기록 실패가 러너 본업을 막지 않는다.

function Get-GissueJstNow {
    $tz = $null
    try { $tz = [System.TimeZoneInfo]::FindSystemTimeZoneById('Tokyo Standard Time') } catch {}
    if (-not $tz) { try { $tz = [System.TimeZoneInfo]::FindSystemTimeZoneById('Asia/Tokyo') } catch {} }
    if ($tz) { return [System.TimeZoneInfo]::ConvertTimeFromUtc([DateTime]::UtcNow, $tz) }
    return [DateTime]::UtcNow.AddHours(9)
}

function Write-GissueGhUsageLog {
    param(
        [Parameter(Mandatory = $true)][string]$Op,
        [string]$Route = 'gh',
        [string]$Csn,
        [int]$Issue = 0
    )
    try {
        if (-not $Csn) {
            $scopeVar = Get-Variable -Name 'csn' -Scope 1 -ErrorAction SilentlyContinue
            if ($scopeVar -and "$($scopeVar.Value)") { $Csn = "$($scopeVar.Value)" }
        }
        if (-not $Csn) { $Csn = '33' }
        $logPath = $env:GITHUB_API_USAGE_LOG
        if (-not $logPath) { $logPath = Join-Path $HOME 'workspace/github-api-usage/log.jsonl' }
        $dir = Split-Path -Parent $logPath
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $rec = [ordered]@{
            ts       = (Get-GissueJstNow).ToString('yyyy-MM-dd HH:mm:ss') + ' JST'
            csn      = "$Csn"
            issue    = $(if ($Issue -gt 0) { $Issue } else { $null })
            route    = $Route
            op       = $Op
            snapshot = $null
        }
        $line = ($rec | ConvertTo-Json -Compress) + "`n"
        [System.IO.File]::AppendAllText($logPath, $line, (New-Object System.Text.UTF8Encoding($false)))
    } catch {}
}
