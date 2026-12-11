# test-check-ready-and-launch.ps1 — scripts/cqe/check-ready-and-launch.ps1 회귀 테스트 (giip 8042)
#
# 무엇을 검증하나:
#   A) 큐 조회 → 기동 판정 → 기동까지의 경로가 기대대로 동작하는가
#   B) 실패 경로가 조용히 성공하지 않는가(종료코드 1 + ERROR 출력)
#
# ★ 검증 대상-수단 일치: 이 테스트는 "코드가 있다"가 아니라 **실제 출구(종료코드)와
#   표준출력 판정 라인**을 확인한다. 기대 PASS 1건뿐 아니라 **기대 FAIL 1건**도 함께 넣는다
#   (rule 42 — "항상 PASS 하는 검사기"와 구분되지 않게).
#
# ★ PS 5.1 배열 함정 고정(중요): PS 5.1 의 ConvertFrom-Json 은 JSON 배열을 파이프라인에
#   "배열 객체 1개"로 흘린다 → `@($json | ConvertFrom-Json).Count` 가 1 이 되고
#   `$a[0].isn` 이 "1 2" 로 문자열화된다. 그 결과 큐 건수와 첫 건 isn 이 둘 다 틀린다.
#   A-1 이 이 회귀를 고정한다(구 코드에서 실패, 현 코드에서 통과).
param()

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath)))
$checkScript = Join-Path $repoRoot 'scripts/cqe/check-ready-and-launch.ps1'

$script:Pass = 0
$script:Fail = 0
$script:Failures = @()

function Ok([string]$id, [string]$msg) { $script:Pass++; Write-Host "  [PASS] $id $msg" }
function Ng([string]$id, [string]$msg) {
    $script:Fail++; $script:Failures += "$id $msg"; Write-Host "  [FAIL] $id $msg" -ForegroundColor Red
}
function AssertEq([string]$id, $expected, $actual, [string]$what) {
    if ("$expected" -eq "$actual") { Ok $id "$what = $actual" }
    else { Ng $id "$what 기대='$expected' 실제='$actual'" }
}
function AssertMatch([string]$id, [string]$pattern, [string]$text, [string]$what) {
    if ($text -match $pattern) { Ok $id "$what 매칭" }
    else { Ng $id "$what 에 '$pattern' 가 없음 :: $(($text -replace "`r?`n", ' | ').Substring(0, [Math]::Min(300, ($text -replace "`r?`n", ' | ').Length)))" }
}
function AssertNotMatch([string]$id, [string]$pattern, [string]$text, [string]$what) {
    if ($text -notmatch $pattern) { Ok $id "$what 미매칭(기대대로)" }
    else { Ng $id "$what 에 '$pattern' 가 있으면 안 됨" }
}

if (-not (Test-Path -LiteralPath $checkScript)) { Write-Host "체크 스크립트 없음: $checkScript" -ForegroundColor Red; exit 1 }

# ── 픽스스처 빌더 ──────────────────────────────────────────────────────────
# $Root 아래 scripts/gissue/list-issues.js (큐 JSON 출력) 와 run-gissue-claude.ps1 (기동 스텁)을 만든다.
function New-Fixture([string]$Root, [string]$QueueJson) {
    $gissue = Join-Path $Root 'scripts/gissue'
    New-Item -ItemType Directory -Force -Path $gissue | Out-Null
    $listJs = Join-Path $gissue 'list-issues.js'
    # 큐 JSON 은 JS 리터럴로 그대로 심는다(따옴표 이스케이프 회피). ASCII 로 써서 BOM 이 없게 한다.
    Set-Content -LiteralPath $listJs -Value ("console.log(" + $QueueJson + ");") -Encoding ASCII
    $runner = Join-Path $gissue 'run-gissue-claude.ps1'
    Set-Content -LiteralPath $runner -Value @'
param([string]$OnlyCsn = '')
$marker = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'launched.txt'
Set-Content -LiteralPath $marker -Value ("launched csn=" + $OnlyCsn) -Encoding UTF8
'@ -Encoding UTF8
    return $Root
}

