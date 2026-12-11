# lib/ready-watch.ps1 — 짧은 간격 폴링 감지기(ready-watch)의 순수 판정 정본 (giip 8042)
#
# 배경: 시간별 스케줄러(:07)만으로는 새 READY 건이 최대 1시간 묵는다. 그렇다고 CSN마다
#   시간별 회차를 늘리면 큐·락·예산 규칙이 전부 흔들린다. 그래서 "발견"과 "처리"를 나눈다 —
#   이 감지기는 설정(csn-projects.json 의 CSN 항목 readyWatch)에서 대상 CSN과 간격을 읽어
#   짧은 간격으로 PENDING/READY 를 조회하고, 새 건만 러너의 -OnlyIsn 지정 실행으로 깨운다.
#   처리에 관한 판정(게이트)은 전부 러너 쪽(lib/only-isn.ps1)이 하며, 이 파일은
#   "무엇을 언제 깨울 것인가"만 판정한다(규칙 48 — 판정은 한 곳에만).
#
# ★ 공통 모듈 원칙: 이 파일과 watch-ready-issues.ps1 어디에도 특정 CSN 번호·이름을
#   하드코딩하지 않는다. 대상과 간격은 전부 설정에서 온다. 설정을 넣은 CSN만 감시되고,
#   설정이 없는 CSN은 종전 시간별 동작 그대로다.
#
# 판정 계약:
#   Get-ReadyWatchTargets      — 설정 객체에서 감시 대상 @{ Csn; IntervalMin } 목록을 뽑는다.
#   Test-ReadyWatchDue         — 상태의 lastPollUtc 와 간격으로 이번 틱에 조회할 차례인지 본다.
#   Select-ReadyWatchCandidates— 조회 행에서 이번에 트리거할 행만 남긴다.
#       남는 것: 상태가 PENDING/READY 이고, 응답 cSn 이 대상 CSN 과 일치하고,
#                자동 감지([OPS] 무소식) 제목이 아니고, 같은 상태로 이미 트리거한 적이 없는 행.
#       상태가 바뀐 행(PENDING→READY 등)은 다시 트리거한다 — SKIP 사유가 해소될 수 있는
#       유일한 신호가 상태 전이이기 때문이다(only-isn-ai-guide §4-3).
#   Get-ReadyWatchFailureAction— 연속 조회 실패가 임계에 닿았고 아직 알리지 않았으면 'notify'.
#       시작 단계 실패(SK 미등록 등)가 조용히 죽지 않게 하는 장치다(giip 7778 교훈).
#
# 상태 형식(호출부가 JSON 으로 저장/복원한다):
#   @{ csns = @{ '<csn>' = @{
#        lastPollUtc = '<ISO8601 UTC>'; consecutiveFailures = 0; opsNotified = $false;
#        opsIsn = 0;
#        triggered = @{ '<isn>' = @{ status = 'READY'; atUtc = '<ISO8601 UTC>'; result = 'RUN' } }
#   } } }

# [OPS] 자동 감지 제목 판정은 lib/only-isn.ps1 의 Test-GissueAutoOpsTitle 이 정본이다(규칙 48).
# 이미 로드돼 있지 않을 때만 같은 폴더의 정본을 읽는다.
if (-not (Get-Command Test-GissueAutoOpsTitle -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot 'only-isn.ps1')
}

# JSON 복원 결과(PSCustomObject)와 손으로 만든 해시테이블을 같은 모양으로 맞춘다.
# 속성이 없으면 $null 을 돌려준다(호출부가 기본값을 정한다).
function Get-ReadyWatchProp {
    param([AllowNull()]$Obj, [Parameter(Mandatory = $true)][string]$Name)
    if ($null -eq $Obj) { return $null }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($Name)) { return $Obj[$Name] }
        return $null
    }
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

