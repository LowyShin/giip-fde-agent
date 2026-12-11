# register-ready-watch-task.ps1 — GIIP_ReadyWatch 작업 스케줄러 등록(멱등) (giip 8042)
#
# 5분마다 watch-ready-issues.ps1 을 실행한다. 감지 대상 CSN과 간격은 스크립트가 아니라
# csn-projects.json 의 CSN 항목 readyWatch 설정이 정한다 — 이 태스크는 전 CSN 공통 1개다.
# 재실행하면 기존 태스크를 갱신한다. 해제: -Unregister.
#
# ★ 설계 원칙(사양서 hourly-issue-scheduler.md §16): 이 감지자는 처리 본체와 **다른 독립
#   태스크**여야 한다. 처리 본체와 같은 태스크·경로로 돌면 같은 장애에 같이 죽는다.
#
# 사용 (사람이 정상 체크아웃에서 실행. 이 PC 에는 pwsh 가 없으므로 항상 powershell):
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\gissue\register-ready-watch-task.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\gissue\register-ready-watch-task.ps1 -OpsCsn <csn>
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\gissue\register-ready-watch-task.ps1 -Unregister
# -OpsCsn 을 주면 감지기의 연속 조회 실패가 그 CSN 에 에피소드 이슈로 표면화된다.
#   안 주면 실패는 감지기 로그와 태스크 LastTaskResult(종료코드 1)로만 남는다.
param(
    [string]$TaskName = 'GIIP_ReadyWatch',
    [string]$OpsCsn = '',
    [switch]$Unregister
)
$ErrorActionPreference = 'Stop'

$ScriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$Target    = Join-Path $ScriptDir 'watch-ready-issues.ps1'

if ($Unregister) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Write-Output "Unregistered: $TaskName"
    return
}

# 등록 전 게이트: 대상 존재·파싱·BOM·임시 worktree 경로 아님 (giip #2431/#2591)
. (Join-Path $ScriptDir 'task-target-guard.ps1')
Assert-ScheduledTaskTarget -Target $Target -TaskName $TaskName

$engine = (Get-Command powershell -ErrorAction SilentlyContinue).Source
if (-not $engine) { throw 'powershell.exe 를 찾을 수 없습니다(Windows PowerShell 5.1 필요).' }

$runnerArgs = "-NoProfile -WindowStyle Hidden -NonInteractive -ExecutionPolicy Bypass -File `"$Target`""
if ($OpsCsn) {
    if ($OpsCsn -notmatch '^\d+$') { throw "-OpsCsn 은 숫자여야 합니다: $OpsCsn" }
    $runnerArgs += " -OpsCsn $OpsCsn"
}
$action = New-ScheduledTaskAction -Execute $engine -Argument $runnerArgs -WorkingDirectory $ScriptDir

# 5분 반복. RepetitionDuration 은 [TimeSpan]::MaxValue 금지(0x80041318, giip #1275) → 3650일.
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date -Hour 0 -Minute 3 -Second 0) -RepetitionInterval (New-TimeSpan -Minutes 5) -RepetitionDuration (New-TimeSpan -Days 3650)

# 주기 자기검증: 이름이 주기를 약속하지 않는 태스크라 공용 cadence 가드의 대상은 아니지만,
# "등록은 됐는데 실제로는 다른 주기로 도는" 사고(giip #2480)를 이 스크립트 안에서도 막는다.
$interval = $trigger.Repetition.Interval
if ($interval -ne 'PT5M') { throw "반복 간격이 5분(PT5M)이 아닙니다: $interval" }

# ExecutionTimeLimit 150분: 지정 실행 1건이 러너의 하드 타임아웃(105분)까지 갈 수 있어
# 그보다 길게 잡는다. MultipleInstances IgnoreNew 로 틱 겹침을 막는다(러너 락과 이중 구조).
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -DontStopOnIdleEnd -ExecutionTimeLimit (New-TimeSpan -Minutes 150) -MultipleInstances IgnoreNew
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force -Description 'GIIP: readyWatch 설정 CSN의 PENDING/READY 5분 폴링 감지기 (giip 8042, 처리 본체와 독립 태스크)'

Write-Output "Registered: $TaskName (every 5 min, engine=$engine)"
Write-Output "Test: powershell -NoProfile -ExecutionPolicy Bypass -File `"$Target`" -DryRun"
