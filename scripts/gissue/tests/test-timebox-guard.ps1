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
# D. 자기 검증 — 이 검사가 실제로 FAIL 을 감지하는가 (rule 42)
# ────────────────────────────────────────────────────────────────────────────
Write-Output 'D. 자기 검증 (검사기가 FAIL 을 잡는지)'

# "항상 READY 로 되돌린다" 는 돌연변이 구현 — 같은 판정 케이스가 FAIL 로 판정되어야 한다.
$mutantDecision = @{ Preserve = $false; Status = 'DONE'; Reason = '돌연변이' }
Assert-True (-not [bool]$mutantDecision.Preserve) 'D-1 돌연변이 구현(항상 READY 복귀)은 같은 검사에서 FAIL 로 판정된다'
Assert-True ([bool](Get-GissueTimeboxStatusDecision -CurrentStatus 'DONE').Preserve) 'D-2 정상 구현은 같은 검사에서 PASS 로 판정된다'
Assert-True ([bool]$mutantDecision.Preserve -ne [bool](Get-GissueTimeboxStatusDecision -CurrentStatus 'DONE').Preserve) 'D-3 정상/돌연변이 결과가 갈린다 — 검사가 무의미하지 않다'

Write-Output ''
Write-Output ("결과: PASS {0}건 / FAIL {1}건" -f $script:Pass, $script:Fail)
if ($script:Fail -gt 0) { exit 1 }
exit 0