# 설정(csn-projects.json 을 ConvertFrom-Json 한 객체)에서 감시 대상을 뽑는다.
# 대상 조건: CSN 항목의 readyWatch.enabled 가 true 이고 intervalMin 이 1 이상이며,
# CSN 항목 자체의 enabled 가 false 가 아니다(스케줄러 비활성 CSN은 감지기도 깨우지 않는다).
# 반환: @(@{ Csn = '<번호 문자열>'; IntervalMin = <int> }) — CSN 오름차순.
function Get-ReadyWatchTargets {
    param([AllowNull()]$Config)
    $targets = @()
    $csnMap = Get-ReadyWatchProp $Config 'csn'
    if ($null -eq $csnMap) { return $targets }
    $keys = @()
    if ($csnMap -is [System.Collections.IDictionary]) { $keys = @($csnMap.Keys) }
    else { $keys = @($csnMap.PSObject.Properties.Name) }
    foreach ($key in $keys) {
        $entry = Get-ReadyWatchProp $csnMap "$key"
        if ($null -eq $entry) { continue }
        $csnEnabled = Get-ReadyWatchProp $entry 'enabled'
        if ($null -ne $csnEnabled -and -not [bool]$csnEnabled) { continue }
        $watch = Get-ReadyWatchProp $entry 'readyWatch'
        if ($null -eq $watch) { continue }
        $watchEnabled = Get-ReadyWatchProp $watch 'enabled'
        if (-not [bool]$watchEnabled) { continue }
        $interval = Get-ReadyWatchProp $watch 'intervalMin'
        $intervalMin = 0
        if ($null -ne $interval) { [void][int]::TryParse("$interval", [ref]$intervalMin) }
        if ($intervalMin -lt 1) { continue }
        $targets += @{ Csn = "$key"; IntervalMin = $intervalMin }
    }
    return @($targets | Sort-Object { [int]$_.Csn })
}

# 이번 틱에 그 CSN을 조회할 차례인가. lastPollUtc 가 없으면(첫 실행) 무조건 차례다.
function Test-ReadyWatchDue {
    param([AllowNull()]$CsnState, [Parameter(Mandatory = $true)][int]$IntervalMin, [Parameter(Mandatory = $true)][datetime]$NowUtc)
    $last = Get-ReadyWatchProp $CsnState 'lastPollUtc'
    if (-not $last) { return $true }
    $lastTime = [datetime]::MinValue
    if (-not [datetime]::TryParse("$last", [ref]$lastTime)) { return $true }
    return ($NowUtc - $lastTime.ToUniversalTime()).TotalMinutes -ge $IntervalMin
}

# 조회 행 목록에서 이번에 -OnlyIsn 으로 깨울 행만 남긴다.
# $Triggered 는 상태의 triggered 맵('<isn>' → @{ status; ... })이다.
# $ExcludeTitles 는 정확 일치로 제외할 제목 목록이다(감지기 자신의 실패 에피소드 등 —
# 감지기가 자기 알림을 작업으로 깨우는 자기참조를 막는다).
function Select-ReadyWatchCandidates {
    param([AllowNull()][object[]]$Issues, [AllowNull()]$Triggered, [Parameter(Mandatory = $true)][string]$Csn, [string[]]$ExcludeTitles = @())
    $picked = @()
    foreach ($row in @($Issues)) {
        if ($null -eq $row) { continue }
        $status = "$(Get-ReadyWatchProp $row 'status')".Trim().ToUpperInvariant()
        if ($status -ne 'PENDING' -and $status -ne 'READY') { continue }
        $rowCsn = "$(Get-ReadyWatchProp $row 'cSn')"
        if ($rowCsn -and $rowCsn -ne $Csn) { continue }
        $title = "$(Get-ReadyWatchProp $row 'title')"
        if (Test-GissueAutoOpsTitle $title) { continue }
        if ($ExcludeTitles -contains $title.Trim()) { continue }
        $isn = "$(Get-ReadyWatchProp $row 'isn')"
        if ($isn -notmatch '^\d+$') { continue }
        $prev = Get-ReadyWatchProp $Triggered $isn
        if ($null -ne $prev) {
            $prevStatus = "$(Get-ReadyWatchProp $prev 'status')".Trim().ToUpperInvariant()
            if ($prevStatus -eq $status) { continue }
        }
        $picked += $row
    }
    return $picked
}

# 연속 실패 시 운영 알림을 낼 차례인가. 임계 도달 + 미통지일 때만 'notify'.
function Get-ReadyWatchFailureAction {
    param([Parameter(Mandatory = $true)][int]$ConsecutiveFailures, [Parameter(Mandatory = $true)][bool]$AlreadyNotified, [int]$Threshold = 3)
    if ($Threshold -lt 1) { $Threshold = 1 }
    if ($ConsecutiveFailures -ge $Threshold -and -not $AlreadyNotified) { return 'notify' }
    return 'none'
}
