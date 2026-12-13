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
#   2) 기동 전 **그 CSN**의 처리 여부 확인 — CSN 락 파일(PID 생존) + -OnlyCsn 실행 여부로
#      판정한다. 시간별 러너는 사실상 상시 살아 있어 호스트 전체를 기준으로 보면 이 체크가
#      영영 기동하지 못한다(2026-12-11 실측). 러너의 CSN 락이 최종 방어선이다.
#   3) "처리할 건" 판정은 **큐 제공자**가 한다(아래). 기본 제공자는 정본 저장소의
#      get-issue-queue.ps1 → list-issues.js --queue (API 경유). 이 큐는 신선한
#      IN_PROGRESS(claim 중)와 [OPS]를 제외하고 NEEDS_DECISION은 큐 상태가 아니므로,
#      claim된 이슈가 기동을 유발하지 않는다.
#
# 파라미터 주입 (CQE 등록 시):
#   -TargetCsn  대상 CSN 번호 (필수). 없으면 환경변수 GISSUE_READY_CHECK_CSN.
#   -AuthCsn    **인증에 쓸 계정**의 CSN 번호(선택, 기본 = -TargetCsn). 조회 대상과 인증을
#               분리한다 — 대상 CSN 전용 SK 가 호스트에 없어도 sysadmin 계정으로 그 CSN 을
#               조회할 수 있다(giip 8042 실측).
#   -RepoRoot   **러너가 있는** 정본 체크아웃 경로 (필수). 없으면 환경변수 GISSUE_REPO_ROOT.
#               run-gissue-claude.ps1 을 여기서 찾는다.
#   -QueueProvider 큐 제공자 .ps1 경로(선택, 기본 = 이 스크립트와 같은 폴더의
#               get-issue-queue.ps1). 다른 출처(예: DB 직접조회 큐)를 쓰는 배치는 이 경로만
#               바꿔서 끼워 넣는다 — 이 체크 스크립트는 수정하지 않는다.
#   -RunnerRunningProbe 러너 실행 여부 판정 .ps1 경로(선택). 기본 판정은 CSN 단위다 —
#               CSN 락 파일의 PID 생존 + 명령줄에 -OnlyCsn <대상> 이 있는 러너 프로세스.
#               주면 그 스크립트가 **러너 PID 를 표준출력**에 낸다(없으면 아무것도 안 낸다 =
#               실행 중 아님). 호스트마다 "러너가 돌고 있는지"를 보는 방법이 다를 때 이
#               경로로 갈아 끼운다.
#   둘 중 하나라도 없으면 오류를 출력하고 종료코드 1로 끝낸다(시작 실패를 숨기지 않는다).
#
# 종료코드: 정상(기동/무기동 포함) = 0, 조회 실패·파라미터 없음 = 1.
# 모든 판정은 [READY-CHECK] 접두사로 표준출력에 남긴다(CQE 실행 로그가 정본 기록).
param(
    [string]$TargetCsn = '',
    [string]$AuthCsn = '',
    [string]$RepoRoot = '',
    [string]$QueueProvider = '',
    [string]$RunnerRunningProbe = '',
    [switch]$DryRun
)

if (-not $TargetCsn) { $TargetCsn = "$($env:GISSUE_READY_CHECK_CSN)".Trim() }
if (-not $RepoRoot) { $RepoRoot = "$($env:GISSUE_REPO_ROOT)".Trim() }
if (-not $AuthCsn) { $AuthCsn = "$($env:GISSUE_READY_CHECK_AUTH_CSN)".Trim() }

function Say([string]$m) { Write-Output "[READY-CHECK] $m" }

