# test-ready-check.ps1 — CQE 5분 체크 스크립트 회귀 테스트 (giip 8042)
# 실행: powershell -NoProfile -ExecutionPolicy Bypass -File scripts/gissue/tests/test-ready-check.ps1
# 네트워크·실제 스케줄러·실제 CQE 를 건드리지 않는다 — 큐 제공자 계약·파라미터 게이트·
# --auth-csn 인증 분기만 격리 환경에서 검증한다.
$ErrorActionPreference = 'Stop'
$script:Pass = 0; $script:Fail = 0
function Assert-True([bool]$Cond, [string]$Name) {
    if ($Cond) { $script:Pass++; Write-Host "  PASS: $Name" }
    else { $script:Fail++; Write-Host "  FAIL: $Name" }
}
function Assert-Eq($Actual, $Expected, [string]$Name) {
    Assert-True ("$Actual" -eq "$Expected") "$Name (기대=$Expected 실제=$Actual)"
}

$repoRoot = (Resolve-Path (Join-Path (Join-Path (Join-Path $PSScriptRoot '..') '..') '..')).Path
$checkScript = Join-Path $repoRoot 'scripts/cqe/check-ready-and-launch.ps1'
$providerScript = Join-Path $repoRoot 'scripts/cqe/get-issue-queue.ps1'
$listIssues = Join-Path $repoRoot 'scripts/gissue/list-issues.js'

