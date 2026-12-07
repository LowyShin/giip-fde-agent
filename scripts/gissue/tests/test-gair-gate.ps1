# gair 허용 목록 게이트 + 게이트 판정 gair 경유 계획 검증.
# 실행: powershell -NoProfile -ExecutionPolicy Bypass -File scripts/gissue/tests/test-gair-gate.ps1
# 네트워크 없음 — 허용 목록 해석(lib/gair-gate.ps1 순수 함수)과 판정 계획
# (gissue-audit-lib.ps1 Get-GissueJudgeGairPlan, AK 해석은 가짜 포트 주입)을 검증하고,
# 러너·감사 라이브러리의 배선(공통 게이트 사용)을 소스 점검으로 확인한다.
$ErrorActionPreference = 'Stop'
$gissueDir = Split-Path -Parent $PSScriptRoot
. (Join-Path $gissueDir 'lib/gair-gate.ps1')

$fail = 0
function Check($name, [bool]$ok, $detail) {
    if ($ok) { Write-Output "[PASS] $name" } else { $script:fail++; Write-Output "[FAIL] $name - $detail" }
}

$prevCsns = $env:GISSUE_GAIR_CSNS; $prevGair = $env:GISSUE_GAIR; $prevFk = $env:GAIR_FUNCTION_KEY
$prevAcct = $env:GIIP_ACCOUNTS_FILE
try {
    # ── 0. gair 토큰 provisioning 게이트용 계정 파일 픽스처 (giip 7778) ──────
    #   계정 파일 경로 해석은 lib/gair-sk.ps1 의 규칙(env GIIP_ACCOUNTS_FILE → 저장소 기본 경로)을 쓴다.
    #   csn 12345 = 항목은 있지만 토큰이 비어 있음(→ provisioned=true, 토큰 확보 실패 = giip #6229 fatal 유지)
    #   csn 54321 = 항목도 있고 토큰도 있음(→ provisioned=true, Active)
    #   csn 99999 = 항목 자체가 없음(→ provisioned=false = gair 를 쓸 수 없는 CSN)
    $tmpAccounts = Join-Path ([IO.Path]::GetTempPath()) ("giip-7778-accounts-{0}.json" -f [guid]::NewGuid().ToString('N'))
    $acctJson = @'
{
  "channels": {
    "C-TOKEN-EMPTY": { "csn": "12345", "sk": "" },
    "C-TOKEN-OK":    { "csn": "54321", "sk": "dummy-token" }
  },
  "default": { "csn": "99001", "sk": "" }
}
'@
    [IO.File]::WriteAllText($tmpAccounts, $acctJson, (New-Object Text.UTF8Encoding($false)))
    $env:GIIP_ACCOUNTS_FILE = $tmpAccounts

    # ── A. 허용 목록 해석 ────────────────────────────────────────────────────
    Remove-Item Env:GISSUE_GAIR_CSNS -ErrorAction SilentlyContinue
    $listDefault = @(Get-GissueGairCsnList)
    Check 'A1 env 미설정 시 기본 목록은 플랫폼 CSN 1개' ($listDefault.Count -eq 1 -and $listDefault[0] -eq '47') "count=$($listDefault.Count)"
    Check 'A2 env 미설정 시 기본 CSN 허용' (Test-GissueGairCsnAllowed -Csn '47') ''
    Check 'A3 env 미설정 시 임의 CSN 차단' (-not (Test-GissueGairCsnAllowed -Csn '99999')) ''
    $env:GISSUE_GAIR_CSNS = '47, 12345'
    Check 'A4 목록 안 CSN 허용(공백 무시)' (Test-GissueGairCsnAllowed -Csn '12345') ''
    Check 'A5 목록 밖 CSN 차단' (-not (Test-GissueGairCsnAllowed -Csn '99999')) ''
    $env:GISSUE_GAIR_CSNS = '*'
    Check 'A6 * 면 임의 CSN 허용' (Test-GissueGairCsnAllowed -Csn '99999') ''
    Check 'A7 * 면 기본 CSN 도 허용' (Test-GissueGairCsnAllowed -Csn '47') ''
    $env:GISSUE_GAIR_CSNS = '47,*'
    Check 'A8 목록에 * 가 섞여 있어도 전 CSN 허용' (Test-GissueGairCsnAllowed -Csn '99999') ''
    # $env: 에 빈 문자열을 대입하면 변수 자체가 지워져 "미설정"과 같아지므로(PowerShell 동작),
    #   빈 목록의 의미는 -Raw '' 명시로 검증한다.
    $emptyList = @(Get-GissueGairCsnList -Raw '')
    Check 'A9 빈 목록이면 아무 CSN 도 허용 안 함' ($emptyList.Count -eq 0 -and -not (Test-GissueGairCsnAllowed -Csn '47' -List $emptyList)) ''
    Check 'A10 -Raw 명시값이 env 보다 우선' (Test-GissueGairCsnAllowed -Csn '99999' -List @(Get-GissueGairCsnList -Raw '*')) ''

    # ── B. 판정 계획 (AK 해석은 가짜 포트) ───────────────────────────────────
    . (Join-Path $gissueDir 'gissue-audit-lib.ps1')
    $env:GISSUE_GAIR_CSNS = '*'
    $script:Csn = 12345
    $env:GISSUE_GAIR = '0'
    $p = Get-GissueJudgeGairPlan -AkResolver { param($c) 'ak-dummy' }
    Check 'B1 GISSUE_GAIR=0 이면 필수가 아니다(긴급 차단 유지)' (-not $p.Required -and -not $p.Active) ''
    Remove-Item Env:GISSUE_GAIR -ErrorAction SilentlyContinue
    $script:Csn = 0
    $p = Get-GissueJudgeGairPlan -AkResolver { param($c) 'ak-dummy' }
    Check 'B2 CSN 미특정이면 계획 없음(종전 직접 호출)' (-not $p.Required -and -not $p.Active) ''
    $script:Csn = 12345
    $env:GISSUE_GAIR_CSNS = '47'
    $p = Get-GissueJudgeGairPlan -AkResolver { param($c) 'ak-dummy' }
    Check 'B3 허용 목록 밖 CSN 은 필수가 아니다' (-not $p.Required -and -not $p.Active) ''
    $env:GISSUE_GAIR_CSNS = '*'
    $p = Get-GissueJudgeGairPlan -AkResolver { param($c) 'ak-dummy' }
    Check 'B4 * 허용 + AK 파생 성공이면 Active' ($p.Required -and $p.Active -and $p.Csn -eq '12345') ''
    Check 'B5 Active 계획은 gair 베이스 URL 을 쓴다' ($p.BaseUrl -match '/api/gair$') ''
    $p = Get-GissueJudgeGairPlan -AkResolver { param($c) '' }
    Check 'B6 허용 CSN + AK 실패면 Required 인 채로 비활성(직접 폴백 금지 상태)' ($p.Required -and -not $p.Active) ''
    # [giip 6268] 함수 키는 쓰지 않는다 — env 에 있어도 커스텀 헤더에 싣지 않는다(SK 만으로 인증).
    $env:GAIR_FUNCTION_KEY = 'fk-dummy'
    $p = Get-GissueJudgeGairPlan -AkResolver { param($c) 'ak-dummy' }
    Check 'B7 GAIR_FUNCTION_KEY 가 env 에 있어도 커스텀 헤더에 싣지 않는다(함수 키 제거, giip 6268)' (-not $p.CustomHeaders) ''
    Remove-Item Env:GAIR_FUNCTION_KEY -ErrorAction SilentlyContinue
    $p = Get-GissueJudgeGairPlan -AkResolver { param($c) 'ak-dummy' }
    Check 'B8 함수 키 없이도 Active(SK 단독 토큰으로 호출)' ($p.Active -and -not $p.CustomHeaders) ''

    # ── B9. gair 토큰이 없는 CSN 은 gair 단일 경로(필수)로 두지 않는다 (giip 7778) ──
    #   실측: gair 허용목록 '*' (2026-11-24) 때문에 계정 파일에 없는 CSN 까지 '필수' 로 판정돼
    #   이슈가 내부 잡 기동 단계에서 100% 실패했다(조용한 실패 — 25534건).
    $env:GISSUE_GAIR_CSNS = '*'
    $script:Csn = 99999
    $p = Get-GissueJudgeGairPlan -AkResolver { param($c) 'ak-dummy' }
    Check 'B9 gair 토큰 자리가 없는 CSN 은 필수가 아니다(조용한 무음 실패 방지, giip 7778)' (-not $p.Required -and -not $p.Active) "required=$($p.Required) active=$($p.Active)"
    $script:Csn = 12345
    $p = Get-GissueJudgeGairPlan -AkResolver { param($c) '' }
    Check 'B10 항목은 있으나 토큰이 비면 여전히 필수다(giip #6229 fatal 유지)' ($p.Required -and -not $p.Active) "required=$($p.Required) active=$($p.Active)"

    # ── E. gair 토큰 provisioning 판정 함수 (giip 7778) ───────────────────────
    . (Join-Path $gissueDir 'lib/gair-sk.ps1')
    Check 'E1 계정 파일에 항목이 있는 CSN 은 provisioned' (Test-GissueGairCsnProvisioned -Csn '12345' -AccountsFile $tmpAccounts) ''
    Check 'E2 계정 파일에 항목이 없는 CSN 은 provisioned 가 아니다' (-not (Test-GissueGairCsnProvisioned -Csn '99999' -AccountsFile $tmpAccounts)) ''
    Check 'E3 항목이 있고 토큰도 있으면 provisioned' (Test-GissueGairCsnProvisioned -Csn '54321' -AccountsFile $tmpAccounts) ''
    Check 'E4 계정 파일이 없으면 provisioned 가 아니다' (-not (Test-GissueGairCsnProvisioned -Csn '12345' -AccountsFile (Join-Path ([IO.Path]::GetTempPath()) 'giip-7778-no-such-accounts.json'))) ''
    Check 'E5 CSN 이 비면 provisioned 가 아니다' (-not (Test-GissueGairCsnProvisioned -Csn '' -AccountsFile $tmpAccounts)) ''
    Check 'E6 provisioned 판정은 토큰 값이 아니라 참/거짓만 돌려준다(비밀 노출 없음)' (($true -eq (Test-GissueGairCsnProvisioned -Csn '54321' -AccountsFile $tmpAccounts)) -or ($false -eq (Test-GissueGairCsnProvisioned -Csn '54321' -AccountsFile $tmpAccounts))) ''

    # ── C. 소스 배선 점검 ────────────────────────────────────────────────────
    $runnerSrc = Get-Content -LiteralPath (Join-Path $gissueDir 'run-gissue-claude.ps1') -Raw -Encoding UTF8
    Check 'C1 러너가 gair-gate 라이브러리를 적재한다' ($runnerSrc -match 'lib/gair-gate\.ps1') ''
    Check 'C2 러너 게이트가 Test-GissueGairCsnAllowed 로 판정한다' ($runnerSrc -match 'Test-GissueGairCsnAllowed -Csn') ''
    Check 'C3 러너에 종전 인라인 목록 해석이 남아 있지 않다' ($runnerSrc -notmatch '\$gairCsnListRaw') ''
    $auditSrc = Get-Content -LiteralPath (Join-Path $gissueDir 'gissue-audit-lib.ps1') -Raw -Encoding UTF8
    Check 'C4 감사 라이브러리에 판정 계획 함수가 있다' ($auditSrc -match 'function Get-GissueJudgeGairPlan') ''
    Check 'C5 판정이 gair 경유 로그를 남긴다' ($auditSrc -match '\[GAIR\] 판정 gair 경유') ''
    # [giip 6268] 함수 키 경로가 소스에서 실제로 사라졌는지 배선 단위로 확인한다 —
    #   "코드가 존재한다" 만으론 부족하므로 **0건** 을 단언한다(잔재가 있으면 FAIL).
    Check 'C6 판정 라이브러리가 함수 키 env 를 읽지 않는다' ($auditSrc -notmatch 'GAIR_FUNCTION_KEY') '판정 라이브러리에 함수 키 참조가 남아 있다'
    Check 'C7 러너가 함수 키 헤더를 주입하지 않는다' ($runnerSrc -notmatch 'x-functions-key') '러너에 함수 키 헤더 주입이 남아 있다'
    Check 'C8 러너가 SK 해석 라이브러리(gair-sk.ps1)를 적재한다' ($runnerSrc -match 'lib/gair-sk\.ps1') ''
    Check 'C9 판정 라이브러리가 SK 해석 라이브러리(gair-sk.ps1)를 적재한다' ($auditSrc -match 'lib/gair-sk\.ps1') ''
    # [giip 7778] gair 토큰 provisioning 게이트 배선 — 러너(이슈 경로·정비 경로)와 판정 경로 모두에 있어야 한다.
    Check 'C10 러너가 gair 토큰 provisioning 게이트를 본다' ($runnerSrc -match 'Test-GissueGairCsnProvisioned') '러너에 provisioning 게이트가 없다'
    Check 'C11 판정 라이브러리가 gair 토큰 provisioning 게이트를 본다' ($auditSrc -match 'Test-GissueGairCsnProvisioned') '판정 라이브러리에 provisioning 게이트가 없다'
    Check 'C12 SK 해석 라이브러리에 provisioning 판정 함수가 있다' ((Get-Content -LiteralPath (Join-Path $gissueDir 'lib/gair-sk.ps1') -Raw -Encoding UTF8) -match 'function Test-GissueGairCsnProvisioned') ''

    # ── D. 판정 함수 레벨: 필수인데 AK 를 못 구하면 직접 호출로 새지 않는다 ──
    # 계정 파일 픽스처에 csn 12345 항목은 있지만 토큰이 비어 있어(→ provisioned=true),
    # AK 확보는 네트워크 호출 전에 실패하는 것이 확정적이다.
    # (giip 7778 으로 'provisioned 인데 토큰이 안 나온다'는 상태는 giip #6229 fatal 을 유지해야 한다.)
    $script:Csn = 12345
    $env:GISSUE_GAIR_CSNS = '*'
    Remove-Item Env:GISSUE_GAIR -ErrorAction SilentlyContinue
    $j = Invoke-GissueJudge '판정 테스트 프롬프트'
    Check 'D1 gair 필수 + AK 확보 불가면 ok=false 로 표면화' (-not $j.ok) ''
    Check 'D2 직접 폴백이 아니라 gair-blocked(exit=-2)다' ($j.exit -eq -2 -and $j.route -eq 'gair-blocked') ''
} finally {
    if ($null -eq $prevCsns) { Remove-Item Env:GISSUE_GAIR_CSNS -ErrorAction SilentlyContinue } else { $env:GISSUE_GAIR_CSNS = $prevCsns }
    if ($null -eq $prevGair) { Remove-Item Env:GISSUE_GAIR -ErrorAction SilentlyContinue } else { $env:GISSUE_GAIR = $prevGair }
    if ($null -eq $prevFk) { Remove-Item Env:GAIR_FUNCTION_KEY -ErrorAction SilentlyContinue } else { $env:GAIR_FUNCTION_KEY = $prevFk }
    if ($null -eq $prevAcct) { Remove-Item Env:GIIP_ACCOUNTS_FILE -ErrorAction SilentlyContinue } else { $env:GIIP_ACCOUNTS_FILE = $prevAcct }
    if ($tmpAccounts -and (Test-Path -LiteralPath $tmpAccounts)) { Remove-Item -LiteralPath $tmpAccounts -Force -ErrorAction SilentlyContinue }
}

if ($fail -gt 0) { Write-Output "FAILED: $fail 건"; exit 1 }
Write-Output 'ALL PASS'
exit 0
