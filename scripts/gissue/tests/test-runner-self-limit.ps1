# test-runner-self-limit.ps1 — 러너 자기 제한 시간 회귀 테스트 (giip 7238)
#
# 왜 필요한가:
#   2026-12 실측 — 러너가 기동 초입의 자동 반영(자기 갱신) `git fetch` 에서 멈춘 채 작업
#   스케줄러의 2시간 실행 제한(id=329)에 kill 당해 36.8h 동안 아무 처리 흔적도 남기지 못했다.
#   그때 러너는 **무엇이 멈췄는지 남기지 못했다** — 강제 종료는 외부에서 일어나기 때문이다.
#   => 러너가 스스로 한도를 넘어섰다고 판단하고 "사유 로그 + 0 이 아닌 종료 코드"로 끝나게 하는
#   장치가 들어갔고, 그 장치가 실제로 동작하는지를 **실행 출력**으로 고정한다.
#
# 고정하는 것:
#   A. 순수 판정  — 경과 시간과 한도를 비교해 초과 여부·사유·종료 코드를 돌려준다.
#   B. 사유 로그 — 초과 시 경보 로그 파일에 사유 줄이 실제로 남는다(그게 없으면 "왜 멈췄는가"가 없다).
#   C. 러너 배선 — 러너가 이 게이트를 호출하고 0 이 아닌 종료 코드로 끝내는 경로가 실재한다.
#   D. 실측 무응답 — 네트워크 git 호출이 자기 제한 시간을 넘기면 실제로 중단되고 Timeout 으로 보고된다.
#
# 실행: powershell -NoProfile -ExecutionPolicy Bypass -File scripts/gissue/tests/test-runner-self-limit.ps1
# 종료코드: 0 = 전건 PASS, 1 = 1건 이상 FAIL
#
# 네트워크는 쓰지 않는다. D 항의 "멈춘 git" 는 잠시만 살아 있는 가짜 실행 파일로 만든다.

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'

$gissueRoot = Split-Path -Parent $PSScriptRoot
$libFile     = Join-Path $gissueRoot 'lib/runner-self-limit.ps1'
$codeSyncLib = Join-Path $gissueRoot 'lib/code-sync.ps1'
$runnerFile  = Join-Path $gissueRoot 'run-gissue-claude.ps1'

$script:Pass = 0
$script:Fail = 0
function Assert-True($cond, $name, $detail = '') {
    if ($cond) { $script:Pass++; Write-Output "  PASS  $name" }
    else { $script:Fail++; Write-Output "  FAIL  $name$(if ($detail) { " — $detail" })" }
}
function Assert-Eq($actual, $expected, $name) {
    Assert-True ("$actual" -eq "$expected") "$name (기대=$expected 실제=$actual)"
}

# ── A. 순수 판정 ──────────────────────────────────────────────────────────────────
Write-Output '== A. 자기 제한 시간 판정 =='
. $libFile

$limit = Resolve-GissueRunnerSelfLimitMin
Assert-True ($limit -gt 0) "기본 한도가 양수다 ($limit 분)"

# 환경변수로 덮어쓸 수 있어야 한다(운영자가 짧게 잡아 시험할 수 있어야 한다).
$prevEnv = [System.Environment]::GetEnvironmentVariable('GISSUE_RUNNER_SELF_LIMIT_MIN')
try {
    [System.Environment]::SetEnvironmentVariable('GISSUE_RUNNER_SELF_LIMIT_MIN', '42')
    Assert-Eq (Resolve-GissueRunnerSelfLimitMin) '42' 'env 로 한도를 덮어쓴다'
    [System.Environment]::SetEnvironmentVariable('GISSUE_RUNNER_SELF_LIMIT_MIN', '0')
    Assert-Eq (Resolve-GissueRunnerSelfLimitMin) "$limit" '양수가 아닌 env 는 기본값을 쓴다'
} finally {
    [System.Environment]::SetEnvironmentVariable('GISSUE_RUNNER_SELF_LIMIT_MIN', $prevEnv)
}

$now = [datetime]::UtcNow
$r1 = Test-GissueRunnerSelfLimit -StartedAtUtc $now.AddMinutes(-10) -NowUtc $now -LimitMin 105
Assert-True (-not $r1.Exceeded) '한도 안쪽(10분) 은 초과 아님'
Assert-Eq $r1.Reason '' '한도 안쪽은 사유가 없음'
Assert-Eq $r1.LimitMin '105' '판정에 쓰인 한도가 그대로 나온다'

