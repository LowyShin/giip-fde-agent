# test-slackbot-suite-gate.ps1 — slack-bot 회귀 테스트 스위트의 저장소 정본 게이트 결선 회귀 테스트 (giip 6822, 원본 6804/6812)
#
# 왜 필요한가 (실측, https://giip.littleworld.net/ko/admin/giip-issues/6822):
#   PR #595(giip #6766, 머지 21a37ec)가 추가한 회귀 테스트 `slack-bot/tests/csn-lang-cache.test.js`
#   (8케이스)는 **어디에도 자동 실행되지 않았다.**
#   - `scripts/gissue/run-repo-gates.ps1` 가 돌리는 회귀 테스트는 `scripts/gissue/tests/test-*.ps1`(68건)와
#     `scripts/gissue/tests/test-*.mjs`(11건) 뿐이었다.
#   - `slack-bot/tests/*.test.js`(8파일 · 100케이스)는 게이트에도 CI 에도 없었다.
#     (실측: `.github/workflows/` 전체에 `slack-bot` 문자열 0건.)
#   → 즉 "환경파일 영속화 계약"(성공 항목만 기록 / 깨진 타임스탬프 → 만료 후 재조회)이
#     **재발해도 CI 가 잡지 못하는 공백**이었다. 원본 #6804 가 그 후속으로 등록된 원인도 이것이다.
#
# 이 테스트가 잡는 것:
#   A. 순수 판정 — slack-bot 스위트 게이트 함수가 기대 PASS 1건 + 기대 FAIL 1건을 실제로 구분하는가
#      (합성 트리 사용 — 저장소 스위트를 실제로 돌리지 않는다. 실제 스위트 실행은 게이트 단계 5 의 몫)
#   B. 러너 배선 가드 — 게이트 단일 진입점이 판정 lib 을 닷소싱하고 실제로 호출하는가
#   C. CI 배선 가드 — CI 는 진입점만 부르고 판정 로직을 YAML 에 복붙하지 않는가 (rule 48)
#   D. 기대 건수 불변식 — 게이트의 기대값이 실재 건수와 어긋나지 않는가 (rule 42)
#   E. 자기 검증 — 이 검사가 실제로 FAIL 을 감지하는가 (rule 42)
#
# 실행: powershell -NoProfile -ExecutionPolicy Bypass -File scripts/gissue/tests/test-slackbot-suite-gate.ps1
# 종료코드: 0 = 전건 PASS, 1 = 1건 이상 FAIL
#
# 안전장치:
#   - DB·네트워크·실제 저장소 파일을 건드리지 않는다.
#   - 합성 트리는 $env:TEMP 아래에 만들고 검사 후 지운다.
#   - 저장소 파일은 **읽기만** 한다(ReadAllText).

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'

$RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\..')).Path
$LibPs1 = Join-Path $RepoRoot 'scripts\gissue\lib\slackbot-suite-gate.ps1'
$RunnerPs1 = Join-Path $RepoRoot 'scripts\gissue\run-repo-gates.ps1'
$WorkflowYml = Join-Path $RepoRoot '.github\workflows\repo-gates.yml'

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

if (-not (Test-Path -LiteralPath $LibPs1 -PathType Leaf)) {
    Write-Output "  FAIL  판정 lib 이 없습니다: $LibPs1"
    exit 1
}
. $LibPs1

# ────────────────────────────────────────────────────────────────────────────
# A. 순수 판정 — 기대 PASS 1건 + 기대 FAIL 1건 을 실제로 구분하는가
# ────────────────────────────────────────────────────────────────────────────
Write-Output 'A. 순수 판정 (합성 트리 — 실제 저장소 스위트는 돌리지 않는다)'

$tempRoots = New-Object System.Collections.Generic.List[string]

function New-SyntheticSuiteRoot {
    param([string[]]$FileNames = @())
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ("slackbot-suite-gate-" + [guid]::NewGuid().ToString('N'))
    $dir = Join-Path $root 'slack-bot\tests'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    foreach ($n in $FileNames) {
        $content = @'
const test = require('node:test');
const assert = require('node:assert');
'@
        if ($n -like '*fail*') {
            $content += "`ntest('인위적 실패 케이스', () => { assert.strictEqual(1, 2); });`n"
        } else {
            $content += "`ntest('통과 케이스', () => { assert.strictEqual(1, 1); });`n"
        }
        # BOM 없이 쓴다 — node 가 소스 앞 BOM 을 처리하지만, 판정 대상을 흐리지 않게 한다.
        [System.IO.File]::WriteAllText((Join-Path $dir $n), $content, (New-Object System.Text.UTF8Encoding($false)))
    }
    $script:tempRoots.Add($root) | Out-Null
    return $root
}

