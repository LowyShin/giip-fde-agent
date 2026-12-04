# run-repo-gates.ps1 — 저장소 자체 게이트 단일 진입점 (로컬 실행 = CI 실행)
#
# 왜 필요한가 (2026-10-24 CSN 70424 저장소 정비 세션 실측):
#   이 저장소에는 이미 "정본 게이트"가 있다 —
#     ① scripts/gissue/check-ps1-parse.ps1  (.ps1 65건 구문 + BOM 검사)
#     ② scripts/gissue/tests/test-*.ps1    (회귀 테스트 20건)
#     ③ scripts/gissue/tests/test-*.mjs    (회귀 테스트 5건)
#   그런데 **이 게이트가 CI 에 결선돼 있지 않았다.**
#   `.github/workflows/` 에는 windows-hook-doctor.yml 하나뿐이라,
#   2026-10-24 이전 정비 세션이 실측한 바로 그 결함들
#   (test-page-feedback-analyze.ps1 의 pwsh 하드코딩 / test-lang-check.mjs 의
#   셸 경유 커밋 본문 소실 / test-lang-qa.mjs 의 /tmp 하드코딩) 이
#   **실패한 채 main 에 유입된 뒤에야** 사람이 수동으로 돌려 발견했다.
#   → "이 게이트가 없으면 다음 결함은 main 에 유입된 채 발견되지 않는다."
#
# 이 스크립트의 목적 (rule 48 single_source_safety_predicate):
#   **판정 로직을 YAML 에 복붙하지 않는다.** CI 워크플로도 이 스크립트만 호출한다.
#   로컬에서 사람이 돌리는 명령과 CI 가 돌리는 명령이 **똑같은 코드**여야
#   "워크트리에서 green ≠ main 에서 green"(KNOW-005) 계열 사고가 재발하지 않는다.
#
# 단계:
#   1) 저장소 정본 게이트  : check-ps1-parse.ps1 -All  (자식 프로세스)
#   2) ps1 회귀 테스트 전수 : scripts/gissue/tests/test-*.ps1
#   3) mjs 회귀 테스트 전수 : scripts/gissue/tests/test-*.mjs
#   4) 마크다운 상대링크 스캔 : scripts/gissue/lib/relative-links.mjs
#   5) slack-bot 회귀 테스트 스위트 : slack-bot/tests/*.test.js
#      (판정은 lib/slackbot-suite-gate.ps1 한 곳 — 여기서는 호출만 한다. giip 6804/6812/6822)
#
# 사용법:
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts/gissue/run-repo-gates.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts/gissue/run-repo-gates.ps1 -SkipPs1Tests
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts/gissue/run-repo-gates.ps1 -SkipMjsTests
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts/gissue/run-repo-gates.ps1 -SkipSlackBotTests
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts/gissue/run-repo-gates.ps1 -RepoRoot <저장소 루트>
#
# 종료코드: 0 = 전 단계 통과 / 1 = 실패 또는 검사 0건
#
# 주의 — 이 스크립트는 **읽기 전용**이다. 살아있는 체크아웃이나 D:\temp\worktrees 를
#   건드리지 않는다(각 회귀 테스트는 $env:TEMP 아래 임시 트리만 만든다).

param(
    # 단계 2(ps1 회귀 테스트)를 건너뛴다.
    [switch]$SkipPs1Tests,

    # 단계 3(mjs 회귀 테스트)를 건너뛴다.
    [switch]$SkipMjsTests,

    # 단계 4(마크다운 상대링크 스캔)를 건너뛴다.
    [switch]$SkipLinkScan,

    # 단계 5(slack-bot 회귀 테스트 스위트)를 건너뛴다.
    [switch]$SkipSlackBotTests,

    # 저장소 루트. 미지정이면 **이 스크립트 위치에서 2단계 상위**로 추정한다
    # (scripts/gissue → scripts → 저장소 루트) — 워크트리/공유 체크아웃 어디서 호출해도
    # 같은 저장소를 가리켜야 한다.
    [string]$RepoRoot = ''
)

# ⚠ NativeCommandError 로 죽지 않게 한다 — 자식 프로세스의 stderr 를 2>&1 로 받아야 한다.
$ErrorActionPreference = 'Continue'