$r2 = Test-GissueRunnerSelfLimit -StartedAtUtc $now.AddMinutes(-200) -NowUtc $now -LimitMin 105
Assert-True ($r2.Exceeded) '한도 밖(200분) 은 초과'
Assert-True ($r2.Reason -match '자기 제한 시간' -and $r2.Reason -match '105') '사유에 한도와 경과 시간이 들어간다'
Assert-True ($r2.ElapsedMin -gt 199 -and $r2.ElapsedMin -lt 201) "경과 분이 계산된다 ($($r2.ElapsedMin))"

# 시작 시각이 없으면 판정 불가 = 초과 아님(오탐으로 종료하지 않는다).
$r3 = Test-GissueRunnerSelfLimit -StartedAtUtc $null -NowUtc $now -LimitMin 105
Assert-True (-not $r3.Exceeded) '시작 시각이 없으면 초과로 판정하지 않는다'

# 경계: 정확히 한도와 같으면 아직 초과가 아니다(<= 비교).
$r4 = Test-GissueRunnerSelfLimit -StartedAtUtc $now.AddMinutes(-105) -NowUtc $now -LimitMin 105
Assert-True (-not $r4.Exceeded) '경계값(정확히 한도) 은 초과 아님'

# ── B. 사유 로그 ─────────────────────────────────────────────────────────────────
Write-Output '== B. 사유 로그 남김 =='
$alertFile = Join-Path ([System.IO.Path]::GetTempPath()) ("gissue-selflimit-alert-" + $PID + '.log')
try {
    $g1 = Invoke-GissueRunnerSelfLimitGate -StartedAtUtc $now.AddMinutes(-200) -NowUtc $now -LimitMin 105 -AlertLogPath $alertFile
    Assert-True ($g1.Exceeded) '게이트가 초과를 판정한다'
    Assert-Eq $g1.ExitCode '3' '게이트가 0 이 아닌 종료 코드를 준다'
    Assert-True (Test-Path -LiteralPath $alertFile) '경보 로그 파일이 만들어진다'
    $alertText = [System.IO.File]::ReadAllText($alertFile, [System.Text.Encoding]::UTF8)
    Assert-True ($alertText -match 'SELF-LIMIT') '경보 로그에 SELF-LIMIT 마커가 남는다'
    Assert-True ($alertText -match '자기 제한 시간 초과') '경보 로그에 사유 본문이 남는다'
    # 한도 안쪽에서는 로그를 남기지 않는다(조용한 종료는 안 된다).
    $g2 = Invoke-GissueRunnerSelfLimitGate -StartedAtUtc $now.AddMinutes(-1) -NowUtc $now -LimitMin 105 -AlertLogPath $alertFile
    Assert-True (-not $g2.Exceeded) '한도 안쪽은 초과 아님'
    Assert-Eq $g2.ExitCode '0' '한도 안쪽은 종료 코드 0'
    $alertText2 = [System.IO.File]::ReadAllText($alertFile, [System.Text.Encoding]::UTF8)
    Assert-Eq $alertText2.Length $alertText.Length '한도 안쪽에서는 경보 로그가 늘어나지 않는다'
} finally {
    Remove-Item -LiteralPath $alertFile -Force -ErrorAction SilentlyContinue
}

# ── C. 러너 배선 ─────────────────────────────────────────────────────────────────
# 러너 본문을 실행하지 않고 **구문** 으로 배선을 확인한다. 이 항 자체는 존재 확인이고 완료
# 증거가 아니지만, "게이트를 호출하고 0 이 아닌 종료 코드로 끝내는 경로가 러너에 실재한다"는
# 것을 고정한다. 완료 증거는 위 A·B 의 실행 출력이다.
Write-Output '== C. 러너 배선 =='
$runnerSrc = [System.IO.File]::ReadAllText($runnerFile, [System.Text.Encoding]::UTF8)
Assert-True ($runnerSrc -match 'Invoke-GissueRunnerSelfLimitGate') '러너가 자기 제한 시간 게이트를 호출한다'
Assert-True ($runnerSrc -match 'exit\s+\$script:GissueSelfLimitGate\.ExitCode') '초과 시 게이트의 종료 코드로 종료한다'
Assert-True ($runnerSrc -match 'exit 3') '무응답(타임아웃) 시에도 0 이 아닌 종료 코드로 종료한다'
Assert-True ($runnerSrc -match 'RunnerStartedAtUtc') '러너 시작 시각이 자기 제한 판정에 쓰인다'
# 시작 시각 정의가 게이트 호출보다 앞에 있는지 — 줄 번호로 비교한다.
$runnerLines = $runnerSrc -split "`r?`n"
$defLine = ($runnerLines | Select-String -Pattern '^\$script:RunnerStartedAtUtc = ' | Select-Object -First 1).LineNumber
$useLine = ($runnerLines | Select-String -Pattern 'Invoke-GissueRunnerSelfLimitGate -StartedAtUtc' | Select-Object -First 1).LineNumber
Assert-True ($defLine -and $useLine -and $defLine -lt $useLine) "시작 시각 정의($defLine 줄)가 게이트 호출($useLine 줄)보다 앞이다"

