# test-rootlevel-remnant-verdict.ps1 — RootLevelScan 연결 이슈 판정 · RemnantScan idle 가드 회귀 테스트
# (giip #6740 / #6749)
#
# 왜 필요한가:
#   `cleanup-worktrees.ps1 -RootLevelScan` 은 연결 이슈 상태를 **자기 안에서** 조회·파싱했다.
#   그 코드에는 두 가지 결함이 동시에 있었다 —
#     ① `get-issue.sh` 의 stdout 은 헤더(`=== Issue #N ===`) + JSON 혼합 형태인데 통째로
#        `ConvertFrom-Json` 했다 → **성공 조회도 항상 파싱 실패** → catch → 항상 ManualReview.
#        그 아래 "이슈가 없거나 DONE → 삭제 진행" 분기는 죽은 코드였다.
#     ② `get-issue.sh` 의 exit≠0 을 "이슈가 없음"으로 취급했다. 그런데 exit≠0 에는 CSN 불일치
#        자동 게이트(exit 2)·네트워크 오류·SK 해석 실패도 포함된다 → **조회 권한만 없던 이슈가
#        삭제**된다(fail-open).
#   그리고 `worktree-safety.ps1 -RemnantScan` 경로는 공용 idle 판정(`Test-GissueWorktreeIdleEnough`)
#   을 쓰지 않고 **같은 판정을 인라인으로 복붙**했다(rule 48 위반). 인라인 판정은 "활동 시각을
#   판정할 수 없음"을 "활동 시각 없음"으로 오독해 **삭제 진행**으로 흘렀다.
#
# 고정하는 것(양방향 — rule 42 "검사기가 0개를 검사하고 PASS 를 반환하는 것은 통과가 아니다"):
#   A. 순수 판정 `Get-GissueRootLevelCleanupVerdict` — 6개 매트릭스(식별 불가/Open/Unknown/미확인/
#      mtime 임계/DONE)
#   B. 호출부 정적 가드(rule 48) — RootLevel 경로에 판정 사본·인라인 파싱이 남지 않았는지
#   C. RootLevelScan 엔진 실측(-DryRun) — DONE 후보=삭제 예정 / OPEN=수동확인 / **조회 실패=수동확인**
#   D. RemnantScan 엔진 실측(-DryRun) — **활동 시각 판정 불가=보호(fail-closed)** / 최근 활동=보호 /
#      오래됨=삭제 예정  + idle 판정 정적 가드
#
# 실행:
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts/gissue/tests/test-rootlevel-remnant-verdict.ps1
# 종료코드: 0 = 전건 PASS, 1 = 1건 이상 FAIL
#
# 이 테스트는 임시 디렉터리($env:TEMP\gissue-rootlevel-remnant-test-<pid>)만 쓴다 — 살아있는 체크아웃이나
# D:\temp\worktrees 를 절대 건드리지 않는다. 네트워크는 쓰지 않는다(issue-status.js 를 스텁한다).

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'

$SafetyLib = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\worktree-safety.ps1')).Path
$CleanupLib = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\cleanup-worktrees.ps1')).Path
. $SafetyLib

$script:Pass = 0
$script:Fail = 0
function Assert-True($cond, $name, $detail = '') {
    if ($cond) { $script:Pass++; Write-Output "  PASS  $name" }
    else { $script:Fail++; Write-Output "  FAIL  $name$(if ($detail) { " — $detail" })" }
}

# ──────────────────────────────────────────────────────────────────────────────
# A. 순수 판정 회귀 — Get-GissueRootLevelCleanupVerdict
# ──────────────────────────────────────────────────────────────────────────────
Write-Output 'A. RootLevel 삭제 판정 순수함수(Get-GissueRootLevelCleanupVerdict)'

function New-TestCandidate([string]$isn = '9001', [bool]$ageOk = $true) {
    [pscustomobject]@{
        Path = "C:\test\isn$isn"; Status = 'RootLevelOrphan'; Isn = $isn
        AgeOk = $ageOk; Registered = $false; Name = "isn$isn"
    }
}
function New-TestIssueVerdict($verdict, $status) {
    [pscustomobject]@{ Isn = 0; Found = $true; Status = $status; Verdict = $verdict; Detail = '(test)' }
}
$done    = New-TestIssueVerdict 'Done'    'DONE'
$open    = New-TestIssueVerdict 'Open'    'READY'
$unknown = New-TestIssueVerdict 'Unknown' $null