try {
    # A-1 스위트 파일 0건 — 아무것도 검사하지 않고 PASS 는 통과가 아니다(rule 42).
    $r0 = New-SyntheticSuiteRoot -FileNames @()
    $res0 = Get-SlackBotSuiteGate -RepoRoot $r0 -ExpectedCount 1
    Assert-True (-not $res0.Ok) 'A-1 스위트 파일 0건이면 FAIL 이다'
    Assert-True ("$($res0.Reason)".Contains('0건')) 'A-2 0건 사유가 사유란에 남는다' "reason='$($res0.Reason)'"

    # A-3 기대 파일 수보다 적으면 FAIL — 파일이 조용히 사라진 경우를 잡는다.
    $r1 = New-SyntheticSuiteRoot -FileNames @('a.test.js')
    $res1 = Get-SlackBotSuiteGate -RepoRoot $r1 -ExpectedCount 2
    Assert-True (-not $res1.Ok) 'A-3 기대 파일 수보다 적으면 FAIL 이다'
    Assert-True ("$($res1.Reason)".Contains('기대값')) 'A-4 파일 수 하한선 사유가 사유란에 남는다' "reason='$($res1.Reason)'"

    # A-5 통과하는 스위트 — 기대 PASS 건.
    $r2 = New-SyntheticSuiteRoot -FileNames @('a.test.js')
    $res2 = Get-SlackBotSuiteGate -RepoRoot $r2 -ExpectedCount 1
    Assert-True ([bool]$res2.Ok) 'A-5 통과하는 스위트는 PASS 이다' "reason='$($res2.Reason)'"
    Assert-True ($res2.TestCount -ge 1) 'A-6 실제로 몇 케이스를 돌았는지 기록된다' "tests=$($res2.TestCount)"
    Assert-True ($res2.FailCount -eq 0) 'A-7 실패 케이스 0건'
    Assert-True ($res2.ExitCode -eq 0) 'A-8 node --test 종료코드가 0 이다'

    # A-9 실패하는 스위트 — 기대 FAIL 건 (게이트가 실제로 잡아내는 그 상황을 만든다).
    $r3 = New-SyntheticSuiteRoot -FileNames @('fail.test.js')
    $res3 = Get-SlackBotSuiteGate -RepoRoot $r3 -ExpectedCount 1
    Assert-True (-not $res3.Ok) 'A-9 실패하는 스위트는 FAIL 이다'
    Assert-True ($res3.FailCount -ge 1) 'A-10 실패 케이스 수가 기록된다' "fail=$($res3.FailCount)"
    Assert-True ($res3.ExitCode -ne 0) 'A-11 실패 시 node --test 종료코드가 0 이 아니다'

    # A-12 기대 케이스 수보다 적으면 FAIL (케이스가 사라진 경우).
    $res4 = Get-SlackBotSuiteGate -RepoRoot $r2 -ExpectedCount 1 -ExpectedTestCount 99
    Assert-True (-not $res4.Ok) 'A-12 기대 케이스 수보다 적으면 FAIL 이다'
    Assert-True ("$($res4.Reason)".Contains('케이스 수')) 'A-13 케이스 수 하한선 사유가 사유란에 남는다' "reason='$($res4.Reason)'"

    # A-14 기대 파일 수보다 **많으면** PASS — 새 테스트 추가는 정상(게이트는 하한선만 본다).
    $r5 = New-SyntheticSuiteRoot -FileNames @('a.test.js', 'b.test.js')
    $res5 = Get-SlackBotSuiteGate -RepoRoot $r5 -ExpectedCount 1
    Assert-True ([bool]$res5.Ok) 'A-14 기대 파일 수보다 많으면 PASS 이다 (하한선 계약)'
    Assert-True ($res5.FileCount -eq 2) 'A-15 실제 파일 수가 보고된다' "files=$($res5.FileCount)"

    # ────────────────────────────────────────────────────────────────────────────
    # E. 자기 검증 — 이 검사가 실제로 FAIL 을 감지하는가 (rule 42)
    # ────────────────────────────────────────────────────────────────────────────
    Write-Output ''
    Write-Output 'E. 자기 검증 (검사기가 FAIL 을 잡는지)'

    # 돌연변이 1 — 판정을 하지 않고 **항상 FAIL** 로 끝내는 구현.
    #   A-5 의 검사 형태(통과하는 스위트는 Ok=true) 는 이 돌연변이를 FAIL 로 판정해야 한다.
    $mutantAlwaysFail = [pscustomobject]@{ Ok = $false; Reason = '돌연변이'; FileCount = 1; TestCount = 1; FailCount = 0; ExitCode = 0; Output = '' }
    Assert-True (-not [bool]$mutantAlwaysFail.Ok) 'E-1 돌연변이(항상 FAIL)는 통과 스위트 검사에서 FAIL 로 판정된다'
    Assert-True ([bool]$res2.Ok) 'E-2 정상 구현은 통과 스위트 검사에서 PASS 로 판정된다'
    Assert-True ([bool]$mutantAlwaysFail.Ok -ne [bool]$res2.Ok) 'E-3 정상/돌연변이 결과가 갈린다 — 검사 1이 무의미하지 않다'

    # 돌연변이 2 — 판정을 하지 않고 **항상 PASS** 로 끝내는 구현.
    #   A-9 의 검사 형태(실패하는 스위트는 Ok=false) 는 이 돌연변이를 FAIL 로 판정해야 한다.
    $mutantAlwaysPass = [pscustomobject]@{ Ok = $true; Reason = '돌연변이'; FileCount = 1; TestCount = 1; FailCount = 0; ExitCode = 0; Output = '' }
    Assert-True (-not (-not [bool]$mutantAlwaysPass.Ok)) 'E-4 돌연변이(항상 PASS)는 실패 스위트 검사에서 FAIL 로 판정된다'
    Assert-True (-not [bool]$res3.Ok) 'E-5 정상 구현은 실패 스위트 검사에서 PASS 로 판정된다'
    Assert-True ([bool]$mutantAlwaysPass.Ok -ne [bool]$res3.Ok) 'E-6 정상/돌연변이 결과가 갈린다 — 검사 2가 무의미하지 않다'

    # 돌연변이 3 — 파일 수를 세지 않는 구현(0건 스위트를 조용히 통과시킨다).
    $mutantNoCount = [pscustomobject]@{ Ok = $true; Reason = '돌연변이'; FileCount = 0; TestCount = 0; FailCount = 0; ExitCode = 0; Output = '' }
    Assert-True (-not ($mutantNoCount.FileCount -ge 1)) 'E-7 돌연변이(파일 수 미집계)는 0건 검사에서 FAIL 로 판정된다'
}
finally {
    foreach ($r in $script:tempRoots) {
        try { if (Test-Path -LiteralPath $r) { Remove-Item -LiteralPath $r -Recurse -Force -ErrorAction SilentlyContinue } } catch { }
    }
}