# 이 PC 의 콘솔 기본 출력 인코딩은 cp932(shift_jis) 라서, 한글 출력이 '?' 로 뭉개진다.
# UTF-8 로 고정한다 (check-ps1-parse.ps1 과 동일한 처리, giip #2429).
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }

# ── 상수: 기대 검사 건수 ────────────────────────────────────────────────────────
# 왜 있는가 (rule 42 — "검사기가 0개를 검사하고 PASS 를 반환하는 것"은 통과가 아니다):
#   회귀 테스트 파일이 **조용히 사라지면** 게이트는 "20건 전부 통과" 처럼 보이면서
#   실제로는 19건만 돌게 된다(2026-10-24 실측: .bak 으로 확장자를 바꿔 우회 시도).
#   그래서 발견된 파일 수가 기대값보다 **적으면 실패**로 처리한다.
#   테스트를 추가하면 이 수를 올리고, 제거하면(의도적 제거일 때만) 이 수를 내린다.
# [giip #4840/#4839] 2026-11-11: 증거 기반 귀속 회귀 테스트 2건(ps1) + 조직 전 탐색 테스트 1건(mjs) 추가.
# 2026-11-13: 머지판정 fail-closed 회귀 테스트 1건(ps1) 추가 → 35 → 36.
#   mjs 는 PR #389 가 테스트 1건(test-liveness-ops-issue.mjs)을 추가하면서 이 수를 올리지 않아
#   6 으로 남아 있었다 — 실재는 7건이라 "mjs 테스트가 사라져도 게이트가 통과" 하는 상태였음 → 7 로 교정.
# 2026-11-13: -AuxTaskNames 기본 배열 회귀 테스트 1건(test-manage-gissue-scheduler.ps1, giip 5053) 추가 → 36 → 37.
# 2026-11-13: -LogDir/-ConfigPath 경로 지정 회귀 테스트 1건(test-manage-gissue-scheduler-logdir.ps1, giip 5054) 추가 → 37 → 38.
# 2026-11-13: 저장소 후보 수집 회귀 테스트 1건(test-git-repo-paths.ps1, giip 5102 — 커밋 0건 제외 + EAP 비파괴 probe) 추가 → 38 → 39.
# 2026-11-14: 큐에서 자동 감지 [OPS] 이슈 제외 회귀 테스트 1건(test-queue-ops-exclude.mjs, giip 4907) 추가 → 7 → 8.
# 2026-11-14: svcguard 측정/조건부 재기동 회귀 테스트 1건(test-svcguard-restart-on-memory.ps1, giip 5142) 추가 → 39 → 40.
#   + 실측 결과 main 에 이미 test-worktree-claude-session-guard.ps1(giip 5175, PR #428)이 기대값 상향 없이
#     들어와 실제 40건이었음(기대 39 과 1건 슬랙) → svcguard 1건까지 반영해 실측 41건에 정확히 고정 → 41.
# 2026-11-16: 고정 임시 파일명 충돌(거짓 FAIL) 회귀 테스트 1건(test-temp-filename-collision.ps1) 추가 → 42 → 43.
# 2026-11-16: 토큰 사용량 합산 회귀 테스트 1건(test-token-usage.ps1, giip 5398) 추가 → 43 → 44.
# 2026-11-20: 저장소 정비 세션 사전 체크 게이트 회귀 테스트 1건(test-repomaint-gate.ps1, giip 5671) 추가 → 48 → 49.
# 2026-11-23: 미매핑 CSN 가드 오프라인 회귀 테스트 1건(test-unmapped-csn-guard.ps1, giip 4116) 추가 → 실측 51건에 고정.
#   ※ 라이브 실측 스크립트(tests/live/test-unmapped-csn-guard-live.ps1)는 SK·네트워크가 있어야만
#     돌 수 있어 CI 게이트가 돌지 않는 하위 디렉터리에 둔다 — 기대 건수에 넣지 않는다.
# 2026-11-23: 자동 반영(자기 갱신) 회귀 테스트 1건(test-code-sync.ps1) + 실행 기록 summary 조립 회귀 테스트 1건(test-run-summary.ps1)
#   추가(giip 6214) → 51 → 53. (병합 시점에 실재 ps1 테스트 53건으로 실측해 정확히 고정 — 슬랙 0)
# 2026-11-25: worktree 정리 시간 한도 + stall 마커 회귀 테스트 1건(test-worktree-cleanup-timebox.ps1) 추가 → 53 → 54.
#   (주의: 실재 ps1 테스트는 56건으로 기대값보다 2건 많다 — 53 고정 이후 기대값 상향 없이 들어온 테스트 2건의
#    기존 슬랙이며, 이번 변경의 범위가 아니라 그대로 둔다. 게이트는 "기대보다 적을 때만" 실패한다.)
# 2026-11-25: 외부 호출 타임아웃 회귀 테스트 1건(test-bounded-process.ps1) 추가 → 54 → 55.
#   (실재 ps1 테스트 58건으로 2026-11-25 실측 — 기대값보다 3건 많다. 게이트는 기대보다 적을 때만 실패한다.)
# 2026-11-27: 일반 worktree 조상(ancestry) 정리 경로 + dirty 하한선 회귀 테스트 1건
#   (test-worktree-ancestry-general-guard.ps1, giip 6401/6423) 추가 → 55 → 56.
#   (실재 ps1 테스트 61건으로 2026-11-27 실측 — 기대값보다 5건 많다. 게이트는 기대보다 적을 때만 실패한다.)
# 2026-11-28: 2시간 초과 분할 잔여 작업 추출기 회귀 테스트 1건(test-overtime-split-residual-items.ps1, giip 6431) 추가 → 56 → 62.
#   (실재 ps1 테스트 62건으로 2026-11-28 실측 — 신규 1건 반영 후 기대값과 정확히 일치(슬랙 0).
#    지시서는 55 → 61 로 적었으나, 지시서 작성(2026-11-27) 이후 같은 파일의 기대값이 다른 작업
#    (giip 6401/6423 ancestry 회귀 테스트 추가)으로 이미 55 → 56 으로 올라간 상태였다.
#    기준선을 56 으로 잡고 신규 1건을 더해 62 로 고정한다 — 게이트는 "기대보다 적을 때만" 실패하므로
#    기대값 == 실재 건수로 맞추면 어떤 ps1 회귀 테스트가 사라져도 잡힌다.)
# 2026-11-28: 판정 호출 stderr 종료성 오류·형식 불일치·무한 대기 회귀 테스트 1건
#   (test-checklist-judge-stderr.ps1, giip 6459) 추가 → 62 → 63.
#   (실재 ps1 테스트 63건으로 2026-11-28 실측 — 신규 1건 반영 후 기대값과 정확히 일치(슬랙 0).)
# 2026-11-28: 후속(캐리오버) 이슈 제목이 큰따옴표에서 잘리는 결함 회귀 테스트 1건
#   (test-followup-title-file.ps1, giip 6620) 추가 → 63 → 64.
#   (실재 ps1 테스트 64건으로 2026-11-28 실측 — 신규 1건 반영 후 기대값과 정확히 일치(슬랙 0).)
# 2026-11-28: 고아(Orphan) 경로 idle 가드·연결 이슈 판정 회귀 테스트 1건
#   (test-orphan-scan-idle-guard.ps1, giip 6603/#6724) 추가 → 65 → 66.
#   (실재 ps1 테스트 66건으로 2026-11-28 실측 — 신규 1건 반영 후 기대값과 정확히 일치(슬랙 0).)
# 2026-11-29: RootLevelScan 연결 이슈 판정 파싱 결함 + RemnantScan idle 가드 인라인 복붙 회귀 테스트 1건
#   (test-rootlevel-remnant-verdict.ps1, giip 6740/#6749) 추가 → 66 → 67.
# 2026-11-29: 시간 캡 초과 시 "종결 상태는 READY 로 되돌리지 않는다" 회귀 테스트 1건
#   (test-timebox-guard.ps1, giip 6739) 추가 → 67 → 68.
#   (실재 ps1 테스트 68건으로 2026-11-29 실측 — 신규 1건 반영 후 기대값과 정확히 일치(슬랙 0).)
# 2026-11-29: slack-bot 회귀 테스트 스위트 게이트 결선 회귀 테스트 1건
#   (test-slackbot-suite-gate.ps1, giip 6812 — 원본 6804) 추가 → 68 → 69.
#   (실재 ps1 테스트 69건으로 2026-11-29 실측 — 신규 1건 반영 후 기대값과 정확히 일치(슬랙 0).)
# 2026-12-04: 러너 자기 제한 시간 회귀 테스트 1건(test-runner-self-limit.ps1, giip 7238) +
#   자동 감지 제목 단일 출처·큐 재진입 방어 회귀 테스트 1건(test-ops-issue-title.ps1, giip 7238) 추가 → 69 → 71.
#   (실재 ps1 테스트 71건으로 2026-12-04 실측 — 신규 2건 반영 후 기대값과 정확히 일치(슬랙 0).)
$ExpectedPs1TestCount = 71
# 2026-11-30: 배포 대조(Deployment Parity) 검사기 회귀 테스트 1건
#   (test-slackbot-deploy-parity.mjs, giip 6844) 커밋 편입 → mjs 11 → 12.
#   이 파일은 giip #6713 세션 산출물이 **미커밋 상태로 워킹 트리에만** 남아 있던 잔재였다.
#   ① 그대로 두면 정본 게이트 단계 3 이 파일시스템을 훑어 이 죽은 파일까지 실행해 CI 를 적색으로 만들고,
#   ② 커밋하면 mjs 기대값과 실재 건수가 어긋난다(11 vs 12) — 원본 #6804 요구사항 ②(기대 건수 정합)의 공백.
#   → 둘 다 남지 않게 하려고 여기서 기대값을 12 로 고정한다(11 → 12).
#   (실재 mjs 테스트 12건으로 2026-11-30 실측 — 신규 1건 반영 후 기대값과 정확히 일치(슬랙 0).)
$ExpectedMjsTestCount = 12

