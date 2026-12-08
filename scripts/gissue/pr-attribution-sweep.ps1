# pr-attribution-sweep.ps1 — 머지된 PR 이 쓸어담은 "남의 파일 변경"을 원 PR/원 이슈에 귀속 안내
#                             (giip #2459, 2026-09-14)
#
# 사용자 지시(giip #2459, 2026-09-14):
#   "봇 PR 이 남의 파일 변경을 쓸어담으면 죽은 코드가 조용히 머지된다 →
#    이렇게 되면 다른 머지된 코드는 다른 PR 의 위치를 알려주면 되는 거 아냐?"
#   → 쓸어담는 행위를 **차단하지 않는다**. 이미 머지된 사실을 사후에 양쪽에 알려서,
#     원 PR 이 영구 충돌로 남아 아무도 눈치채지 못하는 상태만 없앤다.
#
# 무엇을 하는가(3단):
#   1순위 귀속 안내   — 머지된 PR 의 실제 파일 목록을 그 PR 소관 이슈의 선언 범위와 대조해 범위 밖
#                       파일을 찾고, 그 파일을 동시에 건드리는 다른 PR(open / closed-unmerged)을 찾아
#                       **양쪽 PR + 원 이슈**에 상호 참조 코멘트를 남긴다(커밋 해시·파일 경로 포함).
#   2순위 고아 PR 정리 — 원 PR 브랜치가 origin/main 대비 실질 no-op(주석/공백만) 이면 "내용이 PR #<n>
#                       (커밋 <hash>)로 이미 반영됨" 코멘트 후 close 한다.
#                       ⚠ **원격 브랜치는 절대 삭제하지 않는다** — 공유 체크아웃이 그 브랜치에 올라가
#                       있으면 고아가 된다(2026-09-14 실측). 실질 no-op 이 아니면 close 하지 않고
#                       "충돌 해소 필요" 로 표시만 하고 사람/후속 세션에 넘긴다.
#   3순위 유입 억제   — 이 스크립트가 아니라 run-gissue-claude.ps1 위임 프롬프트의 [공통 절대 규칙]에
#                       "자신이 수정한 파일만 명시적 경로로 스테이징, git add -A / git commit -a 금지"를
#                       명시하는 것으로 처리했다(giip #2459).
#
# 범위 판정은 새로 만들지 않는다 — pr-gate-sweep.ps1 의 scope-gate 가 쓰는 판정 자원
#   (gissue-audit-lib.ps1 의 Get-PrDiffSummary / Get-IssueDetail / Get-IssueComments /
#    ConvertTo-CommentsText / Invoke-GissueJudge)을 그대로 재사용한다. 상세는 pr-attribution-lib.ps1 상단.
#
# 안전 설계:
#   - **기본은 DryRun** — `-Live` 없이는 코멘트도 close 도 하지 않고 판정 결과만 출력한다
#     (review-done-audit.ps1 과 동일한 관례: 스크립트 기본 dry-run, 스케줄러가 -Live 를 명시 전달).
#   - 판정이 모호하거나 실패하면 무조건 "아무것도 하지 않음" 으로 폴백한다(오탐 코멘트가 놓치는 것보다 해롭다).
#   - 같은 PR 쌍에 이미 귀속 코멘트가 있으면 건너뛴다(매시 실행돼도 중복이 쌓이지 않는다).
#   - 원격 브랜치 삭제 / main 직접 수정 / 머지 되돌리기는 어떤 경우에도 하지 않는다.
#
# 사용:
#   # 최근 6시간 내 머지된 PR 전부 판정만(기본 DryRun)
#   powershell -NoProfile -ExecutionPolicy Bypass -File pr-attribution-sweep.ps1 -Workdir "<프로젝트 컨테이너>" -ApiKey <SK>
#   # 특정 PR 1건만 판정(과거 사고 재현/회귀 확인용)
#   powershell -NoProfile -ExecutionPolicy Bypass -File pr-attribution-sweep.ps1 -Workdir "<프로젝트 컨테이너>" -ApiKey <SK> -PrNumber 740
#   # 실제 코멘트/close 수행
#   powershell -NoProfile -ExecutionPolicy Bypass -File pr-attribution-sweep.ps1 -Workdir "<프로젝트 컨테이너>" -ApiKey <SK> -Live
param(
    [Parameter(Mandatory = $true)][string]$Workdir,
    [string]$ApiKey,
    [string]$ApiBaseUrl = "https://giipfaw.azurewebsites.net/api",
    # [string[]] 로 받는 이유: `powershell -File` 로 실행하면 인자가 전부 문자열 한 토큰으로 넘어와
    # `-PrNumber 740,741` 이 [int[]] 에 바인딩되지 못하고 조용히 빈 배열이 된다(2026-09-14 실측 —
    # 대상 PR 0건으로 아무 경고 없이 종료됐다). 문자열로 받아 직접 쉼표/공백 분리한다.
    [string[]]$PrNumber = @(),
    [double]$SinceHours = 6,
    [int]$Limit = 50,
    [switch]$Live
)

