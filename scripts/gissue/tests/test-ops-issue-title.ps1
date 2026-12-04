# test-ops-issue-title.ps1 — 자동 감지(무소식) 이슈 제목의 단일 출처 + 큐 재진입 방어 회귀 테스트 (giip 7238)
#
# 왜 필요한가:
#   자동 감지 제목은 "작업"이 아니라 "감지 기록"이라 에이전트 세션 1회분을 소모해서는 안 된다.
#   그런데 그 제목 리터럴이 **세 곳**(list-issues.js / lib/only-isn.ps1 / check-gissue-liveness.ps1)에
#   흩어져 있었고, 한쪽만 고치면 **조용히** 큐 제외가 깨졌다 — 감지 이슈가 다시 작업 큐에 들어와
#   세션 1회분을 소모한다(사람이 알아채기 어렵다).
#   => 정본을 lib/ops-issue-title.json 한 파일로 모으고, "세 소비처가 같은 단일 출처를 읽는다"를
#   고정한다(규칙 48). 그리고 러너 층의 방어(Select-GissueWorkQueueIssues)를 고정한다.
#
# 고정하는 것:
#   A. 단일 출처 파일 — 존재·형식·값(기존 정본 문자열과 동일) 을 고정
#   B. lib/only-isn.ps1 가 단일 출처를 읽는다 (런타임 판정으로 확인)
#   C. list-issues.js 가 단일 출처를 읽는다 (node 로 실제 export 값을 조회해 대조)
#   D. check-gissue-liveness.ps1 가 단일 출처를 읽고 폴백 리터럴도 같은 값이다
#   E. 큐 재진입 방어 — Select-GissueWorkQueueIssues 가 자동 감지 제목만 제외한다
#   F. 접두사 판정 규칙이 유지된다 (정확 일치/접두 일치만, 중간 포함은 제외 아님)
#
# 실행: powershell -NoProfile -ExecutionPolicy Bypass -File scripts/gissue/tests/test-ops-issue-title.ps1
# 종료코드: 0 = 전건 PASS, 1 = 1건 이상 FAIL

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'

$gissueRoot = Split-Path -Parent $PSScriptRoot
$ssotFile    = Join-Path $gissueRoot 'lib/ops-issue-title.json'
$onlyIsnFile = Join-Path $gissueRoot 'lib/only-isn.ps1'
$listIssues  = Join-Path $gissueRoot 'list-issues.js'
$livenessPs  = Join-Path $gissueRoot 'check-gissue-liveness.ps1'

$script:Pass = 0
$script:Fail = 0
function Assert-True($cond, $name, $detail = '') {
    if ($cond) { $script:Pass++; Write-Output "  PASS  $name" }
    else { $script:Fail++; Write-Output "  FAIL  $name$(if ($detail) { " — $detail" })" }
}
function Assert-Eq($actual, $expected, $name) {
    Assert-True ("$actual" -eq "$expected") "$name (기대=$expected 실제=$actual)"
}

# 이 제목은 사람이 읽는 알림 제목이다 — 값이 바뀌면 알림 채널의 이력이 갈라진다.
#   그래서 값 자체는 여기서 명시적으로 고정한다(SSOT 를 읽기만 하면 값이 바뀌어도 조용히 통과한다).
$ExpectedTitle = '[OPS] gissue 처리 무소식 감지'

# ── A. 단일 출처 파일 ─────────────────────────────────────────────────────────────
Write-Output '== A. 단일 출처 파일 =='
Assert-True (Test-Path -LiteralPath $ssotFile) '단일 출처 파일이 존재한다'
$ssot = $null
try {
    $ssot = (Get-Content -LiteralPath $ssotFile -Raw -Encoding UTF8 | ConvertFrom-Json)
    Assert-True ($null -ne $ssot) '단일 출처 파일이 JSON 으로 읽힌다'
} catch {
    Assert-True $false "단일 출처 파일이 JSON 으로 읽힌다" $_.Exception.Message
}
if ($null -ne $ssot) {
    Assert-Eq $ssot.autoOpsTitlePrefix $ExpectedTitle '단일 출처의 값이 정본 제목과 동일하다'
}

# ── B. lib/only-isn.ps1 ───────────────────────────────────────────────────────────
Write-Output '== B. lib/only-isn.ps1 는 단일 출처를 읽는다 =='
. $onlyIsnFile
Assert-Eq $script:GissueAutoOpsTitlePrefix $ExpectedTitle 'only-isn.ps1 의 판정 접두사가 정본 제목과 동일하다'
Assert-Eq $script:GissueAutoOpsTitleFallback $ExpectedTitle '폴백 리터럴도 정본 제목과 동일하다'
$onlyIsnSrc = [System.IO.File]::ReadAllText($onlyIsnFile, [System.Text.Encoding]::UTF8)
Assert-True ($onlyIsnSrc -match [regex]::Escape("ops-issue-title.json")) 'only-isn.ps1 가 단일 출처 파일을 참조한다'
Assert-True ($onlyIsnSrc -match [regex]::Escape('Join-Path $PSScriptRoot')) '단일 출처를 스크립트 위치 기준으로 찾는다(경로 하드코딩 금지)'

