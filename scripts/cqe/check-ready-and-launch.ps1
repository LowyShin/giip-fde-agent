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
#   2) 기동 전 **그 CSN** 이 처리 중인지 확인 — CSN 별 락 파일(pid 생존) + 직전 감지기의 -OnlyCsn 실행.
#      호스트 전체 러너 프로세스를 기준으로 삼지 않는다 — 시간별 러너가 사실상 상시 살아 있어
#      그 기준으로 삼으면 이 체크가 영영 기동되지 않는다(2026-12-11 실측).
#   3) "처리할 건" 판정은 **스케줄러 자신의 큐**를 쓴다. 이 큐는 신선한 IN_PROGRESS(claim 중)와
#      [OPS]를 제외하고 NEEDS_DECISION 은 큐 상태가 아니므로, claim된 이슈가 기동을 유발하지 않는다.
#
# 큐 출처(판정 단일 출처) — 큐 제공자 주입 (giip 8042, 2026-12-11 실측 반영):
#   이 레포(giip-fde-agent)에는 DB 직접접근 수단이 없다 — 이슈 조회/큐는 giipfaw API 경유
#   (list-issues.js)만 쓸 수 있다. 반면 실제 스케줄러 러너가 도는 호스트(라이브 러너)는
#   DB 직접 조회 큐(Get-GissueIssueQueue)를 쓴다 — 두 구현은 서로 다른 큐이고, 체크가
#   다른 사본의 큐를 보면 "대상 CSN의 처리 파이프라인을 깨운다"는 요구가 성립하지 않는다.
#   그래서 큐 조회부는 **큐 제공자 스크립트로 주입**한다:
#     -QueueProvider <경로> 를 주면 그 스크립트를 큐 출처로 쓴다.
#    계약: `powershell -NoProfile -ExecutionPolicy Bypass -File <제공자> -Csn <csn>` 를 실행하고,
#           표준출력에 **`<isn>|<status>` 한 줄씩**만 찍는다. 종료코드 0 = 조회 성공.
#           진단·경고는 표준에러로 낸다(표준출표를 오염시키면 판정 불가로 본다).
#     -QueueProvider 를 주지 않으면 이 레포 기본 경로(list-issues.js --queue --json)를 쓴다.
#
# 파라미터 주입 (CQE 등록 시):
#   -TargetCsn     대상 CSN 번호 (필수). 없으면 환경변수 GISSUE_READY_CHECK_CSN.
#   -RepoRoot      호스트의 정본 체크아웃 경로 (필수). 없으면 환경변수 GISSUE_REPO_ROOT.
#   -QueueProvider 큐 제공자 스크립트 경로 (선택). 없으면 환경변수 GISSUE_QUEUE_PROVIDER,
#                  그것도 없으면 기본 경로(list-issues.js).
#   둘 중 하나라도 없으면 오류를 출력하고 종료코드 1로 끝낸다(시작 실패를 숨기지 않는다).
#
# 종료코드: 정상(기동/무기동 포함) = 0, 조회 실패·파라미터 없음 = 1.
# 모든 판정은 [READY-CHECK] 접두사로 표준출력에 남긴다(CQE 실행 로그가 정본 기록).
param(
    [string]$TargetCsn = '',
    [string]$RepoRoot = '',
    [string]$QueueProvider = '',
    [switch]$DryRun
)

if (-not $TargetCsn) { $TargetCsn = "$($env:GISSUE_READY_CHECK_CSN)".Trim() }
if (-not $RepoRoot) { $RepoRoot = "$($env:GISSUE_REPO_ROOT)".Trim() }
if (-not $QueueProvider) { $QueueProvider = "$($env:GISSUE_QUEUE_PROVIDER)".Trim() }

function Say([string]$m) { Write-Output "[READY-CHECK] $m" }

# 기동 트리거로 삼는 큐 상태. REVIEW/TESTED 는 재검증 백로그이고 시간별 회차가 담당한다 —
#   여기서 포함하면 REVIEW 백로그만 남아 있는 CSN 이 5분마다 러너를 띄우게 된다(요청 범위 밖).
#   STALE_IN_PROGRESS 는 죽은 세션이 claim 을 남긴 건이라 회수 대상이다.
$TriggerStatuses = @('PENDING', 'READY', 'STALE_IN_PROGRESS')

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
if (-not (Test-Path -LiteralPath $runner)) {
    Say "ERROR: 체크아웃에 스케줄러 파일이 없습니다: $runner"
    exit 1
}
if ($QueueProvider) {
    # 상대 경로면 정본 체크아웃 기준으로 해석한다(등록 파라미터가 호스트 절대경로일 수도 있다).
    if (-not [System.IO.Path]::IsPathRooted($QueueProvider)) {
        $QueueProvider = Join-Path $RepoRoot $QueueProvider
    }
    if (-not (Test-Path -LiteralPath $QueueProvider)) {
        Say "ERROR: 큐 제공자 스크립트를 찾을 수 없습니다(-QueueProvider): '$QueueProvider'"
        exit 1
    }
}

