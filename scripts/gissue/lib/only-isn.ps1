# lib/only-isn.ps1 — 이슈 번호 지정 실행(-OnlyIsn)의 판정 정본 (giip 5544)
#
# 배경: 5분 간격 감지기가 "지금 이 이슈를 처리하라"고 번호를 지정해 러너를 깨우는 구조
#   (front-fde 프로젝트 요청)에서는, 큐 우선순위와 READY 경과(기본 60분) 조건을 우회해야
#   지정의 의미가 있다. 그러나 안전 게이트까지 우회하면 지정 1건이 NEEDS_DECISION(사람
#   결정 대기)나 처리 중인 이슈를 건드리게 되므로, 우회 범위와 게이트 유지를 이 파일의
#   순수 판정 함수 하나로 고정한다(규칙 48 — 판정은 한 곳에만).
#
# 판정 계약 (Get-GissueOnlyIsnVerdict):
#   RUN  — 큐에 이미 있으면 그 행 그대로(큐가 [OPS] 제외·라벨 정규화를 끝낸 상태),
#          READY 인데 경과 부족으로 큐에 없을 때만 행을 만들어 RUN(경과 조건 우회 지점).
#   SKIP — CSN_MISMATCH(giip #1053 가드) / AUTO_OPS / NEEDS_DECISION /
#          IN_PROGRESS_ACTIVE(다른 실행이 처리 중 — 신선한 IN_PROGRESS 는 큐에 없다) /
#          REVIEW_NO_NEW_SIGNAL(REVIEW/TESTED 가 dedup·최대 경과로 큐에서 빠진 경우) /
#          STATUS_NOT_PROCESSABLE(DONE 등) / NOT_FOUND.
#   REVIEW/TESTED 의 재검증 쿨다운·회차 상한은 큐가 아니라 잡 루프의 기존 게이트가
#   그대로 적용한다 — 이 판정은 그 앞단(큐 구성)까지만 책임진다.
#
# ⚠ 단일 출처(giip 7238): 자동 감지 제목의 정본은 `lib/ops-issue-title.json` 한 파일이다.
#   예전에는 이 파일 / list-issues.js 의 AUTO_OPS_TITLE_PREFIX / check-gissue-liveness.ps1 의
#   $title 이 각각 리터럴을 들고 있었고, 세 문자열의 일치를 회귀 테스트로만 잡았다 — 한쪽만
#   고치면 **조용히** 큐 제외가 깨진다(감지 이슈가 큐로 다시 들어와 세션을 소모한다).
#   지금은 JSON 을 읽는다. 회귀 테스트(test-ops-issue-title.ps1)가 "세 소비처가 같은 단일
#   출처를 읽는다"를 고정한다(규칙 48 — 판정은 한 곳에만).

# 폴백 리터럴 — JSON 이 없거나 깨졌을 때만 쓴다(파일을 못 읽으면 판정이 조용히 사라지면 안 된다).
$script:GissueAutoOpsTitleFallback = '[OPS] gissue 처리 무소식 감지'
$script:GissueAutoOpsTitlePrefix = $script:GissueAutoOpsTitleFallback
try {
    $opsTitleFile = Join-Path $PSScriptRoot 'ops-issue-title.json'
    if (Test-Path -LiteralPath $opsTitleFile) {
        $opsTitleJson = Get-Content -LiteralPath $opsTitleFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $opsTitleValue = "$($opsTitleJson.autoOpsTitlePrefix)".Trim()
        if ($opsTitleValue) { $script:GissueAutoOpsTitlePrefix = $opsTitleValue }
    }
} catch { }

# 자동 감지(무소식) 이슈 제목인가 — list-issues.js isAutoDetectionOpsTitle 과 동일 규칙
# (제목 정확 일치 또는 그 접두사로 시작).
function Test-GissueAutoOpsTitle {
    param([AllowNull()][AllowEmptyString()][string]$Title)
    $t = "$Title".Trim()
    if (-not $t) { return $false }
    return ($t -eq $script:GissueAutoOpsTitlePrefix -or $t.StartsWith($script:GissueAutoOpsTitlePrefix))
}

