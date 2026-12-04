# slackbot-suite-gate.ps1 — slack-bot 회귀 테스트 스위트 게이트 단계 (giip #6812, 원본 #6804)
#
# ── 왜 필요한가 ─────────────────────────────────────────────────────────────────
# giip #6804(→ 캐리오버 #6812)가 실측한 사실:
#   PR #595(giip #6766, 머지 21a37ec)가 추가한 회귀 테스트 `slack-bot/tests/csn-lang-cache.test.js`
#   (8케이스)는 **어디에도 자동 실행되지 않았다.**
#   - `scripts/gissue/run-repo-gates.ps1` 가 돌리는 회귀 테스트는 `scripts/gissue/tests/test-*.ps1`(68건)와
#     `scripts/gissue/tests/test-*.mjs`(11건) 뿐이다.
#   - `slack-bot/tests/*.test.js`(8파일 · 100케이스)는 게이트에도 CI 에도 없다.
#   → 즉 "환경파일 영속화 계약"(성공 항목만 기록 / 깨진 타임스탬프 → 만료 후 재조회)이
#     **재발해도 CI 가 잡지 못한다.** 2026-11-29 실측: `run-repo-gates.ps1` 안에 `slack-bot` 문자열 0건.
#
# 이 파일이 하는 일:
#   **판정 로직을 여기 한곳에 둔다**(rule 48 single-source). `run-repo-gates.ps1` 과
#   `.github/workflows/repo-gates.yml` 양쪽에 같은 판정을 복붙하지 않는다 —
#   YAML 은 **진입점만** 부르고, 여기 있는 함수 하나로 판정한다.
#   → 로컬에서 사람이 돌리는 명령과 CI 가 돌리는 명령이 **똑같은 코드**여야
#     "워크트리에서 green ≠ main 에서 green"(KNOW-005) 계열 사고가 재발하지 않는다.
#
# ── 판정 계약 (rule 42 — "0건을 검사하고 PASS 를 반환하는 것"은 통과가 아니다) ──────
#   ① 스위트 파일 0건이면 **FAIL**(조용히 통과 금지 — 게이트가 아무것도 안 돌면 안 된다).
#   ② 기대 파일 수보다 적으면 **FAIL**(파일이 조용히 사라진 경우를 잡는다).
#   ③ 기대 파일 수보다 많으면 **PASS**(새 테스트 추가는 정상 — 게이트는 하한선만 본다).
#   ④ node 가 없으면 **FAIL**(설치하지 말고 PATH/Node 설치를 확인하라고 안내).
#   ⑤ node --test 의 종료코드가 0 이 아니면 **FAIL**.
#   ⑥ 실행 결과의 "tests N" / "fail M" 을 읽어 **실제로 몇 케이스를 돌았는지**를 확인한다
#      (0건 실행 → FAIL).
#
# ── 안전 계약 ───────────────────────────────────────────────────────────────────
#   - **읽기 전용**이다. 이 함수들은 저장소 파일을 쓰지 않는다.
#     (slack-bot 테스트 스위트 자체도 $env:TEMP 아래 임시 트리만 만든다 —
#      2026-11-29 실측: 스위트 실행 전후 `git status --short` 가 비어 있었다.)
#   - 네트워크를 쓰지 않는다. LLM 호출 0건 · Slack API 0건.
#   - PowerShell 5.1 호환 (이 저장소/PC 에 pwsh 가 없다).
#
# 사용법:
#   . <이 파일>            # dot-source 후 Get-SlackBotSuiteGate 호출
#   Get-SlackBotSuiteGate -RepoRoot <저장소 루트> -ExpectedCount <기대 파일 수>
#
# 반환: [pscustomobject] @{ Ok=[bool]; Reason=[string]; FileCount=[int]; TestCount=[int]; FailCount=[int]; ExitCode=[int]; Output=[string] }

# 스위트가 놓인 디렉터리 — 저장소 루트 기준 상대 경로.
$script:SlackBotSuiteDir = 'slack-bot/tests'

# 기대 파일 수(하한선). 새 스위트 파일을 추가하면 이 수를 올린다.
#   2026-11-29: slack-bot 회귀 테스트 스위트 신규 결선(giip 6812) → 8건(실재 파일 수에 고정).
#   2026-12-04: giip 7248 (giip-fde-agent/slack-bot gair 2축 괴리 해소) → 9건.
$script:SlackBotSuiteExpectedCount = 9

# 테스트 파일 확장자 — `*.test.js` 만 스위트 파일로 본다.
$script:SlackBotSuitePattern = '*.test.js'

# 스위트 파일 목록 — 저장소 루트 기준. 없으면 빈 배열.
function Get-SlackBotSuiteFiles {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RepoRoot
    )

    $dir = Join-Path $RepoRoot ($script:SlackBotSuiteDir -replace '/', [System.IO.Path]::DirectorySeparatorChar)
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        return @()
    }
    return @(Get-ChildItem -LiteralPath $dir -Filter $script:SlackBotSuitePattern -File -ErrorAction SilentlyContinue |
        Sort-Object Name | ForEach-Object { $_.FullName })
}

