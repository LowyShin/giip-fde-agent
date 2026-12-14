# 판정류 직접 호출의 gair 경유 배선 검증 (CJK-QA 2차 판정 / 무처리(NO_ACTION) 판정 / 페이지 피드백 판정).
# [giip #6268] 엔진 경로가 gair 단독이 된 뒤의 계약 — 직접 claude 로 새는 경로가 없어야 한다.
# 실행: powershell -NoProfile -ExecutionPolicy Bypass -File scripts/gissue/tests/test-gair-judges.ps1
# 네트워크·실제 claude 호출 없음 — 러너는 잡 스코프 안에서만 정의되는 함수들이라 소스 배선 점검으로
# 확인하고(게이트 판정 테스트 test-gair-gate.ps1 의 배선 점검과 같은 방식), 페이지 피드백은 순수
# 경로 결정 함수(Resolve-PfaJudgeRoute)를 직접 검증한다.
$ErrorActionPreference = 'Stop'
$gissueDir = Split-Path -Parent $PSScriptRoot

$fail = 0
function Check($name, [bool]$ok, $detail) {
    if ($ok) { Write-Output "[PASS] $name" } else { $script:fail++; Write-Output "[FAIL] $name - $detail" }
}

$runner = Get-Content -LiteralPath (Join-Path $gissueDir 'run-gissue-claude.ps1') -Raw -Encoding UTF8

# ── A. 무처리(NO_ACTION) 판정 — Invoke-GissueGairAttempt ──────────────────────
Check 'A1 시도 함수가 gair 계획 인자(GairBaseUrl/GairToken)를 받는다' ($runner -match '\[string\]\$GairBaseUrl' -and $runner -match '\[string\]\$GairToken = ''' ) ''
Check 'A2 무처리 판정 gair 경유 로그가 있다' ($runner -match '\[GAIR\] 무처리 판정 gair 경유') ''
Check 'A3 시도 함수가 gair 단독 이름이다(Invoke-GissueGairAttempt)' ($runner -match 'function Invoke-GissueGairAttempt') ''
Check 'A4 엔진이 gair 계획으로 시도 함수를 1회 호출한다' (([regex]::Matches($runner, 'Invoke-GissueGairAttempt -PromptText')).Count -eq 1) "count=$(([regex]::Matches($runner, 'Invoke-GissueGairAttempt -PromptText')).Count)"
# [giip #6268] 직접 판정 호출이 남아 있으면 안 된다 — 판정은 같은 gair 계획 env 아래에서 돈다.
$judgeDirect = ([regex]::Matches($runner, 'judgePrompt \| & claude -p --tools="" --setting-sources="" --model')).Count
Check 'A5 직접 판정(--model 고정) 호출이 없다' ($judgeDirect -eq 0) "count=$judgeDirect"
$judgeGair = ([regex]::Matches($runner, 'judgePrompt \| & claude -p --tools="" --setting-sources="" ')).Count
Check 'A6 무처리 판정은 모델 미고정 gair 경유 호출이다' ($judgeGair -eq 1) "count=$judgeGair"

# ── B. CJK-QA 2차 판정 — Test-GissueCjkContamination ─────────────────────────
Check 'B1 CJK-QA 함수가 gair 계획 인자(GairBaseUrl/GairToken)를 받는다' ($runner -match 'function Test-GissueCjkContamination\([^)]*\$GairBaseUrl[^)]*\$GairToken') ''
Check 'B2 CJK-QA gair 경유 로그가 있다' ($runner -match '\[GAIR\] CJK-QA 판정 gair 경유') ''
Check 'B3 CJK-QA gair 계획 없으면 판정 생략으로 표면화한다' ($runner -match '\[GAIR\] CJK-QA 판정 gair 계획 없음') ''
Check 'B4 CJK-QA 호출부가 이슈 세션 계획을 넘긴다' ($runner -match 'Test-GissueCjkContamination .*?-GairToken \$issueGairToken') ''
Check 'B5 CJK-QA 코멘트 모델 표기가 경로 표기($qaModelNote)를 쓴다' ($runner -match '사용 모델: \$qaModelNote') ''
# 손상 가드 — 편집 전송 과정에서 키 대입문이 깨져 들어간 사고(2026-11-24, PR #557 사후 정정)의 재발 방지
Check 'B6 러너에 손상 토큰(<redacted>)이 없다' (-not $runner.Contains('<redacted>')) ''
# [giip #6268] 판정 2곳의 토큰 env 설정이 ANTHROPIC_AUTH_TOKEN 형식이다(SK 를 Bearer 로 보낸다).
Check 'B7 판정 2곳의 SK 토큰 env 설정이 SetEnvironmentVariable(ANTHROPIC_AUTH_TOKEN) 형태다' (([regex]::Matches($runner, [regex]::Escape("[Environment]::SetEnvironmentVariable('ANTHROPIC_AUTH_TOKEN'"))).Count -ge 2) ''
# EAP 가드 — 호출자가 전역 EAP=Stop 인 PS 5.1 에서는 git 의 무해한 stderr 경고가 NativeCommandError
# 종료 오류가 되어 CJK-QA 게이트가 무동작이 된다(giip #6229 후속, 호스트 실측). diff 수집 구간 가드 확인.
$cjkFnStart = $runner.IndexOf('function Test-GissueCjkContamination')
$cjkFnEnd = if ($cjkFnStart -ge 0) { $runner.IndexOf('# [giip #1558]', $cjkFnStart) } else { -1 }
$cjkFn = if ($cjkFnStart -ge 0 -and $cjkFnEnd -gt $cjkFnStart) { $runner.Substring($cjkFnStart, $cjkFnEnd - $cjkFnStart) } else { '' }
Check 'B8 CJK-QA diff 수집 구간이 EAP 가드(Continue + finally 복원)로 감싸져 있다' ($cjkFn -match [regex]::Escape("`$ErrorActionPreference = 'Continue'") -and $cjkFn -match [regex]::Escape('finally { $ErrorActionPreference = $prevEap }')) ''

