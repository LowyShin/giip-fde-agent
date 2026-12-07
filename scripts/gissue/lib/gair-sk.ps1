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

# [giip 7778] 이 호스트에 해당 CSN 의 gair 토큰 자리가 **provisioning** 돼 있는가 만 판정한다(값은 읽지 않는다).
#
# 구분하는 이유: gair 호출 토큰은 CSN 의 SK 다. 계정 파일에 그 CSN 의 항목이 아예 없으면 이 호스트는
#   그 CSN 을 gair 로 부를 수 없다 — gair 단일 경로(giip #6229)로 판정하면 이슈가 100% 처리되지 않는다.
#   반대로 '항목은 있는데 토큰이 안 나온다'는 것은 provisioning 은 됐으나 토큰이 깨진 상태이므로
#   giip #6229 의 '폴백 없이 오류로 표면화'를 그대로 유지한다(필수 판정을 그대로 둔다).
#
# 실측 근거(giip 7778): 2026-11-24 gair 허용목록 '*' 확대로 이 조건이 빠졌고, 그 뒤 2주간
#   계정 파일에 등록되지 않은 여러 CSN 의 이슈가 내부 잡 기동 단계에서 전부 조용히 실패했다
#   (라이브 로그 'AK 파생 실패' 누적 25534건 — 이 호스트가 처리하는 CSN 14개 분량).
#
# 반환: $true(계정 파일에 해당 CSN 항목 존재) / $false(항목 없음·계정 파일 없음·파싱 실패).
function Test-GissueGairCsnProvisioned {
    param([string]$Csn, [string]$AccountsFile = '')
    if (-not $Csn) { return $false }
    if (-not $AccountsFile) { $AccountsFile = "$($env:GIIP_ACCOUNTS_FILE)" }
    if (-not $AccountsFile) { $AccountsFile = Join-Path $PSScriptRoot '..\..\..\slack-bot\.secrets\giip-accounts.json' }
    if (-not (Test-Path -LiteralPath $AccountsFile)) { return $false }
    try {
        $data = Get-Content -LiteralPath $AccountsFile -Raw -Encoding UTF8 | ConvertFrom-Json
        $entries = @()
        if ($data.channels) { $entries += @($data.channels.PSObject.Properties | ForEach-Object { $_.Value }) }
        if ($data.default) { $entries += $data.default }
        foreach ($e in $entries) {
            if ($e -and "$($e.csn)" -eq "$Csn") { return $true }
        }
    } catch { return $false }
    return $false
}