# A-1 연결 이슈 식별 불가 → ManualReview (fail-closed)
$v = Get-GissueRootLevelCleanupVerdict -Candidate (New-TestCandidate '') -IssueVerdict $done
Assert-True ($v.Decision -eq 'ManualReview') 'A-1 isn 식별 불가 → ManualReview' "Decision=$($v.Decision) Reason=$($v.Reason)"

# A-2 이슈 OPEN → ManualReview (rule 47 최종 조건)
$v = Get-GissueRootLevelCleanupVerdict -Candidate (New-TestCandidate '9002') -IssueVerdict $open
Assert-True ($v.Decision -eq 'ManualReview') 'A-2 이슈 OPEN → ManualReview' "Decision=$($v.Decision) Reason=$($v.Reason)"

# A-3 이슈 Unknown(조회 실패) → ManualReview ★ fail-open 회귀의 핵심
$v = Get-GissueRootLevelCleanupVerdict -Candidate (New-TestCandidate '9003') -IssueVerdict $unknown
Assert-True ($v.Decision -eq 'ManualReview') 'A-3 이슈 Unknown(조회 실패) → ManualReview(삭제 근거 아님)' "Decision=$($v.Decision) Reason=$($v.Reason)"

# A-4 판정값 자체가 없음(조회 결과 없음) → ManualReview
$v = Get-GissueRootLevelCleanupVerdict -Candidate (New-TestCandidate '9004') -IssueVerdict $null
Assert-True ($v.Decision -eq 'ManualReview') 'A-4 판정값 없음 → ManualReview' "Decision=$($v.Decision) Reason=$($v.Reason)"

# A-5 이슈 DONE + mtime 임계 미달 → Protected
$v = Get-GissueRootLevelCleanupVerdict -Candidate (New-TestCandidate '9001' $false) -IssueVerdict $done
Assert-True ($v.Decision -eq 'Protected') 'A-5 이슈 DONE + mtime 임계 미달 → Protected' "Decision=$($v.Decision) Reason=$($v.Reason)"

# A-6 이슈 DONE + mtime 임계 통과 → Delete
$v = Get-GissueRootLevelCleanupVerdict -Candidate (New-TestCandidate '9001' $true) -IssueVerdict $done
Assert-True ($v.Decision -eq 'Delete') 'A-6 이슈 DONE + mtime 임계 통과 → Delete' "Decision=$($v.Decision) Reason=$($v.Reason)"

# A-7 판정값에 'Absent(부재)' 가 없어야 한다 — 조회 실패가 삭제 근거가 되지 않는 구조.
#     공용 파서(ConvertTo-GissueIssueCleanupVerdict)는 Done|Open|Unknown 3종 외에는 Unknown 으로 강등한다.
$absentLine = '{"isn":9003,"found":false,"status":null,"verdict":"Absent","detail":"테스트"}'
$pv = ConvertTo-GissueIssueCleanupVerdict -Line $absentLine -Isn 9003
Assert-True ($pv.Verdict -eq 'Unknown') 'A-7 verdict=Absent 입력 → Unknown 으로 강등(삭제 근거 아님)' "Verdict=$($pv.Verdict)"
$v = Get-GissueRootLevelCleanupVerdict -Candidate (New-TestCandidate '9003') -IssueVerdict $pv
Assert-True ($v.Decision -eq 'ManualReview') 'A-7b Absent 로 분류된 판정 → ManualReview' "Decision=$($v.Decision)"

# ──────────────────────────────────────────────────────────────────────────────
# B. 호출부 정적 가드 (rule 48 — 판정 사본·인라인 파싱 금지)
# ──────────────────────────────────────────────────────────────────────────────
Write-Output ''
Write-Output 'B. 호출부 정적 가드(rule 48)'

$cleanupSrc = Get-Content -LiteralPath $CleanupLib -Raw -Encoding UTF8
$safetySrc  = Get-Content -LiteralPath $SafetyLib  -Raw -Encoding UTF8