$ErrorActionPreference = 'Stop'

# ── [giip #2613] 이 실행의 AI 행위자(actor) 고정 ───────────────────────────────
# 배경(실측 2026-09-16): giip 코멘트 최근 30일 작성자 1위가 `lowyshin.giip` 3,385건이었다.
#   이건 사람 계정이다(tCorpUser usn=156). 코멘트 SP 가 dbo.lwGetUSNbyat(@ak) 로 작성자를 정하는데,
#   이 함수의 마지막 폴백이 "SK 가 가리키는 CSn 의 tCorpUserRel.isPay=1 사용자"라서, csn 스코프 SK 로
#   코멘트를 쓰면 전부 그 CSn 의 결제자(=사람)에게 귀속됐다. authorUsn 도 거의 전부 NULL 이라
#   사후에 "어느 프로세스가 썼는지"를 확인할 방법이 없었다.
# 이 레포는 DB 직접접속 수단이 없으므로(giip #2645 이식) 쓰기 경로는 giipfaw API 하나뿐이다:
#   scripts/gissue/lib/post-comment.js (giipfaw API) -> 이 주체의 AccessToken 으로 인증한다
# 주체 목록/명명 규칙: scripts/gissue/ai-actors.json, 절차: scripts/gissue/AI_ACTOR_ACCOUNTS.md
# PR 귀속 스윕도 :07 스케줄러 계열이다. author 라벨(gissue-pr-attribution)은 유지한다.
# 주체 이름은 하드코딩하지 않는다 — lib/resolve-actor.js 가 csn-projects.json 의 aiName
# (로컬 AI 이름의 단일 출처) → GIIP_ACTOR 환경변수 → 레지스트리 기본값 순으로 해석한다.
# 자식 프로세스 상속을 위해 해석된 이름을 env 에 확정해 둔다(이미 있으면 그 값이 우선).
if (-not $env:GIIP_ACTOR) {
    try {
        $resolvedActorName = (& node (Join-Path $PSScriptRoot 'lib/resolve-actor.js') --name 2>$null | Out-String).Trim()
        if ($resolvedActorName) { $env:GIIP_ACTOR = $resolvedActorName }
    } catch {}
}

# [ENCODING] pr-gate-sweep.ps1 상단과 동일한 이유 — 이 스크립트도 `powershell -File` 로 직접 실행되고
# Invoke-GissueJudge 가 한글 프롬프트를 stdin 파이프로 넘긴다. PowerShell 5.1 기본 코드페이지(949)로
# 인코딩되면 판정 모델이 ENCODING_ERROR 를 돌려준다(giip #1204/#1210 실측 계열).
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

. (Join-Path $PSScriptRoot 'pr-attribution-lib.ps1')