# slack-bot 회귀 테스트 스위트 기대 건수 (단계 5 — giip 6812, 원본 6804).
#   PR #595(giip #6766) 가 추가한 `slack-bot/tests/csn-lang-cache.test.js` 는 어디에도 자동 실행되지
#   않았다 — 게이트가 돌리는 회귀 테스트는 scripts/gissue/tests/test-*.ps1·test-*.mjs 뿐이고
#   `slack-bot/tests/*.test.js` 는 CI 에 결선돼 있지 않았다.
#   → "환경파일 영속화 계약"이 재발해도 CI 가 잡지 못하는 공백. 이 수로 하한선을 둔다.
#   (giip 7248 — giip-fde-agent/slack-bot gair 2축 괴리 해소로 `slack-bot/tests/gair-accounts.test.js` 추가.
#    실재 slack-bot/tests/*.test.js 9건으로 2026-12-04 실측 — 기대값과 정확히 일치(슬랙 0).)
$ExpectedSlackBotTestFileCount = 9

function Write-Gate([string]$Message) {
    Write-Output ("[REPO-GATE] " + $Message)
}

function Write-GateFail([string]$Message) {
    Write-Output ("[REPO-GATE][FAIL] " + $Message)
}

# ── 저장소 루트 확정 ───────────────────────────────────────────────────────────
# $PSScriptRoot 를 쓴다 — $MyInvocation.MyCommand.Path 는 `powershell -File` 로
# 호출했을 때 스크립트 경로가 비어 있을 수 있다(실측: scripts/gissue 가 빈 문자열로 나와
# Join-Path 이 "Path is empty string" 로 죽었다).
$ScriptDir = $PSScriptRoot
if (-not $ScriptDir) {
    Write-GateFail "스크립트 위치를 확인할 수 없습니다 ($PSScriptRoot)"
    exit 1
}
if (-not $RepoRoot) {
    # scripts/gissue → scripts → 저장소 루트 (2단계 상위)
    $RepoRoot = (Split-Path -Parent (Split-Path -Parent $ScriptDir))
}
$resolvedRoot = Resolve-Path -LiteralPath $RepoRoot -ErrorAction SilentlyContinue
if (-not $resolvedRoot) {
    Write-GateFail "저장소 루트를 찾을 수 없습니다: $RepoRoot"
    exit 1
}
$RepoRoot = $resolvedRoot.Path

