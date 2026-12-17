# ready-return-lib.ps1 — READY 복귀의 사유 코드·시도 횟수·죽은 선점 회수 판정 순수 함수 (giip 8428)
#
# 왜 필요한가 (실측, giip 8429 · 2026-12-10 내지 12-16 CSN 47 전이 기록 직접 집계):
#   7일간 착수(READY→IN_PROGRESS) 232건, READY 복귀(IN_PROGRESS→READY) 197건, DONE 전이 47건.
#   같은 이슈의 반복 왕복(3회 이상)은 4건뿐이고, 복귀의 본체는 선점한 세션이 죽어 IN_PROGRESS 가
#   방치됐다가 대량으로 복귀하는 패턴이다(측정 시점 IN_PROGRESS 52건 중 34건이 최신 코멘트
#   90분 이상 경과한 죽은 선점). 그런데 복귀 경로마다 남기는 기록이 제각각이라 —
#   시간 캡은 [TIMEBOX] 한 줄, 오버타임은 [OVERTIME-NOSPLIT] 코멘트, 세션 반납은 자유 서술 —
#   "왜 돌아왔고 몇 번째이며 어디서 이어받아야 하는지"를 이슈만 보고 셀 수 없었다.
#
# 이 파일이 하는 일 — READY 복귀에 공통으로 쓰는 순수 판정을 한 벌로 모은다.
#   1) 복귀 사유 코드 집합 (고정 코드 — 원인별 집계를 코멘트 grep 으로 가능하게 한다)
#   2) 코멘트 본문들에서 과거 복귀 횟수를 세는 함수 (신규 [READY-RETURN] 표식 + 기존 표식 합산)
#   3) 복귀 기록 코멘트 포매터 (첫 줄 "[READY-RETURN] code=<코드> attempt=<N>" 고정)
#   4) 죽은 선점 회수 판정 (IN_PROGRESS + 최신 활동 기준 무활동 시간 — 종결 상태는 절대 회수 안 함)
#   · 조회(I/O)는 호출부가 하고 판정만 여기 둔다 → 회귀 테스트가 러너와 같은 코드를 닷소싱해 검증한다.
#   · fail-open: 입력이 비거나 해석할 수 없으면 기존 동작(복귀 진행)을 막지 않는다.
#   · 파일·DB·네트워크에 닿지 않는다(닷소싱만으로 쓸 수 있는 순수 라이브러리).
#
# 사용처:
#   · scripts/gissue/run-gissue-claude.ps1 — 40분 캡(TIMEBOX) 분기의 복귀 기록 코멘트,
#     큐 순회 전 죽은 선점 기계 회수 단계(후보 선정·판정·기록)
#   · 회귀 테스트 scripts/gissue/tests/test-ready-return-lib.ps1
#   · 후속 단위: 오버타임 NOSPLIT 분기 (giip 8428 체크리스트 단위 3)

# 복귀 사유 코드 집합. 새 코드를 추가할 때는 이 표와 테스트를 함께 고친다.
$GissueReadyReturnCodes = [ordered]@{
    'TIMEBOX_CAP'        = '이슈 처리 시간 캡 초과로 강제 정리되어 복귀'
    'OVERTIME_NOSPLIT'   = '실행 마감 초과, 분할 불가로 복귀'
    'DEAD_PREEMPT'       = '선점 세션 무활동(죽은 선점)으로 회수되어 복귀'
    'AUTO_UNBLOCK'       = '작업 트리 경합 강제 해제로 복귀'
    'SESSION_INCOMPLETE' = '처리 세션이 미완으로 반납해 복귀'
    'GATE_REVERT'        = '게이트 판정 미충족으로 되돌려져 복귀'
    'AUDIT_REVERT'       = '완료 감사 되돌림으로 복귀'
    'RESTORE'            = '잘못 잠긴 상태 복구로 복귀'
    'UNKNOWN'            = '사유 미분류'
}

# 순수: 코드가 집합에 있는 값인가? (대소문자·공백 무시)
function Test-GissueReadyReturnCode {
    param([AllowNull()][AllowEmptyString()][string]$Code)
    $c = "$Code".Trim().ToUpperInvariant()
    if (-not $c) { return $false }
    return $GissueReadyReturnCodes.Contains($c)
}

# 순수: 코드를 정규화한다. 집합에 없으면 'UNKNOWN'.
function Get-GissueReadyReturnCodeNormalized {
    param([AllowNull()][AllowEmptyString()][string]$Code)
    $c = "$Code".Trim().ToUpperInvariant()
    if ($c -and $GissueReadyReturnCodes.Contains($c)) { return $c }
    return 'UNKNOWN'
}

