# worktree-safety.ps1 — worktree 안전 정리 공용 함수 모듈 (dot-source 전용, giip #2439)
#
# 왜 별도 파일인가 (giip #2440):
#   `Test-GissueWorktreeHasLink` / `Get-GissueRepoIntegritySnapshot` 이 `cleanup-worktrees.ps1` 과
#   `run-gissue-claude.ps1` 두 곳에 **복붙**돼 있어, 한쪽만 고쳐지는 사고가 이미 났다. 이 파일이
#   그 로직의 정본이고, 두 호출자는 여기를 dot-source 한다.
#
#     . (Join-Path $PSScriptRoot 'worktree-safety.ps1')
#
# 이 파일은 함수 정의만 한다 — 실행 시 부작용(파일 삭제·git 호출 등)이 전혀 없어야 한다.
# `.agent/rules/55_destructive_cleanup_incident_gate.md` 가 이 파일의 헌법이다.

# 이 모듈 자신의 디렉터리를 dot-source 시점에 고정한다.
# 주의: dot-source 된 파일 안의 **함수 본문**에서 `$PSScriptRoot` 를 읽으면 호출 시점의
# 스크립트(= 호출자 파일)의 디렉터리로 해석된다 — 모듈 자신의 위치가 아니다. 실제로 이
# 함정 때문에 `csn-projects.json` 을 호출자 폴더에서 찾아 "알려진 라이브 체크아웃 목록"이
# 통째로 비는 버그가 났다(2026-09-14 실측 검출). 그래서 dot-source 시점의 값을 변수에 박아둔다.
$script:GissueWorktreeSafetyDir = $PSScriptRoot
if (-not $script:GissueWorktreeSafetyDir) {
    $script:GissueWorktreeSafetyDir = Split-Path -Parent $MyInvocation.MyCommand.Path
}

# 낡은 코드 가드(giip #2471). 이 모듈은 장수 프로세스(run-gissue-claude.ps1)에 닷소싱되므로,
# 여기 담긴 삭제 판정은 그 프로세스가 죽을 때까지 갱신되지 않는다. Test-GissueCodeStale 은
# Initialize-GissueCodeFreshness 를 부른 프로세스에서만 참이 될 수 있고(= 단명 프로세스인
# cleanup-worktrees.ps1 에는 아무 영향이 없다), 그 외 모든 경우 fail-open 이다.
. (Join-Path $script:GissueWorktreeSafetyDir 'code-freshness.ps1')

# 머지판정 디스크 캐시(lib/gh-cache.ps1) — 프로세스를 넘어 성공한 머지 집합 조회를 공유한다.
# 이미 로드돼 있으면(호출자가 먼저 닷소싱했으면) 건너뛴다. 파일이 없어도 머지판정 자체는
# 기존 동작(gh 직접 조회) 그대로여야 하므로, 로드 실패가 이 모듈 전체를 죽이지 않게 감싼다.
if (-not (Get-Command Read-GissueMergedBranchDiskCache -ErrorAction SilentlyContinue)) {
    try {
        $ghCacheLibPath = Join-Path $script:GissueWorktreeSafetyDir 'lib\gh-cache.ps1'
        if (Test-Path -LiteralPath $ghCacheLibPath) { . $ghCacheLibPath }
    } catch {}
}

# 외부 호출 타임아웃(lib/bounded-process.ps1) — gh/git 호출 1회에 유한한 한도를 건다.
# 이미 로드돼 있으면 건너뛴다. 파일이 없어도 이 모듈 전체를 죽이지 않게 감싼다 —
# 헬퍼 미가동 시 아래 Invoke-GissueExternalCall 이 기존 직접 호출로 떨어진다.
if (-not (Get-Command Invoke-GissueBoundedProcess -ErrorAction SilentlyContinue)) {
    try {
        $boundedLibPath = Join-Path $script:GissueWorktreeSafetyDir 'lib\bounded-process.ps1'
        if (Test-Path -LiteralPath $boundedLibPath) { . $boundedLibPath }
    } catch {}
}

# ──────────────────────────────────────────────────────────────────────────────
# 외부 명령(gh/git) 1회 실행 — 유한한 타임아웃付き.
#   lib/bounded-process.ps1 의 Invoke-GissueBoundedProcess 가 로드돼 있으면 그걸 쓰고,
#   없으면(부분 체크아웃 등) 기존 직접 호출(`&`)로 떨어진다 — 타임아웃은 없지만
#   정리 자체는 종전대로 돈다. 반환 형태는 양쪽이 같다:
#   @{ Started; TimedOut; ExitCode; StdOut; StdErr }.
#   타임아웃은 호출처가 "실패"로 취급해 fail-closed 로 처리한다(삭제 금지·다음 항목 진행).
#   StdOut/StdErr 분리 규칙: 직접 호출 폴백은 stderr 를 ErrorRecord 로 구분한다.
#   한도는 -Kind 로 정한다(Gh 60초 / Git 30초, env 재정의는 lib 참조). 명시 -TimeoutSec 우선.
# ──────────────────────────────────────────────────────────────────────────────
function Invoke-GissueExternalCall {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [int]$TimeoutSec = 0,
        [ValidateSet('Gh', 'Git')][string]$Kind = 'Git'
    )
    # 한도 해석 — lib 의 resolver 가 있으면 그걸 쓰고, 없으면(부분 체크아웃) 기본값을 쓴다.
    # Gh 60초 / Git 30초. 명시 -TimeoutSec 가 있으면 그 값을 우선한다.
    if ($TimeoutSec -le 0) {
        if (Get-Command Resolve-GissueBoundedCallTimeoutSec -ErrorAction SilentlyContinue) {
            $TimeoutSec = Resolve-GissueBoundedCallTimeoutSec -Kind $Kind
        } elseif ($Kind -eq 'Gh') { $TimeoutSec = 60 } else { $TimeoutSec = 30 }
    }
    if (Get-Command Invoke-GissueBoundedProcess -ErrorAction SilentlyContinue) {
        return (Invoke-GissueBoundedProcess -FilePath $FilePath -ArgumentList $ArgumentList -TimeoutSec $TimeoutSec)
    }
    try {
        $out = & $FilePath @ArgumentList 2>&1
        $code = $LASTEXITCODE
        $std = @(); $err = @()
        foreach ($line in @($out)) {
            if ($line -is [System.Management.Automation.ErrorRecord]) { $err += "$line" } else { $std += "$line" }
        }
        return [pscustomobject]@{ Started = $true; TimedOut = $false; ExitCode = [int]$code; StdOut = ($std -join "`n"); StdErr = ($err -join "`n") }
    } catch {
        return [pscustomobject]@{ Started = $false; TimedOut = $false; ExitCode = -1; StdOut = ''; StdErr = "$($_.Exception.Message)" }
    }
}