$TestsDir = Join-Path $RepoRoot 'scripts\gissue\tests'
$ParseGate = Join-Path $RepoRoot 'scripts\gissue\check-ps1-parse.ps1'
$LinkScanner = Join-Path $RepoRoot 'scripts\gissue\lib\relative-links.mjs'
$SlackBotSuiteLib = Join-Path $RepoRoot 'scripts\gissue\lib\slackbot-suite-gate.ps1'

Write-Gate "저장소 루트: $RepoRoot"
Write-Gate ("엔진: Windows PowerShell " + $PSVersionTable.PSVersion.ToString())

if (-not (Test-Path -LiteralPath $ParseGate -PathType Leaf)) {
    Write-GateFail "정본 게이트를 찾을 수 없습니다: $ParseGate"
    exit 1
}
if (-not (Test-Path -LiteralPath $TestsDir -PathType Container)) {
    Write-GateFail "회귀 테스트 디렉터리를 찾을 수 없습니다: $TestsDir"
    exit 1
}
if (-not (Test-Path -LiteralPath $SlackBotSuiteLib -PathType Leaf)) {
    Write-GateFail "slack-bot 회귀 테스트 스위트 게이트 라이브러리를 찾을 수 없습니다: $SlackBotSuiteLib"
    exit 1
}
# 판정 로직은 lib 한 곳에 둔다(rule 48 single-source). YAML 과 이 스크립트에 판정을 복붙하지 않는다.
. $SlackBotSuiteLib