if ($TargetCsn -notmatch '^\d+$') {
    Say "ERROR: 대상 CSN이 지정되지 않았습니다(-TargetCsn 또는 환경변수 GISSUE_READY_CHECK_CSN). CQE 등록 파라미터를 확인하십시오."
    exit 1
}
if (-not $AuthCsn) { $AuthCsn = $TargetCsn }
if ($AuthCsn -notmatch '^\d+$') {
    Say "ERROR: 인증 CSN이 올바르지 않습니다(-AuthCsn): '$AuthCsn'"
    exit 1
}
if (-not $RepoRoot -or -not (Test-Path -LiteralPath $RepoRoot)) {
    Say "ERROR: 정본 체크아웃 경로가 없거나 존재하지 않습니다(-RepoRoot 또는 환경변수 GISSUE_REPO_ROOT): '$RepoRoot'"
    exit 1
}
$gissueDir = Join-Path $RepoRoot 'scripts/gissue'
$runner = Join-Path $gissueDir 'run-gissue-claude.ps1'
if (-not (Test-Path -LiteralPath $runner)) {
    Say "ERROR: 러너 파일이 없습니다: $runner"
    exit 1
}
if (-not $QueueProvider) { $QueueProvider = (Join-Path $PSScriptRoot 'get-issue-queue.ps1') }
if (-not (Test-Path -LiteralPath $QueueProvider)) {
    Say "ERROR: 큐 제공자 파일이 없습니다: $QueueProvider"
    exit 1
}

# ── 1) 체크 단기 락 ────────────────────────────────────────────────────────
$lockPath = Join-Path ([System.IO.Path]::GetTempPath()) "gissue-ready-check-$TargetCsn.lock"
if (Test-Path -LiteralPath $lockPath) {
    $age = (Get-Date) - (Get-Item -LiteralPath $lockPath).LastWriteTime
    if ($age.TotalMinutes -lt 10) {
        Say "LOCKED csn=$TargetCsn 이전 체크가 아직 실행 중입니다(락 $($age.TotalMinutes.ToString('0'))분) — 이번 체크는 건너뜁니다."
        exit 0
    }
}
Set-Content -LiteralPath $lockPath -Value ("pid=$PID at={0}" -f (Get-Date -Format 'o')) -Encoding UTF8

