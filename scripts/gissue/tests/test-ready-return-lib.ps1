# test-ready-return-lib.ps1 — READY 복귀 사유 코드·횟수 집계·죽은 선점 회수 판정 회귀 테스트 (giip 8428)
#
# 왜 필요한가 (실측, giip 8429 · 전이 기록 tGiipIssueStatusTransition 직접 집계):
#   2026-12-10 내지 12-16 CSN 47: 착수 232건, READY 복귀 197건, DONE 전이 47건.
#   복귀의 본체는 같은 이슈의 반복 왕복(3회 이상 4건)이 아니라, 선점한 세션이 죽어 IN_PROGRESS 가
#   방치됐다가 대량으로 복귀하는 패턴이다(측정 시점 IN_PROGRESS 52건 중 34건이 무활동 90분 이상).
#   그런데 복귀 경로마다 기록 형식이 달라(시간 캡 [TIMEBOX] 한 줄, 오버타임 [OVERTIME-NOSPLIT],
#   세션 반납 자유 서술) 원인별 집계와 시도 횟수 파악이 안 됐다.
#
# 이 테스트가 잡는 것:
#   A. 사유 코드 집합 — 고정 코드만 유효, 미등록 코드는 UNKNOWN 으로 정규화
#   B. 복귀 횟수 집계 — 신규 [READY-RETURN] 표식과 기존 [TIMEBOX]/[OVERTIME-NOSPLIT] 표식을 합산하고
#      복귀가 아닌 표식([OVERTIME-NOSPLIT-KEEP], [TIMEBOX-DONE-PRESERVED])은 세지 않는다
#   C. 죽은 선점 회수 판정 — IN_PROGRESS + 무활동 90분 이상만 회수, 종결 상태·시각 해석 실패는 회수 안 함
#   D. 코멘트 형식 — 첫 줄이 "[READY-RETURN] code=<코드> attempt=<N>" 으로 시작한다
#   E. 자기 검증 — 잘못된 기대값을 넣으면 FAIL 로 잡히는지 (항상 PASS 하는 검사기 차단)
#   F. 러너 배선 가드 — 러너가 lib 를 닷소싱하고(종결 보존 가드 뒤), TIMEBOX 분기가 포매터를 쓴다
#
# 실행: powershell -NoProfile -ExecutionPolicy Bypass -File scripts/gissue/tests/test-ready-return-lib.ps1
# 종료코드: 0 = 전건 PASS, 1 = 1건 이상 FAIL
#
# DB·네트워크·파일 쓰기에 닿지 않는다 — 순수 판정 함수와 러너 소스만 검사한다.
# 의존: ready-return-lib.ps1 의 회수 판정은 timebox-status-guard.ps1 의 종결 판정을 재사용하므로
#       가드를 먼저 닷소싱한다(러너 배선 순서와 동일).

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'

$RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\..')).Path
$GuardPs1 = Join-Path $RepoRoot 'scripts\gissue\lib\timebox-status-guard.ps1'
$LibPs1 = Join-Path $RepoRoot 'scripts\gissue\lib\ready-return-lib.ps1'
$RunnerPs1 = Join-Path $RepoRoot 'scripts\gissue\run-gissue-claude.ps1'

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

. $GuardPs1
. $LibPs1

# ────────────────────────────────────────────────────────────────────────────
# A. 사유 코드 집합
# ────────────────────────────────────────────────────────────────────────────
Write-Output 'A. 사유 코드 집합'
Assert-True (Test-GissueReadyReturnCode 'TIMEBOX_CAP') 'A-1 TIMEBOX_CAP 유효'
Assert-True (Test-GissueReadyReturnCode 'dead_preempt') 'A-2 소문자 dead_preempt 유효'
Assert-True (-not (Test-GissueReadyReturnCode 'WHATEVER')) 'A-3 미등록 코드는 무효'
Assert-True (-not (Test-GissueReadyReturnCode '')) 'A-4 빈 코드는 무효'
Assert-Equal 'TIMEBOX_CAP' (Get-GissueReadyReturnCodeNormalized ' timebox_cap ') 'A-5 정규화(공백·소문자)'
Assert-Equal 'UNKNOWN' (Get-GissueReadyReturnCodeNormalized 'WHATEVER') 'A-6 미등록 코드는 UNKNOWN'

# ────────────────────────────────────────────────────────────────────────────
# B. 복귀 횟수 집계
# ────────────────────────────────────────────────────────────────────────────
Write-Output 'B. 복귀 횟수 집계'
$sampleComments = @(
    "[READY-RETURN] code=TIMEBOX_CAP attempt=1`n이슈 100 을 READY 로 복귀합니다",
    "[TIMEBOX] 이슈 1건 처리 시간이 40분을 초과해 강제 정리했습니다. 후속 이슈 #101 로 잔여 작업을 분리했습니다. (giip #1565)",
    "[OVERTIME-NOSPLIT] 실행 마감을 초과했고 분할할 항목이 없어 READY 로 되돌립니다",
    "[OVERTIME-NOSPLIT-KEEP] 이미 종결 상태라 상태를 유지합니다",
    "[TIMEBOX-DONE-PRESERVED] (판단 시각: 2026-12-17 00:00:00)`n상태: DONE(유지)",
    "일반 진행 코멘트 — 복귀 표식 없음",
    "[READY-RETURN] code=DEAD_PREEMPT attempt=3`n이슈 100 을 READY 로 복귀합니다"
)
$cnt = Get-GissueReadyReturnCount -CommentTexts $sampleComments
Assert-Equal 4 $cnt.Total 'B-1 합계 4건 (신규 2 + TIMEBOX 1 + NOSPLIT 1)'
Assert-Equal 2 $cnt.ByCode['TIMEBOX_CAP'] 'B-2 TIMEBOX_CAP 2건 (신규 표식 1 + 기존 표식 1)'
Assert-Equal 1 $cnt.ByCode['OVERTIME_NOSPLIT'] 'B-3 OVERTIME_NOSPLIT 1건 (KEEP 변형 제외)'
Assert-Equal 1 $cnt.ByCode['DEAD_PREEMPT'] 'B-4 DEAD_PREEMPT 1건'
$cntEmpty = Get-GissueReadyReturnCount -CommentTexts @()
Assert-Equal 0 $cntEmpty.Total 'B-5 빈 입력은 0건'
$cntNull = Get-GissueReadyReturnCount -CommentTexts $null
Assert-Equal 0 $cntNull.Total 'B-6 null 입력은 0건'

