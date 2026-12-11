# scripts/cqe — CQE 등록용 스크립트 템플릿

호스트의 CQE 에이전트에 등록해 실행하는 스크립트들의 정본 템플릿을 둔다.
템플릿은 범용으로 쓰고, 대상 CSN 같은 운용 값은 코드에 하드코딩하지 않고
**CQE 등록 파라미터**(스크립트 인자 또는 환경변수)로 주입한다.

| 파일 | 용도 |
|---|---|
| `check-ready-and-launch.ps1` | 5분 CQE 체크 — 대상 CSN에 처리할 건이 있고 스케줄러가 실행 중이 아니면 그 CSN의 스케줄러 정규 실행을 기동한다 (giip 8042, 사양은 `docs/60-operations/hourly-issue-scheduler-runtime.md` §19) |
