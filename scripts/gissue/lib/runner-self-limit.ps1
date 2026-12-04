# runner-self-limit.ps1 — 러너 자기 제한 시간(기동 초입 무응답 방지) 순수 로직 (giip 7238)
#
# ── 왜 필요한가 (실측) ────────────────────────────────────────────────────────────
# 러너는 기동 초입에 **자동 반영(자기 갱신)** 을 먼저 돈다. 그 구간의 `git fetch` / `git merge` 는
# **네트워크에 닿는 호출**이라 멈출 수 있다. 멈춘 동안 러너는 어떤 처리 로그에도 줄을 남기지
# 않는다(CSN 별 처리 로그는 Phase 1 이후에만 적힌다) → 감지기는 "모든 CSN 이 동시에 침묵"으로
# 판정하고(ALL_SILENT) 무소식 이슈를 등록한다. 러너 자신은 작업 스케줄러의 2시간 실행 제한에
# 걸려 **외부에서 kill** 되므로 — 즉 사후에 "왜 멈췄는가"를 보여줄 단서가 아무것도 남지 않는다.
#
# ⇒ 러너가 **스스로** 한도를 넘어섰다고 판단하고, 그 사실을 로그에 남기고, 0 이 아닌 종료 코드로
#   종료하게 만든다. 그러면 강제 종료(id=329) 대신 "사유가 남는 자발적 종료"가 된다.
#
# ── 계약 ─────────────────────────────────────────────────────────────────────────
#   Resolve-GissueRunnerSelfLimitMin      → 한도(분, 양의 정수). env GISSUE_RUNNER_SELF_LIMIT_MIN > 기본값.
#   Test-GissueRunnerSelfLimit            → @{ Exceeded; ElapsedMin; LimitMin; Reason }
#   Format-GissueRunnerSelfLimitReason    → 사람이 읽는 한 줄 사유
#   Invoke-GissueRunnerSelfLimitGate      → @{ Exceeded; ExitCode; Reason; ElapsedMin; LimitMin }
#                                          (0 = 계속, 3 = 자기 한도 초과)
#
# ── 종료 코드 ────────────────────────────────────────────────────────────────────
#   0 = 정상 · 2 = 설정 오류(러너의 기존 exit 2) · **3 = 자기 한도 초과**(신규).
#   러너를 호출해 **종료 코드로 분기하는 호출자는 없다** — 작업 스케줄러는 결과 코드만 기록하고,
#   0x41306(SCHED_S_TASK_TERMINATED)은 "스케줄러가 태스크를 종료시킨 것"이지 실패 신호가 아니다.
#   따라서 기존 호출 계약과 충돌하지 않는다(확인 결과: 러너를 직접 호출하는 스크립트 없음).
#
# 이 파일은 함수 정의만 한다 — dot-source 시점에 부작용이 없어야 한다.
# PowerShell 5.1 호환. 소비처: run-gissue-claude.ps1 + tests/test-runner-self-limit.ps1.

# 자기 제한 시간(분)의 기본값 — 105분.
# 근거: 작업 스케줄러의 실행 제한(120분)에서 직렬 후처리·정리용 15분을 뺀 값(§13-5 "모드와 설정값" 표의
# `GISSUE_OVERTIME_RUN_DEADLINE_MIN` 근거와 동일). 러너가 스스로 제한에 닿기 전에 멈춰야
# "사유가 남는 종료"가 되므로, 외부 제한보다 반드시 짧게 둔다.
$script:GissueRunnerSelfLimitDefaultMin = 105

# 자기 제한 시간(분) 해석 — env > 기본값. 양의 정수가 아니면 기본값을 쓴다.
function Resolve-GissueRunnerSelfLimitMin {
    $raw = [System.Environment]::GetEnvironmentVariable('GISSUE_RUNNER_SELF_LIMIT_MIN')
    $n = 0
    if ($null -ne $raw -and [int]::TryParse("$raw".Trim(), [ref]$n) -and $n -gt 0) { return $n }
    return $script:GissueRunnerSelfLimitDefaultMin
}

