# 2026-12-13 CQE 체크 정정 이식 — PR #630의 실측 정정 2건을 PR #631 구조 위로 (giip 8042)

- 경위: 사용자가 PR #630 링크를 제시했다. #630은 #631과 같은 단계(큐 제공자 주입)를 먼저 시도한 병행 구현으로, 제공자 계약(행 단위 출력)과 테스트 파일이 #631(JSON 계약)과 달라 그대로 머지하면 정본이 둘이 된다. #630 자체는 대체로 닫고, 그 실측 정정 2건만 머지된 구조 위로 이식했다.
- 읽은 파일: `AI_MUST_READ.md`, `AGENTS.md`, rules `00_core_principles.md`·`28_response_report_rule.md`·`39_conduct_toward_customers.md`·`42_completion_by_execution_evidence.md`·`55_information_lookup_order_and_feedback.md`·`59_documentation_sync_with_work.md`, roles `developer.md`, PR #630 본문·diff, PR #631로 머지된 `check-ready-and-launch.ps1` 전문, 러너의 CSN 락 경로(`run-gissue-claude.ps1`의 `$LogDir`·`gissue_csn<csn>.lock`).
- 이식한 정정: ① 기동 트리거를 READY·PENDING·STALE_IN_PROGRESS로 한정(REVIEW·TESTED 백로그만으로는 기동 안 함 — 큐 사양 QUEUE_SPEC에 REVIEW/TESTED가 qprio 3으로 포함됨을 코드로 확인). ② 기본 실행 판정을 호스트 전체 프로세스에서 CSN 단위(CSN 락 파일 PID 생존 + `-OnlyCsn <대상>` 프로세스)로 변경 — 시간별 러너 상시 생존 시 체크가 영영 기동 못 하는 결함의 해소.
- 검증: `test-ready-check.ps1` 43건 전부 통과(신규 12건 포함; 로컬은 powershell→pwsh 심으로 실행), `check-ps1-parse.ps1 -All` 통과, push 후 CI로 전수 확인한다.