# ── C. list-issues.js ─────────────────────────────────────────────────────────────
Write-Output '== C. list-issues.js 는 단일 출처를 읽는다 =='
$helperDir = Join-Path ([System.IO.Path]::GetTempPath()) ("gissue-ops-title-" + $PID)
New-Item -ItemType Directory -Path $helperDir -Force | Out-Null
$helper = Join-Path $helperDir 'read-const.cjs'
Set-Content -LiteralPath $helper -Value "const m = require(process.argv[2]); process.stdout.write(String(m.AUTO_OPS_TITLE_PREFIX));" -Encoding ASCII
try {
    $nodeOut = (& node $helper $listIssues 2>$null | Out-String).Trim()
    Assert-Eq $nodeOut $ExpectedTitle 'list-issues.js 의 AUTO_OPS_TITLE_PREFIX 가 정본 제목과 동일하다'
} catch {
    Assert-True $false 'list-issues.js 의 AUTO_OPS_TITLE_PREFIX 를 조회했다' $_.Exception.Message
} finally {
    Remove-Item -LiteralPath $helperDir -Recurse -Force -ErrorAction SilentlyContinue
}
$listSrc = [System.IO.File]::ReadAllText($listIssues, [System.Text.Encoding]::UTF8)
Assert-True ($listSrc -match [regex]::Escape("require('./lib/ops-issue-title.json')")) 'list-issues.js 가 단일 출처를 require 한다'
Assert-True ($listSrc -match [regex]::Escape('const AUTO_OPS_TITLE_PREFIX = OPS_ISSUE_TITLE_SOURCE.autoOpsTitlePrefix;')) 'list-issues.js 의 상수가 단일 출처에서 나온다'

# ── D. check-gissue-liveness.ps1 ──────────────────────────────────────────────────
# 이 스크립트는 등록할 때만 제목을 쓴다(실행하면 등록/network 가 걸린다) → 여기서는 **소스** 로
#   "단일 출처를 읽는다"와 "폴백 리터럴이 같은 값이다"를 고정한다. 값 자체는 A·B·C 가 이미 고정한다.
Write-Output '== D. check-gissue-liveness.ps1 는 단일 출처를 읽는다 =='
$livenessSrc = [System.IO.File]::ReadAllText($livenessPs, [System.Text.Encoding]::UTF8)
Assert-True ($livenessSrc -match [regex]::Escape('ops-issue-title.json')) '단일 출처 파일을 참조한다'
$livenessTitle = ''
$m = [regex]::Match($livenessSrc, '\$title\s*=\s*''([^'']+)''')
if ($m.Success) { $livenessTitle = $m.Groups[1].Value }
Assert-Eq $livenessTitle $ExpectedTitle '폴백 리터럴이 정본 제목과 동일하다'

# ── E. 큐 재진입 방어 ─────────────────────────────────────────────────────────────
Write-Output '== E. 작업 큐 재진입 방어 =='
Assert-True ((Get-Command Select-GissueWorkQueueIssues -ErrorAction SilentlyContinue) -ne $null) '큐 제외 순수 함수가 정의되어 있다'
$rows = @(
    [pscustomobject]@{ Isn = '9001'; Title = $ExpectedTitle; Status = 'PENDING' }
    [pscustomobject]@{ Isn = '9002'; Title = '[후속] 무소식 감지 [OPS] 이슈 큐 오염 정리'; Status = 'PENDING' }
    [pscustomobject]@{ Isn = '9003'; Title = '[OPS] 다른 운영 이슈'; Status = 'PENDING' }
    [pscustomobject]@{ Isn = '9004'; Title = '일반 작업 이슈'; Status = 'READY' }
)
$sel = Select-GissueWorkQueueIssues -Issues $rows
$keptIsns = @(@($sel.Kept) | ForEach-Object { "$($_.Isn)" })
$exclIsns = @(@($sel.Excluded) | ForEach-Object { "$($_.Isn)" })
Assert-Eq ($keptIsns -join ',') '9002,9003,9004' '자동 감지 제목만 큐에서 빠진다'
Assert-Eq ($exclIsns -join ',') '9001' '제외된 행은 Excluded 에 사유 확인용으로 남는다'
Assert-Eq (@($sel.Kept).Count + @($sel.Excluded).Count) '4' '제외/유지 합계가 원래 건수와 같다(행 유실 없음)'
# 빈 입력·null 행에서도 조용히 0건이 아니라 올바르게 처리된다.
$selEmpty = Select-GissueWorkQueueIssues -Issues @()
Assert-Eq (@($selEmpty.Kept).Count) '0' '빈 입력은 0건'
$selNull = Select-GissueWorkQueueIssues -Issues @($null, [pscustomobject]@{ Isn = '9005'; Title = '정상'; Status = 'PENDING' })
Assert-Eq (@($selNull.Kept).Count) '1' 'null 행은 건너뛰고 정상 행만 남는다'

# ── F. 접두사 판정 규칙 ───────────────────────────────────────────────────────────
Write-Output '== F. 접두사 판정 규칙 유지 =='
Assert-True (Test-GissueAutoOpsTitle $ExpectedTitle) '정확 일치 제목은 자동 감지로 판정된다'
Assert-True (Test-GissueAutoOpsTitle "$ExpectedTitle [긴급]") '접두 전체 일치(뒤에 덧붙은 말)도 자동 감지다'
Assert-True (-not (Test-GissueAutoOpsTitle '[후속] 무소식 감지 [OPS] 이슈 큐 오염 정리')) '제목 중간에 [OPS] 가 포함된 후속 이슈는 제외하지 않는다'
Assert-True (-not (Test-GissueAutoOpsTitle '[OPS] 다른 운영 이슈')) '다른 [OPS] 운영 이슈는 제외하지 않는다'
Assert-True (-not (Test-GissueAutoOpsTitle 'gissue 처리 무소식 감지')) '앞부분만 같은 제목은 제외하지 않는다'
Assert-True (-not (Test-GissueAutoOpsTitle '')) '빈 제목은 제외하지 않는다'

Write-Output ''
Write-Output "결과: PASS=$script:Pass FAIL=$script:Fail"
if ($script:Fail -gt 0) { exit 1 }
exit 0