# ── 작업 큐에서 자동 감지 이슈를 제거한다 (giip 7238) ───────────────────────────────
#
# 왜 러너 쪽에서도 필요한가: 정본 list-issues.js 는 --queue 경로에서 이미 [OPS] 자동 감지
#   이슈를 제외한다. 그러나 **큐를 DB 직접접속 SQL 로 뽑는 배포**(lowyworkenv 운영 러너)에는
#   그 제외가 적용되지 않는다 — 즉 "감지 기록"이 그대로 작업 큐에 들어와 러너 세션 1회분을
#   소모한다(큐 오염 2차 방어선이 배포마다 다르다).
# ⇒ **큐를 만드는 쪽이 무엇이든** 같은 순수 판정으로 한 번 더 거른다(심층 방어).
#
# 순수 함수 — 파일·DB·네트워크 없음. 반환: @{ Kept = <배열>; Excluded = <배열> }
#   Excluded 는 제외된 행(사유 확인용) — 호출부가 로그에 남긴다.
function Select-GissueWorkQueueIssues {
    param([AllowNull()][object[]]$Issues)
    $kept = @()
    $excluded = @()
    foreach ($row in @($Issues)) {
        if ($null -eq $row) { continue }
        $title = ''
        try { $title = "$($row.Title)" } catch { $title = '' }
        if (Test-GissueAutoOpsTitle $title) {
            $excluded += $row
            continue
        }
        $kept += $row
    }
    return @{ Kept = $kept; Excluded = $excluded }
}

# 지정 이슈 1건의 조회에 쓸 **상태 목록**(순수 — 파일·DB·네트워크 없음).
#
# 왜 목록이 필요한가 (giip 6814 실측):
#   이 조회는 40분 캡(timebox) 분기의 "종결 상태 보존" 가드가 읽는 **유일한 공급원**이다.
#   run-gissue-claude.ps1 4292행 → Get-GissueIssueByIsn → Get-GissueTimeboxStatusDecision.
#   그런데 조회 상태 목록에 CANCELLED/CLOSED 가 없으면, 그 상태의 이슈는 조회 Row=null 이 되어
#   **fail-open 으로 READY 로 되돌려진다** — 보존 가드가 "보호한다"고 선언한 종결 상태 3종 중
#   2종이 실제로는 보호되지 않는 구조였다(가드는 순수 판정만 정확했고, 판정 입력이 닿지 않았다).
#
# 불변식(회귀 테스트가 고정): **보존 집합(lib/timebox-status-guard.ps1 의
#   $GissueTimeboxPreserveStatuses)의 모든 값은 반드시 이 조회 목록에 포함돼야 한다.**
#   포함되지 않은 상태는 조회 Row=null → fail-open → READY 복귀 → 보존 가드가 동작하지 않는다.
function Get-GissueIssueLookupStatuses {
    return @('PENDING', 'READY', 'IN_PROGRESS', 'REVIEW', 'TESTED', 'NEEDS_DECISION', 'DONE', 'CANCELLED', 'CLOSED')
}

# 지정 이슈 1건의 조회 — list-issues.js --status 직접 조회(큐가 아닌 전 상태 조회라
# NEEDS_DECISION·DONE·CANCELLED·CLOSED 도 보인다). 반환: @{ Row = <행 또는 $null>; Error = <문자열 또는 ''> }
# Row = @{ Isn; Title; Status; Csn } (Csn 은 응답이 실제로 돌려준 소속 — giip #4116).
function Get-GissueIssueByIsn {
    param(
        [Parameter(Mandatory)][string]$ListIssuesScript,
        [Parameter(Mandatory)][string]$Csn,
        [Parameter(Mandatory)][string]$AccountsFile,
        [Parameter(Mandatory)][string]$ApiBase,
        [Parameter(Mandatory)][int]$Isn
    )
    try {
        $lookupStatuses = (Get-GissueIssueLookupStatuses) -join ','
        $raw = & node $ListIssuesScript --csn $Csn --status $lookupStatuses --accounts-file $AccountsFile --api-base $ApiBase --json 2>&1
        if ($LASTEXITCODE -ne 0) {
            return @{ Row = $null; Error = "list-issues exit=$LASTEXITCODE`: $(($raw | Out-String).Trim())" }
        }
        $parsed = ($raw | Out-String) | ConvertFrom-Json
        foreach ($r in @($parsed)) {
            if ($null -ne $r -and "$($r.isn)" -eq "$Isn") {
                return @{ Row = @{ Isn = "$($r.isn)"; Title = "$($r.title)"; Status = "$($r.status)"; Csn = "$($r.cSn)" }; Error = '' }
            }
        }
        return @{ Row = $null; Error = '' }
    } catch {
        return @{ Row = $null; Error = $_.Exception.Message }
    }
}

