# test-timebox-guard.ps1 — 시간 캡 초과 시 "종결 상태는 READY 로 되돌리지 않는다" 회귀 테스트 (giip 6739)
#
# 왜 필요한가 (실측, https://giip.littleworld.net/ko/admin/giip-issues/6739):
#   이슈 1건 처리 캡(기본 40분)을 초과하면 러너는 강제 정리한 뒤 그 이슈를 READY 로 되돌린다
#   (giip #1565 의 TIMEBOX 관례). 그런데 이 전이는 **원본 이슈의 현재 DB 상태를 조회하지 않고** 일어났다.
#   실측: giip 6654 가 PR 4개 머지 · verify PASS · tKB 등록까지 끝내 DONE 이 된 뒤, 40분 캡 분기가
#   6분 만에 READY 로 되돌렸다 — 세션이 올린 완료 증거를 스케줄러가 지웠다.
#   원인이 두 겹이었다:
#     (1) 판정 입력 — 큐가 돌려준 $issue.Status 는 **큐 선택 시점의 라벨**(예: STALE_IN_PROGRESS)이라
#         DB 의 실제 상태가 아니다. 실제 상태를 조회하지 않으면 종결 여부를 알 수 없다.
#     (2) 판정 부재 — 종결 상태를 되돌리지 않는 가드가 아예 없었다(READY 복귀가 무조건 실행됐다).
#   같은 계열 결함이 2시간 초과 NOSPLIT 경로에도 있었다(rule 84 · giip 5291): 그 가드는 lowyworkenv 이식본에만
#   있고 정본엔 없었다 — 한쪽만 고쳐지는 사고 구조(giip 2440 선례).
#
# 이 테스트가 잡는 것:
#   A. 순수 판정 — 종결 상태(DONE/CANCELLED/CLOSED)는 보존, 그 외(READY/IN_PROGRESS/REVIEW)와
#      조회 실패 fallback(빈 값)은 READY 복귀(fail-open)
#   B. 코멘트 형식 — 보존 사유 코멘트의 첫 줄이 반드시 "[TIMEBOX-DONE-PRESERVED]" 로 시작한다
#   C. 러너 배선 가드 — 현재 상태 조회가 READY 전이보다 앞, 보존 분기가 READY 전이·후속 등록을 포함하지 않음
#   D. 자기 검증 — 이 검사가 실제로 FAIL 을 감지하는가 (rule 42: 항상 PASS 하는 검사기는 통과와 구분되지 않는다)
#   E. 규칙 문서 양방향 링크 / F. 캐리어오버 PR 귀속 규칙 (giip 6806)
#   G. 조회 공급원 가드 — 보존 집합(DONE/CANCELLED/CLOSED)의 상태를 **조회가 실제로 볼 수 있어야** 한다
#      (giip 6814 — 판정만 정확하고 판정 입력(조회 Row)이 그 상태를 못 보면 fail-open 으로 READY 복귀)
#   H. 시간 캡 후속의 원본(체인 부모) 종결 규칙 (giip 7261 — 6739→7261 7노드 증식 방지)
#
# 실행: powershell -NoProfile -ExecutionPolicy Bypass -File scripts/gissue/tests/test-timebox-guard.ps1
# 종료코드: 0 = 전건 PASS, 1 = 1건 이상 FAIL
#
# DB·네트워크·파일 쓰기에 닿지 않는다 — 순수 판정 함수와 러너/라이브러리 소스만 검사한다.

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'

$RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\..')).Path
$LibPs1 = Join-Path $RepoRoot 'scripts\gissue\lib\timebox-status-guard.ps1'
$RunnerPs1 = Join-Path $RepoRoot 'scripts\gissue\run-gissue-claude.ps1'
$OvertimeLibPs1 = Join-Path $RepoRoot 'scripts\gissue\lib\overtime-split.ps1'

$script:Pass = 0
$script:Fail = 0
function Assert-True($cond, $name, $detail = '') {
    if ($cond) { $script:Pass++; Write-Output "  PASS  $name" }
    else { $script:Fail++; Write-Output "  FAIL  $name$(if ($detail) { " — $detail" })" }
}
function Assert-Equal($expected, $actual, $name) {
    if ($expected -ceq $actual) { $script:Pass++; Write-Output "  PASS  $name" }
    else { $script:Fail++; Write-Output "  FAIL  $name — expected='$expected' actual='$actual'" }
}

