# scripts/cqe — CQE 등록용 스크립트 템플릿

호스트의 CQE 에이전트에 등록해 실행하는 스크립트들의 정본 템플릿을 둔다.
템플릿은 범용으로 쓰고, 대상 CSN 같은 운용 값은 코드에 하드코딩하지 않고
**CQE 등록 파라미터**(스크립트 인자 또는 환경변수)로 주입한다.

| 파일 | 용도 |
|---|---|
| `check-ready-and-launch.ps1` | 5분 CQE 체크 — 대상 CSN에 처리할 건이 있고 스케줄러가 실행 중이 아니면 그 CSN의 스케줄러 정규 실행을 기동한다 (giip 8042, 사양은 `docs/60-operations/hourly-issue-scheduler-runtime.md` §19) |
| `get-issue-queue.ps1` | 기본 큐 제공자 — 대상 CSN의 스케줄러 우선순위 큐를 JSON 배열로 내준다(giipfaw API 경유 `list-issues.js --queue`). 판정 출처를 갈아 끼우려면 이 경로만 바꾸면 된다 |

## 파라미터 주입 (코드 하드코딩 금지)

| 파라미터 | 의미 | 기본값 |
|---|---|---|
| `-TargetCsn` | 대상 CSN (감시할 큐의 CSN) | 없음(필수) |
| `-AuthCsn` | **인증에 쓸 계정**의 CSN — 조회 대상과 분리된다 | `-TargetCsn` |
| `-RepoRoot` | 러너(`scripts/gissue/run-gissue-claude.ps1`)가 있는 체크아웃 | 없음(필수) |
| `-QueueProvider` | 큐 제공자 .ps1 (JSON 배열을 stdout 으로) | `get-issue-queue.ps1` |
| `-RunnerRunningProbe` | 러너 실행 여부 판정 .ps1 (러너 PID 를 stdout 으로) | CIM 직접 조회 |
| `-DryRun` | 판정만 하고 기동하지 않음 | 꺼짐 |

환경변수 폴백: `GISSUE_READY_CHECK_CSN`, `GISSUE_READY_CHECK_AUTH_CSN`, `GISSUE_REPO_ROOT`.

## 판정 코드 (CQE 실행 로그의 정본 기록)

`[READY-CHECK]` 접두사 뒤에 **ASCII 판정 코드**가 온다 — 로그를 기계 판정할 때 이 코드만 근거로 삼는다
(메시지 본문의 한글은 실행 환경의 코드페이지에 따라 `?` 로 깨질 수 있다).

| 코드 | 뜻 |
|---|---|
| `LOCKED` | 이전 체크가 아직 실행 중(10분 미만) — 이번 회차는 건너뜀 |
| `NO_QUEUE` | 처리할 건 0건 — 기동하지 않음 |
| `QUEUE_OK count=<n>` | 처리할 건 n건 (첫 건 isn/status 함께 출력) |
| `ALREADY_RUNNING` | 러너가 이미 실행 중 — 새로 기동하지 않음 |
| `WOULD_LAUNCH` | `-DryRun` — 기동할 상황이지만 실제로 기동하지 않음 |
| `LAUNCHED` | 러너를 기동함 (pid 출력) |
| `ERROR` | 파라미터·경로·조회 실패 — 종료코드 1 (조용히 죽지 않는다) |

## 배치 원칙

이 폴더의 스크립트는 공통 템플릿이다. 실제 호스트에 배치할 때는 **주 사용 레포**(그 호스트에서 실제로 도는 러너가 있는 레포)에 복사해 쓰고, 큐 조회 출처·체크아웃 경로 같은 환경 고유 부분은 복사본에서 그 레포 기준으로 맞춘다. 공통 레포에 호스트 맞춤 개조를 넣지 않는다 (giip 8042).