# ── 큐 조회 ────────────────────────────────────────────────────────────────
# 반환: "<isn>|<status>" 문자열 배열. 실패하면 예외를 던진다(호출부가 종료코드 1로 전환).
function Get-QueueLines {
    param([string]$Csn)

    if ($QueueProvider) {
        $prev = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $global:LASTEXITCODE = 0
            $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $QueueProvider -Csn $Csn 2>$null
            $code = $LASTEXITCODE
        } finally { $ErrorActionPreference = $prev }
        if ($code -ne 0) { throw "큐 제공자 스크립트 실패(exit=$code): $QueueProvider" }
        return @(@($out) | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
    }

    # 기본 경로 — giipfaw API(list-issues.js). 이 레포에는 DB 접근 수단이 없다.
    if (-not (Test-Path -LiteralPath $listScript)) {
        throw "list-issues.js 가 없습니다: $listScript (큐 제공자(-QueueProvider)를 지정하십시오)"
    }
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $global:LASTEXITCODE = 0
        $out = & node $listScript --csn $Csn --queue --json
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $prev }
    if ($code -ne 0) { throw "list-issues.js 큐 조회 실패(exit=$code)" }
    $json = (@($out) -join "`n")
    if (-not $json.Trim()) { return @() }
    # [PS 5.1 배열 함정] 파이프라인에 넣으면 JSON 배열이 "배열 객체 1개"로 접힌다
    #   (@($json | ConvertFrom-Json).Count 가 1 이 되고 $a[0].isn 이 "1 2" 로 문자열화된다).
    #   파싱 결과를 **변수에 직접 대입**한 뒤 순회한다(같은 규칙을 pr-attribution-lib.ps1 이 쓴다).
    $parsed = $json | ConvertFrom-Json
    $lines = @()
    foreach ($it in @($parsed)) {
        if ($null -eq $it) { continue }
        $isn = $it.isn; if ($null -eq $isn) { $isn = $it.Isn }
        $st = $it.status; if ($null -eq $st) { $st = $it.Status }
        if ($null -eq $isn -or $null -eq $st) { continue }
        $lines += ("{0}|{1}" -f $isn, $st)
    }
    return $lines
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
    try {
        $rawLines = @(Get-QueueLines -Csn $TargetCsn)
    } catch {
        Say "ERROR: csn=$TargetCsn 큐 조회 실패 — $($_.Exception.Message)"
        exit 1
    }

    $items = @()
    $malformed = 0
    foreach ($ln in $rawLines) {
        $parts = $ln -split '\|', 2
        if ($parts.Count -eq 2 -and $parts[0].Trim() -match '^\d+$' -and $parts[1].Trim()) {
            $items += [pscustomobject]@{ Isn = $parts[0].Trim(); Status = $parts[1].Trim() }
        } else {
            $malformed++
        }
    }
    if ($malformed -gt 0) {
        # 표준출력 계약 위반 — 조용히 "처리할 건 없음"으로 접으면 기동 누락이 된다. 실패로 접는다.
        Say "ERROR: csn=$TargetCsn 큐 출력 파싱 불가 행 $malformed건 — 큐 제공자 출력 계약('<isn>|<status>') 위반."
        exit 1
    }

    $targets = @($items | Where-Object { $TriggerStatuses -contains $_.Status })
    if ($targets.Count -eq 0) {
        Say "csn=$TargetCsn 처리할 건이 없습니다 (큐 $($items.Count)건 중 기동 대상 0건) — 기동하지 않습니다."
        exit 0
    }
    $first = $targets[0]
    Say "csn=$TargetCsn 처리할 건 $($targets.Count)건 (첫 건 isn=$($first.Isn) status=$($first.Status))"

    # ── 3) 스케줄러 실행 중 확인 (CSN 단위 단일 인스턴스) ─────────────────
    # **호스트 전체**의 러너 프로세스를 기준으로 삼으면 이 체크는 영원히 죽는다 — 시간별 러너가
    # 매시 :07 에 떠서 tens of 분씩(=이 PC 는 사실상 상시) 살아 있으므로, 다른 CSN 이 처리 중이라는
    # 이유로 대상 CSN의 5분 회수가 영영 기동되지 않는다. 그래서 **그 CSN이 처리 중인지**로 본다.
    #   ① 러너의 CSN 별 락 파일(<scripts/gissue/logs/gissue_csn<csn>.lock) — 러너 자신이 쓰는
    #      상호배제 수단이고, 안의 PID 가 살아 있으면 그 CSN은 지금 처리 중이다(러너도 같은 판정을 한다).
    #   ② 직전 감지기가 띄운 -OnlyCsn 실행이 아직 살아 있는 경우.
    $csnLock = Join-Path (Join-Path $gissueDir 'logs') "gissue_csn$TargetCsn.lock"
    if (Test-Path -LiteralPath $csnLock) {
        $lockPid = $null
        try {
            $lockRaw = (Get-Content -LiteralPath $csnLock -Raw -ErrorAction Stop).Trim()
            if ($lockRaw -match '^\d+$') { $lockPid = [int]$lockRaw }
        } catch { }
        if ($lockPid -and (Get-Process -Id $lockPid -ErrorAction SilentlyContinue)) {
            Say "csn=$TargetCsn 이 지금 처리 중입니다 (CSN 락 pid=$lockPid) — 새로 기동하지 않습니다."
            exit 0
        }
    }
    $running = $null
    try {
        $running = Get-CimInstance Win32_Process -ErrorAction Stop |
            Where-Object {
                $_.CommandLine -and
                $_.CommandLine -match 'run-gissue-claude\.ps1' -and
                $_.CommandLine -match ('-OnlyCsn\s+{0}(\s|$)' -f $TargetCsn) -and
                $_.ProcessId -ne $PID
            } |
            Select-Object -First 1
    } catch {
        Say "WARN: 실행 중 프로세스를 확인하지 못했습니다($($_.Exception.Message)) — 러너 락이 최종 방어선입니다."
    }
    if ($running) {
        Say "csn=$TargetCsn 감지기가 이미 기동한 실행이 진행 중입니다 (pid=$($running.ProcessId)) — 새로 기동하지 않습니다."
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
