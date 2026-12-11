# check-ready-and-launch.ps1 — CQE 5분 체크: 처리할 건이 있으면 스케줄러를 기동한다 (giip 8042)
#
# 무엇을: CQE 반복 실행(5분)으로 도는 짧은 체크다. 대상 CSN의 스케줄러 큐를 조회해
#   처리할 건이 있고 스케줄러가 실행 중이 아니면, 그 CSN으로 범위를 좁힌 스케줄러
#   정규 실행(run-gissue-claude.ps1 -OnlyCsn <대상>)을 기동한다. 처리할 건이 없거나
#   이미 실행 중이면 아무것도 하지 않는다.
#
# 왜 CQE 체크인가: 상시 폴링 스크립트나 별도 스케줄 작업을 호스트마다 만들지 않고,
#   이미 호스트에서 도는 CQE 에이전트의 반복 실행에 얹는다. 대상 CSN은 코드가 아니라
#   CQE 등록 파라미터가 정한다 — 이 파일에는 어떤 CSN 번호도 하드코딩하지 않는다.
#
# 기동 형태의 근거 (giip 8042 설계 정합): 건별 -OnlyIsn 은 큐를 지정 1건으로 교체하는
#   "특정 이슈를 지금" 처리용이라 파이프라인 전체를 깨우는 이 체크의 목적과 맞지 않는다.
#   -OnlyCsn 정규 실행은 큐·게이트·락을 일반 경로 그대로 적용한다.
#
# 중복 기동 방지:
#   1) 체크 자체의 단기 락 — CQE 반복이 겹쳐도 같은 판정을 두 번 실행하지 않는다.
#   2) 기동 전 스케줄러 실행 여부 확인 — 실행 중이면 새로 기동하지 않는다(단일 인스턴스).
#   3) "처리할 건" 판정은 스케줄러 자신의 큐(list-issues.js --queue)를 쓴다. 이 큐는
#      신선한 IN_PROGRESS(claim 중)와 [OPS]를 제외하고 NEEDS_DECISION은 큐 상태가
#      아니므로, claim된 이슈가 기동을 유발하지 않는다.
#
# 파라미터 주입 (CQE 등록 시):
#   -TargetCsn  대상 CSN 번호 (필수). 없으면 환경변수 GISSUE_READY_CHECK_CSN.
#   -RepoRoot   호스트의 정본 체크아웃 경로 (필수). 없으면 환경변수 GISSUE_REPO_ROOT.
#   둘 중 하나라도 없으면 오류를 출력하고 종료코드 1로 끝낸다(시작 실패를 숨기지 않는다).
#
# 종료코드: 정상(기동/무기동 포함) = 0, 조회 실패·파라미터 없음 = 1.
# 모든 판정은 [READY-CHECK] 접두사로 표준출력에 남긴다(CQE 실행 로그가 정본 기록).
param(
    [string]$TargetCsn = '',
    [string]$RepoRoot = '',
    [switch]$DryRun
)

if (-not $TargetCsn) { $TargetCsn = "$($env:GISSUE_READY_CHECK_CSN)".Trim() }
if (-not $RepoRoot) { $RepoRoot = "$($env:GISSUE_REPO_ROOT)".Trim() }

function Say([string]$m) { Write-Output "[READY-CHECK] $m" }

if ($TargetCsn -notmatch '^\d+$') {
    Say "ERROR: 대상 CSN이 지정되지 않았습니다(-TargetCsn 또는 환경변수 GISSUE_READY_CHECK_CSN). CQE 등록 파라미터를 확인하십시오."
    exit 1
}
if (-not $RepoRoot -or -not (Test-Path -LiteralPath $RepoRoot)) {
    Say "ERROR: 정본 체크아웃 경로가 없거나 존재하지 않습니다(-RepoRoot 또는 환경변수 GISSUE_REPO_ROOT): '$RepoRoot'"
    exit 1
}
$gissueDir = Join-Path $RepoRoot 'scripts/gissue'
$listScript = Join-Path $gissueDir 'list-issues.js'
$runner = Join-Path $gissueDir 'run-gissue-claude.ps1'
if (-not (Test-Path -LiteralPath $listScript) -or -not (Test-Path -LiteralPath $runner)) {
    Say "ERROR: 체크아웃에 스케줄러 파일이 없습니다: $gissueDir"
    exit 1
}

# ── 1) 체크 단기 락 ────────────────────────────────────────────────────────
$lockPath = Join-Path ([System.IO.Path]::GetTempPath()) "gissue-ready-check-$TargetCsn.lock"
if (Test-Path -LiteralPath $lockPath) {
    $age = (Get-Date) - (Get-Item -LiteralPath $lockPath).LastWriteTime
    if ($age.TotalMinutes -lt 10) {
        Say "csn=$TargetCsn 이전 체크가 아직 실행 중입니다(락 $($age.TotalMinutes.ToString('0'))분) — 이번 체크는 건너뜁니다."
        exit 0
    }
}
Set-Content -LiteralPath $lockPath -Value ("pid=$PID at={0}" -f (Get-Date -Format 'o')) -Encoding UTF8

try {
    # ── 2) 큐 조회 (스케줄러 자신의 큐가 판정 정본) ────────────────────────
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $global:LASTEXITCODE = 0
        $out = & node $listScript --csn $TargetCsn --queue --json
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $prev }
    $queue = $null
    if ($code -eq 0) {
        $json = (@($out) -join "`n")
        if ($json.Trim()) { try { $queue = @($json | ConvertFrom-Json) } catch { $queue = $null } }
    }
    if ($null -eq $queue) {
        Say "ERROR: csn=$TargetCsn 큐 조회 실패 (exit=$code) — SK/AK 또는 네트워크를 확인하십시오."
        exit 1
    }
    if ($queue.Count -eq 0) {
        Say "csn=$TargetCsn 처리할 건이 없습니다 — 기동하지 않습니다."
        exit 0
    }
    $first = $queue[0]
    Say "csn=$TargetCsn 처리할 건 $($queue.Count)건 (첫 건 isn=$($first.isn) status=$($first.status))"

    # ── 3) 스케줄러 실행 중 확인 (단일 인스턴스) ───────────────────────────
    $running = $null
    try {
        $running = Get-CimInstance Win32_Process -ErrorAction Stop |
            Where-Object { $_.CommandLine -and $_.CommandLine -match 'run-gissue-claude\.ps1' -and $_.ProcessId -ne $PID } |
            Select-Object -First 1
    } catch {
        Say "WARN: 실행 중 프로세스를 확인하지 못했습니다($($_.Exception.Message)) — 러너 락이 최종 방어선입니다."
    }
    if ($running) {
        Say "csn=$TargetCsn 스케줄러가 이미 실행 중입니다 (pid=$($running.ProcessId)) — 새로 기동하지 않습니다."
        exit 0
    }

    # ── 4) 기동 ────────────────────────────────────────────────────────────
    if ($DryRun) {
        Say "csn=$TargetCsn [DRYRUN] 스케줄러를 기동할 상황입니다 (실제로 기동하지 않음)."
        exit 0
    }
    $engine = (Get-Command powershell -ErrorAction SilentlyContinue).Source
    if (-not $engine) { $engine = 'powershell' }
    $proc = Start-Process -FilePath $engine -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $runner, '-OnlyCsn', $TargetCsn) -WorkingDirectory $gissueDir -WindowStyle Hidden -PassThru
    Say "csn=$TargetCsn 스케줄러를 기동했습니다 (pid=$($proc.Id), -OnlyCsn $TargetCsn)."
    exit 0
} finally {
    Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
}
