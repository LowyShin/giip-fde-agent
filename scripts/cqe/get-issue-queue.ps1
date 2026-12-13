# get-issue-queue.ps1 — "처리할 건" 큐를 JSON 배열로 출력하는 큐 제공자 (giip 8042)
#
# 무엇을: check-ready-and-launch.ps1 이 호출하는 **기본 큐 제공자**다. 대상 CSN의 스케줄러
#   우선순위 큐를 조회해 표준출력에 JSON 배열(또는 빈 배열)만 남긴다. 진단은 표준에러로 보낸다.
#
# 왜 별도 파일인가 (giip 8042): "큐 판정 출처"를 주입 가능하게 하려고 분리했다.
#   · 기본 제공자 = 이 파일(giipfaw API 경유 list-issues.js). DB 직접접근이 없는 배포 대상에서
#     그대로 동작한다 — 정본 러너(run-gissue-claude.ps1)도 같은 list-issues.js --queue 를 쓴다.
#   · 호스트에서 DB 직접조회 큐를 쓰는 이식본 러너와 맞춰야 하는 배치는, 제공자 경로만
#     바꿔서(체크 스크립트 수정 없이) 같은 제공자 인터페이스로 끼워 넣는다.
#
# 계약(호출부 check-ready-and-launch.ps1 이 이 형태로 호출한다):
#   표준출력 : JSON 배열 (예: [{"isn":123,"status":"READY",...}]) — 비어 있으면 []
#   표준에러 : 진단 메시지
#   종료코드 : 0 = 조회 성공(빈 큐 포함) / 1 = 조회 실패
#
# 인증 분리(giip 8042): -TargetCsn 은 **조회 대상** CSN, -AuthCsn 은 **인증에 쓸 계정**의 CSN 이다.
#   둘이 같으면 list-issues.js 의 기본 동작과 같다(하위 호환). 다르면 sysadmin 계정의 SK 로
#   대상 CSN 을 조회한다 — 대상 CSN 전용 SK 가 호스트에 없어도 동작하게 하는 것이 목적이다.
#   AuthCsn 을 주지 않으면 대상과 같은 CSN 의 SK 를 쓴다(기존 호출과 동일).
param(
    [Parameter(Mandatory = $true)]
    [string]$TargetCsn,
    [string]$AuthCsn = '',
    [string]$RepoRoot = '',
    [string]$AccountsFile = '',
    [string]$ApiBase = ''
)

$ErrorActionPreference = 'Stop'

if ($TargetCsn -notmatch '^\d+$') {
    [Console]::Error.WriteLine("get-issue-queue: TargetCsn 이 숫자가 아닙니다: '$TargetCsn'")
    exit 1
}
if (-not $AuthCsn) { $AuthCsn = $TargetCsn }
if ($AuthCsn -notmatch '^\d+$') {
    [Console]::Error.WriteLine("get-issue-queue: AuthCsn 이 숫자가 아닙니다: '$AuthCsn'")
    exit 1
}

# list-issues.js 는 이 제공자와 **같은 저장소**에 있다(기본 제공자 = 정본 저장소 경로).
# RepoRoot 이 주어지면 그 쪽을 우선하고, 없으면 이 스크립트 위치 기준(정본 저장소)으로 간다.
$listCandidates = @()
if ($RepoRoot) { $listCandidates += (Join-Path $RepoRoot 'scripts/gissue/list-issues.js') }
$listCandidates += (Join-Path $PSScriptRoot '..' 'gissue' 'list-issues.js')
$listScript = $null
foreach ($c in $listCandidates) {
    if (Test-Path -LiteralPath $c) { $listScript = (Resolve-Path -LiteralPath $c).Path; break }
}
if (-not $listScript) {
    [Console]::Error.WriteLine("get-issue-queue: list-issues.js 를 찾을 수 없습니다 (확인한 경로: $($listCandidates -join ', '))")
    exit 1
}

$nodeArgs = @($listScript, '--csn', $TargetCsn, '--auth-csn', $AuthCsn, '--queue', '--json')
if ($AccountsFile) { $nodeArgs += @('--accounts-file', $AccountsFile) }
if ($ApiBase)      { $nodeArgs += @('--api-base', $ApiBase) }

# PS 5.1 native stderr 규칙(rule 63): stderr 를 표준출력과 섞지 않고 별도 파일로 받는다.
# 그래야 JSON 파싱이 오염되지 않는다(성공 시 stderr 는 비어 있다).
$errFile = Join-Path ([System.IO.Path]::GetTempPath()) ("gissue-queue-" + [guid]::NewGuid().ToString('N') + ".err")
$prev = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    $global:LASTEXITCODE = 0
    $out = & node @nodeArgs 2> $errFile
    $code = $LASTEXITCODE
} finally {
    $ErrorActionPreference = $prev
}
$err = ''
if (Test-Path -LiteralPath $errFile) {
    $err = (Get-Content -Raw -LiteralPath $errFile -ErrorAction SilentlyContinue)
    Remove-Item -LiteralPath $errFile -Force -ErrorAction SilentlyContinue
}

if ($code -ne 0) {
    $detail = ($err -replace '\s+', ' ').Trim()
    if (-not $detail) { $detail = "(stderr 없음)" }
    [Console]::Error.WriteLine("get-issue-queue: 큐 조회 실패 (exit=$code, target=$TargetCsn, auth=$AuthCsn): $detail")
    exit 1
}

$json = (@($out) -join "`n").Trim()
if (-not $json) { $json = '[]' }
# JSON 이 아닌 출력이면(예: 경고 문자열) 그대로 내보내지 않는다 — 호출부가 파싱 실패를 구분해야 한다.
try { $null = ($json | ConvertFrom-Json) } catch {
    [Console]::Error.WriteLine("get-issue-queue: 큐 출력이 JSON 이 아닙니다: $json")
    exit 1
}
Write-Output $json
exit 0
