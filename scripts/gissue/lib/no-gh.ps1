# no-gh.ps1 — 스케줄러에서 gh CLI 를 제거한 뒤의 공통 로그/판정 규약 (dot-source 전용)
#
# 용도: 사용자 지시 2026-12-08 "스케줄러에서 gh 쓰는 것 전부 제거" 에 따라, 종전에 gh(GitHub API)로 하던
#   PR 목록 검색 / PR 생성·머지·코멘트·종료 / CI 확인 / PR 파일 목록 조회는 더 이상 수행하지 않는다.
#   그 자리에서 판정을 포기하는 모든 지점이 같은 문구를 남기도록 이 한 곳에 모은다.
# 처리: Write-NoGhLog 가 `[NO-GH] ...` 한 줄을 (프로세스당 같은 사유 1회) 출력한다. 쓰기(되돌림·삭제·머지)를 하지 않는다.
# 저장처: 호출 스크립트의 stdout(=gissue 러너 로그 gissue_csn<N>.log 로 흘러간다). 별도 파일·KVS 에 저장하지 않는다.
# 소비처: 사람(로그 확인). 기계가 파싱하는 곳은 scripts/gissue/tests/test-no-gh.ps1 뿐이다.
# 정본 문구: "[NO-GH] 사용자 지시 2026-12-08: 스케줄러 gh 제거 — 이 판정/작업은 수행하지 않음"

$script:NoGhPrefix = '[NO-GH] 사용자 지시 2026-12-08: 스케줄러 gh 제거 — 이 판정/작업은 수행하지 않음'
if (-not $script:NoGhLogged) { $script:NoGhLogged = @{} }

function Write-NoGhLog {
    param([string]$What = '')
    $key = "$What"
    if ($script:NoGhLogged.ContainsKey($key)) { return }
    $script:NoGhLogged[$key] = $true
    $suffix = if ($What) { " ($What)" } else { '' }
    # Write-Host: 값을 반환하는 함수 안에서 호출돼도 반환값을 오염시키지 않는다(KNOW-044).
    Write-Host "$($script:NoGhPrefix)$suffix"
}
