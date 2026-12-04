# lib/gair-sk.ps1 — gair 호출 토큰(= 작업 CSN 의 SK) 해석 순수 함수 (giip 6268, 2026-11-25)
#
# 용도: gair(giipAiRouter) 호출의 인증 토큰으로 CSN 의 SK 를 그대로 쓴다. 엔진(run-gissue-claude.ps1 의
#   Get-GissueGairApiKey)과 판정(gissue-audit-lib.ps1 Resolve-GissueJudgeGairAk)이 같은 함수를 부른다.
# 처리: 계정 파일(slack-bot/.secrets/giip-accounts.json, env GIIP_ACCOUNTS_FILE 로 경로 지정 가능)의 channels/default 항목 중
#   csn 이 일치하는 첫 항목의 sk 를 돌려준다. 네트워크·get-ak.sh·AdminGetAK 를 부르지 않는다.
# 결과 저장: 없음(값을 반환만 한다). 소비처: gair 호출의 인증 토큰(x-api-key / Authorization: Bearer).
#
# 왜 AK 파생을 버렸는가(giip 6268, 2026-11-25 대조 프로브): 같은 요청을 SK 단독(A) 과 SK 파생 AK(B) 로 보냈을 때
#   A=200, B=503(Upstream API key not configured). gair 라우터는 SK 를 먼저 bySK 로 해석해 그 CSN 설정을
#   쓰지만, AK 는 토큰 주인의 소속 CSN 으로 풀려 키가 없는 CSN 설정을 읽는다(giip 6294).
#
# 비밀: 반환값은 SK 다. 호출부는 로그·오류·이슈에 쓰지 않는다(마스킹 경로를 함께 쓴다).
function Get-GissueGairSkForCsn {
    param([string]$Csn, [string]$AccountsFile = '')
    if (-not $Csn) { return '' }
    if (-not $AccountsFile) { $AccountsFile = "$($env:GIIP_ACCOUNTS_FILE)" }
    if (-not $AccountsFile) { $AccountsFile = Join-Path $PSScriptRoot '..\..\..\slack-bot\.secrets\giip-accounts.json' }
    if (-not (Test-Path -LiteralPath $AccountsFile)) { return '' }
    try {
        $data = Get-Content -LiteralPath $AccountsFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $entries = @()
        if ($data.channels) { $entries += @($data.channels.PSObject.Properties | ForEach-Object { $_.Value }) }
        if ($data.default) { $entries += $data.default }
        foreach ($e in $entries) {
            if ($e -and "$($e.csn)" -eq "$Csn" -and $e.sk) { return "$($e.sk)" }
        }
    } catch { return '' }
    return ''
}