# ── 격리 환경: 임시 계정 파일·러너 스텁·큐 제공자 스텁 ──────────────────────
$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("ready-check-test-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
try {
    $accounts = Join-Path $tmp 'accounts.json'
    # 두 개 CSN 의 가짜 계정 — 99999 는 "인증용", 88888 은 "조회 대상"으로 쓴다.
    # 값은 더미 문자열이다(실 SK 아님) — 이 테스트는 네트워크에 닿지 않는다.
    $accountsJson = @{ channels = @{
        'C_TEST_AUTH' = @{ csn = 99999; sk = 'test-sk-auth'; login_id = 'test-auth' }
        'C_TEST_QUERY' = @{ csn = 88888; sk = 'test-sk-query'; login_id = 'test-query' }
        # 77777 은 **의도적으로** 계정 파일에 없다 — "인증 CSN 없이 조회하면 SK 해석에서 죽는다" 를 보려면
        # 대상 CSN 의 계정이 없어야 한다.
      } } | ConvertTo-Json -Depth 5
    # BOM 없이 UTF-8 로 쓴다 — node 의 JSON.parse 는 BOM 앞에서 "Unexpected token" 으로 죽는다.
    [System.IO.File]::WriteAllText($accounts, $accountsJson, (New-Object System.Text.UTF8Encoding($false)))

    # 러너 스텁 — 실제 러너를 띄우지 않기 위한 최소 파일(존재 확인만 통과하면 된다).
    $fakeRepo = Join-Path $tmp 'repo'
    New-Item -ItemType Directory -Path (Join-Path $fakeRepo 'scripts/gissue') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $fakeRepo 'scripts/gissue/run-gissue-claude.ps1') -Value '# stub' -Encoding UTF8

    # 큐 제공자 스텁 — TargetCsn 숫자로 동작을 갈라 만든다(1=빈 큐, 2=1건, 3=조회 실패).
    $stubProvider = Join-Path $tmp 'stub-provider.ps1'
    @'
param([string]$TargetCsn = '', [string]$AuthCsn = '')
if ($TargetCsn -eq '1') { Write-Output '[]'; exit 0 }
if ($TargetCsn -eq '2') { Write-Output '[{"isn":4242,"status":"READY","elapsedMin":3,"title":"t","cSn":2}]'; exit 0 }
if ($TargetCsn -eq '4') { Write-Output '[{"isn":5555,"status":"REVIEW","elapsedMin":9,"title":"t","cSn":4}]'; exit 0 }
if ($TargetCsn -eq '5') { Write-Output '[{"isn":5555,"status":"REVIEW","elapsedMin":9,"title":"t","cSn":5},{"isn":6666,"status":"READY","elapsedMin":1,"title":"t","cSn":5}]'; exit 0 }
Write-Error 'stub provider failure' -ErrorAction Continue
exit 1
'@ | Set-Content -LiteralPath $stubProvider -Encoding UTF8

    # 러너 실행 여부 판정 스텁 — 실제 호스트 상태에 의존하지 않게 한다(빈 출력 = 실행 중 아님).
    $stubProbe = Join-Path $tmp 'stub-probe.ps1'
    @'
param([string]$RunnerPath = '')
Write-Output ''
exit 0
'@ | Set-Content -LiteralPath $stubProbe -Encoding UTF8
    # 실행 중이라고 답하는 스텁 — 이 경우 기동하면 안 된다.
    $stubProbeBusy = Join-Path $tmp 'stub-probe-busy.ps1'
    @'
param([string]$RunnerPath = '')
Write-Output '4242'
exit 0
'@ | Set-Content -LiteralPath $stubProbeBusy -Encoding UTF8

    function Invoke-Check([string[]]$CheckArgs) {
        $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $checkScript @CheckArgs 2>&1
        return @{ Code = $LASTEXITCODE; Out = (($out | ForEach-Object { "$_" }) -join "`n") }
    }

    Write-Host '== 파라미터 게이트 (시작 실패를 숨기지 않는다) =='
    $r = Invoke-Check @('-RepoRoot', $fakeRepo, '-QueueProvider', $stubProvider)
    Assert-Eq $r.Code 1 '대상 CSN 없으면 종료코드 1'
    Assert-True ($r.Out -match 'ERROR') '대상 CSN 없으면 ERROR 라인 출력'
    $r = Invoke-Check @('-TargetCsn', '1', '-QueueProvider', $stubProvider)
    Assert-Eq $r.Code 1 '러너 경로 없으면 종료코드 1'
    Assert-True ($r.Out -match 'ERROR') '러너 경로 없으면 ERROR 라인 출력'
    $r = Invoke-Check @('-TargetCsn', '1', '-RepoRoot', (Join-Path $tmp 'nope'), '-QueueProvider', $stubProvider)
    Assert-Eq $r.Code 1 'RepoRoot 없으면 종료코드 1'

    Write-Host '== 큐 판정 → 기동 여부 =='
    $r = Invoke-Check @('-TargetCsn', '1', '-RepoRoot', $fakeRepo, '-QueueProvider', $stubProvider, '-DryRun')
    Assert-Eq $r.Code 0 '빈 큐면 종료코드 0'
    Assert-True ($r.Out -match 'NO_QUEUE') '빈 큐면 NO_QUEUE 출력'
    Assert-True ($r.Out -notmatch 'WOULD_LAUNCH') '빈 큐면 기동 판정을 하지 않음'

    $r = Invoke-Check @('-TargetCsn', '2', '-RepoRoot', $fakeRepo, '-QueueProvider', $stubProvider, '-RunnerRunningProbe', $stubProbe, '-DryRun')
    Assert-Eq $r.Code 0 '처리할 건 있으면 종료코드 0'
    Assert-True ($r.Out -match 'QUEUE_OK .*count=1') '처리할 건 건수를 출력'
    Assert-True ($r.Out -match 'first_isn=4242') '첫 건 isn 을 출력'
    Assert-True ($r.Out -match 'WOULD_LAUNCH') '처리할 건 있으면 기동 판정(WOULD_LAUNCH) 출력'

    Write-Host '== 조회 실패 = 종료코드 1 (조용히 죽지 않는다) =='
    $r = Invoke-Check @('-TargetCsn', '3', '-RepoRoot', $fakeRepo, '-QueueProvider', $stubProvider)
    Assert-Eq $r.Code 1 '큐 조회 실패는 종료코드 1'
    Assert-True ($r.Out -match 'ERROR') '큐 조회 실패는 ERROR 출력'
    Assert-True ($r.Out -match 'exit=1') '큐 조회 실패는 종료코드를 함께 출력'

    Write-Host '== 러너 실행 중이면 기동하지 않는다 (단일 인스턴스) =='
    $r = Invoke-Check @('-TargetCsn', '2', '-RepoRoot', $fakeRepo, '-QueueProvider', $stubProvider, '-RunnerRunningProbe', $stubProbeBusy, '-DryRun')
    Assert-Eq $r.Code 0 '러너 실행 중이면 종료코드 0'
    Assert-True ($r.Out -match 'ALREADY_RUNNING') '러너 실행 중이면 ALREADY_RUNNING 출력'
    Assert-True ($r.Out -notmatch 'WOULD_LAUNCH') '러너 실행 중이면 기동 판정을 하지 않음'
    $r = Invoke-Check @('-TargetCsn', '2', '-RepoRoot', $fakeRepo, '-QueueProvider', $stubProvider, '-RunnerRunningProbe', $stubProbe, '-DryRun')
    Assert-Eq $r.Code 0 '러너 미실행이면 종료코드 0'
    Assert-True ($r.Out -match 'WOULD_LAUNCH') '러너 미실행이면 기동 판정(WOULD_LAUNCH) 출력'
    $r = Invoke-Check @('-TargetCsn', '2', '-RepoRoot', $fakeRepo, '-QueueProvider', $stubProvider, '-RunnerRunningProbe', (Join-Path $tmp 'no-probe.ps1'))
    Assert-Eq $r.Code 1 '판정 스텁이 없으면 종료코드 1'

    Write-Host '== 기본 제공자 경로 (list-issues.js --auth-ctn) =='
    Assert-True (Test-Path -LiteralPath $providerScript) '기본 큐 제공자 파일이 존재'
    $src = Get-Content -Raw -Encoding UTF8 $providerScript
    Assert-True ($src -match "'--auth-csn'") '기본 제공자가 --auth-csn 을 list-issues.js 에 넘긴다'
    $srcCheck = Get-Content -Raw -Encoding UTF8 $checkScript
    Assert-True ($srcCheck -match "QueueProvider = \(Join-Path \`$PSScriptRoot 'get-issue-queue\.ps1'\)") '체크 스크립트가 기본 제공자를 자기 폴더에서 찾는다'
    Assert-True ($srcCheck -match '-AuthCsn') '체크 스크립트가 -AuthCsn 을 받는다'
    Assert-True ($srcCheck -notmatch '70445') '체크 스크립트에 CSN 번호 하드코딩 없음'

    Write-Host '== 기동 트리거는 신규 작업 상태만 (재검증 백로그 제외) =='
    $r = Invoke-Check @('-TargetCsn', '4', '-RepoRoot', $fakeRepo, '-QueueProvider', $stubProvider, '-RunnerRunningProbe', $stubProbe, '-DryRun')
    Assert-Eq $r.Code 0 '재검증 백로그만 있으면 종료코드 0'
    Assert-True ($r.Out -match 'NO_QUEUE') '재검증 백로그만 있으면 NO_QUEUE 출력'
    Assert-True ($r.Out -notmatch 'WOULD_LAUNCH') '재검증 백로그만 있으면 기동 판정을 하지 않음'
    $r = Invoke-Check @('-TargetCsn', '5', '-RepoRoot', $fakeRepo, '-QueueProvider', $stubProvider, '-RunnerRunningProbe', $stubProbe, '-DryRun')
    Assert-Eq $r.Code 0 '백로그+READY 혼합이면 종료코드 0'
    Assert-True ($r.Out -match 'QUEUE_OK .*count=1') '기동 건수는 READY 만 센다'
    Assert-True ($r.Out -match 'first_isn=6666') '첫 기동 건은 READY 건이다'
    Assert-True ($r.Out -match 'WOULD_LAUNCH') 'READY 가 있으면 기동 판정(WOULD_LAUNCH) 출력'

    Write-Host '== 기본 실행 판정은 CSN 단위 (CSN 락 파일) =='
    $fakeLogs = Join-Path $fakeRepo 'scripts/gissue/logs'
    New-Item -ItemType Directory -Path $fakeLogs -Force | Out-Null
    $spArgs = @{}
    if ($env:OS -eq 'Windows_NT') { $spArgs['WindowStyle'] = 'Hidden' }
    $sleeper = Start-Process -FilePath 'powershell' -ArgumentList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 60') -PassThru @spArgs
    try {
        Set-Content -LiteralPath (Join-Path $fakeLogs 'gissue_csn2.lock') -Value "$($sleeper.Id)" -Encoding ASCII
        $r = Invoke-Check @('-TargetCsn', '2', '-RepoRoot', $fakeRepo, '-QueueProvider', $stubProvider, '-DryRun')
        Assert-Eq $r.Code 0 'CSN 락 PID 생존 시 종료코드 0'
        Assert-True ($r.Out -match 'ALREADY_RUNNING') 'CSN 락 PID 가 살아 있으면 ALREADY_RUNNING 출력'
        Assert-True ($r.Out -notmatch 'WOULD_LAUNCH') 'CSN 락 PID 가 살아 있으면 기동 판정을 하지 않음'
        Set-Content -LiteralPath (Join-Path $fakeLogs 'gissue_csn2.lock') -Value '999999' -Encoding ASCII
        $r = Invoke-Check @('-TargetCsn', '2', '-RepoRoot', $fakeRepo, '-QueueProvider', $stubProvider, '-DryRun')
        Assert-Eq $r.Code 0 'CSN 락 PID 사망 시 종료코드 0'
        Assert-True ($r.Out -match 'WOULD_LAUNCH') 'CSN 락 PID 가 죽어 있으면 기동 판정(WOULD_LAUNCH) 출력'
    } finally {
        Stop-Process -Id $sleeper.Id -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath (Join-Path $fakeLogs 'gissue_csn2.lock') -Force -ErrorAction SilentlyContinue
    }

    Write-Host '== list-issues.js: 조회 CSN 과 인증 CSN 분리 (--auth-csn) =='
    $apiBase = 'http://127.0.0.1:1'
    # PS 5.1 규칙(rule 63): native 명령의 stderr 는 terminating 으로 올 수 있다 → stderr 를
    # 별도 파일로 받고 $ErrorActionPreference 를 Continue 로 낮춘 채 실행한다.
    $errFile = Join-Path $tmp 'node.err'
    function Invoke-Node([string[]]$NodeArgs) {
        $prev = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $global:LASTEXITCODE = 0
            $null = & node @NodeArgs 2> $errFile
            $c = $LASTEXITCODE
        } finally { $ErrorActionPreference = $prev }
        $e = ''
        if (Test-Path -LiteralPath $errFile) { $e = (Get-Content -Raw -LiteralPath $errFile -ErrorAction SilentlyContinue) }
        return @{ Code = $c; Err = $e }
    }
    # (1) 인증 CSN 을 주면 SK 해석을 통과하고 API 호출까지 나간다 → "매칭되는 sk" 오류가 없어야 한다.
    $r1 = Invoke-Node @($listIssues, '--csn', '77777', '--auth-csn', '99999', '--queue', '--json', '--accounts-file', $accounts, '--api-base', $apiBase)
    Assert-True ($r1.Code -ne 0) '인증 CSN 지정 시에도 API 는 실패한다(네트워크 없음)'
    Assert-True ($r1.Err -notmatch 'SK_NOT_FOUND') '인증 CSN 이 주어지면 SK 해석을 통과한다'
    # (2) 인증 CSN 을 주지 않으면 대상 CSN 의 SK 를 찾지 못하고 죽는다 → "매칭되는 sk" 오류가 나와야 한다.
    $r2 = Invoke-Node @($listIssues, '--csn', '77777', '--queue', '--json', '--accounts-file', $accounts, '--api-base', $apiBase)
    Assert-True ($r2.Code -ne 0) '인증 CSN 이 없으면 실패한다'
    Assert-True ($r2.Err -match 'SK_NOT_FOUND') 'SK 미등록 오류는 ASCII 코드(SK_NOT_FOUND)로 남는다'
    Assert-True ($r2.Err -match 'SK_NOT_FOUND') '인증 CSN 이 없으면 대상 CSN 의 SK 로 해석한다(기존 동작 유지)'
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host "결과: PASS=$script:Pass FAIL=$script:Fail"
if ($script:Fail -gt 0) { exit 1 }
exit 0