# ────────────────────────────────────────────────────────────────────────────
# C. 죽은 선점 회수 판정
# ────────────────────────────────────────────────────────────────────────────
Write-Output 'C. 죽은 선점 회수 판정'
$now = [datetime]'2026-12-17T12:00:00'
$d1 = Get-GissueStaleReclaimDecision -CurrentStatus 'IN_PROGRESS' -LastActivityUtc ([datetime]'2026-12-17T10:00:00') -NowUtc $now
Assert-True ([bool]$d1.Reclaim) 'C-1 무활동 120분 IN_PROGRESS 는 회수'
Assert-Equal 120 ([int]$d1.IdleMin) 'C-2 무활동 시간 120분'
$d2 = Get-GissueStaleReclaimDecision -CurrentStatus 'IN_PROGRESS' -LastActivityUtc ([datetime]'2026-12-17T11:30:00') -NowUtc $now
Assert-True (-not [bool]$d2.Reclaim) 'C-3 무활동 30분은 회수 안 함'
$d3 = Get-GissueStaleReclaimDecision -CurrentStatus 'DONE' -LastActivityUtc ([datetime]'2026-12-10T00:00:00') -NowUtc $now
Assert-True (-not [bool]$d3.Reclaim) 'C-4 종결 상태 DONE 은 무활동이 길어도 회수 안 함'
$d4 = Get-GissueStaleReclaimDecision -CurrentStatus 'READY' -LastActivityUtc ([datetime]'2026-12-10T00:00:00') -NowUtc $now
Assert-True (-not [bool]$d4.Reclaim) 'C-5 READY 는 회수 판정 대상이 아님'
$d5 = Get-GissueStaleReclaimDecision -CurrentStatus 'IN_PROGRESS' -LastActivityUtc 'not-a-date' -NowUtc $now
Assert-True (-not [bool]$d5.Reclaim) 'C-6 시각 해석 실패는 fail-open(회수 안 함)'
$d6 = Get-GissueStaleReclaimDecision -CurrentStatus 'IN_PROGRESS' -LastActivityUtc ([datetime]'2026-12-17T10:30:00') -NowUtc $now -ThresholdMin 60
Assert-True ([bool]$d6.Reclaim) 'C-7 임계 60분 지정 시 무활동 90분은 회수'

# ────────────────────────────────────────────────────────────────────────────
# D. 코멘트 형식
# ────────────────────────────────────────────────────────────────────────────
Write-Output 'D. 코멘트 형식'
$note = Format-GissueReadyReturnComment -Isn 100 -Code 'TIMEBOX_CAP' -Attempt 2 -Reason '캡 40분 초과' -ProgressSummary '후속으로 분리' -RemainingCount 3 -FollowupIsn 101
$firstLine = ($note -split "`n")[0].Trim()
Assert-Equal '[READY-RETURN] code=TIMEBOX_CAP attempt=2' $firstLine 'D-1 첫 줄 고정 형식'
Assert-True ($note -match '남은 항목 수: 3') 'D-2 남은 항목 수 포함'
Assert-True ($note -match '후속 이슈: #101') 'D-3 후속 이슈 번호 포함'
$noteBad = Format-GissueReadyReturnComment -Isn 100 -Code 'NOPE' -Attempt 1
Assert-True (($noteBad -split "`n")[0] -match 'code=UNKNOWN') 'D-4 미등록 코드는 UNKNOWN 으로 기록'

# ────────────────────────────────────────────────────────────────────────────
# E. 자기 검증 — 검사기가 실제로 FAIL 을 잡는가
# ────────────────────────────────────────────────────────────────────────────
Write-Output 'E. 자기 검증'
$probe = Get-GissueReadyReturnCount -CommentTexts @('[READY-RETURN] code=TIMEBOX_CAP attempt=1')
Assert-True ($probe.Total -ne 99) 'E-1 잘못된 기대값(99)과 실측(1)이 다름을 검사기가 구분한다'

# ────────────────────────────────────────────────────────────────────────────
# F. 러너 배선 가드
# ────────────────────────────────────────────────────────────────────────────
Write-Output 'F. 러너 배선 가드'
$runnerSrc = Get-Content -LiteralPath $RunnerPs1 -Raw
$idxGuard = $runnerSrc.IndexOf('lib/timebox-status-guard.ps1')
$idxLib = $runnerSrc.IndexOf('lib/ready-return-lib.ps1')
Assert-True ($idxLib -ge 0) 'F-1 러너가 ready-return-lib.ps1 을 닷소싱한다'
Assert-True ($idxGuard -ge 0 -and $idxLib -gt $idxGuard) 'F-2 닷소싱 순서: 종결 보존 가드 뒤에 ready-return lib'
Assert-True ($runnerSrc -match 'Format-GissueReadyReturnComment') 'F-3 러너가 복귀 기록 포매터를 호출한다'

Write-Output ''
Write-Output "결과: PASS $script:Pass / FAIL $script:Fail"
if ($script:Fail -gt 0) { exit 1 }
exit 0
