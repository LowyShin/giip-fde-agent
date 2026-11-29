# timebox-status-guard.ps1 — 시간 캡(timebox) 강제 정리 시 "종결 상태 하향 방지" 순수 판정 (giip 6739)
#
# 왜 필요한가 (실측, https://giip.littleworld.net/ko/admin/giip-issues/6739):
#   이슈 1건 처리 캡(기본 40분)을 초과하면 러너는 강제 정리한 뒤 그 이슈를 READY 로 되돌린다
#   (giip #1565 의 TIMEBOX 관례 — 캡 초과 시 잔여 작업을 후속(캐리어오버) 이슈로 분리한다).
#   그런데 이 READY 전이는 **원본 이슈의 현재 DB 상태를 조회하지 않고** 무조건 일어났다.
#   실측: giip 6654 가 PR 4개 머지 · verify PASS · tKB 등록까지 끝내 DONE 이 된 뒤,
#   40분 캡 분기가 6분 만에 READY 로 되돌렸다 — 세션이 올린 완료 증거를 스케줄러가 지웠다.
#   큐가 돌려주는 $issue.Status 는 **큐 선택 시점의 라벨**(예: STALE_IN_PROGRESS)이라
#   DB 의 실제 상태가 아니다 — 이 라벨로 판단해서는 종결 상태를 알 수 없다.
#
#   같은 계열 결함이 2시간 초과 NOSPLIT 경로에도 있다(rule 84 · giip 5291): 분할 불가로 끝난 실행이
#   원본을 무조건 READY 로 덮어써, 이미 DONE 인 이슈를 되돌린다(giip 5248 실측).
#   그 가드는 lowyworkenv 이식본에만 있고 정본엔 없었다 — 한쪽만 고쳐지는 사고 구조(giip 2440 선례).
#   → 두 경로가 **같은 순수 판정 함수**를 쓰도록 여기 한 벌로 모았다.
#
# 이 파일이 하는 일 — "현재 상태가 종결 상태인가"를 **순수 함수**로 판정한다.
#   · 조회(I/O)는 호출부(러너)가 하고 판정만 여기 둔다 → 회귀 테스트가 러너와 같은 코드를 닷소싱해 검증한다.
#   · fail-open: 상태를 못 읽으면(빈 문자열) 종결로 보지 않는다 — READY 복귀는 기존 관례를 유지한다.
#   · 파일·DB·네트워크에 닿지 않는다(닷소싱만으로 쓸 수 있는 순수 라이브러리).
#
# 사용처:
#   · scripts/gissue/run-gissue-claude.ps1 — 40분 캡 분기(READY 복귀 전 판정)
#   · scripts/gissue/lib/overtime-split.ps1 — 2시간 초과 NOSPLIT 분기(rule 84 / giip 5291)
#   · 회귀 테스트 scripts/gissue/tests/test-timebox-guard.ps1

# 종결 상태로 간주해 READY 로 되돌리지 않을 값. 대소문자·공백은 무시한다.
$GissueTimeboxPreserveStatuses = @('DONE','CANCELLED','CLOSED')

# 순수: 현재 상태가 종결 상태인가?
#   빈 값(조회 실패 fallback)은 $false — fail-open(기존 관례 유지).
function Test-GissueTimeboxPreserveStatus {
    param(
        [AllowNull()][AllowEmptyString()][string]$CurrentStatus,
        [string[]]$PreserveStatuses = $GissueTimeboxPreserveStatuses
    )
    $s = "$CurrentStatus".Trim().ToUpperInvariant()
    if (-not $s) { return $false }
    foreach ($p in @($PreserveStatuses)) {
        if ("$p".Trim().ToUpperInvariant() -eq $s) { return $true }
    }
    return $false
}

# 순수: READY 로 되돌릴지 여부를 사유와 함께 돌려준다.
#   반환: @{ Preserve = <bool>; Status = <대문자 정규화 상태 또는 빈 문자열>; Reason = <사유 문자열> }
function Get-GissueTimeboxStatusDecision {
    param(
        [AllowNull()][AllowEmptyString()][string]$CurrentStatus,
        [string[]]$PreserveStatuses = $GissueTimeboxPreserveStatuses
    )
    $s = "$CurrentStatus".Trim().ToUpperInvariant()
    if (-not $s) {
        return @{ Preserve = $false; Status = ''; Reason = '현재 상태를 확인하지 못했음(조회 실패 또는 빈 값) — 종결로 보지 않고 기존 처리 경로를 따른다' }
    }
    if (Test-GissueTimeboxPreserveStatus -CurrentStatus $CurrentStatus -PreserveStatuses $PreserveStatuses) {
        return @{ Preserve = $true; Status = $s; Reason = "현재 상태가 $s (종결 상태) — READY 로 되돌리지 않고 상태를 유지한다" }
    }
    return @{ Preserve = $false; Status = $s; Reason = "현재 상태가 $s (종결 상태 아님) — 기존 처리 경로를 따른다" }
}

# 순수: 종결 상태를 보존한 이유를 남기는 코멘트 본문.
#   첫 줄은 반드시 "[TIMEBOX-DONE-PRESERVED]" 로 시작한다(감사·grep 판정 표식).
function Format-GissueTimeboxPreservedComment {
    param(
        [int]$Isn,
        [string]$CurrentStatus,
        [string]$Reason
    )
    $ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("[TIMEBOX-DONE-PRESERVED] (판단 시각: $ts)")
    [void]$sb.AppendLine("상태: $CurrentStatus(유지) / 로드한 역할: 없음 (스케줄러 스크립트가 LLM 없이 남기는 자동 코멘트)")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine("이슈 $Isn 의 처리 실행이 시간 캡을 초과해 강제 정리되었습니다.")
    [void]$sb.AppendLine("그러나 이 이슈는 이미 **$CurrentStatus** 상태입니다 — 세션이 완료 증거(머지된 PR·verify PASS)를 근거로 올린 종결 상태이므로, 시간 캡 처리가 이를 READY 로 되돌리지 않습니다(giip 6739).")
    [void]$sb.AppendLine("사유: $Reason")
    [void]$sb.AppendLine('후속(캐리어오버) 이슈도 등록하지 않습니다 — 잔여 작업이 없고 이미 종결된 상태입니다.')
    $sb.ToString().TrimEnd()
}