# node --test 로 스위트를 돌리고 결과를 판정한다.
# 반환: [pscustomobject] @{ Ok; Reason; FileCount; TestCount; FailCount; ExitCode; Output }
function Get-SlackBotSuiteGate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RepoRoot,

        # 기대 파일 수(하한선). 0 이면 파일 수 하한선 검사를 건너뛴다.
        [int]$ExpectedCount = 0,

        # 기대 케이스 수(하한선). 0 이면 건너뛴다.
        [int]$ExpectedTestCount = 0
    )

    $result = [pscustomobject]@{
        Ok = $false
        Reason = ''
        FileCount = 0
        TestCount = 0
        FailCount = 0
        ExitCode = 0
        Output = ''
    }

    # ① 스위트 파일 0건 — 아무것도 검사하지 않고 PASS 는 통과가 아니다(rule 42).
    $files = @(Get-SlackBotSuiteFiles -RepoRoot $RepoRoot)
    $result.FileCount = $files.Count
    if ($result.FileCount -eq 0) {
        $result.Reason = ("slack-bot 회귀 테스트 스위트 파일 0건 ({0}/*.test.js) — 검사기가 아무것도 검사하지 않았습니다 (rule 42)" -f $script:SlackBotSuiteDir)
        return $result
    }

    # ② 기대 파일 수보다 적으면 — 파일이 조용히 사라졌을 수 있다.
    if ($ExpectedCount -gt 0 -and $result.FileCount -lt $ExpectedCount) {
        $result.Reason = ("slack-bot 회귀 테스트 스위트 파일이 기대값보다 적습니다: {0}건 < {1}건 — 테스트 파일이 사라졌을 수 있습니다" -f $result.FileCount, $ExpectedCount)
        return $result
    }

    # ④ node 를 못 찾으면 명확한 FAIL 로 끝낸다(무음 PASS 금지).
    $nodeCmd = Get-Command node -ErrorAction SilentlyContinue
    if (-not $nodeCmd) {
        $result.Reason = 'node 를 찾을 수 없습니다 — slack-bot 회귀 테스트를 실행할 수 없습니다 (설치하지 말고 PATH/Node 설치를 확인하십시오)'
        return $result
    }

    # ⑤ 스위트를 실제로 돌린다. 파일 경로를 직접 넘긴다 —
    #    glob 을 그대로 넘기면 PowerShell 이 먼저 확장해 버려 "파일 0건"이 조용히 PASS 될 수 있다.
    #    리포터는 **TAP 로 강제**한다 — 기본 리포터는 TTY 여부에 따라 spec/tap 이 바뀌고
    #    spec 형식에는 "# tests N" 요약 줄이 없어 "몇 케이스를 돌았는지"를 읽을 수 없다(rule 42).
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $nodeCmd.Source '--test' '--test-reporter=tap' @files 2>&1
        $exit = [int]$LASTEXITCODE
    } catch {
        $out = @($_.Exception.Message)
        $exit = 1
    } finally {
        $ErrorActionPreference = $prevEap
    }
    $result.ExitCode = $exit
    $result.Output = (($out | ForEach-Object { "$_" }) -join "`n")

    # ⑥ 실제로 몇 케이스를 돌았는지 읽는다 — 0건 실행은 FAIL.
    #    node 의 TAP 요약 줄은 "# tests N" / "# fail M" 형식이다.
    $text = $result.Output
    $mTests = [regex]::Match($text, '(?m)^#\s*tests\s+(\d+)\s*$')
    $mFail = [regex]::Match($text, '(?m)^#\s*fail\s+(\d+)\s*$')
    if ($mTests.Success) { $result.TestCount = [int]$mTests.Groups[1].Value }
    if ($mFail.Success) { $result.FailCount = [int]$mFail.Groups[1].Value }

    if ($exit -ne 0) {
        $result.Reason = ("slack-bot 회귀 테스트 스위트 실패 — node --test exit {0} (파일 {1}건 · 케이스 {2}건 · 실패 {3}건)" -f $exit, $result.FileCount, $result.TestCount, $result.FailCount)
        return $result
    }

    # TAP 요약을 못 읽었으면 케이스 수를 알 수 없다 → "몇 개를 돌았는지"를 증명할 수 없다(rule 42).
    if (-not $mTests.Success) {
        $result.Reason = ("slack-bot 회귀 테스트 스위트 출력에서 '# tests N' 요약을 읽지 못했습니다 — 실제로 몇 케이스를 돌았는지 확인되지 않습니다 (rule 42)`n출력:`n{1}" -f $result.FileCount, $result.Output)
        return $result
    }

    if ($result.TestCount -eq 0) {
        $result.Reason = ("slack-bot 회귀 테스트 스위트가 0 케이스 실행 — 아무것도 검사하지 않았습니다 (rule 42) (파일 {0}건)" -f $result.FileCount)
        return $result
    }

    if ($result.FailCount -gt 0) {
        $result.Reason = ("slack-bot 회귀 테스트 스위트 실패 케이스 {0}건 (파일 {1}건 · 케이스 {2}건)" -f $result.FailCount, $result.FileCount, $result.TestCount)
        return $result
    }

    if ($ExpectedTestCount -gt 0 -and $result.TestCount -lt $ExpectedTestCount) {
        $result.Reason = ("slack-bot 회귀 테스트 케이스 수가 기대값보다 적습니다: {0}건 < {1}건 — 케이스가 사라졌을 수 있습니다" -f $result.TestCount, $ExpectedTestCount)
        return $result
    }

    $result.Ok = $true
    $result.Reason = ("slack-bot 회귀 테스트 스위트 통과 — 파일 {0}건 · 케이스 {1}건 · 실패 0건" -f $result.FileCount, $result.TestCount)
    return $result
}