# ── C. gair 단독 경로 계약 (giip #6268) ───────────────────────────────────────
#  ① 모든 claude -p 호출이 gair 계획 env 아래에 있는지 — 호출 3곳 전부 세어야 하고,
#     --model 을 붙이는 호출이 하나도 없어야 한다(모델은 gair 라우터가 정한다).
$claudeCalls = ([regex]::Matches($runner, '& claude -p')).Count
Check 'C1 러너의 claude -p 호출은 3곳(엔진 1 + 무처리 판정 1 + CJK-QA 1)이다' ($claudeCalls -eq 3) "count=$claudeCalls"
$modelCalls = ([regex]::Matches($runner, '& claude -p[^\r\n]*--model')).Count
Check 'C2 모델을 고정하는 claude 호출이 없다(모델 미고정)' ($modelCalls -eq 0) "count=$modelCalls"
#  ② 인증은 SK + CSN 만 — 함수 키 헤더 없음 · AK 파생 없음 · x-functions-key 없음.
Check 'C3 러너에 함수 키 헤더(x-functions-key/GAIR_FUNCTION_KEY)가 없다' (($runner -notmatch 'x-functions-key') -and ($runner -notmatch 'GAIR_FUNCTION_KEY')) ''
Check 'C4 러너가 AK 파생(get-ak.sh)을 호출하지 않는다' ($runner -notmatch 'get-ak\.sh') ''
Check 'C5 AK 파생 결과(AK) 를 gair 토큰으로 쓰지 않는다' ($runner -notmatch 'GairApiKey') ''
#  ③ MiniMax 직접 시도·Claude 직접 폴백이 코드에 남아 있지 않다.
Check 'C6 러너에 MiniMax 직접 시도 경로가 없다' (($runner -notmatch 'MiniMax 우선 시도') -and ($runner -notmatch 'Invoke-GissueMinimaxAttempt')) ''
Check 'C7 러너에 직접 폴백(claude 폴백) 경로가 없다' ($runner -notmatch 'claude 폴백') ''
Check 'C8 러너가 MINIMAX_API_KEY 를 읽지 않는다' ($runner -notmatch 'MINIMAX_API_KEY') ''
Check 'C9 엔진 plan 없음/실패가 직접 폴백 없이 오류로 표면화된다' (($runner -match 'gair 계획 없음') -and ($runner -match 'gair 시도 실패')) ''

# ── D. 페이지 피드백 판정 경로 결정 (순수 함수) ──────────────────────────────
. (Join-Path $gissueDir 'page-feedback-analyze.ps1')
$r1 = Resolve-PfaJudgeRoute $null
<<<<<<< HEAD
Check 'C1 계획 없으면 direct' ($r1.Route -eq 'direct') $r1.Route
$r2 = Resolve-PfaJudgeRoute @{ Active = $true; Required = $true; Csn = '47'; BaseUrl = 'https://example.invalid/api/gair'; Ak = 'AK-TEST'; CustomHeaders = 'x-fn: k' }
Check 'C2 계획 Active 면 gair(모델 미고정)' ($r2.Route -eq 'gair' -and $r2.BaseUrl -eq 'https://example.invalid/api/gair' -and $r2.ApiKey -eq 'AK-TEST' -and $r2.Model -eq '') ''
=======
Check 'D1 계획 없으면 direct' ($r1.Route -eq 'direct') $r1.Route
$r2 = Resolve-PfaJudgeRoute @{ Active = $true; Required = $true; Csn = '47'; BaseUrl = 'https://example.invalid/api/gair'; Ak = 'AK-TEST'; CustomHeaders = 'x-functions-key: FK' }
Check 'D2 계획 Active 면 gair(모델 미고정)' ($r2.Route -eq 'gair' -and $r2.BaseUrl -eq 'https://example.invalid/api/gair' -and $r2.ApiKey -eq 'AK-TEST' -and $r2.Model -eq '') ''
>>>>>>> d2011df (wip(gissue): preserve uncommitted gair-only engine work (giip 6328))
$r3 = Resolve-PfaJudgeRoute @{ Active = $false; Required = $true; Csn = '47'; BaseUrl = ''; Ak = ''; CustomHeaders = '' }
Check 'D3 계획 Required·비활성이면 blocked' ($r3.Route -eq 'blocked') $r3.Route
$r4 = Resolve-PfaJudgeRoute @{ Active = $false; Required = $false; Csn = '47'; BaseUrl = ''; Ak = ''; CustomHeaders = '' }
Check 'D4 계획 비활성·비필수면 direct' ($r4.Route -eq 'direct') $r4.Route
$pfa = Get-Content -LiteralPath (Join-Path $gissueDir 'page-feedback-analyze.ps1') -Raw -Encoding UTF8
Check 'D5 판정 호출이 계획을 받아 경로를 정한다' ($pfa -match 'Invoke-PfaClaude\(\[string\]\$SystemPrompt, \[string\]\$UserPrompt, \[string\]\$MiniMaxKey, \[int\]\$TimeoutSec = 150, \[hashtable\]\$GairPlan') ''
Check 'D6 진입점이 계획을 해석해 Ctx 로 넘긴다' ($pfa -match 'Get-PfaGairPlan' -and $pfa -match 'GairPlan = \$gairPlan') ''

if ($fail -gt 0) { Write-Output "FAILED: $fail 건"; exit 1 }
Write-Output 'ALL PASS'
exit 0
