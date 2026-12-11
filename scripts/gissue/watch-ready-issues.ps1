# watch-ready-issues.ps1 — 짧은 간격 폴링 감지기 본체 (giip 8042)
#
# 무엇을: csn-projects.json 의 CSN 항목에 readyWatch(enabled + intervalMin)가 설정된 CSN만,
#   설정 간격으로 PENDING/READY 이슈를 조회해 새 건을 러너의 -OnlyIsn 지정 실행으로 깨운다.
#   판정 정본은 lib/ready-watch.ps1(대상·기한·후보·실패 알림)와 lib/only-isn.ps1(러너 게이트)이며,
#   이 파일은 조회·기동·기록의 실행만 맡는다.
#
# 왜 별도 태스크인가: 감지기는 처리 본체(시간별 러너)와 같은 태스크에 끼우지 않는다
#   (hourly-issue-scheduler.md §16 과 같은 원칙 — 같은 장애에 같이 죽으면 아무도 모른다).
#   등록은 register-ready-watch-task.ps1(5분 반복 태스크)이 한다.
#
# 중복 방지 3중 구조:
#   1) 태스크 설정 MultipleInstances=IgnoreNew + 이 스크립트의 실행 락(수동 실행과의 경합 방지)
#   2) 상태 파일의 triggered 기록 — 같은 이슈를 같은 상태로 두 번 깨우지 않는다
#   3) 러너 게이트(IN_PROGRESS_ACTIVE 등) — 최종 방어선
#
# 시작 실패의 가시화(giip 7778 교훈): 조회 실패는 로그 + 종료코드 1 + 상태의 연속 실패
#   카운터로 남고, 임계(기본 3회 연속)에 닿으면 -OpsCsn 에 에피소드 이슈를 1건 등록한다
#   (lib/liveness-ops-issue.js 재사용 — 같은 제목의 열린 에피소드가 있으면 새로 만들지 않는다).
#   실패가 해소되면 에피소드에 회복 코멘트를 달고 DONE 으로 닫는다.
#
# 사용 (호스트의 정본 체크아웃에서):
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\gissue\watch-ready-issues.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\gissue\watch-ready-issues.ps1 -DryRun
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\gissue\watch-ready-issues.ps1 -OnlyCsn <csn>
#
# 종료코드: 전 CSN 정상 = 0, 어느 CSN 이든 이번 틱 조회 실패 = 1.
param(
    [string]$ConfigPath = '',
    [string]$LogDir = '',
    [string]$OpsCsn = '',
    [int]$FailureNotifyThreshold = 3,
    [string]$OnlyCsn = '',
    [switch]$DryRun
)

$ScriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if (-not $LogDir) { $LogDir = Join-Path $ScriptDir 'logs' }
if (-not $ConfigPath) { $ConfigPath = Join-Path $ScriptDir 'csn-projects.json' }
if (-not $OpsCsn) { $OpsCsn = "$($env:GISSUE_READY_WATCH_OPS_CSN)".Trim() }
$StatePath = Join-Path $LogDir 'ready-watch-state.json'
$LockPath = Join-Path $LogDir 'ready-watch.lock'
$OpsHelperPath = Join-Path (Join-Path $ScriptDir 'lib') 'liveness-ops-issue.js'
$EpisodeTitle = '[READY-WATCH] gissue 폴링 감지기 조회 실패 감지'

. (Join-Path (Join-Path $ScriptDir 'lib') 'ready-watch.ps1')

function Write-WatchLog {
    param([string]$Message)
    $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Write-Output $line
    try {
        $logFile = Join-Path $LogDir ('ready-watch-{0}.log' -f (Get-Date -Format 'yyyyMMdd'))
        Add-Content -LiteralPath $logFile -Value $line -Encoding UTF8
    } catch { }
}