# 지정 실행 판정(순수 함수 — API·파일 접근 없음).
#   Found       : 대상 CSN 스코프 조회에서 이슈가 보였는가
#   Status      : 이슈의 현재 상태(Found 일 때)
#   RowCsn      : 응답이 돌려준 실제 소속 CSN(비면 판정 생략 — 서버가 안 준 경우)
#   TargetCsn   : 이 실행의 대상 CSN
#   Title       : 이슈 제목([OPS] 판정용)
#   InQueue     : 일반 큐(--queue)에 이 이슈가 포함됐는가
#   QueueStatus : 큐에서의 라벨(InQueue 일 때 — STALE_IN_PROGRESS 등 정규화된 값)
# 반환: @{ Action = 'RUN'|'SKIP'; Reason = <SKIP 사유 코드 또는 ''>; QueueStatus = <RUN 시 사용할 큐 상태 라벨> }
function Get-GissueOnlyIsnVerdict {
    param(
        [Parameter(Mandatory)][bool]$Found,
        [AllowEmptyString()][string]$Status = '',
        [AllowEmptyString()][string]$RowCsn = '',
        [Parameter(Mandatory)][string]$TargetCsn,
        [AllowEmptyString()][string]$Title = '',
        [Parameter(Mandatory)][bool]$InQueue,
        [AllowEmptyString()][string]$QueueStatus = ''
    )
    if (-not $Found) {
        return @{ Action = 'SKIP'; Reason = 'NOT_FOUND'; QueueStatus = '' }
    }
    # giip #1053 CSN 가드 — 응답이 다른 CSN 소속이라고 하면 절대 실행하지 않는다.
    if ($RowCsn -and $RowCsn -ne $TargetCsn) {
        return @{ Action = 'SKIP'; Reason = 'CSN_MISMATCH'; QueueStatus = '' }
    }
    if (Test-GissueAutoOpsTitle $Title) {
        return @{ Action = 'SKIP'; Reason = 'AUTO_OPS'; QueueStatus = '' }
    }
    if ($Status -eq 'NEEDS_DECISION') {
        return @{ Action = 'SKIP'; Reason = 'NEEDS_DECISION'; QueueStatus = '' }
    }
    $processable = @('PENDING', 'READY', 'IN_PROGRESS', 'REVIEW', 'TESTED')
    if ($processable -notcontains $Status) {
        return @{ Action = 'SKIP'; Reason = 'STATUS_NOT_PROCESSABLE'; QueueStatus = '' }
    }
    if ($InQueue) {
        # 큐가 이미 [OPS] 제외·경과·라벨 정규화를 적용한 행 — 그대로 쓴다.
        return @{ Action = 'RUN'; Reason = ''; QueueStatus = $QueueStatus }
    }
    switch ($Status) {
        'READY' {
            # 경과(기본 60분) 부족으로 큐에 없을 뿐 — 지정 실행이 우회하는 바로 그 조건.
            return @{ Action = 'RUN'; Reason = ''; QueueStatus = 'READY' }
        }
        'IN_PROGRESS' {
            # 신선한(60분 미만) IN_PROGRESS 는 큐에 없다 = 다른 실행이 처리 중이다.
            return @{ Action = 'SKIP'; Reason = 'IN_PROGRESS_ACTIVE'; QueueStatus = '' }
        }
        'REVIEW' { return @{ Action = 'SKIP'; Reason = 'REVIEW_NO_NEW_SIGNAL'; QueueStatus = '' } }
        'TESTED' { return @{ Action = 'SKIP'; Reason = 'REVIEW_NO_NEW_SIGNAL'; QueueStatus = '' } }
        default  { return @{ Action = 'SKIP'; Reason = 'NOT_IN_QUEUE'; QueueStatus = '' } }
    }
}

# SKIP 사유 코드 → 이슈에 남길 운영 코멘트 문구(사람이 읽는 한 줄 + 판정 근거).
function Get-GissueOnlyIsnSkipNote {
    param(
        [Parameter(Mandatory)][string]$Reason,
        [Parameter(Mandatory)][int]$Isn,
        [AllowEmptyString()][string]$Status = ''
    )
    $detail = switch ($Reason) {
        'CSN_MISMATCH'          { '지정된 이슈가 이 CSN 소속이 아닙니다(CSN 가드, giip #1053).' }
        'AUTO_OPS'              { '자동 감지([OPS] 무소식) 이슈는 작업 대상이 아닙니다.' }
        'NEEDS_DECISION'        { 'NEEDS_DECISION 상태라 지정 실행 대상이 아닙니다(사람의 결정이 먼저 필요합니다).' }
        'IN_PROGRESS_ACTIVE'    { '다른 실행이 이미 IN_PROGRESS로 처리 중이라 중복 실행하지 않습니다.' }
        'REVIEW_NO_NEW_SIGNAL' { 'REVIEW/TESTED 재검증 큐에서 제외된 상태입니다(신규 신호 없음 또는 최대 경과 초과).' }
        'STATUS_NOT_PROCESSABLE' { "현재 상태($Status)는 처리 대상 상태가 아닙니다." }
        default                 { "지정 실행 대상 판정을 통과하지 못했습니다(사유: $Reason)." }
    }
    return "[ONLYISN-SKIP] isn=$Isn 번호 지정 실행을 건너뜁니다 — $detail"
}