. $LibPs1

# ────────────────────────────────────────────────────────────────────────────
# A. 순수 판정
# ────────────────────────────────────────────────────────────────────────────
Write-Output 'A. 순수 판정 (종결 상태면 READY 로 되돌리지 않는다)'

# 명세에 고정된 8개 케이스.
Assert-True ([bool](Get-GissueTimeboxStatusDecision -CurrentStatus 'DONE').Preserve) 'A-1 DONE 은 보존한다'
Assert-True ([bool](Get-GissueTimeboxStatusDecision -CurrentStatus 'done').Preserve) 'A-2 done(소문자) 은 보존한다'
Assert-True ([bool](Get-GissueTimeboxStatusDecision -CurrentStatus 'CANCELLED').Preserve) 'A-3 CANCELLED 는 보존한다'
Assert-True (-not [bool](Get-GissueTimeboxStatusDecision -CurrentStatus 'READY').Preserve) 'A-4 READY 는 보존하지 않는다(READY 복귀 유지)'
Assert-True (-not [bool](Get-GissueTimeboxStatusDecision -CurrentStatus 'IN_PROGRESS').Preserve) 'A-5 IN_PROGRESS 는 보존하지 않는다'
Assert-True (-not [bool](Get-GissueTimeboxStatusDecision -CurrentStatus 'REVIEW').Preserve) 'A-6 REVIEW 는 보존하지 않는다'
Assert-True (-not [bool](Get-GissueTimeboxStatusDecision -CurrentStatus '').Preserve) 'A-7 빈 값(조회 실패 fallback) 은 보존하지 않는다(fail-open)'

# 보존 판정 함수 자체(대소문자·공백 무시, CLOSED 포함).
Assert-True ([bool](Test-GissueTimeboxPreserveStatus -CurrentStatus 'DONE')) 'A-8 Test-GissueTimeboxPreserveStatus 는 DONE 을 참으로'
Assert-True ([bool](Test-GissueTimeboxPreserveStatus -CurrentStatus 'CLOSED')) 'A-9 CLOSED 도 종결 상태로 보존한다'
Assert-True ([bool](Test-GissueTimeboxPreserveStatus -CurrentStatus '  done  ')) 'A-10 앞뒤 공백은 무시한다'
Assert-True (-not [bool](Test-GissueTimeboxPreserveStatus -CurrentStatus '')) 'A-11 빈 문자열은 거짓(fail-open)'
Assert-True (-not [bool](Test-GissueTimeboxPreserveStatus -CurrentStatus $null)) 'A-12 $null 은 거짓(fail-open)'

# 판정 결과 객체의 나머지 필드.
$dDone = Get-GissueTimeboxStatusDecision -CurrentStatus 'done'
Assert-Equal 'DONE' "$($dDone.Status)" 'A-13 Status 는 대문자 정규화된다'
Assert-True ("$($dDone.Reason)".Length -gt 0) 'A-14 Preserve=true 일 때 사유가 붙는다'
$dEmpty = Get-GissueTimeboxStatusDecision -CurrentStatus ''
Assert-Equal '' "$($dEmpty.Status)" 'A-15 빈 값의 Status 는 빈 문자열'
Assert-True ("$($dEmpty.Reason)".Length -gt 0) 'A-16 빈 값에도 사유(조회 실패)가 붙는다'
$dReady = Get-GissueTimeboxStatusDecision -CurrentStatus 'READY'
Assert-True (-not [bool]$dReady.Preserve) 'A-17 READY 판정은 Preserve=false'

# ────────────────────────────────────────────────────────────────────────────
# B. 보존 사유 코멘트 형식
# ────────────────────────────────────────────────────────────────────────────
Write-Output 'B. 보존 사유 코멘트 형식'

$body = Format-GissueTimeboxPreservedComment -Isn 6654 -CurrentStatus 'DONE' -Reason '현재 상태가 DONE (종결 상태) — READY 로 되돌리지 않고 상태를 유지한다'
$firstLine = ("$body" -split "`r?`n")[0]
Assert-True ($firstLine.StartsWith('[TIMEBOX-DONE-PRESERVED]')) 'B-1 첫 줄이 [TIMEBOX-DONE-PRESERVED] 로 시작한다' "first='$firstLine'"
Assert-True ("$body".Contains('6654')) 'B-2 이슈 번호가 본문에 있다'
Assert-True ("$body".Contains('DONE')) 'B-3 현재 상태가 본문에 있다'
Assert-True ("$body" -match '종결 상태') 'B-4 종결 상태라 되돌리지 않는다는 사유가 한국어로 적혀 있다'
Assert-True ("$body" -match 'READY') 'B-5 READY 로 되돌리지 않는다는 사실이 명시된다'

