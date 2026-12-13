# 2026-12-13 CQE 체크 배치 원칙 명시 (giip 8042)

- 경위: PR #629로 넣은 CQE 체크 스크립트를 lowy-dp01에 등록하려던 호스트 실측(giip 8042 코멘트, 2026-12-11)에서 결함 3건이 확정됐다 — 템플릿의 큐 조회(`list-issues.js`)가 라이브 러너의 큐 구현과 다름, 대상 CSN의 SK가 호스트에 없음(큐 판정을 라이브 기준으로 바꾸면 무효화), CQE 큐 행의 csn은 에이전트 소속 CSN이어야 하고 대상 CSN은 custom_values로 넣어야 함. 근본 원인은 템플릿을 둔 레포와 라이브 러너 레포가 다른 것이었다.
- 사용자 확정 (2026-12-13): 이 레포는 오픈된 공통 모듈로 유지하고, 커스터마이징이 필요하면 주 사용 레포에 복사해서 쓴다. 어느 쪽에 해당하는지는 수정 내용으로 판단한다.
- 판단: 체크 메커니즘과 파라미터 주입 구조는 공통(이 레포 유지), 큐 조회 출처·호스트 경로·CQE 등록 행 같은 환경 고유 맞춤은 커스터마이징이라 주 사용 레포의 복사본에서 맞춘다.
- 읽은 파일: `AI_MUST_READ.md`, `AGENTS.md`, rules `00_core_principles.md`·`28_response_report_rule.md`·`39_conduct_toward_customers.md`·`42_completion_by_execution_evidence.md`·`55_information_lookup_order_and_feedback.md`·`59_documentation_sync_with_work.md`, roles `developer.md`, 사양 §19.
- 산출물: 사양 §19-1에 배치 원칙 추가·§19-2에 복사본의 큐 구현 명시, `scripts/cqe/README.md`에 배치 원칙 절 추가, WHATS_NEW, 이 이력. 스크립트 본체 변경은 없다(공통 템플릿 유지).
- 후속: 주 사용 레포 복사·큐 판정 개조·CQE 등록·DryRun·라이브 검증은 giip 8042와 그 후속 이슈에서 진행하고 결과를 같은 이슈에 기록한다.
