# test-ready-watch.ps1 — lib/ready-watch.ps1 회귀 테스트 (giip 8042)
# 실행: pwsh -NoProfile -File scripts/gissue/tests/test-ready-watch.ps1
# 네트워크·실제 스케줄러를 건드리지 않는다 — 설정 해석·기한·후보·실패 알림 판정만 검증한다.
$ErrorActionPreference = 'Stop'
$script:Pass = 0; $script:Fail = 0
function Assert-True([bool]$Cond, [string]$Name) {
    if ($Cond) { $script:Pass++; Write-Host "  PASS: $Name" }
    else { $script:Fail++; Write-Host "  FAIL: $Name" }
}
function Assert-Eq($Actual, $Expected, [string]$Name) {
    Assert-True ("$Actual" -eq "$Expected") "$Name (기대=$Expected 실제=$Actual)"
}

$gissueRoot = Split-Path $PSScriptRoot -Parent
. (Join-Path $gissueRoot 'lib/ready-watch.ps1')

Write-Host '== 감시 대상 선정 (설정 기반 — 코드에 CSN 하드코딩 없음) =='
$cfgJson = @'
{ "csn": {
  "1001": { "project": "a", "enabled": true,  "readyWatch": { "enabled": true,  "intervalMin": 5 } },
  "1002": { "project": "b", "enabled": true },
  "1003": { "project": "c", "enabled": true,  "readyWatch": { "enabled": false, "intervalMin": 5 } },
  "1004": { "project": "d", "enabled": false, "readyWatch": { "enabled": true,  "intervalMin": 5 } },
  "1005": { "project": "e", "enabled": true,  "readyWatch": { "enabled": true,  "intervalMin": 0 } },
  "1006": { "project": "f", "enabled": true,  "readyWatch": { "enabled": true,  "intervalMin": 15 } }
} }
'@
$cfg = $cfgJson | ConvertFrom-Json
$targets = @(Get-ReadyWatchTargets $cfg)
Assert-Eq $targets.Count 2 'readyWatch enabled + intervalMin>=1 + CSN enabled 인 것만 대상'
Assert-Eq $targets[0].Csn '1001' '대상 1 = 1001'
Assert-Eq $targets[0].IntervalMin 5 '대상 1 간격 5분'
Assert-Eq $targets[1].Csn '1006' '대상 2 = 1006 (간격이 달라도 설정대로)'
Assert-Eq $targets[1].IntervalMin 15 '대상 2 간격 15분'
Assert-Eq @(Get-ReadyWatchTargets $null).Count 0 '설정 없음 → 대상 없음'
Assert-Eq @(Get-ReadyWatchTargets ('{}' | ConvertFrom-Json)).Count 0 'csn 맵 없음 → 대상 없음'

Write-Host '== 조회 기한 판정 =='
$now = [datetime]'2026-01-01T12:00:00Z'
Assert-True (Test-ReadyWatchDue $null 5 $now) '상태 없음(첫 실행) → 조회 차례'
Assert-True (Test-ReadyWatchDue ([pscustomobject]@{ lastPollUtc = $null }) 5 $now) 'lastPollUtc 없음 → 조회 차례'
Assert-True (-not (Test-ReadyWatchDue ([pscustomobject]@{ lastPollUtc = '2026-01-01T11:57:00Z' }) 5 $now)) '3분 전 조회 + 간격 5분 → 아직 아님'
Assert-True (Test-ReadyWatchDue ([pscustomobject]@{ lastPollUtc = '2026-01-01T11:55:00Z' }) 5 $now) '5분 전 조회 + 간격 5분 → 조회 차례'
Assert-True (Test-ReadyWatchDue ([pscustomobject]@{ lastPollUtc = '깨진값' }) 5 $now) '시각 파싱 실패 → 조회 차례(누락 방지)'

Write-Host '== 후보 선정 =='
function Row($isn, $status, $title, $csn) {
    [pscustomobject]@{ isn = $isn; status = $status; title = $title; cSn = $csn }
}
$rows = @(
    (Row 11 'READY' '일반 작업' '1001'),
    (Row 12 'PENDING' '정제 대기' '1001'),
    (Row 13 'REVIEW' '검토 중' '1001'),
    (Row 14 'READY' '[OPS] gissue 처리 무소식 감지' '1001'),
    (Row 15 'READY' '[OPS] gissue 처리 무소식 감지 — 후속' '1001'),
    (Row 16 'READY' '남의 CSN 행' '9999'),
    (Row 17 'NEEDS_DECISION' '결정 대기' '1001'),
    (Row 18 'DONE' '끝난 건' '1001')
)
$picked = @(Select-ReadyWatchCandidates -Issues $rows -Triggered $null -Csn '1001')
Assert-Eq $picked.Count 2 'PENDING/READY + 자기 CSN + [OPS] 아님 만 후보'
Assert-Eq $picked[0].isn 11 '후보에 READY 포함'
Assert-Eq $picked[1].isn 12 '후보에 PENDING 포함'

$triggered = [pscustomobject]@{}
$triggered | Add-Member -NotePropertyName '11' -NotePropertyValue ([pscustomobject]@{ status = 'READY'; atUtc = 'x'; result = 'RUN' })
$triggered | Add-Member -NotePropertyName '12' -NotePropertyValue ([pscustomobject]@{ status = 'PENDING'; atUtc = 'x'; result = 'SKIP:NEEDS_DECISION' })
$picked2 = @(Select-ReadyWatchCandidates -Issues $rows -Triggered $triggered -Csn '1001')
Assert-Eq $picked2.Count 0 '같은 상태로 트리거한 건은 다시 깨우지 않는다(SKIP 포함)'

$rowsChanged = @((Row 12 'READY' '정제 대기' '1001'))
$picked3 = @(Select-ReadyWatchCandidates -Issues $rowsChanged -Triggered $triggered -Csn '1001')
Assert-Eq $picked3.Count 1 '상태가 바뀐 건(PENDING→READY)은 다시 깨운다'

$rowsSelf = @((Row 21 'READY' '[READY-WATCH] gissue 폴링 감지기 조회 실패 감지' '1001'))
$picked4 = @(Select-ReadyWatchCandidates -Issues $rowsSelf -Triggered $null -Csn '1001' -ExcludeTitles @('[READY-WATCH] gissue 폴링 감지기 조회 실패 감지'))
Assert-Eq $picked4.Count 0 '제외 제목(자기 에피소드)은 깨우지 않는다'

Write-Host '== 실패 알림 판정 =='
Assert-Eq (Get-ReadyWatchFailureAction -ConsecutiveFailures 2 -AlreadyNotified $false -Threshold 3) 'none' '임계 미만 → 알리지 않음'
Assert-Eq (Get-ReadyWatchFailureAction -ConsecutiveFailures 3 -AlreadyNotified $false -Threshold 3) 'notify' '임계 도달 + 미통지 → 알림'
Assert-Eq (Get-ReadyWatchFailureAction -ConsecutiveFailures 9 -AlreadyNotified $true -Threshold 3) 'none' '이미 통지한 에피소드 → 중복 알림 없음'

Write-Host ''
Write-Host "결과: PASS=$script:Pass FAIL=$script:Fail"
if ($script:Fail -gt 0) { exit 1 }