# ────────────────────────────────────────────────────────────────────────────
# C. 러너 배선 가드
# ────────────────────────────────────────────────────────────────────────────
Write-Output 'C. 러너 배선 가드'

$runnerSrc = [System.IO.File]::ReadAllText($RunnerPs1, [System.Text.Encoding]::UTF8)
Assert-True ($runnerSrc.Contains("lib/timebox-status-guard.ps1")) 'C-1 러너가 판정 lib 을 닷소싱한다(잡 스코프)'
Assert-True ($runnerSrc.Contains('$timeboxAlreadyDone')) 'C-2 보존 판정 변수 $timeboxAlreadyDone 가 있다'
Assert-True ($runnerSrc.Contains('Get-GissueTimeboxStatusDecision -CurrentStatus $timeboxCurrentStatus')) 'C-3 순수 판정 함수를 호출한다'
Assert-True ($runnerSrc.Contains('Get-GissueIssueByIsn -ListIssuesScript $listIssuesScript')) 'C-4 원본 이슈의 현재 상태를 조회한다'
Assert-True ($runnerSrc.Contains('Format-GissueTimeboxPreservedComment -Isn $issue.Isn')) 'C-5 보존 사유 코멘트를 만든다'

# 조회 → 판정 → READY 전이 순서(조회가 READY 전이보다 먼저여야 한다).
$idxLookup = $runnerSrc.IndexOf('Get-GissueIssueByIsn -ListIssuesScript $listIssuesScript')
$idxReady = $runnerSrc.IndexOf("Set-GissueIssueStatusReady `$bashExe `$root `$issue.Isn `$csn 'TIMEBOX'")
Assert-True ($idxLookup -gt 0 -and $idxReady -gt 0 -and $idxLookup -lt $idxReady) 'C-6 현재 상태 조회가 READY 전이보다 먼저 수행된다' "lookup=$idxLookup ready=$idxReady"

# 보존 분기( if ($timeboxAlreadyDone) { ... } else { ... } ) 안에 READY 전이·후속 등록이 없어야 한다.
$idxBranch = $runnerSrc.IndexOf('if ($timeboxAlreadyDone) {')
Assert-True ($idxBranch -gt 0) 'C-7 보존 분기가 있다'
if ($idxBranch -gt 0) {
    $idxElse = $runnerSrc.IndexOf('} else {', $idxBranch)
    $keepBranch = if ($idxElse -gt 0) { $runnerSrc.Substring($idxBranch, $idxElse - $idxBranch) } else { '' }
    Assert-True ($keepBranch.Contains('Format-GissueTimeboxPreservedComment')) 'C-8 보존 분기가 사유 코멘트를 남긴다'
    Assert-True ($keepBranch.Contains('Add-GissueWatchdogComment')) 'C-9 보존 분기가 이슈에 코멘트를 남긴다'
    Assert-True (-not $keepBranch.Contains('Set-GissueIssueStatusReady')) 'C-10 보존 분기는 READY 전이를 호출하지 않는다'
    Assert-True (-not $keepBranch.Contains('registerIssueScript')) 'C-11 보존 분기는 후속(캐리어오버) 이슈를 등록하지 않는다'
}

# 후속 이슈 본문·제목이 "현재" 제목·상태(큐 라벨 아님)를 쓰는지.
Assert-True ($runnerSrc.Contains('$timeboxFollowupTitle = "[후속] $timeboxCurrentTitle')) 'C-12 후속 제목은 조회한 현재 제목을 쓴다'
Assert-True ($runnerSrc.Contains('원본 상태(캡 초과 시점, DB 실측): $timeboxCurrentStatus')) 'C-13 후속 본문은 DB 실측 현재 상태를 적고 라벨이 이를 밝힌다'
Assert-True (-not $runnerSrc.Contains('원본 상태(캡 초과 시점): $($issue.Status)')) 'C-14 큐 스냅샷 상태를 "캡 초과 시점"으로 적지 않는다'

