# test-no-gh.ps1 — 스케줄러/봇 실행 코드에서 gh CLI 사용이 제거됐는지 양방향으로 고정하는 회귀 테스트
#
# 용도: 사용자 지시 2026-12-08 "스케줄러 gh 제거"(정정: `gh pr create` 와 `gh pr merge` 두 가지만 허용)가 지켜지는지 검사한다.
# 처리:
#   1) 정적 스캔: scripts/ · slack-bot/ · slack-bot-minimax/ 의 실행 코드(.ps1 .psm1 .sh .js .mjs; tests/ fixtures/ 제외)에서
#      주석이 아닌 줄의 gh 호출을 찾는다. `gh pr create`/`gh pr merge` 만 허용, 그 외 서브커맨드(pr list/view/checks/diff/
#      comment/close, api, auth, repo, run, search …)와 `Get-Command gh` 는 위반이다.
#   2) 기대 PASS 1건: 실제 레포 스캔 → 위반 0건이어야 한다.
#      기대 FAIL 1건: 일부러 gh 조회를 넣은 픽스처(tests/fixtures/no-gh/violating-sample.txt) → 위반이 검출되어야 한다
#      (검출 못 하면 스캐너가 고장난 것이므로 이 테스트가 FAIL).
#   3) 동작 확인: gh 대체 stub 들이 "판정 불가 = 쓰기 없음"으로 동작하는지(Invoke-GhPrQuery 빈 목록, Test-GissuePrJudgementAvailable
#      false, merge-standing-prs 는 [NO-GH] 후 정상 종료, pr-lookup.mjs 는 ok:false).
# 저장처/소비처: 없음(콘솔 출력 + 종료코드). 소비처는 사람과 CI.
#
# 실행: powershell -NoProfile -ExecutionPolicy Bypass -File scripts/gissue/tests/test-no-gh.ps1
# 종료코드: 0 = 모든 기대가 충족, 1 = 하나라도 어긋남

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$fail = 0
function Report($name, $ok, $detail) {
    if ($ok) { Write-Host "PASS: $name" } else { Write-Host "FAIL: $name — $detail"; $script:fail++ }
}

# ── 스캐너 ──────────────────────────────────────────────────────────────
function Test-AllowedGhArgs([string]$argText) {
    # 인자 목록 문자열(따옴표/쉼표/공백 구분)에서 첫 두 토큰이 pr + (create|merge) 인가.
    $toks = @([regex]::Matches($argText, "[A-Za-z0-9_-]+") | ForEach-Object { $_.Value })
    return ($toks.Count -ge 2 -and $toks[0] -eq 'pr' -and ($toks[1] -eq 'create' -or $toks[1] -eq 'merge'))
}

function Get-GhViolations([string]$path) {
    $ext = [System.IO.Path]::GetExtension($path).ToLower()
    $isJs = ($ext -eq '.js' -or $ext -eq '.mjs')
    $viol = @()
    $lines = [System.IO.File]::ReadAllLines($path, [System.Text.Encoding]::UTF8)
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $l = $lines[$i]
        $t = $l.TrimStart()
        if ($isJs) { if ($t.StartsWith('//') -or $t.StartsWith('*') -or $t.StartsWith('/*')) { continue } }
        else { if ($t.StartsWith('#')) { continue } }
        if ($isJs) {
            foreach ($m in [regex]::Matches($l, "(?:spawn|spawnSync|execFile|execFileSync)\(\s*['""]gh(?:\.exe)?['""]\s*,\s*(\[[^\]]*\]|[A-Za-z_]\w*)")) {
                $a = $m.Groups[1].Value
                if ($a.StartsWith('[')) { if (-not (Test-AllowedGhArgs $a)) { $viol += "${path}:$($i+1): $($l.Trim())" } }
                # 변수 인자(래퍼 정의)는 래퍼 호출 지점(gh([...]))에서 검사한다.
            }
            foreach ($m in [regex]::Matches($l, "(?<![\w.])gh\(\s*(\[[^\]]*\])")) {
                if (-not (Test-AllowedGhArgs $m.Groups[1].Value)) { $viol += "${path}:$($i+1): $($l.Trim())" }
            }
        } else {
            if ($l -match 'Get-Command\s+gh(\.exe)?\b') { $viol += "${path}:$($i+1): $($l.Trim())"; continue }
            foreach ($m in [regex]::Matches($l, "(?:^\s*|[;|(]\s*|=\s*|&\s*|\$\(\s*)gh(?:\.exe)?\s+([A-Za-z][\w-]*(?:\s+[A-Za-z][\w-]*)?)")) {
                if (-not (Test-AllowedGhArgs $m.Groups[1].Value)) { $viol += "${path}:$($i+1): $($l.Trim())" }
            }
        }
    }
    return $viol
}