$failures = New-Object System.Collections.Generic.List[string]
$checkedCount = 0
$linkScanCount = 0

# ── 단계 1: 저장소 정본 게이트 (check-ps1-parse.ps1 -All) ─────────────────────
Write-Gate "단계 1 — 저장소 정본 게이트 (check-ps1-parse.ps1 -All)"
$parseOutput = & powershell -NoProfile -ExecutionPolicy Bypass -File $ParseGate -All -RepoRoot $RepoRoot 2>&1
$parseExit = $LASTEXITCODE
foreach ($line in $parseOutput) { Write-Output ("    " + $line) }
if ($parseExit -ne 0) {
    Write-GateFail "정본 게이트(check-ps1-parse.ps1 -All) 실패 — exit $parseExit"
    $failures.Add("check-ps1-parse.ps1 -All (exit $parseExit)")
} else {
    Write-Gate "단계 1 통과 — 정본 게이트 exit 0"
}
$checkedCount++

# ── 단계 2: ps1 회귀 테스트 전수 ──────────────────────────────────────────────
$ps1Count = 0
if ($SkipPs1Tests) {
    Write-Gate "단계 2 SKIP — ps1 회귀 테스트 (-SkipPs1Tests 지정)"
} else {
    Write-Gate "단계 2 — ps1 회귀 테스트 전수"
    $ps1Tests = @(Get-ChildItem -LiteralPath $TestsDir -Filter 'test-*.ps1' -File -ErrorAction SilentlyContinue |
        Sort-Object Name | ForEach-Object { $_.FullName })
    $ps1Count = $ps1Tests.Count
    Write-Gate ("  발견한 ps1 테스트: {0}건 (기대 {1}건)" -f $ps1Count, $ExpectedPs1TestCount)
    if ($ps1Count -eq 0) {
        Write-GateFail "ps1 회귀 테스트 0건 — 검사기가 아무것도 검사하지 않았습니다 (rule 42)"
        $failures.Add("ps1 회귀 테스트 0건")
    } elseif ($ps1Count -lt $ExpectedPs1TestCount) {
        Write-GateFail ("ps1 회귀 테스트가 기대값보다 적습니다: {0}건 < {1}건 — 테스트 파일이 사라졌을 수 있습니다" -f $ps1Count, $ExpectedPs1TestCount)
        $failures.Add(("ps1 회귀 테스트 {0}건 (기대 {1}건)" -f $ps1Count, $ExpectedPs1TestCount))
    }
    foreach ($t in $ps1Tests) {
        $name = Split-Path -Leaf $t
        $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $t 2>&1
        $code = $LASTEXITCODE
        $checkedCount++
        if ($code -eq 0) {
            Write-Gate ("  PASS  {0}" -f $name)
        } else {
            Write-Gate ("  FAIL  {0} (exit {1})" -f $name, $code)
            foreach ($line in $out) { Write-Output ("      " + $line) }
            $failures.Add(("{0} (exit {1})" -f $name, $code))
        }
    }
}