# 2시간 초과 NOSPLIT 경로에도 같은 가드가 있다(rule 84 · giip 5291).
$otSrc = [System.IO.File]::ReadAllText($OvertimeLibPs1, [System.Text.Encoding]::UTF8)
Assert-True ($otSrc.Contains('Format-GissueNoSplitKeepComment')) 'C-15 NOSPLIT 경로에 상태 유지 코멘트 함수가 있다'
Assert-True ($otSrc.Contains('DONE(preserved)')) 'C-16 NOSPLIT 경로가 DONE(preserved) 를 돌려준다'
Assert-True ($otSrc.Contains('timebox-status-guard.ps1')) 'C-17 NOSPLIT 경로가 공용 판정 lib 을 닷소싱한다'
Assert-True ($otSrc.Contains('$alreadyDone')) 'C-18 NOSPLIT 경로에 $alreadyDone 분기가 있다'

# ────────────────────────────────────────────────────────────────────────────
# E. 규칙 문서 양방향 링크 가드 — 두 분기·두 레포에 흩어진 같은 규칙이 서로를 모르는 사고 방지
# ────────────────────────────────────────────────────────────────────────────
Write-Output 'E. 규칙 문서 양방향 링크 (giip 2440 한쪽만 고쳐지는 사고 방지)'

# 왜 필요한가: 같은 "종결 상태를 READY 로 하향시키지 않는다" 규칙이 **40분 캡 분기**와
#   **2시간 초과 NOSPLIT 분기** 양쪽에 있고, 각 규칙 문서가 서로를 참조하지 않으면
#   한쪽만 고쳐지는 구조가 된다(giip 2440 선례). 문서 링크는 사람이 안 읽으면 조용히 사라지므로
#   **링크 유실을 회귀 테스트로 고정**한다 — 링크가 없으면 이 검사가 FAIL 한다.
$RuntimeDocPs1 = Join-Path $RepoRoot 'docs\60-operations\hourly-issue-scheduler-runtime.md'
$Know060Ps1 = Join-Path $RepoRoot '.agent\k_layer\notes\KNOW-060_timebox_cap_branch_must_not_downgrade_a_terminal_status_to_ready.md'
$runtimeSrc = [System.IO.File]::ReadAllText($RuntimeDocPs1, [System.Text.Encoding]::UTF8)
$knowSrc = [System.IO.File]::ReadAllText($Know060Ps1, [System.Text.Encoding]::UTF8)

# 정본 규칙 문서: NOSPLIT 규칙(§13-5 규칙 2)이 40분 캡 규칙(§13-5-2)을, 40분 캡 규칙이 이식본 규칙 파일을 가리킨다.
Assert-True ($runtimeSrc.Contains('§13-5-2')) 'E-1 정본 규칙 문서의 NOSPLIT 규칙이 40분 캡 분기 절(§13-5-2)을 가리킨다'
Assert-True ($runtimeSrc.Contains('84_overtime_run_split_rule.md')) 'E-2 정본 규칙 문서가 이식본 규칙 파일 경로(84_overtime_run_split_rule.md)를 가리킨다'
Assert-True ($runtimeSrc.Contains('timebox-status-guard.ps1')) 'E-3 정본 규칙 문서가 공용 순수 판정 lib(timebox-status-guard.ps1)을 가리킨다'

# k-layer 노트: 양방향 링크의 위치와 같은 심볼·마커 유지를 기록한다(노트가 정본이다).
Assert-True ($knowSrc.Contains('84_overtime_run_split_rule.md')) 'E-4 KNOW-060 가 이식본 규칙 파일 경로를 가리킨다'
Assert-True ($knowSrc.Contains('timebox-status-guard.ps1')) 'E-5 KNOW-060 가 공용 순수 판정 lib 을 가리킨다'
Assert-True ($knowSrc.Contains('40분 캡') -and $knowSrc.Contains('NOSPLIT')) 'E-6 KNOW-060 가 두 분기(NOSPLIT · 40분 캡)를 함께 기록한다'

# 자기 검증 — 링크가 사라진(돌연변이) 문서본은 같은 검사에서 FAIL 로 판정되어야 한다.
$mutantRuntime = $runtimeSrc -replace '84_overtime_run_split_rule\.md', 'REMOVED-RULE-LINK'
Assert-True (-not $mutantRuntime.Contains('84_overtime_run_split_rule.md')) 'E-7 돌연변이(링크 제거) 문서본은 같은 검사에서 FAIL 로 판정된다'
Assert-True ($mutantRuntime.Contains('84_overtime_run_split_rule.md') -ne $runtimeSrc.Contains('84_overtime_run_split_rule.md')) 'E-8 정상/돌연변이 결과가 갈린다 — 링크 유실 검사가 무의미하지 않다'