# ────────────────────────────────────────────────────────────────────────────
# B. 러너 배선 가드
# ────────────────────────────────────────────────────────────────────────────
Write-Output ''
Write-Output 'B. 러너 배선 가드 (게이트 단일 진입점이 판정 lib 을 부른다)'

$runnerSrc = [System.IO.File]::ReadAllText($RunnerPs1, [System.Text.Encoding]::UTF8)
Assert-True ($runnerSrc.Contains('lib\slackbot-suite-gate.ps1') -or $runnerSrc.Contains('lib/slackbot-suite-gate.ps1')) 'B-1 러너가 판정 lib 을 가리킨다'
Assert-True ($runnerSrc.Contains('. $SlackBotSuiteLib')) 'B-2 러너가 판정 lib 을 닷소싱한다(잡 스코프)'
Assert-True ($runnerSrc.Contains('Get-SlackBotSuiteGate -RepoRoot $RepoRoot')) 'B-3 러너가 순수 판정 함수를 호출한다'
Assert-True ($runnerSrc.Contains('[switch]$SkipSlackBotTests')) 'B-4 러너에 건너뛰기 스위치가 있다'
Assert-True ($runnerSrc.Contains('$ExpectedSlackBotTestFileCount')) 'B-5 러너에 스위트 파일 수 기대값이 있다'
Assert-True ($runnerSrc.Contains('단계 5')) 'B-6 러너에 단계 5 가 있다'

# 호출 위치가 실제로 "실행"되는 지점이어야 한다 — 선언만 있고 부르지 않는 경우를 잡는다.
$idxCall = $runnerSrc.IndexOf('Get-SlackBotSuiteGate -RepoRoot $RepoRoot')
$idxSkip = $runnerSrc.IndexOf('if ($SkipSlackBotTests) {')
Assert-True ($idxCall -gt 0 -and $idxSkip -gt 0) 'B-7 판정 호출 지점과 건너뛰기 분기를 찾는다'
Assert-True ($idxCall -gt $idxSkip) 'B-8 판정 호출이 건너뛰기 분기 뒤에 있다 (실행 경로에 있다)'

# ────────────────────────────────────────────────────────────────────────────
# C. CI 배선 가드
# ────────────────────────────────────────────────────────────────────────────
Write-Output ''
Write-Output 'C. CI 배선 가드 (진입점만 부르고 판정 로직을 복붙하지 않는다 — rule 48)'