# node 도구 호출 — stderr 리다이렉트를 하지 않는다(레포 공통 규칙). 성공/실패 모두
# stdout 의 JSON 한 줄로 판정한다(check-gissue-liveness.ps1 의 Invoke-OpsHelper 와 같은 방식).
function Invoke-NodeJson {
    param([Parameter(Mandatory = $true)][string]$Script, [string[]]$ToolArgs = @())
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $global:LASTEXITCODE = 0
        $out = & node $Script @ToolArgs
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $prev }
    $json = (@($out) -join "`n")
    $data = $null
    if ($json.Trim()) { try { $data = $json | ConvertFrom-Json } catch { $data = $null } }
    return [pscustomobject]@{ Code = $code; Data = $data; Raw = $json }
}

function Write-TempUtf8File {
    param([string]$Text, [string]$Prefix)
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('{0}_{1}.txt' -f $Prefix, [guid]::NewGuid().ToString('N'))
    [System.IO.File]::WriteAllText($tmp, $Text, (New-Object System.Text.UTF8Encoding $true))
    return $tmp
}

# ── 실행 락 ────────────────────────────────────────────────────────────────
if (-not (Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
if (Test-Path -LiteralPath $LockPath) {
    $lockAge = (Get-Date) - (Get-Item -LiteralPath $LockPath).LastWriteTime
    if ($lockAge.TotalMinutes -lt 150) {
        Write-WatchLog '[READY-WATCH] 이전 틱이 아직 실행 중입니다(락) — 이번 틱은 건너뜁니다.'
        return
    }
    Write-WatchLog '[READY-WATCH] 오래된 락(150분 초과)을 회수합니다.'
}
Set-Content -LiteralPath $LockPath -Value ("pid=$PID at={0}" -f (Get-Date -Format 'o')) -Encoding UTF8

$exitCode = 0
try {
    # ── 설정 ──────────────────────────────────────────────────────────────
    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        Write-WatchLog "[READY-WATCH][ERROR] 설정 파일이 없습니다: $ConfigPath"
        exit 1
    }
    try { $config = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch {
        Write-WatchLog "[READY-WATCH][ERROR] 설정 파일을 읽지 못했습니다: $($_.Exception.Message)"
        exit 1
    }
    $targets = @(Get-ReadyWatchTargets $config)
    if ($OnlyCsn) { $targets = @($targets | Where-Object { $_.Csn -eq $OnlyCsn }) }
    if ($targets.Count -eq 0) {
        Write-WatchLog '[READY-WATCH] 감시 대상 CSN이 없습니다(readyWatch 설정 없음) — 종전 시간별 동작만 유지됩니다.'
        return
    }

    # ── 상태 ──────────────────────────────────────────────────────────────
    $state = $null
    if (Test-Path -LiteralPath $StatePath) {
        try { $state = Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $state = $null }
    }
    if ($null -eq $state -or $null -eq $state.PSObject.Properties['csns']) {
        $state = [pscustomobject]@{ csns = [pscustomobject]@{} }
    }
    $nowUtc = (Get-Date).ToUniversalTime()

    foreach ($target in $targets) {
        $csn = $target.Csn
        $csnState = $state.csns.PSObject.Properties[$csn]
        $csnState = if ($csnState) { $csnState.Value } else { $null }
        if ($null -eq $csnState) {
            $csnState = [pscustomobject]@{ lastPollUtc = $null; consecutiveFailures = 0; opsNotified = $false; opsIsn = 0; triggered = [pscustomobject]@{} }
            $state.csns | Add-Member -NotePropertyName $csn -NotePropertyValue $csnState
        }
        if (-not (Test-ReadyWatchDue $csnState $target.IntervalMin $nowUtc)) { continue }
        $csnState.lastPollUtc = $nowUtc.ToString('o')

        # ── 조회 ──────────────────────────────────────────────────────────
        $listScript = Join-Path $ScriptDir 'list-issues.js'
        $res = Invoke-NodeJson -Script $listScript -ToolArgs @('--csn', $csn, '--status', 'PENDING,READY', '--json')
        $issues = $null
        if ($res.Code -eq 0 -and $null -ne $res.Data) { $issues = @($res.Data) }
        if ($null -eq $issues) {
            $csnState.consecutiveFailures = [int]$csnState.consecutiveFailures + 1
            $exitCode = 1
            Write-WatchLog "[READY-WATCH][ERROR] csn=$csn 조회 실패 $($csnState.consecutiveFailures)회 연속 (exit=$($res.Code)) — SK/AK 또는 네트워크를 확인하십시오. 원문: $($res.Raw.Trim())"
            $action = Get-ReadyWatchFailureAction -ConsecutiveFailures ([int]$csnState.consecutiveFailures) -AlreadyNotified ([bool]$csnState.opsNotified) -Threshold $FailureNotifyThreshold
            if ($action -eq 'notify') {
                if ($OpsCsn -match '^\d+$') {
                    $titleFile = Write-TempUtf8File -Text $EpisodeTitle -Prefix 'readywatch_title'
                    $found = Invoke-NodeJson -Script $OpsHelperPath -ToolArgs @('find', '--title-file', $titleFile, '--ops-csn', $OpsCsn)
                    if ($found.Data -and $found.Data.ok -and $found.Data.found -and $found.Data.isn) {
                        $csnState.opsIsn = [int]$found.Data.isn
                        $csnState.opsNotified = $true
                        Write-WatchLog "[READY-WATCH] csn=$csn 실패 에피소드가 이미 있습니다 (isn=$($csnState.opsIsn)) — 중복 등록하지 않습니다."
                    } else {
                        $body = "폴링 감지기(watch-ready-issues.ps1)가 csn=$csn 의 PENDING/READY 조회를 $($csnState.consecutiveFailures)회 연속 실패했습니다. 시작 단계(SK/AK 확보 또는 네트워크) 문제일 가능성이 높습니다 — 호스트의 감지기 로그(logs/ready-watch-*.log)를 확인하십시오. 조회가 회복되면 이 이슈는 감지기가 자동으로 닫습니다."
                        $bodyFile = Write-TempUtf8File -Text $body -Prefix 'readywatch_body'
                        $reg = Invoke-NodeJson -Script $OpsHelperPath -ToolArgs @('register', '--title-file', $titleFile, '--content-file', $bodyFile, '--csn', $OpsCsn)
                        if ($reg.Data -and $reg.Data.ok -and $reg.Data.isn) {
                            $csnState.opsIsn = [int]$reg.Data.isn
                            $csnState.opsNotified = $true
                            Write-WatchLog "[READY-WATCH] csn=$csn 실패 에피소드를 등록했습니다 (isn=$($csnState.opsIsn), opsCsn=$OpsCsn)."
                        } else {
                            Write-WatchLog "[READY-WATCH][ERROR] csn=$csn 실패 에피소드 등록도 실패했습니다: $($reg.Raw.Trim())"
                        }
                        Remove-Item -LiteralPath $bodyFile -Force -ErrorAction SilentlyContinue
                    }
                    Remove-Item -LiteralPath $titleFile -Force -ErrorAction SilentlyContinue
                } else {
                    Write-WatchLog "[READY-WATCH] csn=$csn 연속 실패가 임계에 닿았지만 -OpsCsn 미설정이라 이슈 등록은 건너뜁니다(로그와 종료코드로만 표면화)."
                    $csnState.opsNotified = $true
                }
            }
            continue
        }

        # ── 회복 처리 ─────────────────────────────────────────────────────
        if ([int]$csnState.consecutiveFailures -gt 0) {
            Write-WatchLog "[READY-WATCH] csn=$csn 조회가 회복됐습니다 (연속 실패 $($csnState.consecutiveFailures)회 종료)."
            if ([bool]$csnState.opsNotified -and [int]$csnState.opsIsn -gt 0 -and ($OpsCsn -match '^\d+$')) {
                $noteFile = Write-TempUtf8File -Text '폴링 감지기의 조회가 회복되어 이 에피소드를 닫습니다.' -Prefix 'readywatch_recover'
                [void](Invoke-NodeJson -Script $OpsHelperPath -ToolArgs @('comment', '--isn', "$($csnState.opsIsn)", '--csn', $OpsCsn, '--file', $noteFile))
                [void](Invoke-NodeJson -Script $OpsHelperPath -ToolArgs @('close', '--isn', "$($csnState.opsIsn)", '--csn', $OpsCsn, '--status', 'DONE'))
                Remove-Item -LiteralPath $noteFile -Force -ErrorAction SilentlyContinue
            }
            $csnState.consecutiveFailures = 0
            $csnState.opsNotified = $false
            $csnState.opsIsn = 0
        }

        # ── 후보 선정과 낡은 트리거 기록 정리 ─────────────────────────────
        $candidates = @(Select-ReadyWatchCandidates -Issues $issues -Triggered $csnState.triggered -Csn $csn -ExcludeTitles @($EpisodeTitle))
        $liveIsns = @{}
        foreach ($row in $issues) { $liveIsns["$(Get-ReadyWatchProp $row 'isn')"] = $true }
        foreach ($oldIsn in @($csnState.triggered.PSObject.Properties.Name)) {
            if (-not $liveIsns.ContainsKey($oldIsn)) { $csnState.triggered.PSObject.Properties.Remove($oldIsn) }
        }
        if ($candidates.Count -eq 0) {
            Write-WatchLog "[READY-WATCH] csn=$csn 새 처리 건 없음 (조회 $($issues.Count)건)."
            continue
        }

        # ── 건별 지정 실행 ────────────────────────────────────────────────
        $runner = Join-Path $ScriptDir 'run-gissue-claude.ps1'
        $engine = (Get-Command powershell -ErrorAction SilentlyContinue).Source
        if (-not $engine) { $engine = 'powershell' }
        foreach ($row in ($candidates | Sort-Object { [int](Get-ReadyWatchProp $_ 'isn') })) {
            $isn = "$(Get-ReadyWatchProp $row 'isn')"
            $status = "$(Get-ReadyWatchProp $row 'status')"
            if ($DryRun) {
                Write-WatchLog "[READY-WATCH][DRYRUN] csn=$csn isn=$isn status=$status — 지정 실행 대상입니다(실행하지 않음)."
                continue
            }
            Write-WatchLog "[READY-WATCH] csn=$csn isn=$isn status=$status — -OnlyIsn 지정 실행을 시작합니다."
            $prev = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try { $runOut = @(& $engine -NoProfile -ExecutionPolicy Bypass -File $runner -OnlyCsn $csn -OnlyIsn ([int]$isn)) }
            finally { $ErrorActionPreference = $prev }
            $result = 'UNKNOWN'
            foreach ($line in $runOut) {
                Write-WatchLog "[READY-WATCH][RUNNER] $line"
                if ("$line" -match '\[ONLYISN-SKIP\]\s+isn=\d+\s+reason=([A-Z_]+)') { $result = "SKIP:$($Matches[1])" }
                elseif ("$line" -match '\[ONLYISN\]\s+isn=\d+') { $result = 'RUN' }
            }
            if ($result -eq 'UNKNOWN') {
                Write-WatchLog "[READY-WATCH][WARN] csn=$csn isn=$isn 러너 출력에서 판정 표식을 찾지 못했습니다 — 재트리거 방지를 위해 트리거한 것으로 기록합니다. 러너 로그를 확인하십시오."
            }
            $entry = [pscustomobject]@{ status = $status; atUtc = (Get-Date).ToUniversalTime().ToString('o'); result = $result }
            if ($csnState.triggered.PSObject.Properties[$isn]) { $csnState.triggered.$isn = $entry }
            else { $csnState.triggered | Add-Member -NotePropertyName $isn -NotePropertyValue $entry }
            Write-WatchLog "[READY-WATCH] csn=$csn isn=$isn 결과=$result"
        }
    }

    # ── 상태 저장 ─────────────────────────────────────────────────────────
    try {
        $json = $state | ConvertTo-Json -Depth 8
        [System.IO.File]::WriteAllText($StatePath, $json, (New-Object System.Text.UTF8Encoding $true))
    } catch {
        Write-WatchLog "[READY-WATCH][ERROR] 상태 파일 저장 실패: $($_.Exception.Message)"
        $exitCode = 1
    }
} finally {
    Remove-Item -LiteralPath $LockPath -Force -ErrorAction SilentlyContinue
}
exit $exitCode