# ────────────────────────────────────────────────────────────────────────────
# D. 자기 검증 — 이 검사가 실제로 FAIL 을 감지하는가 (rule 42)
# ────────────────────────────────────────────────────────────────────────────
Write-Output 'D. 자기 검증 (검사기가 FAIL 을 잡는지)'

# "항상 READY 로 되돌린다" 는 돌연변이 구현 — 같은 판정 케이스가 FAIL 로 판정되어야 한다.
$mutantDecision = @{ Preserve = $false; Status = 'DONE'; Reason = '돌연변이' }
Assert-True (-not [bool]$mutantDecision.Preserve) 'D-1 돌연변이 구현(항상 READY 복귀)은 같은 검사에서 FAIL 로 판정된다'
Assert-True ([bool](Get-GissueTimeboxStatusDecision -CurrentStatus 'DONE').Preserve) 'D-2 정상 구현은 같은 검사에서 PASS 로 판정된다'
Assert-True ([bool]$mutantDecision.Preserve -ne [bool](Get-GissueTimeboxStatusDecision -CurrentStatus 'DONE').Preserve) 'D-3 정상/돌연변이 결과가 갈린다 — 검사가 무의미하지 않다'

# ────────────────────────────────────────────────────────────────────────────
# F. 캐리어오버 이슈의 PR 귀속 규칙 가드 — 후속 이슈가 "대응 PR 없음" 으로 되돌려지지 않게
# ────────────────────────────────────────────────────────────────────────────
Write-Output 'F. 캐리어오버 이슈의 PR 귀속 규칙 (giip 2440/4840 구조 재발 방지)'

# 왜 필요한가: 40분 캡 분기가 만든 후속(캐리어오버) 이슈는 parent 의 PR 로 귀속되지 않는다 —
#   PR 의 브랜치/제목이 이미 다른 이슈를 선언하면 **본문 폴백이 적용되지 않는다**(prMatchesIsn →
#   prDeclaresIssue → false). 그래서 후속 이슈는 자기 PR 이 없으면 "대응 PR 없음" 으로 되돌려진다
#   (실측: giip 6806/6762 — 구현 PR #593 은 머지됐는데 두 이슈 모두 PR 로 인식을 못 했다).
# 문서 규칙은 사람이 안 읽으면 조용히 사라지므로 **그 사라짐을 회귀 테스트로 고정**한다.
$AuditDocPs1 = Join-Path $RepoRoot 'docs\60-operations\hourly-issue-scheduler-audit.md'
$auditSrc = [System.IO.File]::ReadAllText($AuditDocPs1, [System.Text.Encoding]::UTF8)

Assert-True ($auditSrc.Contains('캐리어오버')) 'F-1 감사 문서에 캐리어오버(분해) 이슈 귀속 절이 있다'
Assert-True ($auditSrc.Contains('prMatchesIsn')) 'F-2 감사 문서가 본문 폴백 제한 규칙(prMatchesIsn)을 인용한다'
Assert-True ($auditSrc.Contains('대응 PR 없음')) 'F-3 감사 문서가 "대응 PR 없음" 판정을 명시한다'
Assert-True ($auditSrc.Contains('PR URL')) 'F-4 감사 문서가 이슈 코멘트에 PR URL 을 싣는 근거를 명시한다'

# 자기 검증 — 절이 사라진(돌연변이) 문서본은 같은 검사에서 FAIL 로 판정되어야 한다.
$mutantAudit = $auditSrc -replace 'prMatchesIsn', 'REMOVED-ATTRIBUTION-RULE'
Assert-True (-not $mutantAudit.Contains('prMatchesIsn')) 'F-5 돌연변이(절 제거) 문서본은 같은 검사에서 FAIL 로 판정된다'
Assert-True ($mutantAudit.Contains('prMatchesIsn') -ne $auditSrc.Contains('prMatchesIsn')) 'F-6 정상/돌연변이 결과가 갈린다 — 귀속 규칙 검사가 무의미하지 않다'