try {
    # ── 2) 큐 조회 (큐 제공자 = 판정 정본) ─────────────────────────────────
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $global:LASTEXITCODE = 0
        $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $QueueProvider -TargetCsn $TargetCsn -AuthCsn $AuthCsn 2>&1
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $prev }

    if ($code -ne 0) {
        $detail = (@($out) | ForEach-Object { "$_" }) -join ' '
        $detail = ($detail -replace '\s+', ' ').Trim()
        if (-not $detail) { $detail = '(진단 출력 없음)' }
        Say "ERROR: csn=$TargetCsn 큐 조회 실패 (exit=$code) — $detail"
        exit 1
    }
    $json = (@($out) -join "`n").Trim()
    $queue = @()
    if ($json) {
        $parsed = $null
        try { $parsed = $json | ConvertFrom-Json } catch { $parsed = $null }
        if ($null -ne $parsed) { $queue = @($parsed) }
    }
    # 기동 트리거는 신규 작업 상태만이다 — REVIEW/TESTED 재검증 백로그는 시간별 회차의
    # 몫이라, 백로그만으로 기동하면 시간별 주기가 사실상 5분 주기로 바뀐다 (giip 8042).
    $triggerStatuses = @('READY', 'STALE_IN_PROGRESS', 'PENDING')
    $triggerQueue = @($queue | Where-Object { $triggerStatuses -contains "$($_.status)".ToUpper() })
    if ($triggerQueue.Count -eq 0) {
        if ($queue.Count -gt 0) {
            Say "NO_QUEUE csn=$TargetCsn 기동 대상 상태(READY/PENDING/STALE_IN_PROGRESS)가 없습니다 — 재검증 백로그 $($queue.Count)건만 있어 기동하지 않습니다."
        } else {
            Say "NO_QUEUE csn=$TargetCsn 처리할 건이 없습니다 — 기동하지 않습니다."
        }
        exit 0
    }
    $first = $triggerQueue[0]
    Say "QUEUE_OK csn=$TargetCsn count=$($triggerQueue.Count) first_isn=$($first.isn) status=$($first.status)"

    # ── 3) 스케줄러 실행 중 확인 (단일 인스턴스) ───────────────────────────
    $runningPid = 0
    if ($RunnerRunningProbe) {
        if (-not (Test-Path -LiteralPath $RunnerRunningProbe)) {
            Say "ERROR: 러너 실행 여부 판정 스크립트가 없습니다: $RunnerRunningProbe"
            exit 1
        }
        $prev2 = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $global:LASTEXITCODE = 0
            $probeOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $RunnerRunningProbe -RunnerPath $runner 2>$null
            $probeCode = $LASTEXITCODE
        } finally { $ErrorActionPreference = $prev2 }
        if ($probeCode -ne 0) {
            Say "ERROR: 러너 실행 여부 판정 스크립트가 실패했습니다 (exit=$probeCode): $RunnerRunningProbe"
            exit 1
        }
        $probeText = ((@($probeOut) | ForEach-Object { "$_" }) -join ' ').Trim()
        $parsedPid = 0
        if ($probeText -match '(\d+)') { $parsedPid = [int]$Matches[1] }
        $runningPid = $parsedPid
    } else {
        # 기본 판정은 CSN 단위다: ① 러너의 CSN 락 파일(<gissueDir>/logs/gissue_csn<csn>.lock)의
        # PID 생존, ② 명령줄에 -OnlyCsn <대상> 이 있는 러너 프로세스. 시간별 러너(전 CSN 대상)가
        # 살아 있다는 이유만으로는 막지 않는다 — 그 러너가 이 CSN 을 처리 중이면 ①이 잡는다.
        $csnLock = Join-Path (Join-Path $gissueDir 'logs') "gissue_csn$TargetCsn.lock"
        if (Test-Path -LiteralPath $csnLock) {
            $lockPid = 0
            try {
                $lockRaw = (Get-Content -LiteralPath $csnLock -Raw -ErrorAction Stop).Trim()
                if ($lockRaw -match '^\d+$') { $lockPid = [int]$lockRaw }
            } catch { $lockPid = 0 }
            if ($lockPid -gt 0 -and (Get-Process -Id $lockPid -ErrorAction SilentlyContinue)) { $runningPid = $lockPid }
        }
        if ($runningPid -eq 0) {
            try {
                $running = Get-CimInstance Win32_Process -ErrorAction Stop |
                    Where-Object { $_.CommandLine -and $_.CommandLine -match 'run-gissue-claude\.ps1' -and $_.CommandLine -match ('-OnlyCsn\s+{0}(\s|$)' -f $TargetCsn) -and $_.ProcessId -ne $PID } |
                    Select-Object -First 1
                if ($running) { $runningPid = [int]$running.ProcessId }
            } catch {
                Say "WARN: 실행 중 프로세스를 확인하지 못했습니다($($_.Exception.Message)) — 러너 락이 최종 방어선입니다."
            }
        }
    }
    if ($runningPid -gt 0) {
        Say "ALREADY_RUNNING csn=$TargetCsn 스케줄러가 이미 실행 중입니다 (pid=$runningPid) — 새로 기동하지 않습니다."
        exit 0
    }

    # ── 4) 기동 ────────────────────────────────────────────────────────────
    if ($DryRun) {
        Say "WOULD_LAUNCH csn=$TargetCsn [DRYRUN] 스케줄러를 기동할 상황입니다 (실제로 기동하지 않음)."
        exit 0
    }
    $engine = (Get-Command powershell -ErrorAction SilentlyContinue).Source
    if (-not $engine) { $engine = 'powershell' }
    $proc = Start-Process -FilePath $engine -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $runner, '-OnlyCsn', $TargetCsn) -WorkingDirectory $gissueDir -WindowStyle Hidden -PassThru
    Say "LAUNCHED csn=$TargetCsn 스케줄러를 기동했습니다 (pid=$($proc.Id), -OnlyCsn $TargetCsn)."
    exit 0
} finally {
    Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
}