function Invoke-Check([string]$Root, $Csn, [string[]]$ExtraArgs) {
    $args = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $checkScript)
    if ($null -ne $Csn) { $args += @('-TargetCsn', $Csn) }
    $args += @('-RepoRoot', $Root)
    if ($ExtraArgs) { $args += $ExtraArgs }
    $out = & powershell @args 2>&1
    return @{ Code = $LASTEXITCODE; Text = (@($out) -join "`n") }
}

$tmpRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gissue-rc-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tmpRoot | Out-Null

try {
    # ── A-1 : 큐 2건이면 "2건" 이라고 말해야 한다 (PS 5.1 배열 함정 회귀) ──────
    $r = New-Fixture (Join-Path $tmpRoot 'a1') '[{"isn":1,"status":"READY"},{"isn":2,"status":"PENDING"}]'
    $res = Invoke-Check $r '99001' @()
    AssertEq 'A-1' '0' $res.Code '종료코드'
    AssertMatch 'A-1' '처리할 건 2건' $res.Text '기동대상 건수'
    AssertMatch 'A-1' '첫 건 isn=1 status=READY' $res.Text '첫 건 표기'

    # ── A-2 : 큐가 비면 아무것도 하지 않는다 ─────────────────────────────────
    $r = New-Fixture (Join-Path $tmpRoot 'a2') '[]'
    $res = Invoke-Check $r '99002' @()
    AssertEq 'A-2' '0' $res.Code '종료코드'
    AssertMatch 'A-2' '처리할 건이 없습니다' $res.Text '무처리 판정'
    AssertNotMatch 'A-2' 'launched' $res.Text '기동 없음'
    AssertEq 'A-2' '0' (@(Get-ChildItem -LiteralPath (Join-Path $r 'scripts/gissue') -Filter 'launched.txt' -ErrorAction SilentlyContinue)).Count '기동 스텁 미실행'

    # ── A-3 : REVIEW/TESTED 만 있으면 기동 대상 0건 (회차·주기 불변) ──────────
    $r = New-Fixture (Join-Path $tmpRoot 'a3') '[{"isn":3,"status":"REVIEW"},{"isn":4,"status":"TESTED"}]'
    $res = Invoke-Check $r '99003' @()
    AssertEq 'A-3' '0' $res.Code '종료코드'
    AssertMatch 'A-3' '기동 대상 0건' $res.Text '기동대상 0건'
    AssertEq 'A-3' '0' (@(Get-ChildItem -LiteralPath (Join-Path $r 'scripts/gissue') -Filter 'launched.txt' -ErrorAction SilentlyContinue)).Count '기동 스텁 미실행'

    # ── A-4 : 커스텀 큐 제공자로 기동까지 간다 ───────────────────────────────
    $r = New-Fixture (Join-Path $tmpRoot 'a4') '[]'
    $provider = Join-Path $r 'provider.ps1'
    Set-Content -LiteralPath $provider -Value @'
param([string]$Csn = '')
Write-Output ("7|READY")
'@ -Encoding UTF8
    $res = Invoke-Check $r '99004' @('-QueueProvider', $provider)
    AssertEq 'A-4' '0' $res.Code '종료코드'
    AssertMatch 'A-4' '처리할 건 1건' $res.Text '기동대상 건수'
    AssertMatch 'A-4' '스케줄러를 기동했습니다' $res.Text '기동 문구'
    $marker = Join-Path $r 'scripts/gissue/launched.txt'
    $ok = $false
    for ($i = 0; $i -lt 40; $i++) {
        if (Test-Path -LiteralPath $marker) { $ok = $true; break }
        Start-Sleep -Milliseconds 250
    }
    if ($ok) {
        $mt = (Get-Content -LiteralPath $marker -Raw).Trim()
        if ($mt -eq 'launched csn=99004') { Ok 'A-4' "기동 스텁 실행 확인 ($mt)" } else { Ng 'A-4' "기동 스텁 내용 불일치: $mt" }
    } else { Ng 'A-4' '기동 스텁이 실행되지 않음' }

    # ── A-5 : -DryRun 은 판정만 하고 기동하지 않는다 ────────────────────────
    $r = New-Fixture (Join-Path $tmpRoot 'a5') '[{"isn":5,"status":"READY"}]'
    $res = Invoke-Check $r '99005' @('-DryRun')
    AssertEq 'A-5' '0' $res.Code '종료코드'
    AssertMatch 'A-5' '\[DRYRUN\]' $res.Text '드라이런 표기'
    AssertEq 'A-5' '0' (@(Get-ChildItem -LiteralPath (Join-Path $r 'scripts/gissue') -Filter 'launched.txt' -ErrorAction SilentlyContinue)).Count '기동 스텁 미실행'

    # ── A-6 : CSN 락(살아있는 PID)이 있으면 기동하지 않는다 ─────────────────
    $r = New-Fixture (Join-Path $tmpRoot 'a6') '[{"isn":6,"status":"READY"}]'
    $logs = Join-Path $r 'scripts/gissue/logs'
    New-Item -ItemType Directory -Force -Path $logs | Out-Null
    Set-Content -LiteralPath (Join-Path $logs 'gissue_csn99006.lock') -Value "$PID" -Encoding ASCII
    $res = Invoke-Check $r '99006' @()
    AssertEq 'A-6' '0' $res.Code '종료코드'
    AssertMatch 'A-6' '이 지금 처리 중입니다' $res.Text 'CSN 락 감지'
    AssertEq 'A-6' '0' (@(Get-ChildItem -LiteralPath (Join-Path $r 'scripts/gissue') -Filter 'launched.txt' -ErrorAction SilentlyContinue)).Count '기동 스텁 미실행'

    # ── F-1 : 큐 제공자 실패(비정상 종료) → 조용히 성공하지 않는다 ───────────
    $r = New-Fixture (Join-Path $tmpRoot 'f1') '[]'
    $provider = Join-Path $r 'provider-fail.ps1'
    Set-Content -LiteralPath $provider -Value @'
param([string]$Csn = '')
exit 1
'@ -Encoding UTF8
    $res = Invoke-Check $r '99007' @('-QueueProvider', $provider)
    AssertEq 'F-1' '1' $res.Code '종료코드'
    AssertMatch 'F-1' 'ERROR' $res.Text '에러 표기'

    # ── F-2 : 큐 제공자 출력 계약 위반 → 파싱 불가로 접는다 ─────────────────
    $r = New-Fixture (Join-Path $tmpRoot 'f2') '[]'
    $provider = Join-Path $r 'provider-garbage.ps1'
    Set-Content -LiteralPath $provider -Value @'
param([string]$Csn = '')
Write-Output '이건 큐 줄이 아니다'
'@ -Encoding UTF8
    $res = Invoke-Check $r '99008' @('-QueueProvider', $provider)
    AssertEq 'F-2' '1' $res.Code '종료코드'
    AssertMatch 'F-2' '파싱 불가' $res.Text '계약 위반 표기'

    # ── F-3 : 대상 CSN 미지정 → 종료코드 1 ─────────────────────────────────
    $r = New-Fixture (Join-Path $tmpRoot 'f3') '[]'
    $res = Invoke-Check $r $null @()
    AssertEq 'F-3' '1' $res.Code '종료코드'
    AssertMatch 'F-3' '대상 CSN이 지정되지 않았습니다' $res.Text '파라미터 누락 표기'

    # ── F-4 : 체크아웃 경로 없음 → 종료코드 1 ──────────────────────────────
    $res = Invoke-Check (Join-Path $tmpRoot 'no-such-root') '99009' @()
    AssertEq 'F-4' '1' $res.Code '종료코드'
    AssertMatch 'F-4' '정본 체크아웃 경로가 없거나 존재하지 않습니다' $res.Text '경로 누락 표기'

    # ── F-5 : 큐 제공자 스크립트 경로가 없으면 즉시 실패 ───────────────────
    $r = New-Fixture (Join-Path $tmpRoot 'f5') '[]'
    $res = Invoke-Check $r '99010' @('-QueueProvider', (Join-Path $r 'nope.ps1'))
    AssertEq 'F-5' '1' $res.Code '종료코드'
    AssertMatch 'F-5' '큐 제공자 스크립트를 찾을 수 없습니다' $res.Text '제공자 부재 표기'
}
finally {
    Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ""
Write-Host ("PASS={0} FAIL={1}" -f $script:Pass, $script:Fail)
if ($script:Fail -gt 0) {
    Write-Host "실패 목록:" -ForegroundColor Red
    $script:Failures | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
    exit 1
}
exit 0