# ---------------------------------------------------------------------------
# rule 55 §1-2 — 재귀삭제 전 심볼릭 링크/정션 선검사.
# 2026-09-09 사고(giip #2232): worktree 안의 `giipv3` 정션을 재귀삭제가 따라 들어가 진짜
# `giipprj/giipv3` 의 `.git` 과 `giipprj/giipdb` 전체를 삭제했다. 스캔 자체가 실패하면 **링크가
# 있다고 보수적으로 판정**해 자동삭제를 막는다("모르면 지우지 않는다").
#
# giip #2438(2026-09-14): 구현을 `Get-ChildItem -Recurse` 에서 **스택 기반 수동 순회**로 교체했다.
#   (a) reparse point 는 발견 즉시 결과로 기록하고 **그 안으로는 절대 들어가지 않는다** —
#       정션을 따라 들어가면 검사 자체가 라이브 `node_modules` 전체를 훑는다.
#   (b) `MaxLinks` 개를 찾는 즉시 순회를 중단한다(조기중단).
#   (c) 순회하는 김에 트리 안 **최신 수정시각**도 모은다(사용 중 worktree 보호용, 추가 순회 비용 없음).
#   실측(giipv3 DryRun, warm): 306.6초 -> 10.8초. 구현 근거는 rule 55 §1 참조.
# ---------------------------------------------------------------------------
# MAX_PATH(260자) 우회용 확장 경로 접두사 (giip #2449).
#
# 왜 필요한가: .NET Framework 기반 Windows PowerShell 5.1 의 `[System.IO.File]::GetAttributes` 는
# 260자를 넘는 경로에서 "Could not find a part of the path" 로 던진다. pnpm 스토어는 이 한계를
# 일상적으로 넘는다 — 실측(giip #2449): `giipv3\giip2173-tpartner` 의
# `node_modules\.pnpm\@fluentui+react-virtualizer_...\...\useVirtualizerScrollViewDynamicStyles.styles.js`
# 가 264~272자였다. 그 결과 아래 스캐너가 `ScanFailed=$true` 를 돌려주고, 그건 보수적으로
# "링크 있음"으로 판정되어 **그 worktree 는 영구히 자동정리 대상에서 빠진다**. giip #2438 이 고친
# "정션 때문에 영원히 안 지워짐"과 같은 계열의 구조적 교착이며, 이쪽은 원인이 경로 길이다.
#
# `\\?\` 접두사는 Win32 파서를 우회해 32767자까지 허용한다. 로컬 절대경로(`X:\...`)에만 붙이고,
# UNC/이미 접두사가 붙은 경로/상대경로는 그대로 둔다. 접두사는 조회에만 쓰고 **결과 문자열에는
# 남기지 않는다** — 호출자(정션 판정·삭제 경로)가 보는 경로 표기가 달라지면 안 되기 때문이다.
function ConvertTo-GissueExtendedPath([string]$p) {
    if (-not $p) { return $p }
    if ($p.StartsWith('\\?\') -or $p.StartsWith('\\.\')) { return $p }
    if ($p -match '^[A-Za-z]:\\') { return '\\?\' + $p }
    if ($p.StartsWith('\\')) { return '\\?\UNC\' + $p.Substring(2) }
    return $p
}

function Get-GissueWorktreeLinkScan {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$MaxLinks = 1
    )
    $links = New-Object System.Collections.ArrayList
    $scanFailed = $false
    $newest = [datetime]::MinValue
    if (-not (Test-Path -LiteralPath $Path)) {
        return [pscustomobject]@{ Links = @(); ScanFailed = $true; Truncated = $false; NewestWriteUtc = $null }
    }
    $stack = New-Object System.Collections.Stack
    $stack.Push($Path)
    while ($stack.Count -gt 0) {
        if ($links.Count -ge $MaxLinks) { break }
        $dir = $stack.Pop()
        $entries = $null
        try {
            $entries = [System.IO.Directory]::EnumerateFileSystemEntries($dir)
        } catch {
            # 1차 실패 원인이 경로 길이일 수 있다 — 확장 경로로 한 번만 재시도한다(giip #2449).
            try {
                $entries = [System.IO.Directory]::EnumerateFileSystemEntries((ConvertTo-GissueExtendedPath $dir))
            } catch {
                # 접근 거부 등 — 안전 쪽으로(링크가 있다고 볼 수 있게) 실패를 표시한다.
                $scanFailed = $true
                continue
            }
        }
        foreach ($entry in $entries) {
            # 확장 경로로 열거하면 항목 경로에도 `\\?\` 가 붙어 나온다 — 판정·기록은 항상 원래
            # 표기로 하고, 접두사는 파일시스템 조회 순간에만 쓴다.
            $entryPlain = if ($entry.StartsWith('\\?\UNC\')) { '\\' + $entry.Substring(8) }
                          elseif ($entry.StartsWith('\\?\')) { $entry.Substring(4) }
                          else { $entry }
            $attr = $null
            try { $attr = [System.IO.File]::GetAttributes($entryPlain) } catch {
                try { $attr = [System.IO.File]::GetAttributes((ConvertTo-GissueExtendedPath $entryPlain)) } catch { $scanFailed = $true; continue }
            }
            if ($attr -band [System.IO.FileAttributes]::ReparsePoint) {
                [void]$links.Add($entryPlain)
                if ($links.Count -ge $MaxLinks) { break }
                continue   # ★ 절대 안으로 들어가지 않는다(giip #2232 사고의 핵심 방어선이자 성능 개선점)
            }
            try {
                $wt = [System.IO.File]::GetLastWriteTimeUtc((ConvertTo-GissueExtendedPath $entryPlain))
                if ($wt -gt $newest) { $newest = $wt }
            } catch {}
            if ($attr -band [System.IO.FileAttributes]::Directory) { $stack.Push($entryPlain) }
        }
    }
    $newestOut = $null
    if ($newest -gt [datetime]::MinValue) { $newestOut = $newest }
    return [pscustomobject]@{
        Links          = @($links.ToArray())
        ScanFailed     = $scanFailed
        Truncated      = ($links.Count -ge $MaxLinks)
        NewestWriteUtc = $newestOut
    }
}

# rule 55 §1 의 불리언 게이트(기존 시그니처 호환). 스캔 자체가 실패하면 보수적으로 "링크 있음".
function Test-GissueWorktreeHasLink($path) {
    $scan = Get-GissueWorktreeLinkScan -Path $path -MaxLinks 1
    if ($scan.ScanFailed -and $scan.Links.Count -eq 0) { return $true }
    return ($scan.Links.Count -gt 0)
}

# 링크가 발견됐을 때 "무엇이 어디를 가리키는지"를 사람이 읽을 수 있게 돌려준다(보고용).
function Get-GissueWorktreeLinkDetail($path, [int]$Max = 10) {
    try {
        # 보고용이므로 최대 $Max 건만 — 전수 열거는 대형 worktree 에서 몇 분씩 걸린다.
        return @(Get-ChildItem -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.LinkType } | Select-Object -First $Max |
            ForEach-Object { "$($_.FullName) -> $($_.Target -join ',') [$($_.LinkType)]" })
    } catch {
        return @("(링크 스캔 실패: $($_.Exception.Message))")
    }
}

# ---------------------------------------------------------------------------
# rule 55 §3 — 인접 nested repo 무결성 스냅샷(.git 존재 / HEAD / origin remote).
# ---------------------------------------------------------------------------
function Get-GissueRepoIntegritySnapshot($paths) {
    $snap = @{}
    foreach ($p in $paths) {
        $pFull = try { (Resolve-Path -LiteralPath $p -ErrorAction Stop).Path } catch { $p }
        $gitPath = Join-Path $pFull '.git'
        $exists = Test-Path -LiteralPath $gitPath
        $head = $null; $remote = $null
        if ($exists) {
            # 유한한 타임아웃付き — git 이 멈추면 빈 값(판정 불가)으로 떨어진다(종전 실패와 동일).
            $headCall = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $pFull, 'rev-parse', 'HEAD') -Kind Git
            if (-not $headCall.TimedOut -and $headCall.ExitCode -eq 0) { $head = "$($headCall.StdOut)".Trim() }
            $remoteCall = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $pFull, 'remote', 'get-url', 'origin') -Kind Git
            if (-not $remoteCall.TimedOut -and $remoteCall.ExitCode -eq 0) { $remote = "$($remoteCall.StdOut)".Trim() }
        }
        $snap[$pFull] = @{ Exists = $exists; Head = "$head"; Remote = "$remote" }
    }
    return $snap
}

# 주어진 sha 가 그 레포 안의 **정상 커밋 객체**인지 확인한다.
# `git cat-file -t` 는 객체가 없거나 깨졌으면 실패하므로, "HEAD 가 가리키는 값이 실재하는
# 커밋인가"를 판별하는 가장 값싼 수단이다.
function Test-GissueGitObjectIsCommit([string]$RepoPath, [string]$Sha) {
    if ([string]::IsNullOrWhiteSpace($Sha)) { return $false }
    $call = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $RepoPath, 'cat-file', '-t', $Sha) -Kind Git
    if ($call.TimedOut -or $call.ExitCode -ne 0) { return $false }
    return ("$($call.StdOut)".Trim() -eq 'commit')
}

# ---------------------------------------------------------------------------
# 스냅샷 2개를 비교한다. 결과는 `Violations`(즉시 중단) 와 `Warnings`(기록만 하고 계속) 다.
#
# giip #2466 — 판정 의미를 "불변인가"에서 "손상됐는가"로 좁힌다:
#   구현은 `$a.Head -ne $b.Head` 하나로 위반을 선언했다. 즉 규칙 문구("`.git` 존재 여부와
#   `git remote -v`/`git rev-parse HEAD` 가 **정상인지**")와 달리 **불변인지**를 보고 있었다.
#   이 PC 는 여러 세션이 같은 체크아웃을 동시에 쓰므로(메모리
#   `feedback_concurrent_subagents_shared_giipv3_checkout`), 항목 하나 삭제에 10분씩 걸리는
#   대형 트리에서는 **다른 세션의 정상 커밋/pull 한 번에 전체 정리가 중단**됐다.
#   2026-09-14 giip #2449 실행에서 3회 발생(giipv3 HEAD 이동 / bcx-v2 45분 주기 자동커밋 /
#   giipdb `pull --ff-only`). 매번 reflog 로 사고 아님이 확인됐지만 그때마다 정리가 끊겨
#   13건 중 5건만 처리하고 4패스로 쪼개야 했다.
#
#   ⚠️ 완화가 아니다 — 아래는 **그대로 즉시 중단**이다(giip #2220/#2232 사고의 실제 증상):
#     - 인접 레포가 사후 스냅샷에서 사라짐
#     - `.git` 소실
#     - `origin` remote 변경
#     - `git rev-parse HEAD` 실패(직전에는 성공했는데 지금 못 읽음) — 저장소가 깨진 것이다
#     - HEAD 가 바뀌었는데 **새 HEAD 가 정상 커밋 객체가 아님**
#     - HEAD 가 바뀌었는데 **직전 HEAD 객체가 저장소에서 사라짐** — 같은 저장소가 아니라
#       디렉터리가 통째로 교체된 정황이다(정상 커밋/머지/pull 은 직전 커밋을 항상 남긴다)
#
#   WARN 으로 강등되는 것은 **단 하나** — 새 HEAD 도 직전 HEAD 도 정상 커밋 객체로 실재하는
#   경우다. 그건 다른 세션이 정상적으로 커밋/머지/pull 했다는 뜻이고, 저장소는 멀쩡하다.
# ---------------------------------------------------------------------------
function Compare-GissueRepoIntegrity($pre, $post) {
    $violations = @()
    $warnings = @()
    foreach ($k in $pre.Keys) {
        $a = $pre[$k]; $b = $post[$k]
        if ($null -eq $b) { $violations += "인접 레포 '$k' 가 사후 스냅샷에서 사라짐"; continue }
        if ($a.Exists -and (-not $b.Exists)) { $violations += "인접 레포 '$k' 의 .git 이 사라짐"; continue }
        if (-not ($a.Exists -and $b.Exists)) { continue }

        if ($a.Remote -and ($a.Remote -ne $b.Remote)) {
            $violations += "인접 레포 '$k' 의 origin remote 변경됨($($a.Remote) -> $($b.Remote))"
        }

        if (-not $a.Head) { continue }   # 직전에도 HEAD 를 못 읽었으면 비교할 기준이 없다
        if (-not $b.Head) {
            $violations += "인접 레포 '$k' 의 git rev-parse HEAD 가 실패함(직전에는 $($a.Head) 였음) — 저장소 손상"
            continue
        }
        if ($a.Head -eq $b.Head) { continue }

        $newIsCommit = Test-GissueGitObjectIsCommit -RepoPath $k -Sha $b.Head
        $oldSurvives = Test-GissueGitObjectIsCommit -RepoPath $k -Sha $a.Head
        if (-not $newIsCommit) {
            $violations += "인접 레포 '$k' 의 HEAD 가 $($a.Head) -> $($b.Head) 로 바뀌었는데 새 HEAD 가 정상 커밋 객체가 아님 — 저장소 손상"
        } elseif (-not $oldSurvives) {
            $violations += "인접 레포 '$k' 의 HEAD 가 $($a.Head) -> $($b.Head) 로 바뀌었고 직전 HEAD 객체가 저장소에서 사라짐 — 저장소가 교체된 정황"
        } else {
            $warnings += "인접 레포 '$k' 의 HEAD 가 이동함($($a.Head) -> $($b.Head)). 새 HEAD 와 직전 HEAD 모두 정상 커밋 객체로 실재함 = 다른 세션의 정상 커밋/머지/pull. 손상 아니므로 계속 진행한다(giip #2466)."
        }
    }
    return [pscustomobject]@{ Violations = @($violations); Warnings = @($warnings) }
}

# 하위호환 래퍼 — 위반 사유 문자열 배열만 돌려준다(빈 배열이면 정상).
# 호출자는 하나라도 나오면 **즉시 중단**해야 한다(rule 55 §3).
# 경고까지 보고 싶으면 `Compare-GissueRepoIntegrity` 를 직접 쓸 것.
function Compare-GissueRepoIntegritySnapshot($pre, $post) {
    return @((Compare-GissueRepoIntegrity $pre $post).Violations)
}

# ---------------------------------------------------------------------------
# worktree 의 `.git` 포인터 해석.
#
# `git worktree add` 로 만든 worktree 의 `.git` 은 **파일**이고 내용은 한 줄이다:
#     gitdir: <프로젝트 컨테이너>/<nested repo>/.git/worktrees/<name>
# (2026-09-14 실제 파일을 직접 열어 확인함 — 추측 아님.)
# `.git` 이 **디렉터리**면 그건 worktree 가 아니라 독립 클론이다.
# ---------------------------------------------------------------------------
function Get-GissueWorktreePointer([string]$WorktreePath) {
    $dotGit = Join-Path $WorktreePath '.git'
    if (-not (Test-Path -LiteralPath $dotGit)) { return $null }
    $item = Get-Item -LiteralPath $dotGit -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) { return $null }

    if ($item -is [System.IO.DirectoryInfo]) {
        # 독립 클론 — worktree 등록정보라는 개념 자체가 없다. 고아 판정 대상이 아니다.
        return [pscustomobject]@{
            WorktreePath = $WorktreePath
            Kind         = 'StandaloneClone'
            GitDir       = $item.FullName
            AdminExists  = $true
            OwnerRepo    = $WorktreePath
            Name         = Split-Path -Leaf $WorktreePath
        }
    }

    $first = $null
    try { $first = (Get-Content -LiteralPath $dotGit -TotalCount 1 -Encoding UTF8 -ErrorAction Stop) } catch {}
    $line = "$first".Trim()
    if ($line -notmatch '^gitdir:\s*(.+)$') {
        return [pscustomobject]@{
            WorktreePath = $WorktreePath
            Kind         = 'Unparsable'
            GitDir       = $null
            AdminExists  = $false
            OwnerRepo    = $null
            Name         = Split-Path -Leaf $WorktreePath
            Raw          = $line
        }
    }

    $gitDir = $Matches[1].Trim()
    # gitDir = <ownerRepo>/.git/worktrees/<name> → ownerRepo 는 3단계 위.
    $name      = Split-Path -Leaf $gitDir
    $wtRoot    = Split-Path -Parent $gitDir     # <ownerRepo>/.git/worktrees
    $ownerGit  = if ($wtRoot) { Split-Path -Parent $wtRoot } else { $null }   # <ownerRepo>/.git
    $ownerRepo = if ($ownerGit) { Split-Path -Parent $ownerGit } else { $null }

    return [pscustomobject]@{
        WorktreePath = $WorktreePath
        Kind         = 'Worktree'
        GitDir       = $gitDir
        AdminExists  = [bool](Test-Path -LiteralPath $gitDir)
        OwnerRepo    = $ownerRepo
        Name         = $name
    }
}

# 한 레포에 등록된 worktree 경로 집합(정규화된 소문자 전체경로).
function Get-GissueRegisteredWorktreePath([string]$RepoPath) {
    $set = New-Object 'System.Collections.Generic.HashSet[string]'
    if (-not $RepoPath -or -not (Test-Path -LiteralPath $RepoPath)) { return $set }
    $out = @(git -C $RepoPath worktree list --porcelain 2>$null)
    foreach ($line in $out) {
        if ("$line" -match '^worktree\s+(.+)$') {
            [void]$set.Add((ConvertTo-GissueComparablePath $Matches[1].Trim()))
        }
    }
    return $set
}

# 경로 비교용 정규화 — 구분자 통일 + 후행 구분자 제거 + 소문자.
function ConvertTo-GissueComparablePath([string]$p) {
    if (-not $p) { return '' }
    return ($p -replace '/', '\').TrimEnd('\').ToLowerInvariant()
}

# ---------------------------------------------------------------------------
# ScanRoot 안전 가드 (giip 2668 — giip 2660 DryRun 실측, giip 2220/2232 와 같은 계열의 사고 방지).
#
# 사고: -RemnantScan 에 **라이브 레포 루트**를 -ScanRoot 로 주면 그 레포의 .git/.agent/wiki/scripts 같은 정상 내부 디렉터리가
#   "`.git` 없는 2단 자식"이라는 이유로 삭제 후보가 된다(67건, -DryRun 없이 실행하면 라이브 저장소가 지워진다).
# 원인: 스캔은 ScanRoot 를 "레포들을 담는 상위 폴더"(<루트>/<레포>/<워크트리> 2단 구조)로 가정하는데, 그 가정을 문서화하지도 검증하지도 않았다.
#       훅 화이트리스트가 이 도구를 항상 허용하므로 훅으로도 걸러지지 않는다 — 도구 자신이 막아야 한다.
# 가드(원본 lowyworkenv PR 809 의 설계 중 이 저장소 구조에 필요한 부분):
#   G1. ScanRoot 자체가 git 레포/worktree(`.git` 보유)면 거부한다.
#   G2. ScanRoot 가 이 CSN 의 라이브 작업 폴더(csn-projects.json 의 workdir)와 같으면 거부한다.
#   G3. 관리 디렉터리(.git/.agent/.github/.githooks/.husky/.claude)는 후보에서 무조건 제외한다(idle 가드 같은 타이밍에 의존하지 않는다).
# 거부된 ScanRoot 는 경고를 남기고 건너뛴다(예외로 중단하지 않는다 — 다른 ScanRoot 의 정상 처리는 계속된다).
# ---------------------------------------------------------------------------
$script:GissueScanRootManagementDirNames = @('.git', '.agent', '.github', '.githooks', '.husky', '.claude')
$script:GissueProtectedBranches = @('dev', 'stg', 'main', 'master')

# ---------------------------------------------------------------------------
# giip 5175 — Claude Code 격리 worktree 계열(`.claude/worktrees/agent-*`) 전용 안전 게이트
#
# 이 계열은 지금까지 **무조건 제외**돼 어떤 자동 정리 경로에도 잡히지 않았다
# → 레포당 수십 개가 누적됐다(2026-11-13 실측: lowyworkenv `.claude/worktrees` 27건 +
# D:/temp/worktrees 60여 건). 원인은 코드 판단이 아니라 **문서·도구 동작**이었다 —
# "Claude Code 자체 세션 격리 메커니즘이라 완전히 별개 — 항상 제외" 라는 과거 서술이
# 이 계열을 어떤 정리 경로에서도 도달 불가로 만들었다.
#
# 이 계열은 일반 worktree 와 두 가지가 다르다. 그래서 **일반 경로와 다른 판정**을 붙인다.
#
#   ① 브랜치가 `worktree-agent-<id>` 처럼 **PR 이 없는 로컬 전용 브랜치**다.
#      `gh pr list --state merged` 게이트만으로는 전부 "미머지"로 남아 정리 대상이 0건이다.
#      (실측: lowyworkenv `.claude/worktrees/agent-*` 27건 중 머지된 PR 이 붙은 것은 8건뿐)
#      → "HEAD 커밋이 origin/main 의 조상인가"(= 이 worktree 에 고유한 커밋이 이미 main 에 반영됨)
#        판정을 **병행**한다. squash 머지 브랜치도 이 판정으로는 "조상"이 아니므로 PR 게이트와
#        서로를 보완한다(어느 쪽이든 fail-closed).
#
#   ② Claude Code 는 만든 worktree 마다 세션 권한(allow 목록)을 `.claude/settings.local.json` 에
#      기록한다. 이 파일의 미커밋 변경은 **격리 메커니즘의 부산물**이지 작업 산출물이 아니다.
#      (실측: lowyworkenv 27건 중 26건이 이 파일 하나 때문에 "미커밋 변경"으로 잡혔다)
#      → 이를 산출물로 취급하면 이 계열은 **영영 정리 대상이 0건**이 되어 원 문제가 그대로 남는다.
#      → 그래서 **이 파일만** dirty 판정에서 제외한다. 그 밖의 미커밋 변경은 어떤 경우에도
#        자동 삭제 금지(일반 경로와 동일 — rule 57 "❌ 미커밋 변경이 있는 worktree 삭제").
#
# ★ 위 ①② 는 **이 계열에만** 적용한다. 일반 worktree 경로는 손대지 않는다(surgical).
# ---------------------------------------------------------------------------
$script:GissueClaudeWorktreeInfrastructurePaths = @(
    '.claude/settings.local.json'
)
# 이 계열에 적용할 idle 하한(분). 일반 worktree(MinIdleMinutes 기본 120)보다 보수적으로 잡는다 —
# 라이브 서브에이전트가 오래 붙잡고 있는 경우를 보호하기 위함이다.
# (일반 경로의 idle 가드도 "실행 중 세션 보호"를 겸하지만, 이 계열은 격리 세션이 길게 붙잡고
#  있는 일이 잦아 하한을 올린다. 0 이면 하한을 적용하지 않는다 — 호출자가 명시적으로 끈 경우.)
$script:GissueClaudeWorktreeMinIdleMinutes = 240

function Get-GissueLiveWorkdirs {
    param([string]$MapFile = (Join-Path $PSScriptRoot 'csn-projects.json'))
    $out = @()
    try {
        if (Test-Path -LiteralPath $MapFile) {
            $raw = Get-Content -LiteralPath $MapFile -Raw -Encoding UTF8
            $doc = $raw | ConvertFrom-Json
            foreach ($prop in @($doc.csn.PSObject.Properties)) {
                $wd = "$($prop.Value.workdir)"
                if ($wd) { $out += $wd }
            }
        }
    } catch {}
    return @($out)
}

function ConvertTo-GissueNormalPath([string]$Path) {
    try { return ([System.IO.Path]::GetFullPath($Path)).TrimEnd('\', '/') } catch { return $Path.TrimEnd('\', '/') }
}

function Test-GissueScanRootSafe {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [string[]]$LiveWorkdir = $null
    )
    if ($null -eq $LiveWorkdir) { $LiveWorkdir = Get-GissueLiveWorkdirs }
    if (Test-Path -LiteralPath (Join-Path $Root '.git')) {
        return [pscustomobject]@{ Safe = $false; Reason = "ScanRoot 자체가 git 레포/worktree 입니다(.git 보유) — 그 안의 정상 디렉터리가 잔해로 오판되므로 거부" }
    }
    $rootN = ConvertTo-GissueNormalPath $Root
    foreach ($wd in @($LiveWorkdir)) {
        if (-not $wd) { continue }
        if ([string]::Equals($rootN, (ConvertTo-GissueNormalPath $wd), [System.StringComparison]::OrdinalIgnoreCase)) {
            return [pscustomobject]@{ Safe = $false; Reason = "ScanRoot 가 라이브 작업 폴더(csn-projects.json workdir=$wd)와 같습니다 — 거부" }
        }
    }
    return [pscustomobject]@{ Safe = $true; Reason = '' }
}

# ---------------------------------------------------------------------------
# 고아 worktree 탐지 — **파일시스템에서 출발**하는 경로 (giip #2439).
#
# 기존 정리 도구 2종은 전부 `git worktree list` 를 순회한다. 등록정보(`.git/worktrees/<name>`)가
# 사라진 디렉터리는 그 목록에 **아예 나타나지 않으므로**, 몇 번을 돌려도 영원히 회수되지 않는다
# (`git worktree prune` 도 방향이 반대다 — 디렉터리가 사라진 등록정보를 지우는 것).
# 그래서 여기서는 디스크를 먼저 훑고, 각 `.git` 의 `gitdir:` 포인터를 직접 열어 소속 레포를 알아낸
# 뒤, 그 레포의 `git worktree list` 에 없으면 고아로 분류한다.
#
# 반환 객체의 Status:
#   Registered       — 정상(등록정보 실재 + worktree list 에 있음). 기존 도구가 처리한다.
#   OrphanNoAdmin    — `.git/worktrees/<name>` 관리 디렉터리가 없음(등록정보 소실). 전형적 고아.
#   OrphanUnlisted   — 관리 디렉터리는 있으나 그 레포의 worktree list 에 없음.
#   StandaloneClone  — `.git` 이 디렉터리(독립 클론). 고아가 아니므로 자동삭제 대상 아님.
#   Unparsable       — `.git` 파일을 읽었으나 `gitdir:` 형식이 아님. 사람 확인.
# ---------------------------------------------------------------------------
function Get-GissueOrphanWorktree {
    param(
        [string[]]$ScanRoot = @('D:\temp\worktrees'),
        [int]$Depth = 3,
        [string[]]$LiveWorkdir = $null
    )

    $found = @()
    foreach ($root in $ScanRoot) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        $guard = Test-GissueScanRootSafe -Root $root -LiveWorkdir $LiveWorkdir
        if (-not $guard.Safe) { Write-Warning "[SCANROOT-GUARD] 거부: $root — $($guard.Reason)"; continue }
        $gitEntries = @(Get-ChildItem -LiteralPath $root -Recurse -Force -Depth $Depth -Filter '.git' -ErrorAction SilentlyContinue)
        foreach ($g in $gitEntries) {
            $parent = if ($g -is [System.IO.DirectoryInfo]) { $g.Parent.FullName } else { $g.Directory.FullName }
            $found += $parent
        }
    }
    $found = @($found | Select-Object -Unique)

    # 소속 레포별 worktree list 는 레포당 한 번만 조회해 캐시한다(레포 수보다 worktree 수가 훨씬 많다).
    $regCache = @{}

    $results = @()
    foreach ($wt in $found) {
        $ptr = Get-GissueWorktreePointer $wt
        if ($null -eq $ptr) { continue }

        $status = 'Registered'
        $reason = ''
        if ($ptr.Kind -eq 'StandaloneClone') {
            $status = 'StandaloneClone'
            $reason = '.git 이 디렉터리 — worktree 가 아니라 독립 클론'
        } elseif ($ptr.Kind -eq 'Unparsable') {
            $status = 'Unparsable'
            $reason = ".git 파일이 'gitdir:' 형식이 아님: $($ptr.Raw)"
        } elseif (-not $ptr.AdminExists) {
            $status = 'OrphanNoAdmin'
            $reason = "등록정보 없음 — $($ptr.GitDir) 가 실재하지 않음"
        } else {
            $owner = $ptr.OwnerRepo
            if (-not $regCache.ContainsKey($owner)) { $regCache[$owner] = Get-GissueRegisteredWorktreePath $owner }
            if (-not $regCache[$owner].Contains((ConvertTo-GissueComparablePath $wt))) {
                $status = 'OrphanUnlisted'
                $reason = "등록정보는 있으나 '$owner' 의 worktree list 에 없음"
            }
        }

        $lw = $null
        try { $lw = (Get-Item -LiteralPath $wt -Force -ErrorAction Stop).LastWriteTime } catch {}

        $results += [pscustomobject]@{
            Path          = $wt
            Status        = $status
            Reason        = $reason
            OwnerRepo     = $ptr.OwnerRepo
            RepoLabel     = if ($ptr.OwnerRepo) { Split-Path -Leaf $ptr.OwnerRepo } else { '(unknown)' }
            GitDir        = $ptr.GitDir
            LastWriteTime = $lw
        }
    }
    return @($results | Sort-Object RepoLabel, Path)
}

# ---------------------------------------------------------------------------
# `.git` 이 **아예 없는** 잔해 탐지 (giip #2449).
#
# `Get-GissueOrphanWorktree`(giip #2439)는 디스크에서 `.git` 을 가진 디렉터리를 모아 출발한다 —
# 즉 `.git` 자체가 사라진 디렉터리는 **정의상** 그 스캐너에 잡히지 않는다. 실측(2026-09-14):
# `D:\temp\worktrees` 아래에 그런 디렉터리가 13건 있었고, 그중 하나
# (`giipprj\isn1169-protocol-doc`)는 giip #2220 사고를 일으킨 바로 그 정션
# (`giipv3` -> 라이브 `giipprj\giipv3` 레포 루트)을 아직 품고 있었다.
#
# 판정 구조(ScanRoot 아래 2단계까지):
#   - 1단계 디렉터리가 `.git` 을 가지면 레포 체크아웃/worktree 다 → 여기서는 대상 아님(OrphanScan 담당).
#   - 1단계에 하위 디렉터리가 하나도 없으면(빈 폴더이거나 파일만 있음) 그 1단계 자체가 잔해다.
#   - 그렇지 않으면 2단계 자식 중 `.git` 없는 것들이 잔해다(1단계는 레포별 컨테이너 폴더).
# 삭제는 절대 하지 않는다 — 이 함수는 **분류만** 한다.
# ---------------------------------------------------------------------------
function Get-GissueNoGitRemnant {
    param(
        [string[]]$ScanRoot = @('D:\temp\worktrees'),
        [int]$MaxLinksPerItem = 10,
        [string[]]$LiveWorkdir = $null
    )
    $cands = New-Object System.Collections.ArrayList
    foreach ($root in $ScanRoot) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        # giip 2668 G1/G2: 라이브 레포 루트/작업 폴더를 ScanRoot 로 받으면 거부한다.
        $guard = Test-GissueScanRootSafe -Root $root -LiveWorkdir $LiveWorkdir
        if (-not $guard.Safe) { Write-Warning "[SCANROOT-GUARD] 거부: $root — $($guard.Reason)"; continue }
        foreach ($d1 in (Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue)) {
            # giip 2668 G3: 관리 디렉터리(.git/.agent/.github ...)는 후보에서 무조건 제외.
            if ($script:GissueScanRootManagementDirNames -contains $d1.Name) { continue }
            if (Test-Path -LiteralPath (Join-Path $d1.FullName '.git')) { continue }
            $kids = @(Get-ChildItem -LiteralPath $d1.FullName -Directory -Force -ErrorAction SilentlyContinue)
            if ($kids.Count -eq 0) { [void]$cands.Add($d1.FullName); continue }
            foreach ($k in $kids) {
                if ($script:GissueScanRootManagementDirNames -contains $k.Name) { continue }
                if (-not (Test-Path -LiteralPath (Join-Path $k.FullName '.git'))) { [void]$cands.Add($k.FullName) }
            }
        }
    }

    $results = @()
    foreach ($c in @($cands | Sort-Object -Unique)) {
        $lw = $null
        try { $lw = (Get-Item -LiteralPath $c -Force -ErrorAction Stop).LastWriteTime } catch {}
        $scan = Get-GissueWorktreeLinkScan -Path $c -MaxLinks $MaxLinksPerItem
        $linkDetail = @()
        foreach ($l in $scan.Links) {
            $t = $null; $lt = $null
            try {
                $it = Get-Item -LiteralPath $l -Force -ErrorAction Stop
                $t = (@($it.Target)[0]); $lt = "$($it.LinkType)"
            } catch { $t = "(대상 해석 실패: $($_.Exception.Message))" }
            $linkDetail += "$l -> $t [$lt]"
        }
        $topEntries = -1
        try { $topEntries = @(Get-ChildItem -LiteralPath $c -Force -ErrorAction SilentlyContinue).Count } catch {}
        $results += [pscustomobject]@{
            Path           = $c
            Status         = 'NoGit'
            LastWriteTime  = $lw
            NewestWriteUtc = $scan.NewestWriteUtc
            TopEntries     = $topEntries
            LinkCount      = $scan.Links.Count
            ScanFailed     = $scan.ScanFailed
            Links          = $scan.Links
            LinkDetail     = $linkDetail
            Scan           = $scan
        }
    }
    return @($results | Sort-Object Path)
}

# ---------------------------------------------------------------------------
# 레포 루트 직계 고아 후보 탐지 (giip #3590 — giip #2660 후속).
#
# 배경: 기존 Get-GissueOrphanWorktree 은 ScanRoot/.worktrees/ 하위만 스캔한다.
# 레포 루트 직계에 놓인 고아(예: giipv3/giipv3-isn2099)는 66시간 동안 아무도 치우지 못했다.
#
# 판정 조건:
#   - 디렉터리명 (?:isn|giip|issue|pr)-?(\d+) 매칭 → 이 숫자가 후보 isn
#   - .git 보유 레포이거나 관리 디렉터리(.git/.agent/.github/.githooks/.husky/.claude)면 제외
#   - git worktree list 미등록 (이 레포 또는 다른 레포 기준)
#   - mtime 24h 초과 (호출자가 지정, 기본값 24)
#
# 출력: Status='RootLevelOrphan' 인 후보 객체. 삭제 판정은 호출자가 rule 55 기준으로 내린다.
# giip API(issue DONE/부재)는 이 함수에서 호출하지 않는다 — 호출자가 별도 검증한다.
# ---------------------------------------------------------------------------
function Get-GissueRootLevelOrphanCandidates {
    param(
        [Parameter(Mandatory = $true)][string[]]$RepoRoots,
        [string[]]$ManagementDirNames = $null,
        [int]$MinAgeHours = 24,
        [string[]]$ProtectedPaths = @()
    )
    if ($null -eq $ManagementDirNames) {
        $ManagementDirNames = $script:GissueScanRootManagementDirNames
    }
    $cands = @()

    $protectNorm = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($p in @($ProtectedPaths)) {
        if ($p) {
            [void]$protectNorm.Add((ConvertTo-GissueComparablePath $p))
        }
    }

    $now = Get-Date

    foreach ($root in $RepoRoots) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        $rootFull = try { (Resolve-Path -LiteralPath $root -ErrorAction Stop).Path } catch { $root }

        foreach ($child in (Get-ChildItem -LiteralPath $rootFull -Directory -Force -ErrorAction SilentlyContinue)) {
            $childFull = $child.FullName
            $childNorm = ConvertTo-GissueComparablePath $childFull

            # (a) 보호 경로.
            if ($protectNorm.Contains($childNorm)) { continue }

            # (b) 관리 디렉터리 제외.
            if ($ManagementDirNames -contains $child.Name) { continue }

            # (c) .git 보유 레포 제외 — .git 이 디렉터리면 독립 클론(고아 아님).
            $dotGit = Join-Path $childFull '.git'
            if (Test-Path -LiteralPath $dotGit) {
                $gitItem = Get-Item -LiteralPath $dotGit -Force -ErrorAction SilentlyContinue
                if ($null -ne $gitItem -and $gitItem -is [System.IO.DirectoryInfo]) {
                    continue
                }
            }

            # (d) 이름 매칭: (?:isn|giip|issue|pr)-?(\d+)
            $isn = $null
            if ($child.Name -match '^(?:isn|giip|issue|pr)-?(\d+)$') {
                $isn = $Matches[1]
            } else {
                continue
            }

            # (e) mtime 체크.
            $ageOk = $true
            if ($MinAgeHours -gt 0) {
                try {
                    $lw = (Get-Item -LiteralPath $childFull -Force -ErrorAction Stop).LastWriteTime
                    $ageHours = ($now - $lw).TotalHours
                    if ($ageHours -lt $MinAgeHours) { $ageOk = $false }
                } catch { $ageOk = $false }
            }

            # (f) worktree 미등록 확인.
            # .git 파일(gitdir: 포인터)이 있으면 이 루트의 worktree list 에서 찾는다.
            # 없으면 알려진 모든 레포의 worktree list 를 순회한다.
            $registered = $false
            if (Test-Path -LiteralPath $dotGit) {
                $wtList = @(git -C $rootFull worktree list --porcelain 2>$null)
                foreach ($line in $wtList) {
                    if ("$line" -match '^worktree\s+(.+)$') {
                        $wtPath = $Matches[1].Trim()
                        if ((ConvertTo-GissueComparablePath $wtPath) -eq $childNorm) {
                            $registered = $true
                            break
                        }
                    }
                }
            } else {
                foreach ($repoPath in (Get-GissueAllProjectRepoPaths)) {
                    $wtList = @(git -C $repoPath worktree list --porcelain 2>$null)
                    foreach ($line in $wtList) {
                        if ("$line" -match '^worktree\s+(.+)$') {
                            $wtPath = $Matches[1].Trim()
                            if ((ConvertTo-GissueComparablePath $wtPath) -eq $childNorm) {
                                $registered = $true
                                break
                            }
                        }
                    }
                    if ($registered) { break }
                }
            }

            $lw = $null
            try { $lw = (Get-Item -LiteralPath $childFull -Force -ErrorAction Stop).LastWriteTime } catch {}
            $cands += [pscustomobject]@{
                Path          = $childFull
                Status        = 'RootLevelOrphan'
                RepoRoot      = $rootFull
                RepoLabel     = Split-Path -Leaf $rootFull
                Name          = $child.Name
                Isn           = $isn
                LastWriteTime = $lw
                AgeOk         = $ageOk
                Registered    = $registered
            }
        }
    }
    return @($cands | Sort-Object RepoLabel, Path)
}

# ---------------------------------------------------------------------------
# 경로 구분자 소실 탐지 (giip #2439 부수 버그).
#
# 실측: giipv3 에 `D:/tempworktreesgiipv3-kb-i18n-labels` 가 worktree 로 등록돼 있고 D: 루트에
# 실제 디렉터리까지 만들어져 있었다. 원인은 bash 에서 `D:\temp\worktrees\...` 를 **따옴표 없이**
# 넘겨 백슬래시가 이스케이프로 먹힌 것(`D:\t` → `D:t`). 그 증거로 giipv3 의 등록정보 이름 중
# `D-tempworktreesgiipv3-kb-i18n-aigiip-fde-local` 이 남아 있다 — git 이 구분자 없는 경로의
# basename 을 그대로 이름으로 삼고 `:` 만 `-` 로 치환한 형태다.
#
# 판정: 드라이브 문자(`X:`) 바로 뒤에 구분자가 없는 경로.  예) `D:tempworktrees...`, `D:/tempworktrees...`
# 후자는 `D:` + `tempworktrees`(구분자가 통째로 사라짐)라 basename 이 `temp`/`worktrees` 를 품는다.
# ---------------------------------------------------------------------------
function Test-GissueMalformedWorktreePath([string]$Path) {
    if (-not $Path) { return $false }
    $norm = $Path -replace '/', '\'
    # X:foo (드라이브 상대경로) — 정상적인 worktree 경로에서는 나올 수 없다.
    if ($norm -match '^[A-Za-z]:[^\\]') { return $true }
    # 구분자가 먹혀 'temp' 와 'worktrees' 가 한 세그먼트로 붙어버린 형태.
    $leaf = Split-Path -Leaf $norm
    if ($leaf -match '(?i)tempworktrees') { return $true }
    return $false
}

# ──────────────────────────────────────────────────────────────────────────────
# 3. 알려진 "라이브 체크아웃" 목록 (rule 55 §2-예외 조건 3)
# ──────────────────────────────────────────────────────────────────────────────
# 정션 대상이 "알려진 라이브 체크아웃의 node_modules" 인지 확인하기 위한 화이트리스트.
# 출처: `csn-projects.json` 의 workdir + 그 직계 자식 중 git 레포인 것(= 이 PC 가 실제로 다루는
# 프로젝트 체크아웃 전부). 호출자가 추가 루트를 넘길 수 있다(-ExtraLiveRoots).
$script:GissueLiveRootsCache = $null
function Get-GissueKnownLiveCheckoutRoots {
    param([string[]]$ExtraRoots = @())
    if ($null -eq $script:GissueLiveRootsCache) {
        $roots = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $cfgPath = Join-Path $script:GissueWorktreeSafetyDir 'csn-projects.json'
        $workdirs = @()
        if (Test-Path -LiteralPath $cfgPath) {
            try {
                $cfg = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
                foreach ($prop in $cfg.csn.PSObject.Properties) {
                    if ($prop.Value.workdir) { $workdirs += [string]$prop.Value.workdir }
                }
            } catch {}
        }
        foreach ($wd in $workdirs) {
            if (-not (Test-Path -LiteralPath $wd)) { continue }
            $wdFull = try { (Resolve-Path -LiteralPath $wd -ErrorAction Stop).Path } catch { $wd }
            [void]$roots.Add($wdFull.TrimEnd('\', '/'))
            try {
                foreach ($child in (Get-ChildItem -LiteralPath $wdFull -Directory -Force -ErrorAction SilentlyContinue)) {
                    if (Test-Path -LiteralPath (Join-Path $child.FullName '.git')) {
                        [void]$roots.Add($child.FullName.TrimEnd('\', '/'))
                    }
                }
            } catch {}
        }
        $script:GissueLiveRootsCache = $roots
    }
    $result = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $script:GissueLiveRootsCache) { [void]$result.Add($r) }
    foreach ($e in @($ExtraRoots)) {
        if (-not $e) { continue }
        if (-not (Test-Path -LiteralPath $e)) { continue }
        $eFull = try { (Resolve-Path -LiteralPath $e -ErrorAction Stop).Path } catch { $e }
        [void]$result.Add($eFull.TrimEnd('\', '/'))
        # 형제 레포(같은 부모 폴더를 공유하는 다른 nested repo)도 라이브 체크아웃이다.
        $parent = Split-Path -Path $eFull -Parent
        if ($parent -and (Test-Path -LiteralPath $parent)) {
            try {
                foreach ($sib in (Get-ChildItem -LiteralPath $parent -Directory -Force -ErrorAction SilentlyContinue)) {
                    if (Test-Path -LiteralPath (Join-Path $sib.FullName '.git')) {
                        [void]$result.Add($sib.FullName.TrimEnd('\', '/'))
                    }
                }
            } catch {}
        }
    }
    # HashSet 을 그냥 return 하면 PowerShell 파이프라인이 컬렉션을 **언롤**해 Object[] 로 바꿔
    # 버린다. 그러면 .Contains 가 배열의 대소문자 구분 비교가 되어 "...\projects\..." 와
    # "...\Projects\..." 를 다른 경로로 오판한다(2026-09-14 테스트에서 실측 검출).
    # 단항 콤마로 언롤을 막는다.
    return ,$result
}

# ──────────────────────────────────────────────────────────────────────────────
# 4. rule 55 §2-예외: node_modules 정션 한정 예외 (giip #2438, 오너 결정 2026-09-14)
# ──────────────────────────────────────────────────────────────────────────────
# 아래 3조건을 **전부** 만족할 때만 Eligible=$true. 하나라도 어긋나면 기존 rule 55 §2 그대로
# "제외하고 사람에게 보고"다. 이 경계를 코드에서 임의로 넓히지 말 것.
#   1) worktree 최상위의 `node_modules` 정션 1건만 존재하고,
#   2) 그 worktree 안 다른 어떤 경로에도 심볼릭 링크/정션이 없으며,
#   3) 그 정션의 대상이 알려진 라이브 체크아웃의 `node_modules` 일 것(대상 경로를 실제 해석해 확인).
function Get-GissueJunctionExemption {
    param(
        [Parameter(Mandatory = $true)][string]$WorktreePath,
        [string[]]$ExtraLiveRoots = @(),
        $Scan = $null   # 이미 MaxLinks>=2 로 스캔한 결과가 있으면 재스캔을 피한다(성능)
    )
    $fail = {
        param($reason)
        [pscustomobject]@{ Eligible = $false; Reason = $reason; JunctionPath = $null; TargetPath = $null; TargetRepoRoot = $null }
    }
    # 조건 1+2: 트리 전체에서 링크가 정확히 1건인지 확인한다(2건째를 찾는 즉시 중단).
    $scan = $Scan
    if ($null -eq $scan) { $scan = Get-GissueWorktreeLinkScan -Path $WorktreePath -MaxLinks 2 }
    if ($scan.ScanFailed) { return (& $fail '링크 스캔 실패(접근거부/경로길이 등) — 보수적으로 예외 미적용') }
    if ($scan.Links.Count -ne 1) {
        return (& $fail "링크가 1건이 아님(발견 $($scan.Links.Count)건$(if($scan.Truncated){'+'}else{''})) — rule 55 §2-예외 조건 1/2 불충족")
    }
    $link = $scan.Links[0]
    $linkParent = (Split-Path -Path $link -Parent).TrimEnd('\', '/')
    $wtFull = try { (Resolve-Path -LiteralPath $WorktreePath -ErrorAction Stop).Path } catch { $WorktreePath }
    if ($linkParent -ne $wtFull.TrimEnd('\', '/')) {
        return (& $fail "링크가 worktree 최상위가 아님($link) — 조건 1 불충족")
    }
    if ((Split-Path -Path $link -Leaf) -ine 'node_modules') {
        return (& $fail "최상위 링크 이름이 node_modules 가 아님($link) — 조건 1 불충족")
    }
    $item = $null
    try { $item = Get-Item -LiteralPath $link -Force -ErrorAction Stop } catch {
        return (& $fail "링크 조회 실패($link): $($_.Exception.Message)")
    }
    if ("$($item.LinkType)" -ine 'Junction') {
        return (& $fail "정션이 아님(LinkType=$($item.LinkType)) — 이 예외는 정션 한정이다")
    }
    # 조건 3: 대상 경로를 실제 해석해 확인한다.
    $target = @($item.Target)[0]
    if (-not $target) { return (& $fail '정션 대상 경로를 해석할 수 없음 — 조건 3 불충족') }
    $target = ([string]$target).TrimEnd('\', '/')
    if ((Split-Path -Path $target -Leaf) -ine 'node_modules') {
        return (& $fail "정션 대상이 node_modules 가 아님($target) — 조건 3 불충족")
    }
    $targetRepoRoot = (Split-Path -Path $target -Parent)
    if (-not $targetRepoRoot) { return (& $fail "정션 대상의 상위 레포 경로를 얻을 수 없음($target)") }
    $targetRepoRoot = $targetRepoRoot.TrimEnd('\', '/')
    $known = Get-GissueKnownLiveCheckoutRoots -ExtraRoots $ExtraLiveRoots
    if (-not $known.Contains($targetRepoRoot)) {
        return (& $fail "정션 대상의 상위($targetRepoRoot)가 알려진 라이브 체크아웃 목록에 없음 — 조건 3 불충족")
    }
    # 라이브 체크아웃은 `.git` 이 **디렉터리**다(worktree 는 `.git` 이 파일). 이 구분으로
    # "대상이 또 다른 worktree" 인 케이스를 배제한다.
    $targetGit = Join-Path $targetRepoRoot '.git'
    if (-not (Test-Path -LiteralPath $targetGit -PathType Container)) {
        return (& $fail "정션 대상의 상위($targetRepoRoot)가 주 체크아웃이 아님(.git 이 디렉터리가 아님) — 조건 3 불충족")
    }
    return [pscustomobject]@{
        Eligible       = $true
        Reason         = "rule 55 §2-예외 3조건 충족(최상위 node_modules 정션 1건, 다른 링크 없음, 대상=라이브 체크아웃 $targetRepoRoot)"
        JunctionPath   = $link
        TargetPath     = $target
        TargetRepoRoot = $targetRepoRoot
    }
}

# 정션 대상(라이브 체크아웃의 node_modules)이 건전한지 검증. 오너 결정의 "대상 경로 건전성 검증".
function Test-GissueJunctionTargetHealthy {
    param(
        [Parameter(Mandatory = $true)][string]$TargetPath,
        [Parameter(Mandatory = $true)][string]$TargetRepoRoot
    )
    if (-not (Test-Path -LiteralPath $TargetPath -PathType Container)) {
        return [pscustomobject]@{ Ok = $false; Detail = "대상 디렉터리 없음: $TargetPath" }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $TargetRepoRoot '.git'))) {
        return [pscustomobject]@{ Ok = $false; Detail = "대상 레포의 .git 없음: $TargetRepoRoot" }
    }
    $headCall = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $TargetRepoRoot, 'rev-parse', 'HEAD') -Kind Git
    if ($headCall.TimedOut -or $headCall.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace("$($headCall.StdOut)")) {
        $why = if ($headCall.TimedOut) { '시간 초과' } else { '실패' }
        return [pscustomobject]@{ Ok = $false; Detail = "대상 레포 rev-parse HEAD $why`: $TargetRepoRoot" }
    }
    $head = "$($headCall.StdOut)".Trim()
    $remoteCall = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $TargetRepoRoot, 'remote', 'get-url', 'origin') -Kind Git
    if ($remoteCall.TimedOut -or $remoteCall.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace("$($remoteCall.StdOut)")) {
        $why = if ($remoteCall.TimedOut) { '시간 초과' } else { '실패' }
        return [pscustomobject]@{ Ok = $false; Detail = "대상 레포 remote get-url origin $why`: $TargetRepoRoot" }
    }
    $remote = "$($remoteCall.StdOut)".Trim()
    $childCount = -1
    try { $childCount = @([System.IO.Directory]::EnumerateFileSystemEntries($TargetPath) | Select-Object -First 1).Count } catch {}
    return [pscustomobject]@{
        Ok     = $true
        Detail = "대상 살아있음: $TargetPath (비어있지않음=$($childCount -gt 0)) / repo=$TargetRepoRoot HEAD=$("$head".Trim()) origin=$("$remote".Trim())"
    }
}

# 정션 **자체만** 제거한다 — 대상을 절대 따라가지 않는다.
# Windows 에서 정션 자체만 지우는 정확한 수단은 `rmdir <junction>`(/s 없이) 또는
# `[System.IO.Directory]::Delete($path, $false)` 다. 둘 다 reparse point 만 제거하고 대상은 건드리지
# 않는다. 반대로 `Remove-Item -Recurse` / `rm -rf` 계열은 대상을 따라 들어갈 수 있어 **금지**다
# (giip #2220/#2232 사고의 실제 원인). 여기서는 .NET API 를 쓴다 — 셸 파싱을 거치지 않아 경로에
# 공백/특수문자가 있어도 안전하고, 재귀 플래그를 $false 로 명시하므로 의도가 코드에 고정된다.
function Remove-GissueJunctionOnly {
    param([Parameter(Mandatory = $true)][string]$JunctionPath)
    $attr = $null
    try { $attr = [System.IO.File]::GetAttributes($JunctionPath) } catch {
        return [pscustomobject]@{ Ok = $false; Detail = "속성 조회 실패: $($_.Exception.Message)" }
    }
    if (-not ($attr -band [System.IO.FileAttributes]::ReparsePoint)) {
        return [pscustomobject]@{ Ok = $false; Detail = "reparse point 가 아님 — 제거 거부(안전): $JunctionPath" }
    }
    if (-not ($attr -band [System.IO.FileAttributes]::Directory)) {
        return [pscustomobject]@{ Ok = $false; Detail = "디렉터리 정션이 아님 — 제거 거부(안전): $JunctionPath" }
    }
    try {
        [System.IO.Directory]::Delete($JunctionPath, $false)   # recursive=$false — 대상 미추적
    } catch {
        return [pscustomobject]@{ Ok = $false; Detail = "정션 제거 실패: $($_.Exception.Message)" }
    }
    if (Test-Path -LiteralPath $JunctionPath) {
        return [pscustomobject]@{ Ok = $false; Detail = "정션 제거 후에도 경로가 남아있음: $JunctionPath" }
    }
    return [pscustomobject]@{ Ok = $true; Detail = "정션만 제거됨(대상 미추적): $JunctionPath" }
}

# ──────────────────────────────────────────────────────────────────────────────
# 5. 머지판정 (giip #2440 원인 1) — squash-merge 컨벤션이라 ahead-count 를 쓰지 않는다
# ──────────────────────────────────────────────────────────────────────────────
# [106차 수정, 2026-11-13] 이 함수의 **반환값은 반드시 1개 객체**여야 한다.
#   `$Log` 스크립블록은 그 자체로 성공 스트림에 쓰는 구현(`Write-CleanupLog` 의 `Write-Output`)이
#   있어서, `& $Log "..."` 를 그대로 두면 로그 문자열이 반환값에 섞여
#   호출부의 `$merged.Branches` 접근이 `System.Object[]`(=문자열+객체 혼합) 배열로 뭉개진다.
#   실측(106차): 반환값 2개, 타입 `String, PSCustomObject` — 배열의 `.Branches` 는
#   멤버 열거로 잠깐 되지만, 로그가 하나라도 더 섞이거나 $merged 자체가 null 이 되면
#   아래 머지판정 게이트가 통째로 무너진다. 그래서 **모든 `& $Log` 호출에 `| Out-Null`** 를 붙인다.
$script:GissueMergedBranchCache = @{}
function Get-GissueMergedBranchSet {
    param([Parameter(Mandatory = $true)][string]$RepoPath, [scriptblock]$Log)
    $repoFull = try { (Resolve-Path -LiteralPath $RepoPath -ErrorAction Stop).Path } catch { $RepoPath }
    $key = $repoFull.ToLowerInvariant()
    if ($script:GissueMergedBranchCache.ContainsKey($key)) { return $script:GissueMergedBranchCache[$key] }
    $result = [pscustomobject]@{ Ok = $false; OwnerRepo = $null; Branches = (New-Object 'System.Collections.Generic.HashSet[string]') }
    $originUrl = $null
    $originCall = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $repoFull, 'remote', 'get-url', 'origin') -Kind Git
    if ($originCall.TimedOut) {
        if ($Log) { & $Log "머지판정 불가(git remote get-url origin 시간 초과): $repoFull" | Out-Null }
        $script:GissueMergedBranchCache[$key] = $result
        return $result
    }
    # ★ giip 6479(2026-11-27): **실패 유형을 구분한다** — 이전에는 아래 4가지가 전부
    #   "origin remote 없음" 이라는 **한 문구**로 뭉개졌다:
    #     (a) 외부 호출 자체가 **시작되지 못한** 경우(Start-Process 실패 등 · Started=$false)
    #     (b) git 이 실행됐지만 **비정상 종료**한 경우(ExitCode != 0)
    #     (c) git 이 성공(exit=0)했는데 **stdout 이 빈** 경우 = 진짜로 remote 가 없는 경우
    #     (d) 위와 무관한 그 밖의 비정상 stdout
    #   (a)/(b) 는 "remote 가 없다"는 사실과 무관한데도 같은 문구로 남았다 → 운영자가
    #   "origin 이 왜 사라졌지" 를 먼저 뒤지게 되는 **오진단**이 된다.
    #   실측(2026-11-27): 라이브 러너가 origin 이 **존재하는** 저장소에 대해
    #   "머지판정 불가(origin remote 없음)" 를 남기며 그 저장소의 worktree 정리를 통째로
    #   건너뛰었다(그날 8회 중 4회). 같은 시각에 0xE9(콘솔 모드 획득 실패) 예외가 함께
    #   기록돼 있어 (a) 경로였음이 확인된다.
    #   → 실패 유형별 **서로 다른 문구**로 남기고, git 의 stderr 를 함께 실어 진짜 원인을
    #     로그만으로 판별할 수 있게 한다. **판정 결과(Ok=false · 삭제 금지)는 그대로다** —
    #     어떤 실패 유형이든 fail-closed 를 유지한다(안전 판정 단일 소스 — rule 48).
    if (-not $originCall.Started) {
        # (a) 외부 호출이 시작조차 못 함 — "remote 없음"과는 무관한 환경/실행 실패.
        if ($Log) { & $Log "머지판정 불가(외부 호출 기동 실패 — git remote get-url origin 을 실행하지 못함): $repoFull — $($originCall.StdErr)" | Out-Null }
        $script:GissueMergedBranchCache[$key] = $result
        return $result
    }
    if ($originCall.ExitCode -ne 0) {
        # (b) git 이 실제로 실행됐고 비정상 종료 — stderr 가 진짜 원인을 말해 준다.
        if ($Log) { & $Log "머지판정 불가(git remote get-url origin 실패 · 종료코드 $($originCall.ExitCode)): $repoFull — $($originCall.StdErr)" | Out-Null }
        $script:GissueMergedBranchCache[$key] = $result
        return $result
    }
    if ($originCall.ExitCode -eq 0) { $originUrl = "$($originCall.StdOut)".Trim() }
    if (-not $originUrl) {
        # (c) git 이 성공했는데 출력이 비었다 = 진짜로 remote 가 없는 경우(유일하게 이 문구가 맞다).
        if ($Log) { & $Log "머지판정 불가(origin remote 없음): $repoFull" | Out-Null }
        $script:GissueMergedBranchCache[$key] = $result
        return $result
    }
    $ghOwnerRepo = $null
    if ("$originUrl" -match '[:/]([^/:]+)/([^/]+?)(\.git)?\s*$') { $ghOwnerRepo = "$($Matches[1])/$($Matches[2])" }
    if (-not $ghOwnerRepo) {
        if ($Log) { & $Log "머지판정 불가(origin URL 파싱 실패): $originUrl" | Out-Null }
        $script:GissueMergedBranchCache[$key] = $result
        return $result
    }
    # 디스크 캐시(lib/gh-cache.ps1) — TTL 안의 성공 조회가 있으면 gh 를 다시 부르지 않는다.
    # 캐시는 성공 결과만 담으므로 히트는 곧 Ok=$true 다. 미스·만료·손상·빈 집합 파일은
    # 조용히 gh 조회로 떨어진다(Read 가 빈 집합 파일을 $null 로 거른다).
    if (Get-Command Read-GissueMergedBranchDiskCache -ErrorAction SilentlyContinue) {
        $diskHit = Read-GissueMergedBranchDiskCache -OwnerRepo $ghOwnerRepo
        if ($diskHit) {
            foreach ($b in $diskHit.Branches) { [void]$result.Branches.Add($b) }
            $result.Ok = $true
            $result.OwnerRepo = $ghOwnerRepo
            if ($Log) { & $Log "[GH-CACHE] HIT $ghOwnerRepo ($($result.Branches.Count) branches, age $($diskHit.AgeMinutes)m)" | Out-Null }
            $script:GissueMergedBranchCache[$key] = $result
            return $result
        }
    }
    # giip #2220: gh 는 cwd 기준으로 owner/repo 를 추론한다 — 반드시 --repo 를 명시한다.
    # 유한한 타임아웃付き — gh 가 멈추면(2026-11-25 실측: 정리 단계 31분 침묵) Ok=$false 로
    # fail-closed 처리하고 다음 레포로 진행한다. 시간 한도(항목 경계 검사)는 호출
    # 자체가 길어지면 발동하지 않으므로, 호출 자체에 한도를 거는 것이 이 수정의 핵심이다.
    $ghTimeoutSec = if (Get-Command Resolve-GissueBoundedCallTimeoutSec -ErrorAction SilentlyContinue) { Resolve-GissueBoundedCallTimeoutSec -Kind Gh } else { 60 }
    $ghCall = Invoke-GissueExternalCall -FilePath 'gh' -ArgumentList @('pr', 'list', '--repo', $ghOwnerRepo, '--state', 'merged', '--json', 'headRefName', '--limit', '1000') -TimeoutSec $ghTimeoutSec -Kind Gh
    if ($ghCall.TimedOut) {
        if ($Log) { & $Log "WARN: gh pr list --state merged 시간 초과($ghOwnerRepo, ${ghTimeoutSec}초) — 이 레포는 전부 '미머지'로 보수적 처리" | Out-Null }
    } elseif ($ghCall.ExitCode -eq 0) {
        try {
            # 빈 stdout(`[]` 포함)은 빈 집합이 아니라 조회 실패로 취급한다 — 성공으로 보고
            # 캐시하면 빈 집합이 디스크에 남아 다음 조회부터 전부 '미머지'가 된다(2026-11-26 실측).
            # ConvertFrom-Json 은 빈 문자열에 던지므로 파싱 전에 가드한다.
            # ★ [PS 5.1 배열 함정, 2026-11-25 실측 — giip #6354] PowerShell 5.1 의 ConvertFrom-Json 은
            #   JSON 배열을 "요소 N개" 가 아니라 "배열 객체 1개" 로 파이프에 흘린다(PS 6+ 와 다르다).
            #   그래서 `@(<stdOut> | ConvertFrom-Json)` 은 **중첩 배열**(원소 1개 = Object[])이 되고,
            #   아래 `foreach ($p in ...)` 의 `$p` 가 배열이 된다 → `$p.headRefName` 이 **멤버 열거**로
            #   String[] 가 되고 → `HashSet<string>.Add(<String[]>)` 가 PS 의 배열→문자열 변환(공백 결합)
            #   으로 **브랜치 539개가 문자열 1개로 붕괴**한다(실측: `'feat/alpha fix/beta'`).
            #   결과적으로 `Contains(<브랜치>)` 가 항상 false → 전 worktree 가 '미머지' 로 오판되어
            #   정리 대상이 0건이 되고(무한 누적 재현), 머지목록 디스크 캐시도 같은 모양으로 오염되어
            #   매 회차 재생성된다. ⇒ 파이프라인을 @() 로 감싸지 말고 **변수에 직접 대입**한 뒤 순회한다.
            #     (같은 규칙을 pr-attribution-lib.ps1 이 이미 문서화해 쓰고 있다 — 그 주석을 따른다.)
            $parsed = $null
            if ("$($ghCall.StdOut)".Trim()) { $parsed = "$($ghCall.StdOut)" | ConvertFrom-Json }
            $branchNames = @()
            foreach ($p in @($parsed)) {
                if ($null -eq $p) { continue }
                # $p 가 아직 배열이면(중첩 잔여) 원소 단위로 펼친다 — 멤버 열거 함정 재발 방지.
                foreach ($q in @($p)) {
                    if ($null -eq $q) { continue }
                    $hn = $q.headRefName
                    if ($null -eq $hn) { continue }
                    if ($hn -is [System.Array]) { foreach ($h in $hn) { if ($h) { $branchNames += "$h" } } }
                    elseif ("$hn".Trim()) { $branchNames += "$hn" }
                }
            }
            foreach ($b in $branchNames) { [void]$result.Branches.Add($b) }
            if ($result.Branches.Count -eq 0) {
                if ($Log) { & $Log "WARN: gh pr list --state merged 결과가 비어 있음($ghOwnerRepo) — 빈 집합은 캐시하지 않고 '미머지'로 보수적 처리" | Out-Null }
            } else {
                $result.Ok = $true
                $result.OwnerRepo = $ghOwnerRepo
                # 성공한 조회만 디스크 캐시에 남긴다(실패를 캐시하면 fail-closed 가 fail-open 으로 뒤집힌다).
                # Write-GissueMergedBranchDiskCache 도 빈 집합 쓰기를 거부한다(이중 방어).
                if (Get-Command Write-GissueMergedBranchDiskCache -ErrorAction SilentlyContinue) {
                    Write-GissueMergedBranchDiskCache -OwnerRepo $ghOwnerRepo -Branches $result.Branches | Out-Null
                }
                if ($Log) { & $Log "머지된 PR 브랜치 $($result.Branches.Count)개 조회 완료($ghOwnerRepo)" | Out-Null }
            }
        } catch {
            if ($Log) { & $Log "WARN: gh pr list 결과 파싱 예외($ghOwnerRepo) — $($_.Exception.Message)" | Out-Null }
        }
    } else {
        $ghOut = (@($ghCall.StdOut, $ghCall.StdErr) | Where-Object { $_ }) -join "`n"
        if ($ghOut -match 'rate limit') {
            # 한도 초과는 별도 표식으로 남긴다 — 실측(2026-11-26): 종료코드 1, 빈 stdout,
            # stderr "GraphQL: API rate limit already exceeded for user ID ...".
            if ($Log) { & $Log "[GH-RATE-LIMIT] gh pr list --state merged 한도 초과($ghOwnerRepo) — $ghOut (이 레포는 전부 '미머지'로 보수적 처리)" | Out-Null }
        } else {
            if ($Log) { & $Log "WARN: gh pr list --state merged 실패($ghOwnerRepo) — $ghOut (이 레포는 전부 '미머지'로 보수적 처리)" | Out-Null }
        }
    }
    # 조회 실패 시 최후 수단: TTL이 지났어도 비어 있지 않은 마지막 유효 캐시를 임시로 쓴다.
    # 빈 캐시 파일은 Read 가 $null 로 거르므로 오염된 파일이 살아나지 않는다.
    if (-not $result.Ok -and (Get-Command Read-GissueMergedBranchDiskCache -ErrorAction SilentlyContinue)) {
        $staleHit = Read-GissueMergedBranchDiskCache -OwnerRepo $ghOwnerRepo -AllowStale
        if ($staleHit) {
            foreach ($b in $staleHit.Branches) { [void]$result.Branches.Add($b) }
            $result.Ok = $true
            $result.OwnerRepo = $ghOwnerRepo
            if ($Log) { & $Log "[GH-CACHE] STALE $ghOwnerRepo ($($result.Branches.Count) branches, age $($staleHit.AgeMinutes)m) — 조회 실패로 만료된 캐시를 임시 사용" | Out-Null }
        }
    }
    $script:GissueMergedBranchCache[$key] = $result
    return $result
}

# ──────────────────────────────────────────────────────────────────────────────
# 6. worktree 목록 파싱
# ──────────────────────────────────────────────────────────────────────────────
function Get-GissueWorktreeEntries {
    param([Parameter(Mandatory = $true)][string]$RepoPath, [scriptblock]$Log = $null)
    # 유한한 타임아웃付き — 목록 조회가 멈추면 빈 목록으로 돌려준다(이번 실행은 이 레포를
    # 건너뛰고 다음 레포로 진행한다. 다음 실행이 다시 시도한다).
    $wtCall = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $RepoPath, 'worktree', 'list', '--porcelain') -Kind Git
    if ($wtCall.TimedOut) {
        if ($Log) { & $Log "WARN: git worktree list 시간 초과 — 이 레포의 worktree 목록을 못 읽어 이번 실행은 건너뜀: $RepoPath" | Out-Null }
        return @()
    }
    if ($wtCall.ExitCode -ne 0) { return @() }
    $wtOut = @(("$($wtCall.StdOut)" -split "`r?`n") | Where-Object { $_ -ne '' })
    $entries = @()
    $cur = $null
    foreach ($line in $wtOut) {
        if ("$line" -match '^worktree\s+(.+)$') {
            if ($cur) { $entries += [pscustomobject]$cur }
            $cur = @{ Path = $Matches[1].Trim(); Branch = $null; Locked = $false; Detached = $false }
        } elseif ($cur -and "$line" -match '^branch\s+refs/heads/(.+)$') {
            $cur.Branch = $Matches[1].Trim()
        } elseif ($cur -and "$line" -match '^locked') {
            $cur.Locked = $true
        } elseif ($cur -and "$line" -match '^detached') {
            $cur.Detached = $true
        }
    }
    if ($cur) { $entries += [pscustomobject]$cur }
    return $entries
}

# ──────────────────────────────────────────────────────────────────────────────
# 6.5 "작업 중 세션" 활동 판정 (giip #2463)
# ──────────────────────────────────────────────────────────────────────────────
# giip #2440 이 넣은 idle 가드는 **worktree 트리 안 파일 mtime** 하나만 봤다. 그런데 세션이
# `git commit` / `git push` 를 하면 worktree 안의 **작업파일은 전혀 안 바뀐다** — 바뀌는 것은
# 주 저장소의 `.git/worktrees/<name>/` (index, HEAD, ORIG_HEAD, logs/HEAD, refs/) 쪽이다.
# 그래서 "12:00 에 파일 편집 → 13:00 에 커밋·push → CI/머지/이슈 코멘트 대기" 인 세션은
# 14:05 의 정리에서 트리 mtime 기준 125분 idle 로 계산되어 **작업 중인데도 삭제된다**.
# 이것이 giip #2445 세션이 당한 시나리오이고, #2440 수정 후에도 그대로 남아 있었다.
#
# 또 하나의 구멍(fail-open): 활동 시각을 못 구했을 때(`NewestWriteUtc=$null`, 스캔 실패,
# MaxLinks 로 조기중단되어 트리를 다 못 본 경우) 구현이 idle 가드를 **통째로 건너뛰어**
# 그대로 삭제로 진행했다. "모르면 지우지 않는다"(rule 55) 원칙과 정반대다.
#
# 이 함수는 두 출처를 합쳐 "마지막 활동 시각"을 구하고, 신뢰할 수 없으면 Determined=$false 를
# 돌려준다. 호출자는 Determined=$false 를 **삭제 금지**로 다뤄야 한다.
#   Sources: 'tree'(worktree 안 파일)  /  'gitadmin'(.git/worktrees/<name> 관리 디렉터리)
function Get-GissueWorktreeActivity {
    param(
        [Parameter(Mandatory = $true)][string]$WorktreePath,
        $Scan = $null   # Get-GissueWorktreeLinkScan 결과가 있으면 재사용(추가 순회 비용 0)
    )
    $treeUtc = $null; $treeReliable = $false
    $scan = $Scan
    if ($null -eq $scan) { $scan = Get-GissueWorktreeLinkScan -Path $WorktreePath -MaxLinks 2 }
    if ($scan) {
        $treeUtc = $scan.NewestWriteUtc
        # 스캔이 실패했거나 링크 상한으로 조기중단됐으면 트리 전체를 본 게 아니다 → 트리 시각은
        # "하한"일 뿐이므로 단독으로는 신뢰하지 않는다.
        $treeReliable = ($treeUtc -and (-not $scan.ScanFailed) -and (-not $scan.Truncated))
    }

    # ── git 관리 디렉터리(.git/worktrees/<name>) 최신 변경시각 ──
    # 여기 파일들은 커밋/체크아웃/스테이징/브랜치 이동 때마다 갱신된다. 디렉터리가 작아서
    # (수~수십 파일) 전수 순회해도 비용이 무시할 수준이다.
    $adminUtc = $null; $adminDir = $null
    $ptr = $null
    try { $ptr = Get-GissueWorktreePointer $WorktreePath } catch {}
    if ($ptr -and $ptr.Kind -eq 'Worktree' -and $ptr.AdminExists) {
        $adminDir = $ptr.GitDir
        $newest = [datetime]::MinValue
        $stack = New-Object System.Collections.Stack
        $stack.Push($adminDir)
        while ($stack.Count -gt 0) {
            $d = $stack.Pop()
            $entries = $null
            try { $entries = [System.IO.Directory]::EnumerateFileSystemEntries($d) } catch { continue }
            foreach ($entry in $entries) {
                $attr = $null
                try { $attr = [System.IO.File]::GetAttributes($entry) } catch { continue }
                if ($attr -band [System.IO.FileAttributes]::ReparsePoint) { continue }   # 링크는 따라가지 않는다
                # `*.lock` 은 git 명령이 잠깐 만들었다 지우는 파일이라 활동 근거가 아니다.
                if ([System.IO.Path]::GetExtension($entry) -ieq '.lock') { continue }
                try {
                    $wt = [System.IO.File]::GetLastWriteTimeUtc($entry)
                    if ($wt -gt $newest) { $newest = $wt }
                } catch {}
                if ($attr -band [System.IO.FileAttributes]::Directory) { $stack.Push($entry) }
            }
        }
        if ($newest -gt [datetime]::MinValue) { $adminUtc = $newest }
    }

    # 둘 중 **더 최근** 쪽을 채택한다(활동이 한쪽에만 남는 경우가 정상이다).
    $newestUtc = $null; $source = ''
    if ($treeUtc -and $adminUtc) {
        if ($treeUtc -ge $adminUtc) { $newestUtc = $treeUtc; $source = 'tree' } else { $newestUtc = $adminUtc; $source = 'gitadmin' }
    } elseif ($treeUtc) { $newestUtc = $treeUtc; $source = 'tree' }
    elseif ($adminUtc) { $newestUtc = $adminUtc; $source = 'gitadmin' }

    # 신뢰성: (a) 트리 스캔이 온전했거나 (b) git 관리 디렉터리 시각을 얻었으면 판정 가능.
    # 둘 다 아니면 "모름" → 호출자가 보수적으로 보류해야 한다.
    $determined = [bool]($treeReliable -or $adminUtc)
    $detail = "tree=$(if ($treeUtc) { $treeUtc.ToString('yyyy-MM-dd HH:mm:ss') } else { '(없음)' })" +
              "$(if ($scan -and $scan.ScanFailed) { '(스캔실패)' } elseif ($scan -and $scan.Truncated) { '(조기중단)' } else { '' })" +
              " / gitadmin=$(if ($adminUtc) { $adminUtc.ToString('yyyy-MM-dd HH:mm:ss') } else { '(없음)' })"

    return [pscustomobject]@{
        Determined = $determined
        NewestUtc  = $newestUtc
        Source     = $source
        TreeUtc    = $treeUtc
        GitAdminUtc = $adminUtc
        AdminDir   = $adminDir
        Detail     = $detail
    }
}

# idle 판정 — 순수 함수(부작용 없음). 회귀 테스트가 시각을 주입해 고정할 수 있게 분리한다.
# 반환: Idle=$true 여야만 삭제 후보로 넘어간다. 판정 불가는 **항상 Idle=$false**(fail-closed).
function Test-GissueWorktreeIdleEnough {
    param(
        # Mandatory 로 두지 않는다 — $null 이 들어오면 **에러가 아니라 보수적 보류**여야 한다.
        # Mandatory 면 $null 바인딩이 예외가 되고, 호출자의 try/catch 에 따라 가드 자체가
        # 건너뛰어질 수 있다(= fail-open 재현). 판정 불가는 항상 "지우지 않는다"로 수렴시킨다.
        $Activity = $null,
        [int]$MinIdleMinutes = 120,
        [datetime]$NowUtc = [datetime]::UtcNow
    )
    if ($MinIdleMinutes -le 0) {
        return [pscustomobject]@{ Idle = $true; IdleMinutes = $null; Reason = "idle 가드 비활성(MinIdleMinutes=$MinIdleMinutes)" }
    }
    if ($null -eq $Activity -or -not $Activity.Determined -or -not $Activity.NewestUtc) {
        $d = if ($Activity) { $Activity.Detail } else { '(활동정보 없음)' }
        return [pscustomobject]@{
            Idle = $false; IdleMinutes = $null
            Reason = "최근 활동 시각을 판정할 수 없음 — 보수적으로 보류(MinIdleMinutes=$MinIdleMinutes): $d"
        }
    }
    $idleMin = ($NowUtc - $Activity.NewestUtc).TotalMinutes
    if ($idleMin -lt $MinIdleMinutes) {
        return [pscustomobject]@{
            Idle = $false; IdleMinutes = $idleMin
            Reason = ("최근 {0:N0}분 전 활동({1}) — 사람/다른 세션이 작업 중일 수 있음, MinIdleMinutes={2} [{3}]" -f $idleMin, $Activity.Source, $MinIdleMinutes, $Activity.Detail)
        }
    }
    return [pscustomobject]@{
        Idle = $true; IdleMinutes = $idleMin
        Reason = ("마지막 활동 {0:N0}분 전({1}) — MinIdleMinutes={2} 초과" -f $idleMin, $Activity.Source, $MinIdleMinutes)
    }
}

# ──────────────────────────────────────────────────────────────────────────────
# 6.6 giip 5175 — "고유 커밋 없음"(조상) 판정 + dirty 경로 판정 2종
#    (giip 6401/6423: 조상 판정은 Claude Code 격리 계열 전용이 아니라 **모든 worktree** 에 병행된다)
# ──────────────────────────────────────────────────────────────────────────────

# (1) "이 worktree 에 고유한 커밋이 이미 main 에 반영되었는가" 판정 — fail-closed.
#
#     왜 필요한가: Claude Code 격리 worktree 의 브랜치는 `worktree-agent-<id>` 처럼
#     **PR 이 없는 로컬 전용 브랜치**가 많다. PR 머지 게이트(`gh pr list --state merged`)
#     만으로는 이 계열 전부가 "미머지"로 남아 정리 대상이 0건이 된다(= 무한 누적의 원인).
#
#     판정: worktree 의 HEAD 커밋 H 가 `origin/main` 의 **조상**(ancestor)이면
#       → 이 worktree 에 고유한 커밋이 main 에 이미 반영된 상태(내용 유실 없음) → 정리 후보.
#       → H 가 origin/main 에 없으면 아직 반영되지 않음 → 삭제 금지.
#     판정 불가(HEAD 를 못 읽음 · MainRef 없음 · git 실패)는 Determined=$false → 삭제 금지.
#
#     주의: squash 머지된 브랜치는 조상이 아니다 — 그래서 이 판정은 PR 게이트를 대체하지 않고
#     **병행**한다(어느 쪽이든 fail-closed 라 "조용히 삭제"는 없다).
function Test-GissueWorktreeContentInMain {
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [Parameter(Mandatory = $true)][string]$WorktreePath,
        [string]$MainRef = 'origin/main'
    )
    $headCall = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $WorktreePath, 'rev-parse', 'HEAD') -Kind Git
    $head = ("$($headCall.StdOut)".Trim())
    if ($headCall.TimedOut -or $headCall.ExitCode -ne 0 -or -not $head) {
        $why = if ($headCall.TimedOut) { '시간 초과' } else { '읽을 수 없음' }
        return [pscustomobject]@{ Determined = $false; InMain = $false; Head = $null
            Detail = "worktree HEAD 커밋을 읽을 수 없음($why) — 판정 불가(fail-closed)" }
    }
    # MainRef 자체가 없으면(미 fetch 등) 판정 불가 — "모르면 지우지 않는다"(rule 55).
    $refExists = $false
    $refCall = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $RepoPath, 'rev-parse', '--verify', '--quiet', $MainRef) -Kind Git
    $refExists = (-not $refCall.TimedOut -and $refCall.ExitCode -eq 0)
    if (-not $refExists) {
        $why = if ($refCall.TimedOut) { '시간 초과' } else { '없음(미 fetch 등)' }
        return [pscustomobject]@{ Determined = $false; InMain = $false; Head = $head
            Detail = "$MainRef ref $why — 판정 불가(fail-closed)" }
    }
    $isAncestor = $false
    $ancestorCall = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $RepoPath, 'merge-base', '--is-ancestor', $head, $MainRef) -Kind Git
    if ($ancestorCall.TimedOut) {
        return [pscustomobject]@{ Determined = $false; InMain = $false; Head = $head
            Detail = "merge-base --is-ancestor 시간 초과 — 판정 불가(fail-closed)" }
    }
    $isAncestor = ($ancestorCall.ExitCode -eq 0)
    if ($isAncestor) {
        return [pscustomobject]@{ Determined = $true; InMain = $true; Head = $head
            Detail = "HEAD $head 가 $MainRef 의 조상 — 이 worktree 에 고유한 커밋 없음(내용 유실 없음)" }
    }
    return [pscustomobject]@{ Determined = $true; InMain = $false; Head = $head
        Detail = "HEAD $head 가 $MainRef 에 없음 — 아직 main 에 반영되지 않음" }
}

# (2) worktree 의 미커밋 변경 경로 목록 — "基础设施 부산물"은 제외할 수 있게 한다.
#
#     $IgnorePaths 에 준 경로(슬래시 정규화 상대경로)는 결과에서 빠진다. 제외된 항목도
#     호출자가 로그에 남길 수 있도록 Ignored 로 함께 돌려준다(숨기지 않는다).
#     renames(`R  old -> new`)는 양쪽 경로를 모두 펼친다.
function Get-GissueWorktreeDirtyPaths {
    param(
        [Parameter(Mandatory = $true)][string]$WorktreePath,
        [string[]]$IgnorePaths = @()
    )
    $ignore = @{}
    foreach ($ip in @($IgnorePaths)) {
        if ($ip) { $ignore[(([string]$ip) -replace '\\', '/' ).TrimStart('/').ToLowerInvariant()] = $true }
    }
    $dirty = @(); $ignored = @()
    $out = @()
    # `-uall`(untracked-files=all): 미추적 **디렉터리**를 통째로(`?? .claude/`) 접지 않고
    # 개별 파일로 펼친다. 접으면 격리 산출물(`.claude/settings.local.json`) 하나가
    # "디렉터리 1개"로 뭉개져 경로 매칭이 통하지 않는다 → 이 계열이 영영 정리 대상 0건이 된다.
    # 유한한 타임아웃付き — 멈추면 TimedOut=$true 로 돌려주고 호출자가 판정 불가로 보류한다.
    $statusCall = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $WorktreePath, 'status', '--porcelain', '-uall') -Kind Git
    if ($statusCall.TimedOut) {
        return [pscustomobject]@{ Dirty = @(); Ignored = @(); TimedOut = $true }
    }
    if ($statusCall.ExitCode -eq 0) { $out = @(("$($statusCall.StdOut)" -split "`r?`n") | Where-Object { $_ -ne '' }) }
    foreach ($line in $out) {
        $s = [string]$line
        if (-not $s.Trim()) { continue }
        if ($s.Length -lt 4) { continue }
        $code = $s.Substring(0, 2)
        $rest = $s.Substring(3)
        $paths = @()
        if ($code -match 'R' -and $rest -match '^(.*?) -> (.*)$') { $paths = @($Matches[1], $Matches[2]) }
        else { $paths = @($rest) }
        foreach ($p in $paths) {
            $norm = (([string]$p) -replace '\\', '/').TrimStart('/').ToLowerInvariant()
            if ($ignore.ContainsKey($norm)) { $ignored += $p } else { $dirty += $p }
        }
    }
    return [pscustomobject]@{ Dirty = @($dirty); Ignored = @($ignored); TimedOut = $false }
}

# ──────────────────────────────────────────────────────────────────────────────
# 7. 단일 레포 정리 엔진 — 두 호출자가 **동일 정책**을 쓰게 하는 지점
# ──────────────────────────────────────────────────────────────────────────────
# 정책(= rule 55 + giip #2438 예외 + giip #2440 판정 수정):
#   - 주 worktree / locked / detached → 건드리지 않음
#   - `.claude\worktrees\` (Claude Code 격리 worktree) → **giip 5175 로 정책 변경**:
#     "무조건 제외" 를 폐기하고 일반 worktree 와 **동일한 가드**(머지확인 → 링크 선검사 →
#     idle 가드 → dirty 판정)를 태운다. 이 계열 전용으로 ① "HEAD 커밋이 origin/main 의 조상"
#     (= 고유 커밋 없음, 내용 유실 없음) 판정을 PR 머지 판정과 **병행**하고,
#     ② `.claude/settings.local.json`(격리 메커니즘 자체의 부산물)만 dirty 판정에서 제외한다.
#     그 밖의 미커밋 변경 · locked · detached · 미머지는 여전히 자동 삭제 금지다.
#   - **일반 worktree** → **giip 6401/6423 로 정책 변경**:
#     "고유 커밋 없음"(HEAD 가 origin/main 의 조상) 판정을 PR 머지 판정과 **병행**한다.
#     왜 필요한가: `gh pr list --state merged` 는 **PR 헤드 브랜치 이름**만 준다. PR 이 없거나
#     (로컬 전용 검증 브랜치) PR 헤드 이름과 worktree 의 **로컬 브랜치 이름**이 다르면 그 worktree 는
#     PR 게이트만으로는 **영영** '미머지' 로 남아 정리 대상이 0건이 된다 = 무한 누적의 잔류 경로
#     (실측 giip 6401, 2026-11-26: 이 레포 잔여 worktree 5건 **전부** HEAD 가 origin/main 의 조상인데도
#     5건 전부 MANUAL-REVIEW 였다).
#     ★ 하한선: 조상 판정은 **커밋된 내용**만 증명한다 — **미커밋 산출물은 증명에 포함되지 않는다**.
#     그래서 이 경로는 dirty 판정을 **엄격하게** 태운다(미커밋 1건이라도 있으면 ManualReview 보류).
#     PR 머지 게이트를 통과한 경로의 기존 동작(더티여도 진행)은 그대로 둔다 — surgical.
#   - 머지판정은 `gh pr list --state merged` 로만 한다(ahead-count 금지 — squash-merge 오판).
#     "워킹트리가 clean 하고 push 됐다"는 것만으로는 절대 삭제하지 않는다 — 세션은 push 이후에도
#     CI 대기·머지·이슈 코멘트·사양서 갱신을 계속한다(giip #2463). 머지된 PR + idle 가드 둘 다 통과해야 한다.
#   - dirty 는 **머지 확인된 경우에만** `--force` 로 진행(미머지 dirty 는 사람 작업이므로 절대 제외)
#   - idle 가드(giip #2440 신설 / #2463 강화): 트리 mtime **과** `.git/worktrees/<name>` mtime 중
#     더 최근 쪽으로 마지막 활동을 판정하고, 판정 불가면 삭제하지 않는다(fail-closed)
#   - 삭제 직전 링크 선검사 → 링크 있으면 rule 55 §2-예외 3조건 판정 → 불충족이면 ManualReview
#   - 예외 충족 시: 대상 사전 건전성 확인 → 정션만 제거 → 대상 사후 건전성 재확인 → worktree 제거
#   - 항목별 삭제 직후 인접 nested repo 무결성 재검증, 이상 시 즉시 전체 중단
#   - 시간 한도(타임박스): 이 레포 1건당 Resolve-GissueWorktreeCleanupBudgetSec(기본 180초,
#     env GISSUE_WORKTREE_CLEANUP_BUDGET_SEC 으로 덮어쓰기). 항목 사이에서 경과를 확인해
#     한도에 걸리면 멈추고 "시간 한도 도달 — 나머지는 다음 실행" 한 줄과 함께 정상 반환한다
#     (throw 하지 않는다 — 호출자는 다음 단계/잡으로 진행한다). 남은 항목은 다음 실행이
#     처리한다. 한 항목 안의 작업(링크 스캔·삭제)은 동기라 중간에 끊을 수 없어
#     한도는 항목 경계에서만 확인된다. 다만 외부 호출(gh/git)은 lib/bounded-process.ps1
#     경유로 1회마다 유한한 한도가 걸린다(Gh 기본 60초 / Git 기본 30초, env 재정의) —
#     호출이 멈추면 그 레포·항목만 fail-closed 로 건너뛰고 다음으로 진행하므로,
#     2026-11-25 실측(17:07 회차, gh 조회 안에서 31분 침묵) 같은 교착은 재발하지 않는다.
#     기본값 180초의 근거: 항목 1건당 수십 ms~1초 수준이면 100건 규모도 100초 안팎에
#     끝나고, 병목 시에도 한 단계가 러너를 3분 넘게 붙잡지 못하게 한다(RunTimeoutMin
#     105분·사후 스윕 반복당 예산 90초와 견줘도 한 단계의 최악 블로킹이 작게 묶인다).
#
# ★ 결과는 **`-ResultRef ([ref]$var)` 로만** 돌려준다 — 이 함수 자체는 반환값을 파이프라인에 내보내지
#   않는다. 이유: 로그 콜백(`-Log`)이 `Write-Output` 으로 찍는 구현(이 레포의 Write-Log/
#   Write-CleanupLog 가 그렇다)이면 그 로그가 함수의 성공 스트림에 섞여, 호출자가
#   `$r = Invoke-...` 로 받는 순간 **로그가 통째로 사라지고 $r 이 배열이 된다**(2026-09-14 실측).
#   결과를 [ref] 로 빼면 로그는 호출자 스트림으로 그대로 흘러가고 rule 55 §5(과정 로그)가 지켜진다.
#
# 시간 한도 해석: 양의 정수 초. 명시값이 있으면 그 값, 없으면 환경변수
# GISSUE_WORKTREE_CLEANUP_BUDGET_SEC, 둘 다 없거나 양의 정수가 아니면 기본값.
# $DefaultSec 으로 기본값을 바꿀 수 있다(하루 1회 전체 스윕은 호출자가 더 크게 준다).
function Resolve-GissueWorktreeCleanupBudgetSec($Value, [int]$DefaultSec = 180) {
    if ($null -ne $Value) {
        $s = "$Value".Trim()
        $n = 0
        if ([int]::TryParse($s, [ref]$n) -and $n -gt 0) { return $n }
    }
    $envValue = $env:GISSUE_WORKTREE_CLEANUP_BUDGET_SEC
    if ($null -ne $envValue) {
        $s = "$envValue".Trim()
        $n = 0
        if ([int]::TryParse($s, [ref]$n) -and $n -gt 0) { return $n }
    }
    if ($DefaultSec -gt 0) { return $DefaultSec }
    return 180
}
function Invoke-GissueWorktreeCleanupForRepo {
    param(
        [Parameter(Mandatory = $true)][string]$RepoPath,
        [switch]$DryRun,
        [bool]$DeleteRemoteBranch = $false,
        [scriptblock]$Log = $null,
        [string[]]$ProtectedPaths = @(),
        [string[]]$SiblingRepos = @(),
        [string]$OnlyPath = $null,
        [int]$MinIdleMinutes = 120,
        [double]$TimeBudgetSec = -1,
        [ref]$ResultRef = $null
    )
    $say = {
        param($m)
        if ($Log) { & $Log $m } else { Write-Output $m }
    }
    $result = [pscustomobject]@{
        RepoPath = $RepoPath; Removed = @(); ManualReview = @(); SkippedLocked = @()
        Aborted = $false; AbortReason = $null
        SkippedStaleCode = $false; StaleCodeReason = $null
        TimeBudgetExpired = $false; TimeBudgetSec = 0
        ProcessedCount = 0; RemainingCount = 0; TotalEntries = 0
    }
    $publish = { if ($ResultRef) { $ResultRef.Value = $result } }
    # 시간 한도: -1(기본)이면 환경변수·기본값(180초)으로 해석한다. 스톱워치는 여기서
    # 시작해 `gh pr list` 조회까지 측정 창에 넣는다 — 다만 한도 확인은 항목 경계에서만
    # 하므로 조회 자체가 길어지면 그 시간은 막지 못한다(위 정책 주석 참조).
    $effectiveBudgetSec = if ($TimeBudgetSec -gt 0) { $TimeBudgetSec } else { Resolve-GissueWorktreeCleanupBudgetSec $null }
    $result.TimeBudgetSec = $effectiveBudgetSec
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $processedCount = 0

    # ── 낡은 코드 가드(giip #2471) ──
    # 이 함수 전체가 호출자 프로세스의 메모리에 고정된 판정이다. 그 프로세스가 기동한 뒤 이 판정
    # 로직이 바뀌었다면(= 안전수정이 머지됐다면) 지금 여기서 내리는 삭제 결정은 **이미 폐기된
    # 기준**으로 내리는 것이다. 2026-09-14 실측 사고가 정확히 그것이었다 — 12:54:53 에 머지로
    # 제거된 `clean+pushed` 판정이 13:03:59 에 남의 작업 중 worktree 를 지웠다.
    # DryRun 은 아무것도 지우지 않으므로 막지 않는다(검증·관측 목적까지 멈출 이유가 없다).
    if (-not $DryRun) {
        if (Test-GissueCodeStale -Log $Log) {
            $result.SkippedStaleCode = $true
            $result.StaleCodeReason = (Get-GissueCodeStaleReason)
            & $say "SKIP(낡은 코드 — giip #2471): '$RepoPath' 정리를 건너뛴다(다음 :07 의 새 프로세스가 최신 판정으로 처리한다). 사유: $($result.StaleCodeReason)"
            & $publish
            return
        }
    }

    if (-not (Test-Path -LiteralPath (Join-Path $RepoPath '.git'))) { & $publish; return }
    $repoFull = try { (Resolve-Path -LiteralPath $RepoPath -ErrorAction Stop).Path } catch { $RepoPath }
    $result.RepoPath = $repoFull

    # 인접 nested repo(rule 55 §3 재검증 대상) — 호출자가 준 목록 + 부모 폴더 공유 레포
    $siblings = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    [void]$siblings.Add($repoFull)
    foreach ($s in @($SiblingRepos)) { if ($s) { [void]$siblings.Add($s) } }
    $parent = Split-Path -Path $repoFull -Parent
    if ($parent -and (Test-Path -LiteralPath $parent)) {
        try {
            foreach ($d in (Get-ChildItem -LiteralPath $parent -Directory -Force -ErrorAction SilentlyContinue)) {
                if (Test-Path -LiteralPath (Join-Path $d.FullName '.git')) { [void]$siblings.Add($d.FullName) }
            }
        } catch {}
    }
    $siblingList = @($siblings)

    # 자기 자신(이 스크립트가 실행 중인 위치)은 절대 지우지 않는다 — 자기발밑 삭제 방지.
    $selfPaths = @()
    foreach ($c in @($PSScriptRoot, (Get-Location).Path)) {
        if ($c) { $selfPaths += ([string]$c).TrimEnd('\', '/') }
    }
    $protectedAll = @($ProtectedPaths) + $selfPaths | Where-Object { $_ }

    # 유한한 타임아웃付き — prune 이 멈추면 건너뛰고(삭제는 prune 없이도 계속된다)
    # 목록 조회가 멈추면 이 레포는 이번 실행에서 건너뛴다.
    $pruneCall = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $repoFull, 'worktree', 'prune') -Kind Git
    if ($pruneCall.TimedOut) { & $say "WARN: git worktree prune 시간 초과 — prune 없이 계속: $repoFull" }
    $merged = Get-GissueMergedBranchSet -RepoPath $repoFull -Log $Log
    $entries = Get-GissueWorktreeEntries -RepoPath $repoFull -Log $Log
    $result.TotalEntries = @($entries).Count

    foreach ($e in $entries) {
        if ($result.Aborted) { break }
        # ── 시간 한도: 항목 경계에서 확인한다. 한 항목 안의 작업(링크 스캔·삭제)은 동기라
        #   중간에 끊을 수 없으므로, 여기서 걸리면 이 항목은 건드리지 않고 멈춘다. 남은
        #   항목은 다음 실행이 처리한다. throw 하지 않고 정상 반환한다 — 호출자
        #   (사후 스윕 큐)가 다음 단계로 진행할 수 있게 Aborted 는 세우지 않는다.
        #   외부 호출(gh/git)은 항목 안에서도 lib/bounded-process.ps1 의 한도로 끊긴다.
        if ($sw.Elapsed.TotalSeconds -ge $effectiveBudgetSec) {
            $result.TimeBudgetExpired = $true
            $result.ProcessedCount = $processedCount
            $result.RemainingCount = @($entries).Count - $processedCount
            & $say "시간 한도 도달 — 나머지는 다음 실행 (처리 $($processedCount)건, 남음 $($result.RemainingCount)건, 경과 $([int]$sw.Elapsed.TotalSeconds)초, 예산 ${effectiveBudgetSec}초): $repoFull"
            break
        }
        $processedCount++
        $ePath = try { (Resolve-Path -LiteralPath $e.Path -ErrorAction Stop).Path } catch { $e.Path }
        if ($ePath -ieq $repoFull) { continue }                                   # 주 worktree
        # ★ giip 5175(2026-11-14): `.claude/worktrees` 를 **무조건 제외하지 않는다**.
        #   과거 판단("Claude Code 자체 세션 격리 메커니즘이라 완전히 별개 — 항상 제외")이
        #   서브에이전트 worktree 를 어떤 자동 정리 경로에서도 못 지우게 만들어 무한 누적
        #   (lowyworkenv `.claude/worktrees` 27건 + D:/temp/worktrees 60여 건)을 만든 것이 원인.
        #   이제는 아래 일반 worktree 와 **동일한 가드**를 태우고, 이 계열에 맞춰 두 가지를 더한다:
        #     ① "고유 커밋 없음"(HEAD 가 origin/main 의 조상) 판정을 PR 머지 판정과 병행
        #     ② `.claude/settings.local.json` 만 dirty 판정에서 제외(격리 메커니즘의 부산물)
        #   일반 worktree 경로는 손대지 않는다(surgical).
        $isClaudeSessionWorktree = ($ePath -match '\.claude[\\/]worktrees[\\/]')
        # -OnlyPath 지정 시 그 항목 하나만 처리한다(핀포인트 정리/검증용).
        if ($OnlyPath -and (([string]$ePath).TrimEnd('\', '/') -ine ([string]$OnlyPath).TrimEnd('\', '/'))) { continue }
        $ePathNorm = ([string]$ePath).TrimEnd('\', '/')
        $isProtected = $false
        foreach ($pp in $protectedAll) {
            if ($ePathNorm -ieq $pp -or $pp.StartsWith($ePathNorm + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
                $isProtected = $true; break
            }
        }
        if ($isProtected) { & $say "SKIP(보호 경로 — 현재 작업 중이거나 호출자가 지정): $ePath"; continue }
        if ($e.Locked) { & $say "SKIP(locked): $ePath"; $result.SkippedLocked += $ePath; continue }
        if ($e.Detached -or (-not $e.Branch)) {
            & $say "MANUAL-REVIEW(detached HEAD, 브랜치 없음): $ePath"
            $result.ManualReview += [pscustomobject]@{ Path = $ePath; Branch = '(detached)'; Reason = 'detached HEAD' }
            continue
        }
        if (-not (Test-Path -LiteralPath $ePath)) { continue }   # 물리적으로 이미 없음 — 위 prune 이 회수

        # 장기 브랜치는 "머지된 작업 브랜치"가 아니다. dev→master PR 이 있으면 머지 목록에 dev 가 들어가,
        # dev 를 체크아웃한 worktree 를 --force 로 지우고 branch -D dev 까지 시도하게 된다.
        if ($script:GissueProtectedBranches -contains $e.Branch) {
            & $say "SKIP(보호 브랜치): $ePath (branch=$($e.Branch))"
            continue
        }

        # ── 머지판정(giip #2440 원인 1): ahead-count 금지, 머지된 PR 목록만 신뢰 ──
        # [106차 수정, 2026-11-13] **판정 불가 → 삭제 금지(fail-closed)** 로 명시적으로 닫는다.
        #   이전 구현은 `$merged` 가 null 이면 `$merged.Branches.Contains()` 가 런타임 예외를 던졌고,
        #   그 예외는 PowerShell 의 비치명적 오류라 **'if' 문장 하나만 버리고** 흐름이 다음 문장으로
        #   넘어간다 → 링크스캔(1183) → idle 게이트(1217) → DryRun 보고(1231) → **`git worktree remove`(1272)**.
        #   즉 "머지 확인" 한 번도 하지 않은 채 **삭제**까지 갈 수 있었다(106차 DryRun 에서 1회 실측).
        #   이 파일의 다른 게이트(활동시각 판정 불가, 정션 사전검증 실패)는 이미 fail-closed 였고,
        #   머지판정만 fail-open 으로 남아 있었다 — giip #2463 의 의도와 어긋난다.
        #   "판정 불가" 와 "미머지" 는 결론(삭제 금지)은 같지만 사유가 다르므로 분리해 기록한다.
        $mergedBranches = $null
        $mergeBasisNote = '머지 확인'
        $mergedByAncestry = $false
        if ($null -ne $merged) { $mergedBranches = $merged.Branches }
        if ($null -eq $mergedBranches) {
            & $say "MANUAL-REVIEW(머지판정 불가 — 자동삭제 대상 아님): $ePath (branch=$($e.Branch))"
            $result.ManualReview += [pscustomobject]@{ Path = $ePath; Branch = $e.Branch; Reason = '머지판정 결과 없음(PR 목록 조회 실패) — 삭제 금지(fail-closed)' }
            continue
        }
        if ($mergedBranches.Count -eq 0 -and $merged.Ok -eq $false) {
            & $say "MANUAL-REVIEW(머지판정 조회 실패 — 자동삭제 대상 아님): $ePath (branch=$($e.Branch))"
            $result.ManualReview += [pscustomobject]@{ Path = $ePath; Branch = $e.Branch; Reason = '머지된 PR 목록 조회 실패(gh pr list) — 삭제 금지(fail-closed)' }
            continue
        }
        if (-not $mergedBranches.Contains($e.Branch)) {
            # ── "고유 커밋 없음" 판정을 **모든** worktree 에 병행한다 (giip 5175 → giip 6401) ──
            #   왜 일반 worktree 에도 필요한가:
            #   `gh pr list --state merged --json headRefName` 는 **PR 헤드 브랜치 이름**만 준다.
            #   PR 이 없거나(로컬 전용 검증 브랜치·main 에서 직접 만든 브랜치) PR 헤드 이름과
            #   worktree 의 로컬 브랜치 이름이 다른 경우, 그 worktree 는 PR 게이트만으로는
            #   **영영** '미머지' 로 남아 정리 대상이 0건이 된다 — 그게 바로 무한 누적의 잔류 경로다.
            #   실측(giip 6401, 2026-11-26): 이 레포의 잔여 worktree 5건 **전부** HEAD 가
            #   origin/main 의 조상(= 커밋된 내용이 이미 main 에 있음)인데도 5건 전부 MANUAL-REVIEW 였다.
            #
            #   판정: HEAD 커밋이 origin/main 의 **조상**이면 이 worktree 에 고유한 커밋이 없다
            #   → 커밋된 내용은 main 에 이미 반영되어 있다 → 내용 유실 없이 정리할 수 있다.
            #   판정 불가/미반영은 둘 다 삭제 금지(fail-closed)로 수렴한다.
            #
            #   ★ 하한선: 조상 판정은 **커밋된 내용**만 증명한다. 미커밋 변경은 main 에 없을 수
            #   있으므로, 일반 worktree 는 **clean 일 때만** 조상 판정으로 삭제 허용한다
            #   (아래 dirty 판정 절). PR 머지 게이트를 통과한 경로의 기존 동작(더티여도 진행)은
            #   그대로 둔다 — surgical.
            $contentInMain = Test-GissueWorktreeContentInMain -RepoPath $repoFull -WorktreePath $ePath
            if ($contentInMain.Determined -and $contentInMain.InMain) {
                $mergeBasisNote = '머지 판정(고유 커밋 없음 — HEAD 가 origin/main 의 조상)'
                $mergedByAncestry = $true
                & $say "MERGED-BY-ANCESTRY(giip 5175/6401 — PR 없음이나 고유 커밋이 이미 main 에 반영됨): $ePath (branch=$($e.Branch)) — $($contentInMain.Detail)"
            } else {
                & $say "MANUAL-REVIEW(미머지 — 자동삭제 대상 아님): $ePath (branch=$($e.Branch)) — $($contentInMain.Detail)"
                $result.ManualReview += [pscustomobject]@{ Path = $ePath; Branch = $e.Branch
                    Reason = "머지 PR 없음 + 아직 main 에 미반영(사람 확인 필요 — 미완료 작업일 수 있음): $($contentInMain.Detail)" }
                continue
            }
        }

        # ── rule 55 §1: 링크 선검사(DryRun 포함 항상) ──
        # MaxLinks=2 로 한 번만 스캔한다 — 0건이면 게이트 통과, 1건이면 예외 판정에 그대로 재사용,
        # 2건째를 찾는 순간 순회를 중단한다(예외 조건 2가 이미 깨졌으므로 더 볼 필요가 없다).
        $linkScan = Get-GissueWorktreeLinkScan -Path $ePath -MaxLinks 2
        $exemption = $null
        if ($linkScan.ScanFailed -or $linkScan.Links.Count -gt 0) {
            $exemption = Get-GissueJunctionExemption -WorktreePath $ePath -ExtraLiveRoots $siblingList -Scan $linkScan
            if (-not $exemption.Eligible) {
                & $say "MANUAL-REVIEW(심볼릭 링크/정션 발견 — rule 55 §2, 자동삭제 대상에서 제외): $ePath — $($exemption.Reason)"
                $result.ManualReview += [pscustomobject]@{ Path = $ePath; Branch = $e.Branch; Reason = "심볼릭 링크/정션 포함 — 자동삭제 금지(rule 55 §2): $($exemption.Reason)" }
                continue
            }
            & $say "LINK-EXEMPT(rule 55 §2-예외, giip #2438): $ePath — $($exemption.Reason)"
        }

        # ── 사용 중 worktree 보호(giip #2440 신설 → giip #2463 강화) ──
        # 구 판정의 dirty/ahead>0 SKIP 은 결과적으로 "지금 사람/다른 세션이 쓰고 있는 worktree"를
        # 보호하고 있었다. 그 둘을 가이드대로 거두자, 브랜치가 머지되기만 하면 **작업 중인 worktree 까지**
        # 스케줄러가 지우게 된다 — 2026-09-14 실측으로 동시 진행 중이던 다른 세션의 worktree
        # (`lowyworkenv\orphan-wt-2439`, `lowyworkenv\parse-gate-fix-2436`)가 삭제 후보로 잡혔다.
        #
        # giip #2463: 판정 출처를 트리 mtime **하나**에서 "트리 mtime + git 관리 디렉터리 mtime"
        # 둘로 넓히고, 판정 불가일 때 삭제로 흘러가던 fail-open 을 fail-closed 로 뒤집었다.
        # 커밋/push 는 worktree 안 파일을 갱신하지 않으므로(변경되는 곳은 `.git/worktrees/<name>/`)
        # 트리 mtime 만 보면 "push 하고 CI 를 기다리는 세션"이 idle 로 오판된다 — giip #2445 실측.
        # 상세는 Get-GissueWorktreeActivity / Test-GissueWorktreeIdleEnough 헤더 주석 참조.
        #
        # ★ 순서 주의(giip #2463 실측): 이 판정은 **이 worktree 에 대한 어떤 git 명령보다 먼저** 해야 한다.
        #   `git status` 는 stat 정보가 달라졌으면 `.git/worktrees/<name>/index` 를 다시 쓴다. 즉
        #   정리 도구 자신의 dirty 검사가 관리 디렉터리 mtime 을 '지금'으로 갱신해버려, 그 값을 나중에
        #   읽으면 무엇이든 "방금 활동함"으로 보이고 정리가 영영 멈춘다(테스트에서 실제로 재현됐다).
        #   그래서 dirty 검사는 아래 idle 통과 이후로 내렸다.
        $activity = Get-GissueWorktreeActivity -WorktreePath $ePath -Scan $linkScan
        # ── giip 5175: Claude Code 격리 worktree 계열은 idle 하한을 더 보수적으로 잡는다 ──
        #   라이브 서브에이전트가 붙잡고 있는 세션을 보호하기 위한 하한이다(실행 중 에이전트 보호를
        #   idle 가드가 겸한다). 일반 worktree 의 임계는 그대로 둔다(surgical).
        $effectiveIdleMinutes = $MinIdleMinutes
        if ($isClaudeSessionWorktree -and $script:GissueClaudeWorktreeMinIdleMinutes -gt 0) {
            if ($effectiveIdleMinutes -lt $script:GissueClaudeWorktreeMinIdleMinutes) {
                $effectiveIdleMinutes = $script:GissueClaudeWorktreeMinIdleMinutes
            }
        }
        $idleVerdict = Test-GissueWorktreeIdleEnough -Activity $activity -MinIdleMinutes $effectiveIdleMinutes
        if (-not $idleVerdict.Idle) {
            & $say "SKIP($($idleVerdict.Reason)): $ePath"
            $result.ManualReview += [pscustomobject]@{ Path = $ePath; Branch = $e.Branch; Reason = $idleVerdict.Reason }
            continue
        }

        # ── dirty 판정(giip #2440 원인 2): 머지 확인된 경우에만 --force 로 진행 ──
        # (giip #2463: 위 idle 판정 뒤로 내렸다 — 이 `git status` 자체가 관리 디렉터리를 갱신하기 때문)
        # ── giip 5175: Claude Code 격리 worktree 계열은 **실제 산출물만** dirty 로 본다 ──
        #   `.claude/settings.local.json` 은 격리 메커니즘이 세션 권한을 기록하는 파일이라
        #   worktree **전체**에 항상 붙어 있다(실측 27건 중 26건). 이를 산출물로 취급하면
        #   이 계열은 영영 정리 대상이 0건이 된다. 그 밖의 미커밋 변경이 있으면 자동 삭제 금지.
        $dirtyNote = ''
        # ── giip 6401/6423: **조상 판정(ancestry) 경로** 도 clean 일 때만 삭제 허용한다 ──
        #   조상 판정은 **커밋된 내용**만 증명한다("HEAD 가 origin/main 의 조상" = 커밋된 내용은
        #   이미 main 에 있음). **미커밋 산출물은 그 증명에 포함되지 않는다** — 미커밋 변경이 있는
        #   worktree 를 조상 판정만으로 지우면 다른 세션의 유일한 산출물을 잃는다(rule 57 금지).
        #   그래서 ancestry 경로는 dirty 판정을 **엄격하게** 태운다(미커밋 1건이라도 있으면 보류).
        #   PR 머지 게이트를 통과한 경로의 기존 동작(더티여도 진행)은 그대로 둔다 — surgical.
        $strictDirty = ($isClaudeSessionWorktree -or $mergedByAncestry)
        if ($strictDirty) {
            # 격리 계열만 격리 메커니즘의 부산물(`.claude/settings.local.json`)을 제외한다.
            # ancestry 경로의 일반 worktree 는 제외 대상이 없다 — 미커밋 1건이라도 보류.
            $dirtyIgnore = if ($isClaudeSessionWorktree) { $script:GissueClaudeWorktreeInfrastructurePaths } else { @() }
            $dirtyInfo = Get-GissueWorktreeDirtyPaths -WorktreePath $ePath -IgnorePaths $dirtyIgnore
            if ($dirtyInfo.TimedOut) {
                # dirty 판정 자체가 안 났다 — "모르면 지우지 않는다". 삭제 없이 보류한다.
                & $say "MANUAL-REVIEW(git status 시간 초과 — dirty 판정 불가, 삭제 보류): $ePath"
                $result.ManualReview += [pscustomobject]@{ Path = $ePath; Branch = $e.Branch
                    Reason = "git status 시간 초과 — dirty 판정 불가, 삭제 보류(rule 57)" }
                continue
            }
            if (@($dirtyInfo.Dirty).Count -gt 0) {
                & $say "MANUAL-REVIEW(미커밋 변경 있음 — 자동삭제 대상 아님): $ePath — $($dirtyInfo.Dirty -join ', ')"
                $result.ManualReview += [pscustomobject]@{ Path = $ePath; Branch = $e.Branch
                    Reason = "미커밋 변경(실제 산출물) 존재 — 삭제 금지(rule 57): $($dirtyInfo.Dirty -join ', ')" }
                continue
            }
            if (@($dirtyInfo.Ignored).Count -gt 0) {
                $dirtyNote = " [격리 메커니즘 부산물만 미커밋($($dirtyInfo.Ignored -join ', ')) — 산출물 아님]"
                & $say "NOTE(giip 5175 — 격리 메커니즘 부산물로 보고 미커밋 판정에서 제외): $ePath — $($dirtyInfo.Ignored -join ', ')"
            }
            elseif ($mergedByAncestry) {
                # clean 확인 사실은 **로그로만** 남긴다. $dirtyNote 는 "이 worktree 가 dirty 였다"는
                # **플래그**로 쓰인다(remove 실패 시 --force 재시도 분기의 조건 — rule 57 은
                # `--force` 를 금지한다). 조상 판정 경로는 clean 이므로 이 플래그는 **빈 값**이어야 한다.
                & $say "NOTE(giip 6401/6423 — 조상 판정 경로: 미커밋 산출물 없음(clean) 확인됨): $ePath"
            }
        } else {
            # 유한한 타임아웃付き — 멈추면 dirty 여부를 알 수 없으므로 비고만 생략하고
            # 진행한다(참고용 메모라 삭제 판정에 쓰이지 않는다).
            # NOTE(giip 6401/6423): 여기로 오는 worktree 는 PR 머지 게이트를 통과한 경로다(조상 판정 경로가 아님).
            $dirtyCall = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $ePath, 'status', '--porcelain') -Kind Git
            if (-not $dirtyCall.TimedOut -and $dirtyCall.ExitCode -eq 0 -and "$($dirtyCall.StdOut)".Trim()) { $dirtyNote = ' [dirty 상태였음 — 머지 PR 확인되어 진행]' }
        }

        if ($DryRun) {
            if ($exemption) {
                & $say "[DRY-RUN] 삭제 예정($mergeBasisNote + $($idleVerdict.Reason) + rule 55 §2-예외 적용): $ePath (branch=$($e.Branch)) / 제거할 정션=$($exemption.JunctionPath) -> 대상(보존)=$($exemption.TargetPath)"
            } else {
                & $say "[DRY-RUN] 삭제 예정($mergeBasisNote, $($idleVerdict.Reason), 링크 없음 확인됨): $ePath (branch=$($e.Branch))$dirtyNote"
            }
            $result.Removed += [pscustomobject]@{ Path = $ePath; Branch = $e.Branch; Exempt = [bool]$exemption }
            continue
        }

        $preSnap = Get-GissueRepoIntegritySnapshot $siblingList

        # ── rule 55 §2-예외 절차: 대상 사전확인 → 정션만 제거 → 대상 사후확인 ──
        if ($exemption) {
            $preHealth = Test-GissueJunctionTargetHealthy -TargetPath $exemption.TargetPath -TargetRepoRoot $exemption.TargetRepoRoot
            if (-not $preHealth.Ok) {
                & $say "MANUAL-REVIEW(정션 대상이 이미 비정상 — 예외 미적용): $ePath — $($preHealth.Detail)"
                $result.ManualReview += [pscustomobject]@{ Path = $ePath; Branch = $e.Branch; Reason = "정션 대상 사전검증 실패: $($preHealth.Detail)" }
                continue
            }
            & $say "  정션 대상 사전검증 OK — $($preHealth.Detail)"
            $rmJunction = Remove-GissueJunctionOnly -JunctionPath $exemption.JunctionPath
            if (-not $rmJunction.Ok) {
                & $say "MANUAL-REVIEW(정션 제거 실패 — worktree 는 건드리지 않음): $ePath — $($rmJunction.Detail)"
                $result.ManualReview += [pscustomobject]@{ Path = $ePath; Branch = $e.Branch; Reason = "정션 제거 실패: $($rmJunction.Detail)" }
                continue
            }
            & $say "  $($rmJunction.Detail)"
            $postHealth = Test-GissueJunctionTargetHealthy -TargetPath $exemption.TargetPath -TargetRepoRoot $exemption.TargetRepoRoot
            if (-not $postHealth.Ok) {
                & $say "CRITICAL: 정션 제거 직후 대상이 비정상이 됨 — 즉시 중단, 남은 항목은 처리하지 않음. $($postHealth.Detail)"
                $result.Aborted = $true
                $result.AbortReason = "정션 제거 후 대상 검증 실패: $($postHealth.Detail)"
                break
            }
            & $say "  정션 대상 사후검증 OK(대상 생존 확인) — $($postHealth.Detail)"
        }

        # ── rule 55 §4: git worktree remove 우선 ──
        # 유한한 타임아웃付き — remove 가 멈추면 MANUAL-REVIEW 로 보류하고 다음 항목으로
        # 간다. --force 재시도는 하지 않는다(멈춘 삭제의 상태를 알 수 없는데 강제하면
        # 무엇이 지워졌는지 모른다 — "모르면 지우지 않는다").
        $removedOk = $false
        try {
            $rmCall = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $repoFull, 'worktree', 'remove', $ePath) -Kind Git
            $rmOut = (@($rmCall.StdOut, $rmCall.StdErr) | Where-Object { $_ }) -join "`n"
            if ($rmCall.TimedOut) {
                & $say "WARN: worktree remove 시간 초과 — 수동 확인 필요: $ePath"
                $result.ManualReview += [pscustomobject]@{ Path = $ePath; Branch = $e.Branch; Reason = "$mergeBasisNote, worktree remove 시간 초과 — 수동 확인 필요" }
            } elseif ($rmCall.ExitCode -ne 0) {
                if (-not $dirtyNote) {
                    & $say "WARN: worktree remove 실패(clean 인데도, 원인 불명 — 수동 확인 필요): $ePath — $rmOut"
                    $result.ManualReview += [pscustomobject]@{ Path = $ePath; Branch = $e.Branch; Reason = "$mergeBasisNote, clean 인데도 remove 실패: $rmOut" }
                } else {
                    $rmCall2 = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $repoFull, 'worktree', 'remove', '--force', $ePath) -Kind Git
                    $rmOut2 = (@($rmCall2.StdOut, $rmCall2.StdErr) | Where-Object { $_ }) -join "`n"
                    if ($rmCall2.TimedOut) {
                        & $say "WARN: worktree remove --force 시간 초과 — 수동 확인 필요: $ePath"
                        $result.ManualReview += [pscustomobject]@{ Path = $ePath; Branch = $e.Branch; Reason = "$mergeBasisNote, worktree remove --force 시간 초과 — 수동 확인 필요" }
                    } elseif ($rmCall2.ExitCode -ne 0) {
                        & $say "WARN: worktree remove --force 도 실패($mergeBasisNote 인데도): $ePath — $rmOut2"
                        $result.ManualReview += [pscustomobject]@{ Path = $ePath; Branch = $e.Branch; Reason = "$mergeBasisNote, --force 도 remove 실패: $rmOut2" }
                    } else { $removedOk = $true }
                }
            } else { $removedOk = $true }
        } catch {
            & $say "WARN: 삭제 중 예외($ePath) — $($_.Exception.Message)"
        }

        # ── rule 55 §3: 삭제 시도 직후(성공/실패 무관) 인접 nested repo 즉시 재검증 ──
        $postSnap = Get-GissueRepoIntegritySnapshot $siblingList
        $integrity = Compare-GissueRepoIntegrity $preSnap $postSnap
        # giip #2466 — 다른 세션의 정상 커밋으로 HEAD 가 움직인 것은 손상이 아니다. 기록만 남기고 진행.
        foreach ($w in $integrity.Warnings) { & $say "WARN(rule 55 §3, giip #2466): $w" }
        $regress = @($integrity.Violations) -join ' / '
        if ($regress) {
            & $say "CRITICAL: '$ePath' 삭제 직후 $regress — giip #2232 재발 의심. 즉시 중단, 남은 항목은 처리하지 않음."
            $result.Aborted = $true; $result.AbortReason = $regress
            break
        }
        if ($exemption) {
            $finalHealth = Test-GissueJunctionTargetHealthy -TargetPath $exemption.TargetPath -TargetRepoRoot $exemption.TargetRepoRoot
            if (-not $finalHealth.Ok) {
                & $say "CRITICAL: '$ePath' 삭제 직후 정션 대상이 비정상 — 즉시 중단. $($finalHealth.Detail)"
                $result.Aborted = $true; $result.AbortReason = "worktree 제거 후 정션 대상 검증 실패: $($finalHealth.Detail)"
                break
            }
            & $say "  worktree 제거 후 정션 대상 재검증 OK — $($finalHealth.Detail)"
        }
        if (-not $removedOk) { continue }
        & $say "삭제됨($mergeBasisNote, $($idleVerdict.Reason), 인접 레포 무결성 재검증 통과)$dirtyNote : $ePath (branch=$($e.Branch))"
        # 유한한 타임아웃付き — 로컬 브랜치 삭제는 best-effort(종전과 동일), 원격 삭제는
        # ls-remote 가 멈추면 건너뛰고 push --delete 가 멈추면 경고만 남긴다.
        $branchCall = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $repoFull, 'branch', '-D', $e.Branch) -Kind Git
        if ($branchCall.TimedOut) { & $say "WARN: 로컬 브랜치 삭제 시간 초과 — 다음 실행이 다시 시도: $($e.Branch)" }
        if ($DeleteRemoteBranch) {
            $lsCall = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $repoFull, 'ls-remote', '--heads', 'origin', $e.Branch) -Kind Git
            if ($lsCall.TimedOut) {
                & $say "WARN: ls-remote 시간 초과 — 원격 브랜치 삭제 건너뜀: $($e.Branch)"
            } elseif ($lsCall.ExitCode -eq 0 -and "$($lsCall.StdOut)".Trim()) {
                $pushCall = Invoke-GissueExternalCall -FilePath 'git' -ArgumentList @('-C', $repoFull, 'push', 'origin', '--delete', $e.Branch) -Kind Git
                if ($pushCall.TimedOut) { & $say "WARN: 원격 브랜치 삭제 시간 초과: $($e.Branch)" }
                elseif ($pushCall.ExitCode -eq 0) { & $say "원격 브랜치 삭제: $($e.Branch)" }
                else { & $say "WARN: 원격 브랜치 삭제 실패($($e.Branch)) — $($pushCall.StdErr)" }
            }
        }
        $result.Removed += [pscustomobject]@{ Path = $ePath; Branch = $e.Branch; Exempt = [bool]$exemption }
    }
    # 정상 완료(시간 한도 미도달) — 처리 건수를 확정해 호출자가 마커·로그에 쓸 수 있게 한다.
    # 시간 한도로 멈춘 경우는 위 break 분기에서 이미 채웠다.
    if (-not $result.TimeBudgetExpired) {
        $result.ProcessedCount = $processedCount
        $result.RemainingCount = 0
    }
    & $publish
}

# ──────────────────────────────────────────────────────────────────────────────
# 8. 스코프 (giip #2440 원인 3) — csn-projects.json 전 레포 목록
# ──────────────────────────────────────────────────────────────────────────────
# 상시 로직이 CSN 의 workdir + 직계자식으로만 한정돼 있어, 어느 CSN 의 workdir 에도 직계로 들어있지
# 않은 레포(실측: uamath)의 worktree 가 22일간 방치됐다. 이 함수는 csn-projects.json 에 등록된
# 전 workdir 과 그 직계 자식 git 레포를 전부 돌려준다(하루 1회 스윕용).
function Get-GissueAllProjectRepoPaths {
    $paths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $cfgPath = Join-Path $script:GissueWorktreeSafetyDir 'csn-projects.json'
    if (-not (Test-Path -LiteralPath $cfgPath)) { return @() }
    $cfg = $null
    try { $cfg = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return @() }
    foreach ($prop in $cfg.csn.PSObject.Properties) {
        $wd = [string]$prop.Value.workdir
        if (-not $wd -or -not (Test-Path -LiteralPath $wd)) { continue }
        $wdFull = try { (Resolve-Path -LiteralPath $wd -ErrorAction Stop).Path } catch { $wd }
        if (Test-Path -LiteralPath (Join-Path $wdFull '.git')) { [void]$paths.Add($wdFull) }
        try {
            foreach ($child in (Get-ChildItem -LiteralPath $wdFull -Directory -Force -ErrorAction SilentlyContinue)) {
                if (Test-Path -LiteralPath (Join-Path $child.FullName '.git')) { [void]$paths.Add($child.FullName) }
            }
        } catch {}
    }
    return @($paths)
}

# ──────────────────────────────────────────────────────────────────────────────
# 8-b. MAX_PATH 안전 디렉터리 트리 삭제 (giip #2449)
# ──────────────────────────────────────────────────────────────────────────────
# `Remove-Item -Recurse` 도 260자 한계에 걸린다 — 실측(2026-09-14): `giipv3\giip2173-tpartner`
# 삭제가 `Could not find a part of the path 'useOverlayDrawerSurfaceStyles.styles.js.map'` 로
# 실패해 트리가 **반쯤 지워진 채** 남았다(링크 스캐너만 고쳐서는 부족했다).
#
# 폴백은 `[System.IO.Directory]::Delete($extended, $true)` 다. **호출자는 이 함수를 부르기 직전에
# 그 트리에 reparse point 가 0건임을 재검사해 두어야 한다**(rule 55 §1-2 / 고아·잔해 경로의 2차
# 링크 재검사). 그 전제가 성립할 때만 재귀삭제가 링크를 따라갈 여지가 원천적으로 없다.
# 이 함수는 스스로 그 전제를 만들지 않으므로, 링크 검사 없이 호출하지 말 것.
function Remove-GissueDirectoryTreeSafely {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [scriptblock]$Log = $null
    )
    $say = { param($m) if ($Log) { & $Log $m } }
    $firstErr = $null
    try {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
        if (-not (Test-Path -LiteralPath $Path)) {
            return [pscustomobject]@{ Ok = $true; Detail = 'Remove-Item -Recurse 로 삭제 완료'; UsedFallback = $false }
        }
        $firstErr = '삭제 후에도 경로가 남아있음'
    } catch {
        $firstErr = $_.Exception.Message
    }
    # [106차 수정, 2026-11-13] `| Out-Null` — 이 함수는 **객체를 반환**하는 함수다.
    #   로그 콜백이 성공 스트림에 쓰면 반환값이 `@(문자열, 객체)` 로 섞여 호출부의
    #   `$del.Ok` / `$del.Detail` 이 배열이 된다(`.Detail` 이 " 사유1 사유2" 로 뒤엉킨다).
    & $say "  1차 삭제 실패($Path) — $firstErr / MAX_PATH 가능성 → \\?\ 확장 경로로 재시도" | Out-Null
    try {
        [System.IO.Directory]::Delete((ConvertTo-GissueExtendedPath $Path), $true)
    } catch {
        return [pscustomobject]@{ Ok = $false; Detail = "1차: $firstErr / 확장경로 재시도: $($_.Exception.Message)"; UsedFallback = $true }
    }
    if (Test-Path -LiteralPath $Path) {
        return [pscustomobject]@{ Ok = $false; Detail = "1차: $firstErr / 확장경로 재시도 후에도 경로가 남아있음"; UsedFallback = $true }
    }
    return [pscustomobject]@{ Ok = $true; Detail = "확장 경로(\\?\) 폴백으로 삭제 완료 (1차 실패: $firstErr)"; UsedFallback = $true }
}

# ──────────────────────────────────────────────────────────────────────────────
# 9. `.git` 없는 잔해 회수 엔진 (giip #2449)
# ──────────────────────────────────────────────────────────────────────────────
# `Invoke-GissueWorktreeCleanupForRepo`(정식 등록 worktree)와 `-OrphanScan`(등록정보 소실 고아)
# 어느 쪽도 `.git` 이 아예 없는 디렉터리에는 도달하지 못한다. 이 엔진이 그 구멍을 메운다.
#
# 고아와 마찬가지로 `git worktree remove` 가 물리적으로 불가능하므로(등록정보는커녕 `.git` 자체가
# 없다) 디렉터리 삭제로 회수하고, 그 대가로 rule 55 §1~3 을 더 엄격하게 적용한다:
#   - `-Protect` 명시 경로와 최근 `-ProtectRecentMinutes` 분 내 수정된 것은 **판정과 무관하게** 보호
#     (giip #2432: DryRun 시점 판정이 실행 시점에 달라져 제외 지정 경로가 삭제된 사고).
#   - 링크 선검사 → 링크가 있으면 rule 55 §2-예외 3조건 판정 → 불충족이면 ManualReview(삭제 금지).
#   - 예외 충족 시에만: 대상 사전 건전성 → 정션만 제거 → 대상 사후 건전성 → **2차 링크 재검사(0건)**
#     → 디렉터리 삭제. 예외의 근거는 giip #2438 오너 결정이며 경계를 넓히지 않는다.
#   - 항목별 삭제 직후 인접 nested repo 무결성 재검증, 하나라도 어긋나면 즉시 전체 중단.
#   - ScanRoot 밖 경로, 대상 자체가 링크/정션인 경우는 삭제를 거부한다.
#
# ★ 결과는 `Invoke-GissueWorktreeCleanupForRepo` 와 같은 이유로 `-ResultRef ([ref]$var)` 로만 준다.
function Invoke-GissueRemnantCleanup {
    param(
        [string[]]$ScanRoot = @('D:\temp\worktrees'),
        [switch]$DryRun,
        [scriptblock]$Log = $null,
        [string[]]$ProtectedPaths = @(),
        [int]$ProtectRecentMinutes = 60,
        [int]$MinIdleMinutes = 120,
        [string[]]$VerifyRepos = @(),
        [ref]$ResultRef = $null
    )
    $say = { param($m) if ($Log) { & $Log $m } else { Write-Output $m } }
    $result = [pscustomobject]@{
        Scanned = 0; Removed = @(); Protected = @(); ManualReview = @()
        Aborted = $false; AbortReason = $null
    }
    $publish = { if ($ResultRef) { $ResultRef.Value = $result } }

    # rule 55 §3 재검증 대상 — csn-projects.json 등록 레포 전체(ScanRoot 밖만).
    # ScanRoot 안의 것을 넣으면 정상 삭제만으로도 "인접 레포가 사라짐" 위반이 떠서 첫 항목에서
    # 무조건 중단된다(giip #2439 에서 실측된 오탐).
    $verify = @(@($VerifyRepos) + @(Get-GissueAllProjectRepoPaths) | Where-Object { $_ } | Where-Object {
        $c = ConvertTo-GissueComparablePath $_
        $inScan = $false
        foreach ($r in $ScanRoot) {
            $rc = ConvertTo-GissueComparablePath $r
            if ($c -eq $rc -or $c.StartsWith($rc + '\')) { $inScan = $true }
        }
        -not $inScan
    } | Select-Object -Unique)
    if ($verify.Count -eq 0) {
        & $say 'ERROR: 인접 nested repo 재검증 대상이 0개입니다 — rule 55 §3 검증 불가로 삭제를 수행하지 않습니다.'
        $result.Aborted = $true; $result.AbortReason = '재검증 대상 0개'
        & $publish; return
    }
    & $say "인접 nested repo 재검증 대상($($verify.Count)개): $($verify -join ', ')"

    $items = Get-GissueNoGitRemnant -ScanRoot $ScanRoot
    $result.Scanned = $items.Count
    & $say "=== .git 없는 잔해 $($items.Count)건 발견 (ScanRoot=$($ScanRoot -join ', '), DryRun=$($DryRun.IsPresent)) ==="

    $protectNorm = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($p in @($ProtectedPaths)) { if ($p) { [void]$protectNorm.Add((ConvertTo-GissueComparablePath $p)) } }
    $cutoff = (Get-Date).AddMinutes(-1 * $ProtectRecentMinutes)

    foreach ($o in $items) {
        if ($result.Aborted) { break }

        # (a) 명시 보호 — 판정 결과보다 우선(giip #2432).
        $oNorm = ConvertTo-GissueComparablePath $o.Path
        $isProtected = $protectNorm.Contains($oNorm)
        if (-not $isProtected) {
            foreach ($pp in $protectNorm) { if ($pp.StartsWith($oNorm + '\')) { $isProtected = $true; break } }
        }
        if ($isProtected) {
            & $say "PROTECTED(명시 지정 — 다른 세션 작업 중이거나 보호 경로의 상위): $($o.Path)"
            $result.Protected += [pscustomobject]@{ Path = $o.Path; Reason = '-Protect 로 명시 지정됨(또는 그 상위 경로)' }
            continue
        }
        # (b) 디렉터리 자체의 최근 수정.
        if ($o.LastWriteTime -and ($o.LastWriteTime -gt $cutoff)) {
            & $say "PROTECTED(최근 $ProtectRecentMinutes 분 내 수정 $($o.LastWriteTime)): $($o.Path)"
            $result.Protected += [pscustomobject]@{ Path = $o.Path; Reason = "최근 $ProtectRecentMinutes 분 내 수정됨($($o.LastWriteTime))" }
            continue
        }
        # (c) 트리 안 최신 수정시각 — **공용 idle 판정 함수**를 쓴다(rule 48 — 판정 복붙 금지,
        #     giip #6740/#6749). 이전엔 여기 같은 판정을 인라인으로 복붙해 두 벌이 있었다 —
        #     한쪽만 고쳐지면 같은 순간에 한쪽은 보호하고 한쪽은 삭제한다(giip #2463).
        #     잔해는 `.git` 이 없어 git 관리 디렉터리 시각이 없고 **트리 시각만** 기준이 된다.
        #     공용 판정은 "활동 시각 판정 불가"도 Idle=false(fail-closed)로 수렴시킨다 —
        #     고아(Orphan) 경로와 동일 의미로 수렴한다.
        $remnantActivity = Get-GissueWorktreeActivity -WorktreePath $o.Path -Scan $o.Scan
        $remnantIdle = Test-GissueWorktreeIdleEnough -Activity $remnantActivity `
            -MinIdleMinutes $MinIdleMinutes -NowUtc ([datetime]::UtcNow)
        if (-not $remnantIdle.Idle) {
            & $say ("PROTECTED(idle 가드): {0} — {1}" -f $o.Path, $remnantIdle.Reason)
            $result.Protected += [pscustomobject]@{ Path = $o.Path; Reason = $remnantIdle.Reason }
            continue
        }
        # (d) 경로 형태 가드.
        $underRoot = $false
        foreach ($r in $ScanRoot) {
            if ($oNorm.StartsWith((ConvertTo-GissueComparablePath $r) + '\')) { $underRoot = $true }
        }
        if (-not $underRoot) {
            & $say "MANUAL-REVIEW(ScanRoot 밖 경로 — 삭제 거부): $($o.Path)"
            $result.ManualReview += [pscustomobject]@{ Path = $o.Path; Reason = 'ScanRoot 밖 경로' }
            continue
        }
        $selfItem = Get-Item -LiteralPath $o.Path -Force -ErrorAction SilentlyContinue
        if ($selfItem -and $selfItem.LinkType) {
            & $say "MANUAL-REVIEW(대상 자체가 링크/정션 — 삭제 거부): $($o.Path)"
            $result.ManualReview += [pscustomobject]@{ Path = $o.Path; Reason = '대상 디렉터리 자체가 심볼릭 링크/정션' }
            continue
        }

        # (e) rule 55 §1-2 링크 판정 + §2-예외.
        $exemption = $null
        if ($o.ScanFailed -or $o.LinkCount -gt 0) {
            $exemption = Get-GissueJunctionExemption -WorktreePath $o.Path -ExtraLiveRoots $verify
            if (-not $exemption.Eligible) {
                & $say "MANUAL-REVIEW(심볼릭 링크/정션 — rule 55 §1-2, 자동삭제 금지): $($o.Path) — $($exemption.Reason)"
                foreach ($d in $o.LinkDetail) { & $say "      link: $d" }
                $result.ManualReview += [pscustomobject]@{
                    Path = $o.Path
                    Reason = "링크/정션 포함 — 자동삭제 금지(rule 55 §1-2): $($exemption.Reason)"
                    Links = $o.LinkDetail
                }
                continue
            }
            & $say "LINK-EXEMPT(rule 55 §2-예외, giip #2438): $($o.Path) — $($exemption.Reason)"
        }

        if ($DryRun) {
            if ($exemption) {
                & $say "[DRY-RUN] 삭제 예정(§2-예외 적용): $($o.Path) / 제거할 정션=$($exemption.JunctionPath) -> 대상(보존)=$($exemption.TargetPath)"
            } else {
                & $say "[DRY-RUN] 삭제 예정(링크 없음 확인됨): $($o.Path) (최상위 항목 $($o.TopEntries)개)"
            }
            $result.Removed += [pscustomobject]@{ Path = $o.Path; Exempt = [bool]$exemption }
            continue
        }

        $preSnap = Get-GissueRepoIntegritySnapshot $verify

        if ($exemption) {
            $preHealth = Test-GissueJunctionTargetHealthy -TargetPath $exemption.TargetPath -TargetRepoRoot $exemption.TargetRepoRoot
            if (-not $preHealth.Ok) {
                & $say "MANUAL-REVIEW(정션 대상이 이미 비정상 — 예외 미적용): $($o.Path) — $($preHealth.Detail)"
                $result.ManualReview += [pscustomobject]@{ Path = $o.Path; Reason = "정션 대상 사전검증 실패: $($preHealth.Detail)" }
                continue
            }
            & $say "  정션 대상 사전검증 OK — $($preHealth.Detail)"
            $rmJunction = Remove-GissueJunctionOnly -JunctionPath $exemption.JunctionPath
            if (-not $rmJunction.Ok) {
                & $say "MANUAL-REVIEW(정션 제거 실패 — 디렉터리는 건드리지 않음): $($o.Path) — $($rmJunction.Detail)"
                $result.ManualReview += [pscustomobject]@{ Path = $o.Path; Reason = "정션 제거 실패: $($rmJunction.Detail)" }
                continue
            }
            & $say "  $($rmJunction.Detail)"
            $postHealth = Test-GissueJunctionTargetHealthy -TargetPath $exemption.TargetPath -TargetRepoRoot $exemption.TargetRepoRoot
            if (-not $postHealth.Ok) {
                & $say "CRITICAL: 정션 제거 직후 대상이 비정상 — 즉시 중단. $($postHealth.Detail)"
                $result.Aborted = $true; $result.AbortReason = "정션 제거 후 대상 검증 실패: $($postHealth.Detail)"
                break
            }
            & $say "  정션 대상 사후검증 OK — $($postHealth.Detail)"
        }

        # 선검사와 삭제 사이의 경합 차단용 2차 링크 재검사 — 예외 경로에서는 정션 제거가 실제로
        # 먹혔는지(0건이 됐는지) 확인하는 역할도 겸한다. 여기서 1건이라도 나오면 절대 지우지 않는다.
        $reScan = Get-GissueWorktreeLinkScan -Path $o.Path -MaxLinks 1
        if ($reScan.ScanFailed -or $reScan.Links.Count -gt 0) {
            & $say "MANUAL-REVIEW(삭제 직전 2차 링크 검사에서 링크 발견/스캔실패 — 중단): $($o.Path)"
            $result.ManualReview += [pscustomobject]@{ Path = $o.Path; Reason = '삭제 직전 2차 링크 검사 실패(링크 발견 또는 스캔 실패)' }
            continue
        }

        $del = Remove-GissueDirectoryTreeSafely -Path $o.Path -Log $Log
        $delOk = $del.Ok
        if (-not $delOk) {
            & $say "WARN: 잔해 삭제 실패($($o.Path)) — $($del.Detail)"
            $result.ManualReview += [pscustomobject]@{ Path = $o.Path; Reason = "삭제 실패: $($del.Detail)" }
        }

        # rule 55 §3 — 삭제 시도 직후(성공/실패 무관) 즉시 재검증.
        $postSnap = Get-GissueRepoIntegritySnapshot $verify
        $integrity = Compare-GissueRepoIntegrity $preSnap $postSnap
        # giip #2466 — 다른 세션의 정상 커밋으로 HEAD 가 움직인 것은 손상이 아니다. 기록만 남기고 진행.
        # (이 경로가 바로 giip #2449 실행에서 3회 abort 당한 곳이다.)
        foreach ($w in $integrity.Warnings) { & $say "WARN(rule 55 §3, giip #2466): $w" }
        $violations = @($integrity.Violations)
        if ($violations.Count -gt 0) {
            foreach ($v in $violations) { & $say "CRITICAL: '$($o.Path)' 삭제 직후 — $v (giip #2232 재발 의심)" }
            & $say 'CRITICAL: 즉시 중단합니다. 남은 항목은 처리하지 않습니다.'
            $result.Aborted = $true; $result.AbortReason = ($violations -join ' / ')
            break
        }
        if ($exemption) {
            $finalHealth = Test-GissueJunctionTargetHealthy -TargetPath $exemption.TargetPath -TargetRepoRoot $exemption.TargetRepoRoot
            if (-not $finalHealth.Ok) {
                & $say "CRITICAL: '$($o.Path)' 삭제 직후 정션 대상이 비정상 — 즉시 중단. $($finalHealth.Detail)"
                $result.Aborted = $true; $result.AbortReason = "삭제 후 정션 대상 검증 실패: $($finalHealth.Detail)"
                break
            }
            & $say "  삭제 후 정션 대상 재검증 OK — $($finalHealth.Detail)"
        }
        if ($delOk) {
            & $say "삭제됨(잔해, 인접 레포 $($verify.Count)개 무결성 재검증 통과): $($o.Path)"
            $result.Removed += [pscustomobject]@{ Path = $o.Path; Exempt = [bool]$exemption }
        }
    }
    & $publish
}

# ──────────────────────────────────────────────────────────────────────────────
# 7. 고아(Orphan) 경로 안전 판정 — 공용 판정 함수 3종 + 엔진 (giip #6603 / #6724)
#
# 왜 필요한가:
#   `cleanup-worktrees.ps1 -OrphanScan` 은 `MinIdleMinutes` 를 **전달하지 않았다**. 고아 판정은
#   `Get-GissueOrphanWorktree` 로 출발하는데 idle 파라미터를 넘길 자리가 없었고, 고아 경로의 유일한
#   시간 가드는 **디렉터리 mtime** 이었다. Windows 에서 디렉터리 mtime 은 직계 자식의 추가·삭제·
#   이름 변경 때만 갱신되고 **안쪽 파일 편집으로는 갱신되지 않는다** → 활동 중인 다른 세션의
#   worktree 가 오래된 디렉터리 mtime 을 달고 "삭제 예정"으로 내려갈 수 있다.
#   실측(giip #6575/#6603): 연결 이슈가 READY 인 상태의 worktree 가 "삭제 예정"으로 분류됐다.
#
# ★ rule 48 — 판정은 함수 1개, 호출은 여러 곳. 고아 경로에 판정 로직을 복붙하지 말 것.
# ★ rule 47 — 삭제 최종 조건: 5대 안전요건을 전부 통과했고 **연결 이슈가 DONE 인 경우에만** 삭제한다.
# ──────────────────────────────────────────────────────────────────────────────

# (a-0) 이슈 상태 1줄 JSON → 판정 객체 — **순수 함수**(부작용 없음, 네트워크 없음).
#      `Get-GissueIssueCleanupVerdict` 의 파싱/판정 부분을 분리한 이유: 큰따옴표 문자열 안에서
#      멤버 접근을 `$()` 로 감싸지 않으면("$j.status" → $j + 리터럴 ".status") 판정값이 조용히
#      전부 Unknown 으로 붕괴한다 — **파일을 읽고 실행해야만 드러나는 부류의 결함**이라
#      순수 함수로 떼어내 회귀 테스트가 직접 검증하게 한다.
function ConvertTo-GissueIssueCleanupVerdict {
    param(
        [Parameter(Mandatory = $true)][string]$Line,
        [int]$Isn = 0
    )
    $j = $null
    try { $j = $Line | ConvertFrom-Json } catch { $j = $null }
    if ($null -eq $j) {
        return [pscustomobject]@{
            Isn = $Isn; Found = $false; Status = $null; Verdict = 'Unknown'
            Detail = '이슈 조회 결과 JSON 파싱 실패 — 조회 실패로 간주(rule 47 최종 조건 확인 불가)'
        }
    }
    $verdict = if ($j.verdict) { "$($j.verdict)" } else { 'Unknown' }
    if (@('Done', 'Open', 'Unknown') -notcontains $verdict) { $verdict = 'Unknown' }
    $status = if ($j.status) { "$($j.status)" } else { $null }
    return [pscustomobject]@{
        Isn     = $Isn
        Found   = [bool]$j.found
        Status  = $status
        Verdict = $verdict
        Detail  = if ($j.detail) { "$($j.detail)" } else { '' }
    }
}

# (a) 연결 이슈 상태 조회 래퍼 — 조회 수단은 신규 노드 헬퍼 `lib/issue-status.js`.
#
#     판정값: Done | Open | Unknown. **Absent(부재) 판정은 만들지 않는다** — giip API 는
#     "이슈 없음"과 "권한 없음"을 같은 응답(404 + error_code=ISSUE_NOT_FOUND_OR_NO_PERMISSION)으로
#     돌려주므로 부재를 삭제 허용 근거로 쓰면 **조회 권한만 없던 이슈가 삭제**된다(fail-open).
#     그래서 삭제 허용은 **DONE 이 명시적으로 확인된 경우만**이고 나머지는 Unknown → ManualReview 다.
#     조회 CSN 은 **SK 선택용**이고, 조회 대상 CSN 은 이슈 자체의 cSn 을 따른다.
function Get-GissueIssueCleanupVerdict {
    param(
        [Parameter(Mandatory = $true)][int]$Isn,
        [int]$Csn = 0
    )
    $unknown = {
        param($detail)
        [pscustomobject]@{ Isn = $Isn; Found = $false; Status = $null; Verdict = 'Unknown'; Detail = $detail }
    }
    $helper = Join-Path $PSScriptRoot 'lib\issue-status.js'
    if (-not (Test-Path -LiteralPath $helper)) {
        return (& $unknown "issue-status.js 헬퍼 없음 — 이슈 상태 판정 불가(rule 47 최종 조건 확인 불가)")
    }
    $nodeCmd = Get-Command node -ErrorAction SilentlyContinue
    if (-not $nodeCmd) {
        return (& $unknown "node 를 찾을 수 없음 — 이슈 상태 판정 불가(rule 47 최종 조건 확인 불가)")
    }
    $errPath = Join-Path ([System.IO.Path]::GetTempPath()) ("gissue-issue-status-$Isn-$PID.err")
    $raw = $null
    try {
        $raw = & $nodeCmd.Source $helper $Isn $Csn 2> $errPath
    } catch {
        $errText = ''
        try { $errText = (Get-Content -LiteralPath $errPath -Raw -ErrorAction SilentlyContinue) } catch {}
        Remove-Item -LiteralPath $errPath -Force -ErrorAction SilentlyContinue
        return (& $unknown "이슈 조회 실행 실패: $($_.Exception.Message) $errText")
    }
    $errText = ''
    try { $errText = (Get-Content -LiteralPath $errPath -Raw -ErrorAction SilentlyContinue) } catch {}
    Remove-Item -LiteralPath $errPath -Force -ErrorAction SilentlyContinue

    $line = @(@($raw) | Where-Object { "$_".Trim() } | Select-Object -First 1)
    if ($line.Count -eq 0) {
        return (& $unknown "이슈 조회 결과가 비어 있음 — 조회 실패로 간주(rule 47 최종 조건 확인 불가) $errText")
    }
    # ★ 판정/파싱은 순수 함수 `ConvertTo-GissueIssueCleanupVerdict` 가 담당한다(rule 48).
    #   여기서 JSON 필드를 큰따옴표 문자열로 직접 보간하지 않는다 — 멤버 접근을 $() 로 감싸지
    #   않으면("$j.status" → $j + 리터럴 ".status") 판정값이 조용히 전부 Unknown 으로 붕괴한다.
    return (ConvertTo-GissueIssueCleanupVerdict -Line "$line" -Isn $Isn)
}

# (b) 고아 디렉터리 → 연결 이슈 번호 추출(순수 함수).
#     규칙: 디렉터리 리프 이름에서 `(?i)(?:isn|giip|issue|pr)[-_]?(\d+)` 첫 매치.
#     예: isn6442-know103 → 6442 · giip-6558-mergegate-logtype → 6558 · task-giip-1545 → 1545.
#     매치 없음 → $null(연결 이슈 식별 불가) — 호출부는 fail-closed 로 ManualReview 처리한다.
function Get-GissueOrphanIssueNumber([string]$Path) {
    if (-not $Path) { return $null }
    $leaf = Split-Path -Leaf $Path
    if (-not $leaf) { return $null }
    if ($leaf -match '(?i)(?:isn|giip|issue|pr)[-_]?(\d+)') { return [int]$Matches[1] }
    return $null
}

# (c) 고아 1건의 삭제 판정 — **순수 함수**(부작용 없음).
#     시각은 -NowUtc 로 주입한다(회귀 테스트가 시각을 고정할 수 있게 한다).
#     -Activity 를 주면 활동 판정 결과를 그대로 쓴다(없으면 파일시스템에서 산출).
#     판정 순서(앞에서 하나라도 걸리면 확정):
#       1. 링크/정션 포함 또는 링크 스캔 실패 → ManualReview (rule 55 §1-2)
#       2. 공용 idle 판정 Idle=false          → Protected   (fail-closed)
#       3. 연결 이슈 Open/Unknown              → ManualReview (rule 47 최종 조건)
#       4. OrphanNoAdmin(등록정보 소실)        → ManualReview (미커밋 산출물 판정 불가)
#       5. 그 외                                → Delete
#     ★ 1~4 는 "강등"으로만 쓴다 — 기존에 삭제되던 것의 삭제 조건을 완화하지 않는다.
function Get-GissueOrphanCleanupVerdict {
    param(
        [Parameter(Mandatory = $true)]$Orphan,
        [int]$MinIdleMinutes = 120,
        $LinkScan = $null,
        $IssueVerdict = $null,
        [datetime]$NowUtc = [datetime]::UtcNow,
        $Activity = $null
    )
    # (1) 링크/정션 — 있으면 자동삭제 금지(rule 55 §1-2).
    if ($null -ne $LinkScan) {
        $linkCount = @(@($LinkScan.Links)).Count
        if ($LinkScan.ScanFailed -or $linkCount -gt 0) {
            $detail = "링크/정션 $($linkCount)건" + $(if ($LinkScan.ScanFailed) { '(링크 스캔 실패 포함)' } else { '' })
            return [pscustomobject]@{
                Decision = 'ManualReview'
                Reason   = "$detail — 자동삭제 금지(rule 55 §1-2)"
            }
        }
    }
    # (2) 공용 idle 판정 — "실제 파일 활동" 기준(rule 47 §1). 판정 불가도 여기로 수렴(fail-closed).
    $act = $Activity
    if ($null -eq $act) {
        $act = Get-GissueWorktreeActivity -WorktreePath ([string]$Orphan.Path) -Scan $LinkScan
    }
    $idle = Test-GissueWorktreeIdleEnough -Activity $act -MinIdleMinutes $MinIdleMinutes -NowUtc $NowUtc
    if (-not $idle.Idle) {
        return [pscustomobject]@{ Decision = 'Protected'; Reason = $idle.Reason }
    }
    # (3) 연결 이슈 상태 — DONE 이 명시적으로 확인된 경우만 삭제 허용(rule 47 최종 조건).
    if ($null -eq $IssueVerdict) {
        return [pscustomobject]@{
            Decision = 'ManualReview'
            Reason   = '연결 이슈 식별 불가(디렉터리 이름에서 isn 추출 실패) — rule 47 최종 조건 확인 불가(fail-closed)'
        }
    }
    $iv = "$($IssueVerdict.Verdict)"
    if ($iv -ne 'Done') {
        $st = if ($IssueVerdict.Status) { "$($IssueVerdict.Status)" } else { '미확인' }
        return [pscustomobject]@{
            Decision = 'ManualReview'
            Reason   = "연결 이슈 상태=$st — 삭제 보류(rule 47 최종 조건): $($IssueVerdict.Detail)"
        }
    }
    # (4) 등록정보 소실(dangling .git) — 미커밋 산출물 여부를 확인할 수 없다(rule 47/57).
    if ("$($Orphan.Status)" -eq 'OrphanNoAdmin') {
        return [pscustomobject]@{
            Decision = 'ManualReview'
            Reason   = '등록정보 소실(dangling .git) — git status 로 미커밋 산출물 판정 불가(rule 47/57)'
        }
    }
    return [pscustomobject]@{
        Decision = 'Delete'
        Reason   = "공용 idle 가드 통과 + 연결 이슈 DONE 확인 + 등록정보 정상: $($idle.Reason)"
    }
}

# (d) 고아 경로 정리 엔진 — 판정 엔진의 정본(cleanup-worktrees.ps1 는 호출만 한다).
#     `Invoke-GissueRemnantCleanup` 와 같은 모양이다(테스트 가능성 + rule 48).
function Invoke-GissueOrphanCleanup {
    param(
        [string[]]$ScanRoot = @('D:\temp\worktrees'),
        [int]$Csn = 0,
        [int]$MinIdleMinutes = 120,
        [int]$ProtectRecentMinutes = 60,
        [string[]]$ProtectedPaths = @(),
        [switch]$DryRun,
        [scriptblock]$Log = $null,
        [ref]$ResultRef = $null,
        # ★ 삭제 판정 바인딩(giip 6603). 기본값 = 공용 순수 판정 `Get-GissueOrphanCleanupVerdict`.
        #   호출부(cleanup-worktrees.ps1)가 이 자리를 명시적으로 채우면 "이 경로의 삭제는 어떤 판정으로
        #   결정되는가"가 **호출 지점**에서 확인 가능하다 — 호출부가 자기 사본을 들고 가지 않는다는
        #   것(rule 48: 판정 함수 자체는 한 곳에만 두고 호출만 여러 곳)이 코드로 드러난다.
        #   계약: param($orphan, $linkScan, $issueVerdict, $nowUtc, $minIdleMinutes) → {Decision;Reason}
        #  임계값은 인자로 넘긴다(클로저 변수 캡처에 의존하지 않는다).
        [scriptblock]$VerdictProvider = $null
    )
    $say = { param($m) if ($Log) { & $Log $m } else { Write-Output $m } }
    # ★ 삭제 판정 함수 자체는 공용 순수 함수 1개뿐이다(rule 48). 여기서는 "어떤 판정을 쓸지"만
    #   결정한다 — 기본은 공용 판정, 호출부가 바인딩하면 그것이 쓰인다(바인딩은 호출 시점 해석).
    $verdictFn = $VerdictProvider
    if ($null -eq $verdictFn) {
        $verdictFn = {
            param($orphan, $linkScan, $issueVerdict, $nowUtc, $minIdleMinutes)
            Get-GissueOrphanCleanupVerdict -Orphan $orphan -MinIdleMinutes $minIdleMinutes `
                -LinkScan $linkScan -IssueVerdict $issueVerdict -NowUtc $nowUtc
        }
    }
    $result = [pscustomobject]@{
        ScannedTotal = 0; OrphanTotal = 0
        Removed = @(); Protected = @(); ManualReview = @(); Malformed = @()
        Aborted = $false; AbortReason = $null
    }
    $publish = { if ($ResultRef) { $ResultRef.Value = $result } }

    # rule 47 최종 조건(연결 이슈 DONE 확인)을 수행할 수단이 없으면 삭제 경로를 열지 않는다.
    if ($Csn -le 0) {
        & $say 'ERROR: 연결 이슈 상태 판정 수단(-Csn)이 없습니다 — rule 47 최종 조건을 확인할 수 없으므로 삭제 경로를 열지 않습니다.'
        $result.Aborted = $true
        $result.AbortReason = '연결 이슈 판정 수단(-Csn) 없음'
        & $publish
        return
    }

    $all = @(Get-GissueOrphanWorktree -ScanRoot $ScanRoot)
    $orphans = @($all | Where-Object { $_.Status -like 'Orphan*' })
    $result.ScannedTotal = $all.Count
    $result.OrphanTotal = $orphans.Count
    & $say "디스크상 .git 보유 디렉터리 $($all.Count)건 발견"
    foreach ($grp in ($all | Group-Object Status | Sort-Object Name)) {
        & $say "  상태 $($grp.Name): $($grp.Count)건"
    }

    # `.git` 이 아예 없는 잔해는 이 스캐너의 정의 밖이다(보고만, 회수는 -RemnantScan 담당).
    $noGit = @(Get-GissueNoGitRemnant -ScanRoot $ScanRoot)
    if ($noGit.Count -gt 0) {
        & $say "  상태 NoGit: $($noGit.Count)건 (이 모드의 정의 밖 — 회수는 -RemnantScan 으로, giip #2449)"
        foreach ($n in $noGit) {
            $linkNote = if ($n.ScanFailed) { '링크스캔실패' } elseif ($n.LinkCount -gt 0) { "링크 $($n.LinkCount)건" } else { '링크없음' }
            & $say "    - $($n.Path) [$linkNote, 최상위 $($n.TopEntries)개]"
        }
    }

    & $say "--- 고아 $($orphans.Count)건 (레포별 내역) ---"
    foreach ($grp in ($orphans | Group-Object RepoLabel | Sort-Object Name)) {
        & $say "  [$($grp.Name)] $($grp.Count)건: $((@($grp.Group | ForEach-Object { Split-Path -Leaf $_.Path })) -join ', ')"
    }

    # 경로 구분자 소실 탐지(등록된 것/디스크 양쪽) — 자동삭제하지 않고 보고만 한다.
    $malformed = @()
    foreach ($repo in @($all | Where-Object { $_.OwnerRepo } | Select-Object -ExpandProperty OwnerRepo -Unique)) {
        foreach ($p in (Get-GissueRegisteredWorktreePath $repo)) {
            if (Test-GissueMalformedWorktreePath $p) { $malformed += "[$repo] $p" }
        }
    }
    if ($malformed.Count -gt 0) {
        & $say "--- WARN: 경로 구분자가 소실된 worktree 등록 $($malformed.Count)건(자동삭제 안 함, giip #2439) ---"
        foreach ($m in $malformed) { & $say "  - $m" }
    }
    $result.Malformed = @($malformed)

    $protectNorm = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($p in @($ProtectedPaths)) { if ($p) { [void]$protectNorm.Add((ConvertTo-GissueComparablePath $p)) } }
    $cutoff = (Get-Date).AddMinutes(-1 * $ProtectRecentMinutes)

    # rule 55 §3 재검증 대상: 고아들이 속한 모든 레포 + 그 레포들의 형제 레포(ScanRoot 밖만).
    $verifyRepos = @($all | Where-Object { $_.OwnerRepo } | Select-Object -ExpandProperty OwnerRepo -Unique)
    $verifyRepos += @($verifyRepos | ForEach-Object {
        $par = Split-Path -Parent $_
        if ($par -and (Test-Path -LiteralPath $par)) {
            Get-ChildItem -LiteralPath $par -Directory -Force -ErrorAction SilentlyContinue |
                Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName '.git') } |
                ForEach-Object { $_.FullName }
        }
    })
    $verifyRepos = @($verifyRepos | Where-Object { $_ } | Where-Object {
        $c = ConvertTo-GissueComparablePath $_
        $inScan = $false
        foreach ($r in $ScanRoot) {
            $rc = ConvertTo-GissueComparablePath $r
            if ($c -eq $rc -or $c.StartsWith($rc + '\')) { $inScan = $true }
        }
        -not $inScan
    } | Select-Object -Unique)
    if ($verifyRepos.Count -eq 0) {
        & $say 'ERROR: 인접 nested repo 재검증 대상이 0개입니다 — rule 55 §3 검증을 할 수 없으므로 삭제를 수행하지 않습니다.'
        $result.Aborted = $true
        $result.AbortReason = '재검증 대상 0개'
        & $publish
        return
    }
    & $say "인접 nested repo 재검증 대상($($verifyRepos.Count)개): $($verifyRepos -join ', ')"

    foreach ($o in $orphans) {
        if ($result.Aborted) { break }

        # (a) 명시 보호 — 판정 결과와 무관하게 무조건 제외.
        if ($protectNorm.Contains((ConvertTo-GissueComparablePath $o.Path))) {
            & $say "PROTECTED(명시 지정 — 다른 세션 작업 중): $($o.Path)"
            $result.Protected += [pscustomobject]@{ Path = $o.Path; Reason = '-Protect 로 명시 지정됨(다른 세션 작업 중)' }
            continue
        }
        # (b) 디렉터리 자체의 최근 수정 — 작업 중일 수 있으므로 남긴다.
        if ($o.LastWriteTime -and ($o.LastWriteTime -gt $cutoff)) {
            & $say "PROTECTED(최근 $ProtectRecentMinutes 분 내 수정 $($o.LastWriteTime)): $($o.Path)"
            $result.Protected += [pscustomobject]@{ Path = $o.Path; Reason = "최근 $ProtectRecentMinutes 분 내 수정됨($($o.LastWriteTime)) — 작업 중일 수 있음" }
            continue
        }

        # (c) 링크 스캔은 **1회만** 수행한다 — 링크 판정과 활동 시각 산출에 재사용한다
        #     (원인 #6: 링크 검사와 활동 산출이 별개 스캔이라 판정이 어긋날 수 있었다).
        $linkScan = Get-GissueWorktreeLinkScan -Path $o.Path -MaxLinks 2

        # (d) 연결 이슈 상태 조회(삭제 허용은 DONE 확인 시에만).
        $isn = Get-GissueOrphanIssueNumber $o.Path
        $issueVerdict = $null
        if ($null -ne $isn) {
            $issueVerdict = Get-GissueIssueCleanupVerdict -Isn $isn -Csn $Csn
            $istatus = if ($issueVerdict.Status) { $issueVerdict.Status } else { '미확인' }
            & $say "  연결 이슈 isn=$isn 판정=$($issueVerdict.Verdict) (상태=$istatus)"
        }

        # (e) 공용 판정 — idle 가드 + 연결 이슈 + 등록정보 (rule 47/48).
        #     ★ idle 판정은 어떤 git 명령보다 먼저 수행한다(git status 가 관리 디렉터리 mtime 을
        #     "지금"으로 갱신하면 idle 가드가 영영 멈춘다 — giip #2463 실측).
        #     판정 함수 자체는 Get-GissueOrphanCleanupVerdict 하나뿐이다(위 $verdictFn 바인딩).
        $verdict = & $verdictFn $o $linkScan $issueVerdict ([datetime]::UtcNow) $MinIdleMinutes
        if ($verdict.Decision -eq 'Protected') {
            & $say "PROTECTED(idle 가드): $($o.Path) — $($verdict.Reason)"
            $result.Protected += [pscustomobject]@{ Path = $o.Path; Reason = $verdict.Reason }
            continue
        }
        if ($verdict.Decision -eq 'ManualReview') {
            & $say "MANUAL-REVIEW: $($o.Path) — $($verdict.Reason)"
            foreach ($d in (Get-GissueWorktreeLinkDetail $o.Path 5)) { & $say "      link: $d" }
            $result.ManualReview += [pscustomobject]@{ Path = $o.Path; Reason = $verdict.Reason }
            continue
        }

        # (f) 경로 형태 가드 — ScanRoot 밖이거나 reparse point 자체면 손대지 않는다.
        $underRoot = $false
        foreach ($r in $ScanRoot) {
            if ((ConvertTo-GissueComparablePath $o.Path).StartsWith((ConvertTo-GissueComparablePath $r) + '\')) { $underRoot = $true }
        }
        if (-not $underRoot) {
            & $say "MANUAL-REVIEW(ScanRoot 밖 경로 — 삭제 거부): $($o.Path)"
            $result.ManualReview += [pscustomobject]@{ Path = $o.Path; Reason = 'ScanRoot 밖 경로' }
            continue
        }
        $selfItem = Get-Item -LiteralPath $o.Path -Force -ErrorAction SilentlyContinue
        if ($selfItem -and $selfItem.LinkType) {
            & $say "MANUAL-REVIEW(대상 자체가 링크/정션 — 삭제 거부): $($o.Path)"
            $result.ManualReview += [pscustomobject]@{ Path = $o.Path; Reason = '대상 디렉터리 자체가 심볼릭 링크/정션' }
            continue
        }

        if ($DryRun) {
            & $say "[DRY-RUN] 삭제 예정(고아, 링크 없음 확인됨): $($o.Path) — $($o.Reason) / 판정: $($verdict.Reason)"
            $result.Removed += [pscustomobject]@{ Path = $o.Path; Reason = $o.Reason; Verdict = $verdict.Reason }
            continue
        }

        # rule 55 §3 — 삭제 직전 스냅샷.
        $preSnap = Get-GissueRepoIntegritySnapshot $verifyRepos
        # 선검사와 삭제 사이의 경합 차단용 2차 링크 검사(직전).
        if (Test-GissueWorktreeHasLink $o.Path) {
            & $say "MANUAL-REVIEW(삭제 직전 2차 검사에서 링크 발견 — 중단): $($o.Path)"
            $result.ManualReview += [pscustomobject]@{ Path = $o.Path; Reason = '삭제 직전 2차 링크 검사에서 링크 발견' }
            continue
        }
        # 고아는 등록정보가 없어 `git worktree remove` 가 통하지 않는다 → 디렉터리 삭제로 회수.
        $oDel = Remove-GissueDirectoryTreeSafely -Path $o.Path -Log $Log
        $delOk = $oDel.Ok
        if (-not $delOk) {
            & $say "WARN: 고아 삭제 실패($($o.Path)) — $($oDel.Detail)"
            $result.ManualReview += [pscustomobject]@{ Path = $o.Path; Reason = "삭제 실패: $($oDel.Detail)" }
        }
        # rule 55 §3 — 삭제 직후 즉시 재검증(성공/실패 무관).
        $postSnap = Get-GissueRepoIntegritySnapshot $verifyRepos
        $oIntegrity = Compare-GissueRepoIntegrity $preSnap $postSnap
        foreach ($w in $oIntegrity.Warnings) { & $say "WARN(rule 55 §3, giip #2466): $w" }
        $violations = @($oIntegrity.Violations)
        if ($violations.Count -gt 0) {
            foreach ($v in $violations) { & $say "CRITICAL: '$($o.Path)' 삭제 직후 — $v (giip #2232 재발 의심)" }
            & $say 'CRITICAL: 즉시 중단합니다. 남은 항목은 처리하지 않습니다.'
            $result.Aborted = $true
            $result.AbortReason = ($violations -join ' / ')
            break
        }
        if ($delOk) {
            & $say "삭제됨(고아, 인접 레포 무결성 재검증 통과 — 검증 $($verifyRepos.Count)개 전부 정상): $($o.Path)"
            $result.Removed += [pscustomobject]@{ Path = $o.Path; Reason = $o.Reason; Verdict = $verdict.Reason }
        }
    }
    & $publish
}

# ──────────────────────────────────────────────────────────────────────────────
# 8. 레포 루트 직계 고아(RootLevel) 경로 안전 판정 — 공용 순수 판정 (giip #6740/#6749)
#
# 왜 필요한가:
#   `cleanup-worktrees.ps1 -RootLevelScan` 은 연결 이슈 상태를 **자기 안에서** 조회·파싱했다.
#   그 코드가 두 가지 결함을 동시에 안고 있었다 —
#     ① `get-issue.sh` 의 stdout 은 헤더(`=== Issue #N ===`) + JSON 혼합 형태인데 통째로
#        `ConvertFrom-Json` 했다 → **성공 조회도 항상 파싱 실패**(Invalid JSON primitive: .)
#        → catch → **항상 ManualReview**. 그 아래 "이슈가 없거나 DONE → 삭제 진행" 분기는
#        죽은 코드였다(RootLevelScan 이 어느 것도 지우지 못한다).
#     ② `get-issue.sh` 의 exit≠0 을 "이슈가 없음"으로 취급했다. 그런데 exit≠0 에는
#        **CSN 불일치 자동 게이트(exit 2)·네트워크 오류·SK 해석 실패**도 포함된다 →
#        **조회 권한만 없던 이슈가 삭제**된다(fail-open).
#   그래서 이 경로의 판정을 순수 함수로 떼어내 회귀 테스트가 직접 검증하게 한다.
#
# ★ rule 48 — 판정(predicate)은 함수 1개, 호출은 여러 곳. 호출부(cleanup-worktrees.ps1)는
#   이 함수를 **호출만** 한다(자기 사본을 들고 가지 않는다).
# ★ rule 47 — 삭제 최종 조건: 연결 이슈가 **DONE 으로 명시적으로 확인된 경우에만** 삭제한다.
#   판정값은 Done | Open | Unknown 3종뿐이며 **Absent(부재) 판정을 만들지 않는다** —
#   giip API 는 "이슈 없음"과 "권한 없음"을 같은 응답으로 돌려주므로 부재를 삭제 근거로
#   삼으면 조회 실패만으로 후보가 삭제된다(fail-open).
#
# 판정 순서(앞에서 하나라도 걸리면 확정):
#   1. 연결 이슈 식별 불가(candidate 에 isn 이 없음) → ManualReview (rule 47 최종 조건 확인 불가)
#   2. 연결 이슈 판정 != Done                        → ManualReview (조회 실패·권한없음은 삭제 근거 아님)
#   3. mtime 임계 미달(AgeOk=false)                → Protected    (fail-closed)
#   4. 그 외                                         → Delete
function Get-GissueRootLevelCleanupVerdict {
    param(
        [Parameter(Mandatory = $true)]$Candidate,
        $IssueVerdict = $null
    )
    # (1) 연결 이슈 식별 불가 — 이름에서 isn 을 못 뽑았으면 rule 47 최종 조건을 확인할 수 없다.
    $isn = $null
    if ($null -ne $Candidate) {
        $prop = $Candidate.PSObject.Properties['Isn']
        if ($null -ne $prop -and $prop.Value) { $isn = $prop.Value }
    }
    if ($null -eq $isn) {
        return [pscustomobject]@{
            Decision = 'ManualReview'
            Reason   = '연결 이슈 식별 불가(디렉터리 이름에서 isn 추출 실패) — rule 47 최종 조건 확인 불가(fail-closed)'
        }
    }
    # (2) 연결 이슈 상태 — DONE 이 **명시적으로** 확인된 경우만 삭제 허용(rule 47 최종 조건).
    if ($null -eq $IssueVerdict) {
        return [pscustomobject]@{
            Decision = 'ManualReview'
            Reason   = "연결 이슈 isn=$isn 상태 미확인(조회 결과 없음) — 삭제 보류(rule 47 최종 조건)"
        }
    }
    $iv = "$($IssueVerdict.Verdict)"
    if ($iv -ne 'Done') {
        $st = if ($IssueVerdict.Status) { "$($IssueVerdict.Status)" } else { '미확인' }
        return [pscustomobject]@{
            Decision = 'ManualReview'
            Reason   = "연결 이슈 isn=$isn 상태=$st — 삭제 보류(rule 47 최종 조건): $($IssueVerdict.Detail)"
        }
    }
    # (3) mtime 임계 — 후보 탐지 단계(Get-GissueRootLevelOrphanCandidates)가 이미 산출한
    #     AgeOk 를 그대로 쓴다(판정 복붙 금지 — 여기서 mtime 을 다시 계산하지 않는다).
    $ageOk = $true
    if ($null -ne $Candidate) {
        $ageProp = $Candidate.PSObject.Properties['AgeOk']
        if ($null -ne $ageProp) { $ageOk = [bool]$ageProp.Value }
    }
    if (-not $ageOk) {
        return [pscustomobject]@{
            Decision = 'Protected'
            Reason   = '디렉터리 mtime 이 임계 이내 — 최근 작업 가능성(보류)'
        }
    }
    return [pscustomobject]@{
        Decision = 'Delete'
        Reason   = "연결 이슈 isn=$isn DONE 확인 + mtime 임계 통과 — 삭제 허용(rule 47 최종 조건 충족)"
    }
}