Assert-True ($cleanupSrc -match 'Get-GissueRootLevelCleanupVerdict') 'B-1 cleanup-worktrees.ps1 이 공용 RootLevel 판정을 호출한다' ''
Assert-True ($cleanupSrc -match 'Get-GissueIssueCleanupVerdict') 'B-2 cleanup-worktrees.ps1 이 공용 이슈 판정 조회 함수를 쓴다' ''
Assert-True ($cleanupSrc -notmatch 'function\s+Get-GissueRootLevelCleanupVerdict') 'B-3 cleanup-worktrees.ps1 에 RootLevel 판정 사본 정의가 없다(rule 48)' ''
Assert-True ($cleanupSrc -notmatch 'issueDoneOrAbsent') 'B-4 RootLevel 경로에 "이슈 부재=삭제 진행" 분기가 남아 있지 않다(fail-open 회귀)' ''
Assert-True ($cleanupSrc -notmatch 'get-issue\.sh') 'B-5 RootLevel 경로가 get-issue.sh 텍스트+JSON 혼합 출력을 파싱하지 않는다' ''
Assert-True ($safetySrc -match 'function\s+Get-GissueRootLevelCleanupVerdict') 'B-6 공용 RootLevel 판정 함수가 worktree-safety.ps1 에 있다' ''

# RemnantScan 경로의 idle 판정 — 인라인 복붙이 남아 있지 않은지(함수 본문만 대상으로 검사).
$remnantBody = ''
$m = [regex]::Match($safetySrc, '(?s)function\s+Invoke-GissueRemnantCleanup\s*\{(.*?)\r?\n\}\r?\n')
if ($m.Success) { $remnantBody = $m.Groups[1].Value }
Assert-True ($remnantBody.Length -gt 0) 'B-7 Invoke-GissueRemnantCleanup 함수 본문을 찾았다' "length=$($remnantBody.Length)"
Assert-True ($remnantBody -match 'Test-GissueWorktreeIdleEnough') 'B-8 RemnantScan 경로가 공용 idle 판정 함수를 쓴다' ''
Assert-True ($remnantBody -notmatch 'NewestWriteUtc') 'B-9 RemnantScan 경로에 idle 판정 인라인 복붙이 남아 있지 않다(rule 48)' ''

# ──────────────────────────────────────────────────────────────────────────────
# C. RootLevelScan 엔진 실측 (-DryRun) — 이슈 상태는 node 스텁으로 만든다
# ──────────────────────────────────────────────────────────────────────────────
Write-Output ''
Write-Output 'C. RootLevelScan 엔진 실측(-DryRun, 이슈 조회 스텁)'

$tempRootLong = (Get-Item -LiteralPath $env:TEMP).FullName
$root = Join-Path $tempRootLong ("gissue-rootlevel-remnant-test-$PID")
if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force -Confirm:$false }
New-Item -ItemType Directory -Path $root -Force | Out-Null
$repoRoot   = Join-Path $root 'repo'
$scanRoot   = Join-Path $root 'scan'
$stubBin    = Join-Path $root 'bin'
New-Item -ItemType Directory -Path $repoRoot -Force | Out-Null
New-Item -ItemType Directory -Path $scanRoot -Force | Out-Null
New-Item -ItemType Directory -Path $stubBin  -Force | Out-Null

# node 스텁 — lib/issue-status.js 는 그대로 두고, 호출되는 node 실행 파일만 가짜로 대체한다.
#   %2 = isn, %3 = csn (호출부: & node <helper.js> <isn> <csn>)
$stubNode = Join-Path $stubBin 'node.cmd'
$stubBody = @(
    '@echo off',
    'set "ISN=%~2"',
    'if "%ISN%"=="9002" (',
    '  echo {"isn":9002,"found":true,"status":"READY","verdict":"Open","detail":"stub-open"}',
    '  exit /b 0',
    ')',
    'if "%ISN%"=="9003" (',
    '  echo {"isn":9003,"found":false,"status":null,"verdict":"Unknown","detail":"stub-unknown"}',
    '  exit /b 0',
    ')',
    'echo {"isn":%ISN%,"found":true,"status":"DONE","verdict":"Done","detail":"stub-done"}',
    'exit /b 0'
) -join "`r`n"
Set-Content -LiteralPath $stubNode -Value $stubBody -Encoding ASCII

function Set-DirAge([string]$Path, [datetime]$Utc) {
    try { [System.IO.Directory]::SetLastWriteTimeUtc($Path, $Utc) } catch {}
}

