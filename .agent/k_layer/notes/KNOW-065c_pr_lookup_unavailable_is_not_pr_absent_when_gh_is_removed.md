# KNOW-065c — PR 조회가 불가능해진 자리에서 "빈 결과 = PR 없음"으로 읽지 않는다

> 발행: 2026-12-08 · 상태: 설계 근거(테스트로 검증, 라이브 미검증) · 관련: [KNOW-044](KNOW-044_log_callback_pollutes_the_return_value_of_a_value_returning_function.md)

- **근거**: 사용자 지시 2026-12-08("스케줄러 gh 쓰는 것 전부 제거", 정정: `gh pr create`·`gh pr merge` 만 허용). GitHub API 한도 소진이 반복돼 스케줄러가 마비된 것이 이유다.
- **함정**: 스케줄러의 여러 판정(`Test-IssueHasPr`, `audit-review-prs.mjs`, `pr-gate-sweep`, `review-done-audit`)은 gh 의 빈 결과를 곧 "대응 PR 없음"으로 읽고 REVIEW/DONE 을 READY 로 되돌리거나 "PR 없음" 코멘트를 쓴다. gh 호출만 지우면 이 호출이 항상 빈 결과를 돌려주므로 **모든 이슈가 "PR 없음"으로 판정되는 대량 오발동**이 난다(giip #2504 의 `PR #()` 오탐과 같은 계열).
- **처방**:
  1. 조회 함수는 "조회 불가"를 명시적으로 돌려준다(`Invoke-GhPrQuery`=빈 목록 + `[NO-GH]`, `pr-lookup.mjs` `execGh`=`ok:false`).
  2. 빈 결과를 쓰기 근거로 쓰는 호출부는 `Test-GissuePrJudgementAvailable`(현재 항상 false) 또는 `ok:false → undetermined` 분기로 먼저 막는다. 진입 즉시 종료(pr-gate-sweep, pr-attribution-sweep, merge-standing-prs)가 가장 안전하다.
  3. git 으로 얻는 증거는 **양성 증거만** 인정한다(`Get-GitMergedEvidenceForIsn`: 기준 브랜치 커밋 메시지의 `giip <isn>` 흔적 / 머지된 원격 브랜치). 증거 0건 = "판정 불가"(`Known=$false`)이지 "PR 없음"이 아니다. 번호만의 `#N` 은 GitHub PR 번호와 충돌하므로 근거로 쓰지 않는다.
  4. 값을 돌려주는 함수 안에서는 `Write-Output` 대신 `Write-Host` 로 `[NO-GH]` 를 남긴다(KNOW-044: 로그가 반환값을 오염시킨다).
- **회귀 테스트**: `scripts/gissue/tests/test-no-gh.ps1` — 허용 외 gh 호출 0건(기대 PASS), 일부러 gh 를 넣은 픽스처가 검출됨(기대 FAIL), stub 동작.
- **상세·호출 지점 표**: `docs/60-operations/hourly-issue-scheduler-runtime.md` §스케줄러 gh 제거.
