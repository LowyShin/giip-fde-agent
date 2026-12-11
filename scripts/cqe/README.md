# scripts/cqe — CQE 등록용 스크립트 템플릿

호스트의 CQE 에이전트에 등록해 실행하는 스크립트들의 정본 템플릿을 둔다.
템플릿은 범용으로 쓰고, 대상 CSN 같은 운용 값은 코드에 하드코딩하지 않고
**CQE 등록 파라미터**(스크립트 인자 또는 환경변수)로 주입한다.

| 파일 | 용도 |
|---|---|
| `check-ready-and-launch.ps1` | 5분 CQE 체크 — 대상 CSN에 처리할 건이 있고 그 CSN이 지금 처리 중이 아니면 그 CSN의 스케줄러 정규 실행을 기동한다 (giip 8042, 사양은 `docs/60-operations/hourly-issue-scheduler-runtime.md` §19) |

## 큐 제공자(queue provider) 계약

체크는 **그 CSN의 스케줄러가 쓰는 큐**를 물어야 한다. 이 레포에는 DB 직접접근 수단이 없어
기본 큐는 giipfaw API 경유(`scripts/gissue/list-issues.js --csn <N> --queue --json`)지만,
러너가 직접 도는 호스트의 큐는 DB 직접 조회일 수 있다 — 체크가 다른 구현의 큐를 보면
"대상 CSN의 처리 파이프라인을 깨운다"는 요구가 성립하지 않는다.

그래서 큐 조회부는 주입된다.

- 계약: `powershell -NoProfile -ExecutionPolicy Bypass -File <제공자> -Csn <csn>` 를 실행하고
  표준출력에 **`<isn>|<status>` 한 줄씩**만 찍는다. 종료코드 0 = 조회 성공.
  진단·경고는 **표준에러**로 낸다(표준출표를 오염시키면 조회 실패로 접는다).
- 지정: `-QueueProvider <경로>` 또는 환경변수 `GISSUE_QUEUE_PROVIDER`.
  미지정이면 기본 경로(`list-issues.js`)를 쓴다.
- 실패 처리: 제공자가 비정상 종료하거나 계약에 어긋난 출력을 내면(파싱 불가 행) 조용히
  "처리할 건 없음"으로 접지 않고 **종료코드 1 + `[READY-CHECK] ERROR`**로 접는다.

## 등록 파라미터

| 파라미터 | 필수 | 설명 |
|---|---|---|
| `-TargetCsn` | O (환경변수 `GISSUE_READY_CHECK_CSN`) | 대상 CSN 번호. 코드에 하드코딩하지 않는다. |
| `-RepoRoot` | O (환경변수 `GISSUE_REPO_ROOT`) | 호스트의 정본 체크아웃 경로. |
| `-QueueProvider` | N (환경변수 `GISSUE_QUEUE_PROVIDER`) | 큐 제공자 스크립트 경로. |
| `-DryRun` | N | 판정만 하고 기동하지 않는다(등록 직후 검증용). |

회귀 테스트: `scripts/gissue/tests/test-check-ready-and-launch.ps1` (30개 판정, 기대 PASS·FAIL 모두 포함).