$DryRun = -not $Live
# "740,741" / "740 741" / -PrNumber 740 -PrNumber 741 어느 형태로 와도 int 목록으로 정규화한다.
$TargetPrNumbers = @()
foreach ($tok in @($PrNumber)) {
    foreach ($piece in ("$tok" -split '[,\s]+')) {
        if ("$piece".Trim() -match '^\d+$') { $TargetPrNumbers += [int]$piece }
    }
}

function Write-AttrLog($msg) {
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    Write-Output "[$ts] [pr-attribution] $msg"
}

# ── giip 이슈 코멘트 등록(pr-gate-sweep.ps1 과 동일 경로 재사용) ─────────
function Add-GiipIssueNote($isn, $body, $label) {
    if ($DryRun) {
        Write-AttrLog "[DRYRUN] giip #$isn 에 귀속 안내 코멘트 등록 예정 ($label). 본문 미리보기:"
        foreach ($l in ($body -split "`r?`n")) { Write-Output "          | $l" }
        return
    }
    # [giip #2645 이식] 이 레포는 DB 직접접속(giipdb/mgmt/addIssueComment.ps1)이 없다 —
    # pr-gate-sweep.ps1 / review-done-audit.ps1 과 동일하게 giipfaw API 경로(lib/post-comment.js:
    # 등록 → 즉시 재조회 → mojibake 검증 → 1회 재시도)를 쓴다. 본문은 UTF-8(BOM) 파일로 넘겨
    # 한글/이모지 깨짐을 막는다(giip #1030).
    # author 라벨($script:AttributionAuthor)은 API 경로에서 클라이언트가 지정할 수 없고
    # $env:GIIP_ACTOR 인증 주체로 결정되므로 인자로 넘기지 않는다. 중복 방지는 author 가 아니라
    # 본문 마커 판정(Test-AlreadyAttributed)이 담당하므로 동작에 차이가 없다.
    if (-not $ApiKey) {
        Write-AttrLog "WARN: -ApiKey 가 없어 giip #$isn 이슈 코멘트를 건너뜁니다(PR 코멘트는 정상 등록됨)."
        return
    }
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("gissue_attr_isn{0}_{1}.txt" -f $isn, [guid]::NewGuid().ToString('N'))
    try {
        [System.IO.File]::WriteAllText($tmp, $body, (New-Object System.Text.UTF8Encoding $true))
        # rule 63: 네이티브 호출에 `2>&1` 리다이렉트를 쓰지 않는다($ErrorActionPreference='Stop' 과
        # 만나면 자식이 경고 한 줄만 내도 NativeCommandError 로 스윕 전체가 죽는다).
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $global:LASTEXITCODE = 0
            & node (Join-Path $PSScriptRoot 'lib\post-comment.js') $isn "@$tmp" $ApiKey $ApiBaseUrl 'note' | Out-Null
            if ($LASTEXITCODE -ne 0) {
                Write-AttrLog "WARN: giip #$isn 이슈 코멘트 등록 실패(post-comment.js exit=$LASTEXITCODE)."
            } else {
                Write-AttrLog "giip #$isn 귀속 안내 코멘트 등록 완료 ($label)."
            }
        } finally { $ErrorActionPreference = $prevEap }
    } finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
}

# ── 본 처리 ─────────────────────────────────────────────────────────────
# giip 7881: 이 스윕의 결과물(PR 코멘트·PR close)은 git 으로 할 수 없고 gh 는 pr create/merge 만 허용된다.
Write-AttrLog '비활성: PR 코멘트·close 는 허용되지 않습니다(giip 7881).'
return

# giip 7862 (사용자 지시 2026-12-08): 스케줄러의 gh 호출을 전부 제거했다.
#   PR 코멘트·close·머지 PR 수집은 git 으로 대체할 수 없어 기능을 뺐다 — 귀속 안내는
#   커넥터 경로(감독 측)가 맡는다. 종전 함수 본문과 도달 불가한 본 처리는 삭제했다.