# ── 단계 3: mjs 회귀 테스트 전수 ──────────────────────────────────────────────
$mjsCount = 0
if ($SkipMjsTests) {
    Write-Gate "단계 3 SKIP — mjs 회귀 테스트 (-SkipMjsTests 지정)"
} else {
    Write-Gate "단계 3 — mjs 회귀 테스트 전수"
    $mjsTests = @(Get-ChildItem -LiteralPath $TestsDir -Filter 'test-*.mjs' -File -ErrorAction SilentlyContinue |
        Sort-Object Name | ForEach-Object { $_.FullName })
    $mjsCount = $mjsTests.Count
    Write-Gate ("  발견한 mjs 테스트: {0}건 (기대 {1}건)" -f $mjsCount, $ExpectedMjsTestCount)
    if ($mjsCount -eq 0) {
        Write-GateFail "mjs 회귀 테스트 0건 — 검사기가 아무것도 검사하지 않았습니다 (rule 42)"
        $failures.Add("mjs 회귀 테스트 0건")
    } elseif ($mjsCount -lt $ExpectedMjsTestCount) {
        Write-GateFail ("mjs 회귀 테스트가 기대값보다 적습니다: {0}건 < {1}건 — 테스트 파일이 사라졌을 수 있습니다" -f $mjsCount, $ExpectedMjsTestCount)
        $failures.Add(("mjs 회귀 테스트 {0}건 (기대 {1}건)" -f $mjsCount, $ExpectedMjsTestCount))
    }
    # node 를 못 찾으면 **무음 PASS 금지** — 명확한 FAIL 로 끝낸다.
    # (이 저장소에서 "조용히 아무 일도 하지 않고 끝난" 도구가 이미 한 번 사고를 만들었다)
    $nodeCmd = Get-Command node -ErrorAction SilentlyContinue
    if (-not $nodeCmd) {
        Write-GateFail "node 를 찾을 수 없습니다 — mjs 회귀 테스트를 실행할 수 없습니다 (설치하지 말고 PATH/Node 설치를 확인하십시오)"
        $failures.Add("node 미설치 — mjs 회귀 테스트 미실행")
    } else {
        $nodePath = $nodeCmd.Source
        Write-Gate ("  node: {0}" -f $nodePath)
        foreach ($t in $mjsTests) {
            $name = Split-Path -Leaf $t
            $out = & $nodePath $t 2>&1
            $code = $LASTEXITCODE
            $checkedCount++
            if ($code -eq 0) {
                Write-Gate ("  PASS  {0}" -f $name)
            } else {
                Write-Gate ("  FAIL  {0} (exit {1})" -f $name, $code)
                foreach ($line in $out) { Write-Output ("      " + $line) }
                $failures.Add(("{0} (exit {1})" -f $name, $code))
            }
        }
    }
}

# ── 단계 4: 마크다운 상대링크 스캔 ─────────────────────────────────────────────
# 왜 필요한가 (2026-10-25 CSN 70424 저장소 정비 51차 세션 실측):
#   43~50차 정비 세션이 **매번 새로 짠 스캐너**로 상대링크를 스캔했다.
#   스캐너가 회차마다 달라 "미존재 링크 N건" 기준선이 11↔34 사이를 흔들었고,
#   "N건 = 스캐폴딩 A + 코드예시 B" 분류를 매 회차 사람이 손으로 해야 했다.
#   → 판정 로직을 저장소 정규본(`lib/relative-links.mjs`)으로 고정하고 게이트에 결선한다.
#   같은 스캐너를 쓰면 다음 회차의 기준선은 **이번 회차와 동일**하다.
if ($SkipLinkScan) {
    Write-Gate "단계 4 SKIP — 마크다운 상대링크 스캔 (-SkipLinkScan 지정)"
} else {
    Write-Gate "단계 4 — 마크다운 상대링크 스캔"
    if (-not (Test-Path -LiteralPath $LinkScanner -PathType Leaf)) {
        Write-GateFail "상대링크 스캐너를 찾을 수 없습니다: $LinkScanner"
        $failures.Add("상대링크 스캐너 없음")
    } else {
        $nodeCmd4 = Get-Command node -ErrorAction SilentlyContinue
        if (-not $nodeCmd4) {
            Write-GateFail "node 를 찾을 수 없습니다 — 상대링크 스캔을 실행할 수 없습니다 (설치하지 말고 PATH/Node 설치를 확인하십시오)"
            $failures.Add("node 미설치 — 상대링크 스캔 미실행")
        } else {
            $linkOut = & $nodeCmd4.Source $LinkScanner --repo-root $RepoRoot 2>&1
            $linkExit = $LASTEXITCODE
            foreach ($line in $linkOut) { Write-Output ("    " + $line) }
            $checkedCount++
            $linkScanCount = 1
            if ($linkExit -eq 0) {
                Write-Gate "단계 4 통과 — 실제 결함 0건"
            } else {
                Write-GateFail ("상대링크 스캔 실패 — exit {0} (결함 링크 있음 또는 검사 대상 0건)" -f $linkExit)
                $failures.Add(("상대링크 스캔 (exit {0})" -f $linkExit))
            }
        }
    }
}

