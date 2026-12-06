# test-comment-model-tagging.ps1 — gissue 엔진이 쓰는 코멘트의 "사용 모델" 표기 회귀 테스트 (giip #5449)
#
# 왜 필요한가:
#   #5449 요구 — AI 엔진이 작성하는 모든 이슈 코멘트에 그 코멘트를 만든 실제 모델이 표기되어야 한다.
#   엔진(claude 프로세스)은 자기 모델을 알 수 없고 러너(호스트)만 안다 → 러너가 프롬프트 맨 앞에
#   [실행 모델] 라인을 주입해 엔진이 그 값을 코멘트에 적게 한다. 이 주입/표기가 어느 한 경로에서
#   조용히 빠지면 그 경로가 만든 코멘트는 모델 표기 없이 나간다(정적으로는 티가 안 나는 회귀).
#
# 고정하는 것 — run-gissue-claude.ps1 안의 "AI 엔진이 코멘트를 쓰는" 모든 경로:
#   [giip #6268] 엔진 경로가 gair 단독이 됐다 — 경로는 두 개뿐이다.
#   1) 엔진 실행(Invoke-GissueGairAttempt): [실행 모델] 라인을 프롬프트 앞에 붙여 gair 경유로 호출
#   2) CJK-QA 2차 판정(Test-GissueCjkContamination): 판정 결과 코멘트에 "사용 모델: <경유 표기>" 표기
#   또한 공통 블록(러너 프롬프트)이 "모든 코멘트에 사용 모델 표기" 지시를 담고 있는지.
#   음성 가드: 모델 라인을 붙이지 않은 원본 프롬프트 변수($PromptText)가 claude 로
#   직접 파이프되지 않는지(= 주입을 우회하는 호출이 새로 생기지 않았는지).
#
# 왜 소스 단언 방식인가:
#   위 함수들은 run-gissue-claude.ps1 안의 잡 스크립트블록($jobScript) 내부에 정의돼 있어 개별
#   dot-source 가 불가능하다. 엔진은 실제 `claude` 프로세스를 띄우므로 행위 테스트는 claude 스텁과
#   잡 블록 추출이 필요하다. 이 레포의 가드 테스트 관례(test-stale-code-guard.ps1 등과 동일)에 따라,
#   주입/표기 코드가 각 경로에 실재하는지를 소스 단언으로 고정해 "조용한 제거"를 막는다.
#
# 실행:
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts/gissue/tests/test-comment-model-tagging.ps1
# 종료코드: 0 = 전건 PASS, 1 = 1건 이상 FAIL

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'

$script:Pass = 0
$script:Fail = 0
function Assert-True($cond, $name, $detail = '') {
    if ($cond) { $script:Pass++; Write-Output "  PASS  $name" }
    else { $script:Fail++; Write-Output "  FAIL  $name$(if ($detail) { " — $detail" })" }
}

$runnerPath = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\run-gissue-claude.ps1')).Path
$src = Get-Content -LiteralPath $runnerPath -Raw

Write-Output '1. 엔진 실행 경로(gair 단독) — [실행 모델] 주입'
# [giip #6268] gair 는 모델을 고정하지 않는다 — 라우터가 정한다. 그래서 주입 문구는 경로 표기다.
Assert-True ($src.Contains('$modelLine = "[실행 모델]')) '1a 모델(경로) 라인 정의'
Assert-True ($src.Contains('[실행 모델] 이 세션은 gair')) '1a-2 gair 경유에 [실행 모델] 마커 주입'
Assert-True ($src.Contains('$gairPrompt = "$modelLine')) '1c 모델 라인을 프롬프트 앞에 결합'
Assert-True ($src.Contains('$gairPrompt | & claude')) '1d claude 호출이 모델(경로) 포함 프롬프트를 사용'
# 음성 가드 — MiniMax/직접 폴백 경로의 표기가 남아 있지 않다(giip #6268).
Assert-True (-not ($src.Contains('[실행 모델] 이 세션은 MiniMax'))) '1e MiniMax 경로 표기가 남아 있지 않다'
Assert-True (-not ($src.Contains('$fallbackPromptWithModel'))) '1f 직접 폴백 프롬프트가 남아 있지 않다'

Write-Output ''
Write-Output '2. CJK-QA 2차 판정 코멘트 — 판정 경로 표기 (giip #5449 갭 보완)'
Assert-True ($src.Contains("`$qaModelNote = 'gair 경유(모델 미고정 — gair 라우터가 선택)'")) '2a 판정 표기는 단일 출처($qaModelNote) — gair 경유 표기'
Assert-True ($src.Contains('사용 모델: $qaModelNote')) '2b 혼입 의심 코멘트 본문에 판정 모델 표기'
Assert-True (-not ($src.Contains('--model $qaJudgeModel'))) '2c 판정 호출이 모델을 고정하지 않는다(gair 라우터가 선택)'

Write-Output ''
Write-Output '3. 공통 블록(러너 프롬프트) — 모든 코멘트에 사용 모델 표기 지시'
Assert-True ($src -match '그 코멘트를 작성한 AI 모델') '3a 공통 블록이 코멘트 모델 표기를 지시'

Write-Output ''
Write-Output '4. 음성 가드 — 모델 미주입 원본 프롬프트가 claude 로 직접 파이프되지 않음'
Assert-True (-not ($src -match '\$PromptText\s*\|\s*&\s*claude')) '4a $PromptText 원본이 claude 로 직접 파이프되지 않음'
Assert-True (-not ($src -match '\$fallbackPrompt\s*\|\s*&\s*claude')) '4b 폴백 프롬프트 원본이 claude 로 직접 파이프되지 않음'

Write-Output ''
Write-Output "결과: PASS=$($script:Pass) FAIL=$($script:Fail)"
if ($script:Fail -gt 0) { exit 1 }
exit 0