# 사람이 읽는 한 줄 사유 — 로그·경보·종료 코멘트에 그대로 실린다.
function Format-GissueRunnerSelfLimitReason {
    param([double]$ElapsedMin, [int]$LimitMin)
    return ("러너 자기 제한 시간 초과 — 경과 {0:N1}분 > 한도 {1}분. " +
            "작업 스케줄러의 실행 제한으로 외부 kill 되기 전에 자발적으로 종료한다. " +
            "주요 후보는 기동 초입 자동 반영(자기 갱신)의 네트워크 git 호출 무응답이다 — " +
            "해당 호출에 유한 타임아웃이 걸려 있는지 확인한다.") -f $ElapsedMin, $LimitMin
}

# 한도 초과 판정(순수) — 파일·네트워크 없음.
#   StartedAtUtc : 러너 프로세스 시작 시각(UTC). $null 이면 판정 불가(= 초과 아님).
#   NowUtc       : 판정 기준 시각(UTC). $null 이면 현재 시각.
#   LimitMin     : 한도(분). 0 이하면 Resolve-GissueRunnerSelfLimitMin 으로 해석.
function Test-GissueRunnerSelfLimit {
    param(
        [AllowNull()]$StartedAtUtc,
        [AllowNull()]$NowUtc,
        [int]$LimitMin = 0
    )
    if ($LimitMin -le 0) { $LimitMin = Resolve-GissueRunnerSelfLimitMin }
    if ($null -eq $StartedAtUtc) {
        return @{ Exceeded = $false; ElapsedMin = 0.0; LimitMin = $LimitMin; Reason = '' }
    }
    $start = [datetime]$StartedAtUtc
    $now = if ($null -eq $NowUtc) { [datetime]::UtcNow } else { [datetime]$NowUtc }
    $elapsed = ($now - $start).TotalMinutes
    if ($elapsed -le $LimitMin) {
        return @{ Exceeded = $false; ElapsedMin = $elapsed; LimitMin = $LimitMin; Reason = '' }
    }
    return @{
        Exceeded  = $true
        ElapsedMin = $elapsed
        LimitMin  = $LimitMin
        Reason    = (Format-GissueRunnerSelfLimitReason -ElapsedMin $elapsed -LimitMin $LimitMin)
    }
}

# 게이트 — 초과하면 사유를 경보 로그에 남기고 0 이 아닌 종료 코드를 돌려준다.
#   AlertLogPath 를 주면 그 파일에 사유 줄을 추가한다(러너의 gissue_ALERT.log).
#   로그 쓰기 실패는 예외를 밖으로 내보내지 않는다 — 사유를 남기는 것이 목적이고,
#   경보 로그가 잠겨 있어도 판정·종료는 계속돼야 한다(원인 확인 단계가 죽으면 안 된다).
function Invoke-GissueRunnerSelfLimitGate {
    param(
        [AllowNull()]$StartedAtUtc,
        [AllowNull()]$NowUtc,
        [int]$LimitMin = 0,
        [string]$AlertLogPath = ''
    )
    $r = Test-GissueRunnerSelfLimit -StartedAtUtc $StartedAtUtc -NowUtc $NowUtc -LimitMin $LimitMin
    if (-not $r.Exceeded) {
        return @{ Exceeded = $false; ExitCode = 0; Reason = ''; ElapsedMin = $r.ElapsedMin; LimitMin = $r.LimitMin }
    }
    if ($AlertLogPath) {
        try {
            $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
            Add-Content -LiteralPath $AlertLogPath -Value "[$ts][SELF-LIMIT] $($r.Reason)" -Encoding UTF8
        } catch { }
    }
    return @{ Exceeded = $true; ExitCode = 3; Reason = $r.Reason; ElapsedMin = $r.ElapsedMin; LimitMin = $r.LimitMin }
}