# ── 단계 5: slack-bot 회귀 테스트 스위트 ───────────────────────────────────────
# 왜 필요한가 (giip 6804 → 6812 → 6822):
#   PR #595 가 추가한 `slack-bot/tests/csn-lang-cache.test.js` 는 **어디에도 자동 실행되지 않았다.**
#   게이트가 돌리는 회귀 테스트는 `scripts/gissue/tests/test-*.ps1`·`test-*.mjs` 뿐이고
#   `slack-bot/tests/*.test.js`(8파일 · 100케이스)는 CI 에 결선돼 있지 않았다.
#   → "환경파일 영속화 계약"이 재발해도 CI 가 못 잡는다.
# 판정은 lib(slackbot-suite-gate.ps1) 한 곳에 있고 여기서는 호출만 한다(rule 48 single-source).
$slackBotSuiteCount = 0
if ($SkipSlackBotTests) {
    Write-Gate "단계 5 SKIP — slack-bot 회귀 테스트 스위트 (-SkipSlackBotTests 지정)"
} else {
    Write-Gate "단계 5 — slack-bot 회귀 테스트 스위트"
    $suiteResult = Get-SlackBotSuiteGate -RepoRoot $RepoRoot -ExpectedCount $ExpectedSlackBotTestFileCount
    $slackBotSuiteCount = $suiteResult.FileCount
    $checkedCount++
    if ($suiteResult.Ok) {
        Write-Gate ("  PASS  slack-bot 회귀 테스트 스위트 — {0}" -f $suiteResult.Reason)
    } else {
        Write-GateFail ("slack-bot 회귀 테스트 스위트 실패 — {0}" -f $suiteResult.Reason)
        # 실패한 케이스(TAP 의 "not ok")와 요약 줄만 뽑아 보여준다 — 전체 출력을 쏟으면 안 읽힌다.
        foreach ($line in ($suiteResult.Output -split "`r?`n")) {
            if ($line -match '^\s*not ok' -or $line -match '^#\s*(tests|pass|fail)\s') {
                Write-Output ("      " + $line)
            }
        }
        $failures.Add(("slack-bot 회귀 테스트 스위트 (exit {0})" -f $suiteResult.ExitCode))
    }
}

# ── 판정 ───────────────────────────────────────────────────────────────────────
if ($checkedCount -eq 0) {
    Write-GateFail "총 검사 건수가 0건입니다 — 통과로 읽지 않습니다 (rule 42)"
    $failures.Add("총 검사 0건")
}

Write-Output ""
if ($failures.Count -gt 0) {
    foreach ($f in $failures) { Write-GateFail ("실패: " + $f) }
    Write-Gate ("결과: ps1 {0}건 / mjs {1}건 / 링크스캔 {2} / slack-bot 스위트 {3}건 / 실패 {4}건" -f $ps1Count, $mjsCount, $linkScanCount, $slackBotSuiteCount, $failures.Count)
    exit 1
}

Write-Gate ("결과: ps1 {0}건 / mjs {1}건 / 링크스캔 {2} / slack-bot 스위트 {3}건 / 실패 0건" -f $ps1Count, $mjsCount, $linkScanCount, $slackBotSuiteCount)
exit 0