# ── D. 실측 무응답 — 멈춘 git 대역으로 유한 타임아웃이 실제로 끊는지 본다 ─────────────
Write-Output '== D. 네트워크 git 호출의 유한 타임아웃 =='
. $codeSyncLib

$fakeBin = Join-Path ([System.IO.Path]::GetTempPath()) ("gissue-fakegit-" + $PID)
New-Item -ItemType Directory -Path $fakeBin -Force | Out-Null
# 멈춘 git 대역: 인자를 무시하고 잠시만 살아 있는 실행 파일(Windows 의 ping 은 1초 간격 N회).
#   Start-Process 는 .bat 을 실행할 수 있다 — 이 PC 에서 실측 확인했다.
#   **PATH 를 바꾸지 않는다** — 바꾸면 상태 조회(rev-parse/status)까지 멈춰 테스트가 무의미해진다.
#   그래서 git 실행 파일 경로만 주입한다(-GitExe).
$fakeGit = Join-Path $fakeBin 'git.cmd'
Set-Content -LiteralPath $fakeGit -Value "@echo off`r`nping -n 10 127.0.0.1 > nul`r`nexit /b 0" -Encoding ASCII

# 실제 git 저장소 하나를 만든다(상태 조회는 진짜 git 이 해야 한다).
$repoDir = Join-Path $fakeBin 'repo'
New-Item -ItemType Directory -Path $repoDir -Force | Out-Null
$prevEap = $ErrorActionPreference
try {
    $ErrorActionPreference = 'Continue'
    & git -C $repoDir init -q 2>&1 | Out-Null
    & git -C $repoDir symbolic-ref HEAD refs/heads/main 2>&1 | Out-Null
    & git -C $repoDir config user.email 'gissue-selftest@example.invalid' 2>&1 | Out-Null
    & git -C $repoDir config user.name 'gissue selftest' 2>&1 | Out-Null
    & git -C $repoDir config commit.gpgsign false 2>&1 | Out-Null
    Set-Content -LiteralPath (Join-Path $repoDir 'README.md') -Value 'test' -Encoding UTF8
    & git -C $repoDir add README.md 2>&1 | Out-Null
    & git -C $repoDir commit -q -m 'init' 2>&1 | Out-Null
} finally {
    $ErrorActionPreference = $prevEap
}

try {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $b1 = Get-GissueGitOutputBounded -RepoRoot $repoDir -GitArgs @('fetch', 'origin', 'main') -GitExe $fakeGit -TimeoutSec 3
    $sw.Stop()
    Assert-True ($b1.Bounded) '유한 타임아웃 실행기를 쓴다'
    Assert-True ($b1.TimedOut) "멈춘 호출이 타임아웃으로 끊긴다 (실측 $([int]$sw.Elapsed.TotalSeconds)초, 제한 3초)"
    Assert-True ($b1.Text -match 'timeout') '타임아웃 사유가 결과에 남는다'
    Assert-True ($sw.Elapsed.TotalSeconds -lt 9) "제한 시간 안에 끝난다 (실측 $([int]$sw.Elapsed.TotalSeconds)초)"

    # 동기화 본체는 타임아웃을 TimedOut 로 표시한다(무응답 != 일반 실패) — 러너가 이 표시로
    # "사유를 남기고 자발적으로 종료"를 결정한다.
    $sync = Sync-GissueAgentRepo -RepoRoot $repoDir -ExecRoot $repoDir -GitExe $fakeGit -GitNetTimeoutSec 3
    Assert-Eq $sync.Status 'failed' '무응답 동기화는 failed 로 보고된다'
    Assert-True ($sync.TimedOut) '무응답이 TimedOut 로 표시된다'
    Assert-True ($sync.FetchError -match 'timeout') 'fetch 무응답 사유가 FetchError 에 남는다'
    Assert-Eq $sync.FetchTimeoutSec '3' '적용된 유한 타임아웃이 기록된다'
    Assert-True ($sync.Reason -match 'fetch 실패') '사유 문구에 fetch 실패가 포함된다'
} finally {
    Remove-Item -LiteralPath $fakeBin -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Output ''
Write-Output "결과: PASS=$script:Pass FAIL=$script:Fail"
if ($script:Fail -gt 0) { exit 1 }
exit 0