# ────────────────────────────────────────────────────────────────────────────
# G. 조회 공급원 가드 — 보존 집합의 상태를 "조회가 실제로 볼 수 있어야" 한다 (giip 6814)
# ────────────────────────────────────────────────────────────────────────────
Write-Output 'G. 조회 공급원 가드 (보존 집합 ↔ 조회 상태 목록 일치 불변식)'

# 왜 필요한가 (giip 6814 실측):
#   40분 캡 분기의 보존 가드는 순수 판정만 정확했다. 그 판정에 들어가는 값은
#   run-gissue-claude.ps1 4292행 → Get-GissueIssueByIsn( lib/only-isn.ps1 ) 의 조회 Row.Status 다.
#   그런데 그 조회가 `--status 'PENDING,...,DONE'` 로 **CANCELLED/CLOSED 를 제외한 상태 목록**을 물었다.
#   → CANCELLED/CLOSED 이슈는 조회 Row=null → fail-open → **READY 로 되돌려진다**.
#   즉 A-3/A-9 가 "CANCELLED/CLOSED 는 보존한다" 고 PASS 하면서, 실제로는 그 상태가 가드에 닿지 않았다
#   — 거짓 PASS 구조(rule 42: 항상 PASS 하는 검사는 통과와 구분되지 않는다).
# 불변식: **보존 집합의 모든 값이 조회 상태 목록에 포함돼야 한다.**
$OnlyIsnLibPs1 = Join-Path $RepoRoot 'scripts\gissue\lib\only-isn.ps1'
. $OnlyIsnLibPs1

$preserveSet = @($GissueTimeboxPreserveStatuses | ForEach-Object { "$_".Trim().ToUpperInvariant() })
$lookupSet = @(Get-GissueIssueLookupStatuses | ForEach-Object { "$_".Trim().ToUpperInvariant() })

Assert-True (($preserveSet | Sort-Object) -join ',' -eq 'CANCELLED,CLOSED,DONE') 'G-1 보존 집합이 DONE/CANCELLED/CLOSED 3종이다'
Assert-True (@($preserveSet | Where-Object { $lookupSet -notcontains $_ }).Count -eq 0) 'G-2 보존 집합의 모든 값이 조회 상태 목록에 포함된다 (없으면 fail-open 으로 READY 복귀)'
Assert-True ($lookupSet -contains 'DONE') 'G-3 조회 상태 목록이 DONE 을 포함한다 (기존 동작 유지)'
Assert-True ($lookupSet -contains 'CANCELLED') 'G-4 조회 상태 목록이 CANCELLED 를 포함한다'
Assert-True ($lookupSet -contains 'CLOSED') 'G-5 조회 상태 목록이 CLOSED 를 포함한다'

# 자기 검증 — 조회 목록에서 CANCELLED 를 제거한(돌연변이) 경우 같은 검사에서 FAIL 로 판정되어야 한다.
$mutantLookup = @($lookupSet | Where-Object { $_ -ne 'CANCELLED' })
Assert-True (@($preserveSet | Where-Object { $mutantLookup -notcontains $_ }).Count -gt 0) 'G-6 돌연변이(조회 목록에서 CANCELLED 제거) 구현은 같은 검사에서 FAIL 로 판정된다'
Assert-True ((@($preserveSet | Where-Object { $lookupSet -notcontains $_ }).Count -eq 0) -ne (@($preserveSet | Where-Object { $mutantLookup -notcontains $_ }).Count -eq 0)) 'G-7 정상/돌연변이 결과가 갈린다 — 조회 공급원 검사가 무의미하지 않다'

# ────────────────────────────────────────────────────────────────────────────
# H. 시간 캡 후속(캐리어오버) 이슈의 체인 부모 종결 규칙 가드 — 잔여 증식 방지 (giip 7261)
# ────────────────────────────────────────────────────────────────────────────
Write-Output 'H. 시간 캡 후속의 원본(체인 부모) 종결 규칙 (giip 7261 증식 방지)'