# ── 1) 기대 PASS: 실제 레포 ─────────────────────────────────────────────
$scanRoots = @('scripts', 'slack-bot', 'slack-bot-minimax') | ForEach-Object { Join-Path $repoRoot $_ } | Where-Object { Test-Path $_ }
$files = @()
foreach ($r in $scanRoots) {
    $files += @(Get-ChildItem -LiteralPath $r -Recurse -File -Include *.ps1, *.psm1, *.sh, *.js, *.mjs -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '[\\/](tests|fixtures|node_modules|logs)[\\/]' -and $_.FullName -notmatch '[\\/]tools[\\/]test-' })
}
$real = @()
foreach ($f in $files) { $real += @(Get-GhViolations $f.FullName) }
Report "기대 PASS — 실제 코드($($files.Count)개 파일)에 허용 외 gh 호출 0건" ($real.Count -eq 0) ("위반 $($real.Count)건:`n  " + (($real | Select-Object -First 15) -join "`n  "))

# ── 2) 기대 FAIL: 일부러 gh 를 넣은 픽스처 ───────────────────────────────
$fixture = Join-Path $PSScriptRoot 'fixtures\no-gh\violating-sample.txt'
$tmpPs1 = Join-Path ([System.IO.Path]::GetTempPath()) ("no-gh-fixture-{0}.ps1" -f [guid]::NewGuid().ToString('N'))
Copy-Item -LiteralPath $fixture -Destination $tmpPs1
try { $fv = @(Get-GhViolations $tmpPs1) } finally { Remove-Item -LiteralPath $tmpPs1 -Force -ErrorAction SilentlyContinue }
Write-Host "  (픽스처 검출 $($fv.Count)건 — 기대: pr list / pr view / pr checks / Get-Command gh = 4건, pr create·pr merge 는 허용)"
Report '기대 FAIL — 픽스처의 gh 조회 4건이 검출된다(검출 못 하면 스캐너 고장)' ($fv.Count -eq 4) "검출 $($fv.Count)건(기대 4건)"
Write-Host "  [기대된 FAIL 출력] 픽스처 위반 예시:"
foreach ($v in ($fv | Select-Object -First 4)) { Write-Host "    VIOLATION $($v -replace [regex]::Escape($tmpPs1), 'violating-sample')" }

# ── 3) 동작 확인 ────────────────────────────────────────────────────────
. (Join-Path $repoRoot 'scripts\gissue\gissue-audit-lib.ps1')
$q = @(Invoke-GhPrQuery 'C:\nonexistent' @('pr', 'list'))
Report 'Invoke-GhPrQuery 는 gh 를 실행하지 않고 빈 목록' ($q.Count -eq 0) "Count=$($q.Count)"
# (병합 정합 2026-12-10: Test-GissuePrJudgementAvailable 은 PR #626 쪽 lib 에만 있고 병합 트리에는 호출부가 없어 넣지 않았다.
#  병합 트리의 판정은 git 기반 Get-IssuePrInfo/Get-GitMergedEvidenceForIsn 이 담당한다.)
$ev = Get-GitMergedEvidenceForIsn 1 @('slug:LowyShin/none')
Report 'git 머지 증거: slug 항목·증거 없음은 HasMerged=$false(= 판정 불가, PR 없음 아님)' (-not $ev.HasMerged) ''
. (Join-Path $repoRoot 'scripts\gissue\pr-attribution-lib.ps1')
# (병합 정합 2026-12-10: 병합 트리에서는 gh 로만 가능했던 후보 조회·기등록 판정 함수를 제거했다 (giip 7862).
#  stub 으로 남기는 대신 함수 자체가 없음을 확인한다.)
Report 'pr-attribution-lib: gh 전용 함수(Test-PrAlreadyAttributed/Get-CandidatePrs)는 제거됨' ((-not (Get-Command Test-PrAlreadyAttributed -ErrorAction SilentlyContinue)) -and (-not (Get-Command Get-CandidatePrs -ErrorAction SilentlyContinue))) ''

# (병합 정합 2026-12-10: 병합 트리의 merge-standing-prs 는 [NO-GH] 비활성이 아니라 로컬 git 머지로 동작한다 (giip 7862).
#  실행 대신 정적 확인 — gh 호출이 없고 git merge --squash 를 쓴다.)
$mspText = Get-Content -LiteralPath (Join-Path $repoRoot 'scripts\gissue\merge-standing-prs.ps1') -Raw -Encoding UTF8
Report 'merge-standing-prs: gh 호출 없이 로컬 git squash 머지' (($mspText -match 'git merge --squash') -and ($mspText -notmatch '&\s*gh\s')) ''

$nodeOut = & node -e "import('file:///' + process.argv[1].replace(/\\/g,'/') + '/scripts/gissue/lib/pr-lookup.mjs').then(m => { const r = m.findIssuePrsInRepo(process.argv[1], 1); console.log(JSON.stringify({ok:r.ok, n:r.prs.length, err:r.err||''})); })" $repoRoot 2>&1 | Out-String
Report 'pr-lookup.mjs 는 gh 없이 git 으로 답한다(ok 필드 반환, gh 오류 없음)' (($nodeOut -match '"ok":(true|false)') -and ($nodeOut -notmatch 'gh')) $nodeOut

if ($fail -gt 0) { Write-Host "`n결과: $fail 건 어긋남"; exit 1 }
Write-Host "`n결과: 모든 기대 충족 (기대 PASS 1 + 기대 FAIL 1 + 동작 확인)"
exit 0
