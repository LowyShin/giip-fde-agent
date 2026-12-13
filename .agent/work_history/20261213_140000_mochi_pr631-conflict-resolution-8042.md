# 2026-12-13 PR #631 충돌 해소와 병합 정합 (giip 8042)

- 경위: PR #631(큐 제공자 주입 + 조회/인증 CSN 분리, 2026-12-12 세션 산출)이 PR #632(배치 원칙 명시, 같은 날 13:2x 머지)와 같은 문서 3곳(사양 §19·WHATS_NEW·scripts/cqe/README)을 건드려 충돌 상태였다. 사용자가 PR #631 링크를 이 채팅에 제시해 처리를 맡겼다.
- 읽은 파일: `AI_MUST_READ.md`, `AGENTS.md`, rules `00_core_principles.md`·`28_response_report_rule.md`·`39_conduct_toward_customers.md`·`42_completion_by_execution_evidence.md`·`55_information_lookup_order_and_feedback.md`·`59_documentation_sync_with_work.md`, roles `developer.md`, PR #631 본문과 전체 diff.
- 정합 판단: 큐 제공자 주입(`-QueueProvider`)·러너 판정 주입·조회/인증 CSN 분리(`--auth-csn`, 기본값 동일로 하위 호환)는 범용 메커니즘이라 공통 레포에 두는 것이 2026-12-13 배치 원칙과 맞는다. 배치 원칙이 말하는 "복사본에서 맞추는 지점"이 바로 이 주입 지점이며, DB 직접조회 큐 같은 구체 제공자는 주 사용 레포 복사본 쪽에 둔다. §19-1에 배치 원칙 문구를 제공자 주입과 연결해 유지했다.
- 해소: WHATS_NEW는 기준일 2026-12-13 + 12-13 항목 + 12-12 항목 순으로 합치고, README는 파일 표·파라미터 주입·판정 코드(HEAD)와 배치 원칙(main)을 모두 살렸으며, 사양 §19는 HEAD의 메커니즘 서술에 배치 원칙 문구를 삽입했다.
- 검증: 로컬에서 test-ready-check.ps1와 파싱 검사를 돌리고, push 후 CI 전 항목 성공을 확인한 뒤 main에 병합한다(결과는 giip 8042 코멘트에 기록).