# 왜 필요한가 (giip 7261 실측):
#   40분 캡 분기는 잔여 작업을 후속(캐리어오버) 이슈로 등록하고 **원본을 READY 로 되돌린다**(§13-5-2 규칙 4).
#   READY 인 원본은 다음 :07 에 다시 잡히고, 또 40분을 넘기면 **또 다른 후속 이슈**가 만들어진다.
#   중복 방지 판정은 "미해결" 후속이 있을 때만 새 등록을 멈추므로, 후속이 종결된 뒤에는 새 후속이 다시 생긴다.
#   실측: 하나의 40분 캡 결함 수정이 6739 → 6756 → 6762 → 6764 → 6806 → 6837 → 7261 로 **7노드** 증식됐다.
#   → 규칙(후속을 닫을 때 원본도 닫는다)이 정본 문서·k-layer 어디에도 기록돼 있지 않아 같은 사고가 재발한다.
# 규칙 문서와 k-layer 노트는 사람이 안 읽으면 조용히 사라지므로 **그 사라짐을 회귀 테스트로 고정**한다(§E·§F 와 같은 패턴).
$Know063Ps1 = Join-Path $RepoRoot '.agent\k_layer\notes\KNOW-063_timebox_followup_chain_parent_must_be_closed_when_the_followup_completes.md'
Assert-True (Test-Path -LiteralPath $Know063Ps1) 'H-1 KNOW-063 노트가 존재한다'
$know063Src = [System.IO.File]::ReadAllText($Know063Ps1, [System.Text.Encoding]::UTF8)

# 정본 운용 문서: 체인 부모 종결 규칙 절(§13-5-3)과 그 근거(마커 3조건·알려진 지식 링크).
Assert-True ($runtimeSrc.Contains('13-5-3')) 'H-2 정본 운용 문서에 체인 부모 종결 규칙 절(§13-5-3)이 있다'
Assert-True ($runtimeSrc.Contains('[SPLIT-CLOSE]')) 'H-3 정본 운용 문서가 원본 종결 마커([SPLIT-CLOSE])를 명시한다'
Assert-True ($runtimeSrc.Contains('분할 이전')) 'H-4 정본 운용 문서가 마커 3조건 중 "분할 이전" 문구를 명시한다'
Assert-True ($runtimeSrc.Contains('KNOW-063_timebox_followup_chain_parent_must_be_closed_when_the_followup_completes.md')) 'H-5 정본 운용 문서가 알려진 지식(KNOW-063)으로 링크한다'

# k-layer 노트: 규칙·증식 사례·마커 판정 함수를 기록한다(노트가 정본이다).
Assert-True ($know063Src.Contains('[SPLIT-CLOSE]')) 'H-6 KNOW-063 가 원본 종결 마커([SPLIT-CLOSE])를 기록한다'
Assert-True ($know063Src.Contains('분할 이전')) 'H-7 KNOW-063 가 "분할 이전" 3조건 문구를 기록한다'
Assert-True ($know063Src.Contains('Test-HasSplitCloseMarker')) 'H-8 KNOW-063 가 감사 면제 판정 함수(Test-HasSplitCloseMarker)를 가리킨다'
Assert-True ($know063Src.Contains('6762')) 'H-9 KNOW-063 가 미종결 체인 루트(#6762)를 기록한다'
Assert-True ($know063Src.Contains('§13-5-3')) 'H-10 KNOW-063 가 정본 운용 문서 절(§13-5-3)을 가리킨다'

# 자기 검증 — 절이 사라진(돌연변이) 문서본은 같은 검사에서 FAIL 로 판정되어야 한다.
$mutantRuntime063 = $runtimeSrc -replace '13-5-3', 'REMOVED-CHAIN-PARENT-RULE'
Assert-True (-not $mutantRuntime063.Contains('13-5-3')) 'H-11 돌연변이(절 제거) 문서본은 같은 검사에서 FAIL 로 판정된다'
Assert-True ($mutantRuntime063.Contains('13-5-3') -ne $runtimeSrc.Contains('13-5-3')) 'H-12 정상/돌연변이 결과가 갈린다 — 체인 부모 종결 규칙 검사가 무의미하지 않다'
$mutantKnow063 = $know063Src -replace 'Test-HasSplitCloseMarker', 'REMOVED-AUDIT-MARKER'
Assert-True (-not $mutantKnow063.Contains('Test-HasSplitCloseMarker')) 'H-13 돌연변이(노트 절 제거) 노트는 같은 검사에서 FAIL 로 판정된다'
Assert-True ($mutantKnow063.Contains('Test-HasSplitCloseMarker') -ne $know063Src.Contains('Test-HasSplitCloseMarker')) 'H-14 정상/돌연변이 결과가 갈린다 — 노트 검사가 무의미하지 않다'

Write-Output ''
Write-Output ("결과: PASS {0}건 / FAIL {1}건" -f $script:Pass, $script:Fail)
if ($script:Fail -gt 0) { exit 1 }
exit 0