# 순수: 코멘트 본문 배열에서 과거 READY 복귀 횟수를 센다.
#   세는 표식 (줄 첫머리 기준):
#     · "[READY-RETURN]" — 이 lib 의 신규 구조화 기록 (code= 값으로 코드별 집계)
#     · "[TIMEBOX]" — 기존 시간 캡 복귀 note (후속 재사용 note 포함, 원본 이슈에 남는 것만 셈)
#     · "[OVERTIME-NOSPLIT]" — 기존 오버타임 복귀 코멘트 (KEEP 변형은 복귀가 아니므로 제외)
#   반환: @{ Total = <int>; ByCode = @{ <코드> = <int> } }
function Get-GissueReadyReturnCount {
    param([AllowNull()][object[]]$CommentTexts)
    $byCode = @{}
    $total = 0
    foreach ($text in @($CommentTexts)) {
        if ($null -eq $text) { continue }
        foreach ($line in ("$text" -split "`n")) {
            $l = $line.TrimStart()
            $code = $null
            if ($l -match '^\[READY-RETURN\]\s+code=([A-Z_]+)') {
                $code = Get-GissueReadyReturnCodeNormalized $Matches[1]
            } elseif ($l -match '^\[TIMEBOX\]') {
                $code = 'TIMEBOX_CAP'
            } elseif ($l -match '^\[OVERTIME-NOSPLIT\]') {
                $code = 'OVERTIME_NOSPLIT'
            }
            if ($code) {
                $total++
                if ($byCode.ContainsKey($code)) { $byCode[$code]++ } else { $byCode[$code] = 1 }
            }
        }
    }
    return @{ Total = $total; ByCode = $byCode }
}

# 순수: 죽은 선점(무활동 IN_PROGRESS) 회수 판정.
#   기준: 상태가 IN_PROGRESS 이고 최신 활동 이후 무활동 시간이 임계(기본 90분, giip 8209 규격)를
#   넘으면 회수 대상. 종결 상태(DONE/CANCELLED/CLOSED)는 어떤 경우에도 회수하지 않는다
#   (timebox-status-guard.ps1 의 보존 규칙과 같은 집합). 시각 해석 실패는 fail-open(회수 안 함 —
#   살아 있는 세션을 죽은 것으로 오판해 회수하는 쪽이 더 나쁘다).
#   반환: @{ Reclaim = <bool>; IdleMin = <double 또는 -1>; Reason = <사유 문자열> }
function Get-GissueStaleReclaimDecision {
    param(
        [AllowNull()][AllowEmptyString()][string]$CurrentStatus,
        [AllowNull()][object]$LastActivityUtc,
        [AllowNull()][object]$NowUtc,
        [int]$ThresholdMin = 90
    )
    $s = "$CurrentStatus".Trim().ToUpperInvariant()
    if (-not $s) {
        return @{ Reclaim = $false; IdleMin = -1; Reason = '현재 상태를 확인하지 못했음 — 회수하지 않는다' }
    }
    if (Test-GissueTimeboxPreserveStatus -CurrentStatus $CurrentStatus) {
        return @{ Reclaim = $false; IdleMin = -1; Reason = "현재 상태가 $s (종결 상태) — 회수 대상이 아니다" }
    }
    if ($s -ne 'IN_PROGRESS') {
        return @{ Reclaim = $false; IdleMin = -1; Reason = "현재 상태가 $s — IN_PROGRESS 만 회수 판정한다" }
    }
    $last = $null; $now = $null
    try { $last = [datetime]$LastActivityUtc } catch { $last = $null }
    try { $now = [datetime]$NowUtc } catch { $now = $null }
    if (-not $last -or -not $now) {
        return @{ Reclaim = $false; IdleMin = -1; Reason = '최신 활동 시각을 해석하지 못했음 — 회수하지 않는다(fail-open)' }
    }
    $idle = ($now - $last).TotalMinutes
    if ($idle -lt 0) {
        return @{ Reclaim = $false; IdleMin = $idle; Reason = '최신 활동 시각이 판정 시각보다 미래 — 시계 불일치로 보고 회수하지 않는다' }
    }
    if ($idle -ge $ThresholdMin) {
        return @{ Reclaim = $true; IdleMin = $idle; Reason = "IN_PROGRESS 무활동 $([math]::Round($idle, 1))분 — 임계 ${ThresholdMin}분 이상이라 죽은 선점으로 판정" }
    }
    return @{ Reclaim = $false; IdleMin = $idle; Reason = "IN_PROGRESS 무활동 $([math]::Round($idle, 1))분 — 임계 ${ThresholdMin}분 미만이라 회수하지 않는다" }
}