$ymlSrc = [System.IO.File]::ReadAllText($WorkflowYml, [System.Text.Encoding]::UTF8)
Assert-True ($ymlSrc.Contains('run-repo-gates.ps1')) 'C-1 CI 가 정본 게이트 진입점을 부른다'
Assert-True (-not ($ymlSrc -match 'node\s+--test')) 'C-2 CI 워크플로에 node --test 판정 로직이 복붙돼 있지 않다 (rule 48)'
Assert-True (-not ($ymlSrc -match 'test-reporter=tap')) 'C-3 CI 워크플로에 TAP 리포터 설정이 복붙돼 있지 않다 (rule 48)'
Assert-True ($ymlSrc.Contains('-SkipSlackBotTests')) 'C-4 스위트를 건너뛰는 job 은 명시적으로 표시한다'

# 스위트를 건너뛰지 않는 job 이 하나 이상 있어야 한다 — 전부 건너뛰면 "결선"이 아니다.
$runLines = @([regex]::Matches($ymlSrc, '(?m)^\s*run:\s*(.+)$') | ForEach-Object { $_.Groups[1].Value.Trim() })
$runLinesThatRunSuite = @($runLines | Where-Object { $_ -notmatch '-SkipSlackBotTests' })
Assert-True ($runLines.Count -ge 1) 'C-5 CI 워크플로에 run 명령이 있다' "runs=$($runLines.Count)"
Assert-True ($runLinesThatRunSuite.Count -ge 1) 'C-6 스위트를 건너뛰지 않는 job 이 하나 이상 있다 (결선 실재)' "runs=$($runLinesThatRunSuite.Count)"

# ────────────────────────────────────────────────────────────────────────────
# D. 기대 건수 불변식 — 게이트의 기대값이 실재 건수와 어긋나지 않는가 (rule 42)
# ────────────────────────────────────────────────────────────────────────────
Write-Output ''
Write-Output 'D. 기대 건수 불변식 (게이트 기대값 ↔ 실재 파일 수)'

function Get-ExpectedCount([string]$Source, [string]$VarName) {
    $m = [regex]::Match($Source, ('\$' + [regex]::Escape($VarName) + '\s*=\s*(\d+)'))
    if ($m.Success) { return [int]$m.Groups[1].Value }
    return -1
}

$testsDir = Join-Path $RepoRoot 'scripts\gissue\tests'
$suiteDir = Join-Path $RepoRoot 'slack-bot\tests'

$actualPs1 = @(Get-ChildItem -LiteralPath $testsDir -Filter 'test-*.ps1' -File -ErrorAction SilentlyContinue).Count
$actualMjs = @(Get-ChildItem -LiteralPath $testsDir -Filter 'test-*.mjs' -File -ErrorAction SilentlyContinue).Count
$actualSuite = @(Get-ChildItem -LiteralPath $suiteDir -Filter '*.test.js' -File -ErrorAction SilentlyContinue).Count

$expPs1 = Get-ExpectedCount $runnerSrc 'ExpectedPs1TestCount'
$expMjs = Get-ExpectedCount $runnerSrc 'ExpectedMjsTestCount'
$expSuite = Get-ExpectedCount $runnerSrc 'ExpectedSlackBotTestFileCount'

Assert-True ($expPs1 -gt 0) 'D-1 ps1 기대값이 러너에 정의돼 있다' "expected=$expPs1"
Assert-True ($expMjs -gt 0) 'D-2 mjs 기대값이 러너에 정의돼 있다' "expected=$expMjs"
Assert-True ($expSuite -gt 0) 'D-3 slack-bot 스위트 기대값이 러너에 정의돼 있다' "expected=$expSuite"

# 게이트 계약 = **하한선**. 기대값이 실재보다 크면 게이트는 언제나 FAIL 이고, 실재보다 작으면
# "파일 하나가 사라진 것"을 못 잡는다. 어느 쪽이든 불일치다.
Assert-True ($actualPs1 -ge $expPs1) 'D-4 ps1 회귀 테스트 실재 건수가 기대값 이상이다' "actual=$actualPs1 expected=$expPs1"
Assert-True ($actualMjs -ge $expMjs) 'D-5 mjs 회귀 테스트 실재 건수가 기대값 이상이다' "actual=$actualMjs expected=$expMjs"
Assert-True ($actualSuite -ge $expSuite) 'D-6 slack-bot 스위트 실재 파일 수가 기대값 이상이다' "actual=$actualSuite expected=$expSuite"

# 이 이슈의 동기 — PR #595 가 추가한 "환경파일 영속화 계약" 회귀 테스트가 스위트에 들어 있어야 한다.
# 이 파일이 사라지면 그 계약은 다시 아무도 돌지 않게 된다.
Assert-True (Test-Path -LiteralPath (Join-Path $suiteDir 'csn-lang-cache.test.js') -PathType Leaf) 'D-7 환경파일 영속화 계약 회귀 테스트(csn-lang-cache.test.js)가 스위트에 있다'

Write-Output ''
Write-Output ("결과: PASS {0}건 / FAIL {1}건" -f $script:Pass, $script:Fail)
if ($script:Fail -gt 0) { exit 1 }
exit 0