# 후보 픽스처 — 이름이 isn|giip|issue|pr-<숫자> 형태여야 후보로 잡히고, mtime 이 24h 넘게
# 오래됐어야(하한선) 판정 단계까지 도달한다.
$oldUtc = [datetime]::UtcNow.AddHours(-48)
$candDone    = Join-Path $repoRoot 'isn9001'
$candOpen    = Join-Path $repoRoot 'isn9002'
$candUnknown = Join-Path $repoRoot 'isn9003'
foreach ($c in @($candDone, $candOpen, $candUnknown)) {
    New-Item -ItemType Directory -Path $c -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $c 'file.txt') -Value 'fixture' -Encoding ASCII
    Set-DirAge $c $oldUtc
    try { [System.IO.File]::SetLastWriteTimeUtc((Join-Path $c 'file.txt'), $oldUtc) } catch {}
}

$origPath = $env:PATH
try {
    $env:PATH = "$stubBin;$origPath"
    $cliOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $CleanupLib `
        -RootLevelScan -RepoRoots $repoRoot -Csn 70424 -DryRun 2>&1
    $cliExit = $LASTEXITCODE
} finally {
    $env:PATH = $origPath
}
$cliText = (@($cliOut) | ForEach-Object { "$_" }) -join "`n"
Write-Output '  --- CLI 로그(발췌) ---'
foreach ($l in @($cliOut) | Where-Object { "$_" -match '연결 이슈|DRY-RUN|MANUAL-REVIEW|SKIP|요약' }) { Write-Output "  | $l" }
Write-Output '  ------------------------'

Assert-True ($cliExit -eq 0) 'C-1 RootLevelScan CLI 가 정상 종료했다(exit 0)' "exit=$cliExit"
Assert-True ($cliText -match 'isn9001') 'C-2 후보 isn9001 이 스캔에 잡혔다' ''
Assert-True ($cliText -match ([regex]::Escape($candDone))) 'C-3 이슈 DONE 후보 isn9001 → 삭제 예정(DRY-RUN)' ''
Assert-True ($cliText -match ([regex]::Escape($candOpen))) 'C-4 이슈 OPEN 후보 isn9002 → 삭제 대상 아님(수동확인)' ''
Assert-True ($cliText -match ([regex]::Escape($candUnknown))) 'C-5 조회 실패 후보 isn9003 → 삭제 대상 아님(수동확인)' ''

# ★ 핵심 회귀 — 조회 실패(Unknown)가 삭제 진행으로 흐르지 않아야 한다.
$deletePat9001 = [regex]::Escape("[DRY-RUN] 삭제 예정(루트레벨 고아") + '[^:]*:\s*' + [regex]::Escape($candDone)
$deletePat9003 = [regex]::Escape("[DRY-RUN] 삭제 예정(루트레벨 고아") + '[^:]*:\s*' + [regex]::Escape($candUnknown)
$deletePat9002 = [regex]::Escape("[DRY-RUN] 삭제 예정(루트레벨 고아") + '[^:]*:\s*' + [regex]::Escape($candOpen)
Assert-True ($cliText -match $deletePat9001) 'C-6 이슈 DONE 후보만 "삭제 예정" 으로 올라간다' ''
Assert-True ($cliText -notmatch $deletePat9002) 'C-7 이슈 OPEN 후보는 "삭제 예정" 으로 올라가지 않는다' ''
Assert-True ($cliText -notmatch $deletePat9003) 'C-8 ★ 조회 실패 후보는 "삭제 예정" 으로 올라가지 않는다(fail-open 차단)' ''
Assert-True ($cliText -notmatch '이슈 부재') 'C-9 "이슈 부재" 를 삭제 근거로 쓰는 문구가 없다' ''

# ──────────────────────────────────────────────────────────────────────────────
# D. RemnantScan idle 가드 실측 (-DryRun) — 공용 idle 판정 경로
# ──────────────────────────────────────────────────────────────────────────────
Write-Output ''
Write-Output 'D. RemnantScan idle 가드 실측(-DryRun)'

# 인접 repo 재검증 대상(ScanRoot 밖) — 없으면 엔진이 rule 55 §3 때문에 중단한다.
$verifyRepo = Join-Path $root 'verify-repo'
New-Item -ItemType Directory -Path $verifyRepo -Force | Out-Null
& git -C $verifyRepo init -q -b 'main' 2>&1 | Out-Null

$remEmpty  = Join-Path $scanRoot 'remnant-empty'
$remRecent = Join-Path $scanRoot 'remnant-recent'
$remOld    = Join-Path $scanRoot 'remnant-old'
foreach ($d in @($remEmpty, $remRecent, $remOld)) {
    New-Item -ItemType Directory -Path $d -Force | Out-Null
    Set-DirAge $d $oldUtc
}
# (1) 최근 파일 — 활동 있음
Set-Content -LiteralPath (Join-Path $remRecent 'now.txt') -Value 'edited now' -Encoding ASCII
Set-DirAge $remRecent $oldUtc
# (2) 오래된 파일 — 활동 없음
Set-Content -LiteralPath (Join-Path $remOld 'old.txt') -Value 'old' -Encoding ASCII
try { [System.IO.File]::SetLastWriteTimeUtc((Join-Path $remOld 'old.txt'), [datetime]::UtcNow.AddHours(-5)) } catch {}
Set-DirAge $remOld $oldUtc

$remLog = New-Object System.Collections.ArrayList
$remLogger = { param($m) [void]$remLog.Add([string]$m) }
$remResult = $null
Invoke-GissueRemnantCleanup -ScanRoot $scanRoot -VerifyRepos @($verifyRepo) -MinIdleMinutes 120 `
    -ProtectRecentMinutes 60 -DryRun -Log $remLogger -ResultRef ([ref]$remResult)
$remLogText = ($remLog -join "`n")
Write-Output '  --- 엔진 로그(발췌) ---'
foreach ($l in $remLog) { if ("$l" -match 'PROTECTED|DRY-RUN|잔해') { Write-Output "  | $l" } }
Write-Output '  ------------------------'

$remRemoved   = @(@($remResult.Removed)   | ForEach-Object { ([string]$_.Path).TrimEnd('\','/') })
$remProtected = @(@($remResult.Protected) | ForEach-Object { ([string]$_.Path).TrimEnd('\','/') })
$emptyNorm   = (Resolve-Path -LiteralPath $remEmpty).Path.TrimEnd('\','/')
$recentNorm = (Resolve-Path -LiteralPath $remRecent).Path.TrimEnd('\','/')
$oldNorm    = (Resolve-Path -LiteralPath $remOld).Path.TrimEnd('\','/')

Assert-True ($remRemoved -notcontains $emptyNorm) 'D-1 ★ 활동 시각 판정 불가(빈 잔해) → 삭제 대상 아님(fail-closed)' "Removed=$($remRemoved -join ', ')"
Assert-True ($remProtected -contains $emptyNorm) 'D-1b 빈 잔해 → 보호 목록' "Protected=$($remProtected -join ', ')"
Assert-True ($remRemoved -notcontains $recentNorm) 'D-2 최근 활동 잔해 → 삭제 대상 아님' "Removed=$($remRemoved -join ', ')"
Assert-True ($remProtected -contains $recentNorm) 'D-2b 최근 활동 잔해 → 보호 목록' "Protected=$($remProtected -join ', ')"
Assert-True ($remRemoved -contains $oldNorm) 'D-3 오래된 잔해 → 삭제 대상(공용 idle 가드 통과)' "Removed=$($remRemoved -join ', ')"
Assert-True ($remLogText -match 'PROTECTED\(idle 가드\)') 'D-4 보호 사유 로그에 공용 idle 가드 표기(rule 47 §5)' ''
Assert-True (Test-Path -LiteralPath $remEmpty) 'D-5 DryRun 은 실제 삭제하지 않음(empty)' ''
Assert-True (Test-Path -LiteralPath $remRecent) 'D-5b DryRun 은 실제 삭제하지 않음(recent)' ''
Assert-True (Test-Path -LiteralPath $remOld) 'D-5c DryRun 은 실제 삭제하지 않음(old)' ''

# ──────────────────────────────────────────────────────────────────────────────
# E. 정리 — 이 테스트가 만든 임시 트리만 제거한다(rule 55 — 링크 선검사 후 삭제)
# ──────────────────────────────────────────────────────────────────────────────
try {
    if (Test-GissueWorktreeHasLink $root) {
        Write-Output "  NOTE: 임시 루트에 링크가 감지되어 자동 삭제하지 않음 — 수동 확인: $root"
    } else {
        Remove-Item -LiteralPath $root -Recurse -Force -Confirm:$false
    }
} catch {
    Write-Output "  NOTE: 임시 루트 정리 실패(무해) — $($_.Exception.Message) / 경로: $root"
}

Write-Output ''
Write-Output "결과: PASS=$($script:Pass) FAIL=$($script:Fail)"
if ($script:Fail -gt 0) { exit 1 }
exit 0