# 순수: 복귀 기록 코멘트 본문.
#   첫 줄은 반드시 "[READY-RETURN] code=<코드> attempt=<N>" 으로 시작한다(집계·grep 판정 표식).
#   attempt 는 이번 복귀를 포함한 누적 복귀 횟수다(호출부가 Get-GissueReadyReturnCount 로 센 과거 횟수 + 1).
function Format-GissueReadyReturnComment {
    param(
        [int]$Isn,
        [string]$Code,
        [int]$Attempt,
        [AllowEmptyString()][string]$Reason = '',
        [AllowEmptyString()][string]$ProgressSummary = '',
        [AllowNull()][object]$RemainingCount = $null,
        [AllowNull()][object]$FollowupIsn = $null
    )
    $codeNorm = Get-GissueReadyReturnCodeNormalized $Code
    $ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("[READY-RETURN] code=$codeNorm attempt=$Attempt")
    [void]$sb.AppendLine("이슈 $Isn 을 READY 로 복귀합니다 (기록 시각: $ts, 로드한 역할: 없음 — 스케줄러 스크립트가 LLM 없이 남기는 자동 코멘트).")
    [void]$sb.AppendLine("복귀 사유 코드: $codeNorm — $($GissueReadyReturnCodes[$codeNorm])")
    if ($Reason) { [void]$sb.AppendLine("사유: $Reason") }
    if ($ProgressSummary) { [void]$sb.AppendLine("진행 지점: $ProgressSummary") }
    if ($null -ne $RemainingCount) { [void]$sb.AppendLine("남은 항목 수: $RemainingCount") }
    if ($null -ne $FollowupIsn) { [void]$sb.AppendLine("후속 이슈: #$FollowupIsn (잔여 작업은 후속 이슈가 이어받습니다)") }
    [void]$sb.AppendLine('재개 안내: 이어서 처리할 세션은 위 진행 지점과 이슈 코멘트의 직전 기록부터 재개합니다.')
    $sb.ToString().TrimEnd()
}

# 순수: 시각 문자열/값을 UTC [datetime] 으로 정규화한다. 해석 실패 시 $null.
#   API regdate 는 UTC 기준 문자열이다(오프셋 표기가 없을 수 있다). 오프셋이 없으면 UTC 로
#   간주하고(AssumeUniversal), 오프셋/Z 가 있으면 그 기준으로 UTC 로 환산한다 — 실행 호스트의
#   로컬 시간대에 따라 무활동 판정이 흔들리지 않게 하기 위해서다.
function ConvertTo-GissueUtcDateTime {
    param([AllowNull()][object]$Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [datetime]) {
        if ($Value.Kind -eq [System.DateTimeKind]::Local) { return $Value.ToUniversalTime() }
        return [datetime]::SpecifyKind($Value, [System.DateTimeKind]::Utc)
    }
    $s = "$Value".Trim()
    if (-not $s) { return $null }
    $dto = [datetimeoffset]::MinValue
    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
    if ([datetimeoffset]::TryParse($s, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$dto)) {
        return $dto.UtcDateTime
    }
    return $null
}

# 순수: 코멘트 등록 시각들과 이슈 등록 시각 중 가장 최근 활동을 UTC 로 돌려준다.
#   코멘트가 하나도 없으면 이슈 등록 시각이 최신 활동이다. 전부 해석 실패면 $null
#   (호출부의 회수 판정이 fail-open 으로 회수하지 않는다).
function Get-GissueLatestActivityUtc {
    param(
        [AllowNull()][object[]]$CommentRegdates,
        [AllowNull()][object]$IssueRegdate
    )
    $latest = ConvertTo-GissueUtcDateTime $IssueRegdate
    foreach ($v in @($CommentRegdates)) {
        $d = ConvertTo-GissueUtcDateTime $v
        if ($d -and (-not $latest -or $d -gt $latest)) { $latest = $d }
    }
    return $latest
}

# 순수: 큐 행들에서 죽은 선점 기계 회수 후보를 고른다 (giip 8428 단위 2).
#   후보 조건: Status 가 STALE_IN_PROGRESS(무활동 60분 이상 라벨)이고 ElapsedMin 이 임계
#   (기본 90분) 이상. 단 ElapsedMin 은 [USER-REQUEST] 이슈에서 등록 시각 기준이라 무활동을
#   과대평가할 수 있으므로 이 함수는 후보 필터일 뿐이고, 실제 회수 여부는 호출부가 이슈 상세를
#   재조회해 Get-GissueStaleReclaimDecision 으로 다시 판정한다. 반대로 무활동 90분 이상인
#   이슈는 ElapsedMin 도 90 이상이라 후보에서 빠지지 않는다(기준이 등록 시각이면 더 크다).
#   정렬: ElapsedMin 내림차순(가장 오래 방치된 것부터). 회차 상한을 넘으면 OverflowCount 로
#   돌려주고 호출부가 다음 회차로 이월한다.
#   반환: @{ Candidates = <행 배열>; OverflowCount = <int> }
function Select-GissueDeadPreemptReclaimCandidates {
    param(
        [AllowNull()][object[]]$QueueRows,
        [int]$ThresholdMin = 90,
        [int]$MaxPerRun = 50
    )
    $picked = @()
    foreach ($row in @($QueueRows)) {
        if ($null -eq $row) { continue }
        if ("$($row.Status)".Trim().ToUpperInvariant() -ne 'STALE_IN_PROGRESS') { continue }
        $elapsed = 0.0
        if (-not [double]::TryParse("$($row.ElapsedMin)", [ref]$elapsed)) { continue }
        if ($elapsed -lt $ThresholdMin) { continue }
        $picked += $row
    }
    $picked = @($picked | Sort-Object { [double]$_.ElapsedMin } -Descending)
    $overflow = 0
    if ($MaxPerRun -gt 0 -and $picked.Count -gt $MaxPerRun) {
        $overflow = $picked.Count - $MaxPerRun
        $picked = @($picked[0..($MaxPerRun - 1)])
    }
    return @{ Candidates = $picked; OverflowCount = $overflow }
}
