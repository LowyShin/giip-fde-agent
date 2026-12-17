# 매시 이슈 처리 스케줄러 표준 스펙 — 실행·감시 상세

> 본문(정본): [hourly-issue-scheduler.md](./hourly-issue-scheduler.md) 에서 분리된 절
> 모음이다 (giip #6329 — 500라인 초과 분리). 절 번호는 본문과 동일하게 유지한다.
> 담는 절: §13-5 2시간 초과 실행 · §16 처리 무소식 알람 · §17 본체 비AI 원칙/tKVS · §18 이슈 번호 지정 실행

## 13-5) 2시간 초과 실행 처리 규칙 — 러너 자기 마감시각 + 원인 보고/분할/종료/DONE (giip 4429)

> 근거 이슈: giip 4428(복구 후 실가동 검증에서 발견된 강제 종료 원인 조사) → giip 4429(규칙 구현).
> 코드: `scripts/gissue/lib/overtime-split.ps1`(순수 로직 + 포트 주입), `scripts/gissue/run-gissue-claude.ps1`(Phase 2 `Invoke-GissueOvertimeCheck`),
> `scripts/gissue/gissue-audit-lib.ps1`(`Test-HasSplitCloseMarker`), `scripts/gissue/review-done-audit.ps1`(감사 면제).
> 테스트: `scripts/gissue/tests/test-overtime-split.ps1`, `scripts/gissue/tests/test-overtime-split-residual-items.ps1`(잔여 작업 절 추출 범위 · giip 6431).

### 왜 필요한가 (실측)

매시 :07 인스턴스가 작업 스케줄러 `ExecutionTimeLimit=PT2H` 에 걸려 **외부에서** 강제 종료됐다(이벤트 329, 완료 코드 `0x8007050B`).
외부 종료는 러너가 CSN 락·클레임을 정리할 기회가 없다. 원인은 세 가지가 겹친 구조 결함이었다.

1. **마감 기준 어긋남** — CSN 잡 마감 `RunTimeoutMin`(105분)은 *잡 launch 시각* 기준인데 작업 스케줄러 제한은 *프로세스 시작 시각* 기준이다.
   launch 전 사전 단계(자기 갱신, guard, merge-sweep, reaper)가 인스턴스마다 1~21분 걸려 마감이 제한보다 늦게 걸렸다.
2. **직렬 후처리가 TIMEOUT 판정을 막음** — Phase 2 는 한 CSN 이 끝나면 `Complete-Run`(게이트 스윕·감사·귀속 스윕·worktree 정리)을 직렬로 돌린다.
   그 동안 다른 CSN 잡의 마감 판정이 멈춘다.
3. **저장소 정비 세션에는 시간 캡이 없다** — 이슈별 40분 캡(`[TIMEBOX]`)은 이슈 순회에만 걸려 있다.

### 알려진 결함과 수정 — 포트 출력 혼입 (2026-11-02, giip 4429 후속)

러너의 Log 포트(`Write-Log`)가 `Write-Output` 으로 줄을 흘리면 `Invoke-GissueOvertimeSplit` 의 반환이 `[문자열..., 결과]` 배열이 되어, 러너 로그의 `[OVERTIME] 결과 ... errors=` 가 실제 오류가 없는데도 1 로 찍히고 내용 없는 `[OVERTIME][WARN] ` 줄이 따라왔다(쓰기 0건이라 피해는 없었다). 수정: 포트 호출(`Log`/`StopJob`/`RemoveLocks`)은 `$null = & $Ports.X` 로 출력을 버리고, `Invoke-GissueOvertimeGuard` 는 결과를 `Steps` 를 가진 객체 1개로 고정하며, 러너는 빈 `Errors` 항목에도 원인 안내 문구를 담는다. 순서(원인 코멘트 -> 서브 이슈 -> 종료/락 정리 -> `[SPLIT-CLOSE]` -> DONE)와 fail-closed 조건은 불변. 테스트: `tests/test-overtime-split.ps1` [M2].

### 규칙 (사용자 지시 2026-11-02)

1. 단일 이슈 처리 실행이 한도를 넘기면 먼저 **원인을 그 이슈 코멘트에 보고**한다(무엇을 하다 어디서 시간이 걸렸는지, 모르면 "미상").
2. 남은 작업을 나눌 수 있으면 **서브 이슈로 쪼개 등록**한다(원본 체크리스트 잔여 항목 기준, 최대 5건, 제목 `(원본 giip <isn> 분해 i/N)`,
   `## 완료조건` 에 ` ```verify ` 블록). 같은 원본의 미해결 서브/후속 이슈가 이미 있으면 새로 만들지 않는다(rule 69-4). 기존 서브 이슈 조회가
   실패하면 중복 등록 위험이 있으므로 분할을 보류한다(fail-closed). 나눌 수 없으면 사유 코멘트(`[OVERTIME-NOSPLIT]`) 후 **READY 로 복귀**하고 DONE 하지 않는다.
   **단, 원본이 이미 종결 상태(DONE/CANCELLED/CLOSED)면 READY 로 하향하지 않고** 상태를 그대로 유지한 채 `[OVERTIME-NOSPLIT-KEEP]` 사유 코멘트만 남긴다(`FinalStatus=DONE(preserved)`) — giip 5291 / giip 6739.
   **같은 규칙이 40분 캡(timebox) 분기에도 적용된다** — 아래 §13-5-2 참조(giip 6739). 두 분기는 같은 순수 판정 함수(`scripts/gissue/lib/timebox-status-guard.ps1`)를 공유하며,
   이식본 규칙 문서는 `lowyworkenv/.agent/rules/84_overtime_run_split_rule.md` §2 다(양방향 링크 — giip 2440 선례: 한쪽만 고쳐지는 사고 방지).
   **잔여 작업 항목의 인식 범위** (giip 5200 C5 잔여 · giip 6431 반영): 분할 단위는 원본 본문에서 아래 3종으로 추출한다 —
   ① `## 완료조건` 절의 **미체크 체크박스**(`- [ ]`)만(기존 동작 유지 — 그 절의 서술형 불릿·번호목록은 "무엇을 검증하는지" 설명이지 잔여 작업이 아니다),
   ② **잔여 작업 절**(제목에 남은/잔여/미완료/미처리/미해결/해야 할/할 일/구현 대상/남겨진/후속 작업/다음 작업/TODO 가 match 되는 절)의
   **번호 목록**(`1. ` / `1) `)·**미체크 체크박스**·**일반 불릿**(`- `) 전부, ③ 최근 `[REVIEW-AUDIT:CHECKLIST-REVERT]` 코멘트의 미충족 항목.
   체크된 체크박스(`- [x]`)는 완료로 보고 제외하고, 코드펜스(verify 포함) 안은 어느 절에서도 건너뛴다.
   잔여 작업 절이 **있는데** 인식 가능한 항목이 0건이면 "잔여 작업 절은 있으나 인식 가능한 항목 형식이 없어 분할 불가"로 사유를 구분해
   "원본에 잔여 작업이 아예 없다"와 오판하지 않는다(사유 코멘트 `[OVERTIME-NOSPLIT]`).
3. 그 뒤 **과시간 잡을 종료(Stop-Job)** 하고 이 러너가 만든 락만 정리한다: CSN 락 파일은 *락의 PID 가 이 러너 프로세스일 때만*,
   repo 락은 holder 가 `gissue-csn<이 CSN>:<pid>` 이고 pid 가 죽었을 때만(또는 이 잡 소유일 때만). 다른 CSN·다른 인스턴스(생존 PID)의 락과
   worktree 는 건드리지 않는다.
4. 원본에 **서브 이슈 번호를 코멘트로 달고 DONE** 한다. 코멘트 첫 줄은 `[SPLIT-CLOSE]`, 본문에 "분할 이전" 문구와 서브 이슈 번호를 반드시 넣는다.

실행 순서는 **원인 코멘트 → 서브 이슈 등록 → 잡 종료·락 정리 → 원본 `[SPLIT-CLOSE]` 코멘트 → DONE** 이며, 앞 단계가 실패하면 DONE 으로 가지 않는다
(원인 코멘트 실패 시 분할·DONE 보류, 서브 이슈 일부 등록 실패 시 DONE 보류, 종결 코멘트 실패 시 DONE 보류; 종료·락 정리는 항상 수행).

**rule 57("완료 판정은 실행 결과로만")과의 관계**: 이 DONE 은 "구현 완료"가 아니라 "남은 작업이 DB 에 등록된 서브 이슈로 이전됨"이다.
rule 69-5 가 분해 완료 판정을 *DB 에 실제로 등록된 자식 이슈*로 하도록 정했으므로, 원본 DONE 의 근거는 자식 이슈의 존재다.
각 서브 이슈는 자신의 verify 블록으로 rule 57 을 따로 통과해야 한다(원본에 verify 블록이 있으면 승계하고, 없으면 *의도적으로 실패하는* 블록을 넣어
착수 세션이 교체하게 한다 — 검증 없이 DONE 되는 것을 막기 위해서다).

**감사 면제**: `review-done-audit.ps1` 이 DONE + `[SPLIT-CLOSE]`(첫 줄 마커 + "분할 이전" + 서브 이슈 번호 참조, 3조건)를 확인하면 PR 유무·체크리스트
재판정 *전에* 반환한다. 면제하지 않으면 "PR 없음"으로 되돌려져 분할 → DONE → 되돌림 → 재처리 무한루프가 된다(`[NO-PR-REASON]` 선례, giip 2415).

### 모드와 설정값

| 설정 | 기본값 | 근거 |
| --- | --- | --- |
| `-OvertimeSplitMode` / `GISSUE_OVERTIME_SPLIT_MODE` | `Shadow` | `Off` / `Shadow` / `Live`. 알 수 없는 값은 Shadow. **Live 는 사람이 명시적으로 켠다.** |
| `GISSUE_OVERTIME_RUN_DEADLINE_MIN` | 105 | 태스크 제한 120분에서 직렬 후처리·정리용 15분을 뺀 값(giip 1572 의 105 와 같은 근거). **프로세스 시작 시각** 기준 |
| `GISSUE_OVERTIME_ISSUE_MIN` | 105 | 이슈 1건 처리 시작(`[ISSUE-T0]`) 기준 경과 임계 |
| `GISSUE_TASK_LIMIT_MIN` | 120 | 작업 스케줄러 `ExecutionTimeLimit` 을 러너에 알려준다. 위 두 값은 `제한 - 10분` 이하로 강제 보정된다 |

- **Shadow(기본)**: 검사는 수행하되 `[OVERTIME] 결과 mode=Shadow …` / `[OVERTIME-SHADOW] would: …` 로그만 남긴다. 코멘트·서브 이슈 등록·종료·락 정리·상태전이 쓰기는 0건이다.
  기존 `RunTimeoutMin`/TIMEOUT/ZOMBIE 경로는 그대로 동작한다.
- **Live**: 자기 마감시각에 규칙 1~4 를 수행한다. 처리 중인 이슈가 없으면(저장소 정비·대기 단계) 규칙 1·2·4 대상이 없으므로 원인만 기록하고,
  기존 TIMEOUT 경로가 *외부 강제 종료보다 먼저* 같은 회차에서 잡을 종료한다.
- 처리 중 이슈는 잡 출력의 `[ISSUE-T0] isn=<n> status=<S> utc=<iso>` / `[ISSUE-END] isn=<n>` 표식으로 안다(`Receive-Job -Keep`).

### 운영 가이드 (유저가이드)

- 켜기(사람 결정): 작업 스케줄러 실행 환경에 `GISSUE_OVERTIME_SPLIT_MODE=Live` 를 주거나 러너에 `-OvertimeSplitMode Live` 를 준다. 먼저 Shadow 로 며칠 돌려
  `[OVERTIME-SHADOW] would:` 로그가 의도와 맞는지 확인한 뒤 전환한다.
- Live 전환 전 확인할 것: ① `[OVERTIME] 결과` 로그의 `steps`/`final` ② 서브 이슈 verify 블록이 자동 생성 불가한 경우 *의도적 실패 블록*이 들어가므로 착수 세션이 교체해야 함
  ③ 분할이 잔여 체크리스트 항목 단위의 *결정적 분할*이라 항목 간 독립성은 보장하지 않음.
- 이 규칙은 태스크 정의(`ExecutionTimeLimit`, `MultipleInstancesPolicy`)를 바꾸지 않는다.
- **위 세 한계는 giip 4431(4429 후속)에서 모두 해소됐다** — 아래 §13-5-1 참조.
- **종결 상태는 되돌리지 않는다 (giip 6739)**: 40분 캡(§13-5-2)·2시간 초과 NOSPLIT(§13-5 규칙 2) 어느 쪽이든
  원본 이슈가 이미 `DONE`/`CANCELLED`/`CLOSED` 면 READY 로 하향시키지 않는다. 이슈 화면에는
  `[TIMEBOX-DONE-PRESERVED]` / `[OVERTIME-NOSPLIT-KEEP]` 코멘트만 남고 상태는 그대로다.

### 13-5-1) 2시간 강제 종료 잔여 원인 해소 (giip 4431, 4429 후속)

> 근거 이슈: giip 4428(원인 판정) → giip 4429(러너 자기 마감시각 규칙) → **giip 4431**(4429 범위 밖으로 남겼던 구조 결함 3건 해소 + 조사 2건).

giip 4429 의 "한계(알려진 미해결)" 3건을 각각 독립 PR 로 해소했다.

| 항목 | 문제 | 해법 | 코드 / 테스트 |
| --- | --- | --- | --- |
| **1. 직렬 `Complete-Run` 이 마감 판정을 막음** | 한 CSN 의 사후 스윕(게이트·감사·귀속·worktree 정리) 5~7개가 동기로 연달아 돌아 1시간+ 걸리면(CSN 47 실측 02:50~04:09) 그동안 다른 잡의 과시간/TIMEOUT/좀비 판정이 통째로 멈췄다 | `Complete-Run` 은 선점 해제·종료 기록만 즉시 하고 `$r.Done=$true` 후 사후 스윕을 큐에 쌓는다. Phase 2 `while` 루프가 매 바퀴 **반복당 시간예산**(기본 90초, 최소 1건 보장) 안에서 큐를 펌프하고 양보 — 한 스윕이 길어도 다음 바퀴의 마감 판정을 막지 않는다. 루프 종료 후 `-Drain` 으로 잔여 전부 처리(Option A) | `lib/run-finalize.ps1`(순수 로직 + 포트), `run-gissue-claude.ps1`(`Invoke-GissuePostProcessStep`/`Invoke-GissuePostProcessPump`). 테스트 `tests/test-complete-run-nonblocking.ps1`(이 이슈 verify 블록). 예산 상수 `GISSUE_POSTPROC_BUDGET_SEC`(기본 90) |
| **2. REPO-MAINT 세션에 시간 캡 없음** | 이슈별 40분 캡은 이슈 순회에만 있었다. TIMEOUT(105분)으로 회수된 잡 출력이 전부 저장소 정비 세션의 엔진 호출 줄에서 끝났다 | 정비 세션의 `Invoke-GissueEngine` 호출을 이슈 순회와 **동일한 내부 `Start-Job` + `Wait-Job -Timeout` 폴링**으로 감싸 캡(기본 20분)을 둔다. 초과 시 `Stop-Job`/`Remove-Job` 후 이슈 순회로 진행(정비 세션은 멱등) | `run-gissue-claude.ps1` REPO-MAINT 블록. 캡 상수 `$RepoMaintDeadlineMin`(기본 20, `GISSUE_REPO_MAINT_CAP_MIN` 로 덮어씀) |
| **3. 외부 종료·마감 정리 시 잡 출력 유실** | `Receive-Job`→`out.log` 가 `Complete-Run` 에서만 호출돼 정상 종료 경로에서만 `gissue_csn<N>.out.log` 가 채워졌다. 외부 PT2H 종료로 러너가 죽으면 그 CSN 내부 단계가 사후에 전혀 남지 않았다 | Phase 2 `while` 루프가 running 잡마다 매 바퀴 `Receive-Job -Keep` 결과를 `out.log` 에 **증분 append**. `-Keep` 은 매번 전체 버퍼를 돌려주므로 `OutLogWritten` 카운터로 아직 안 쓴 꼬리만 골라 이중 기록 방지. `Complete-Run` 은 `-Final`(버퍼 소비)로 최종 flush — 증분 경로로 일원화 | `lib/job-out-tail.ps1`(순수 로직 `Split-GissueJobOutTail`), `run-gissue-claude.ps1`(`Write-GissueJobOutIncremental`). 테스트 `tests/test-job-out-incremental.ps1` |

**조사 항목(코드/조치 근거는 이슈 코멘트에 기록)**:
- **항목 4 — 06:07 인스턴스 120분 무기록 구간**: guard 이후 로그가 없던 구간. 1차 가설은 (a) 엔진(claude) 호출이 로그인/connectors 경고에서 블록, (b) `Start-Job` 출력 유실, (c) 외부 PT2H 종료가 `Receive-Job` 전에 발생. (c)는 **항목 3 구현으로 증분 보존돼 다음 회차부터 사후 재구성이 가능**해졌다 — 무기록 구간의 실제 원인 좁히기는 운영(lowyworkenv) 런타임 로그가 필요하다.
- **항목 5 — reaper 직렬 종료가 사전 단계를 5~9분 늘림**: Phase 0 reaper 가 외부 종료가 남긴 claude 고아 10~15개를 순회 처리. 병목은 `Stop-Process` 자체가 아니라 PID 당 조상/자손/커맨드라인 조회(하위 프로세스 호출)다. 이미지명 기준 일괄 종료는 금지(PID 지정 `Stop-Process -Id` 만, giip #2673). 조치 후보는 reaper 사전 단계 시간 상한 — 상세는 이슈 코멘트 참조.

**운영 이식**: 정본은 giip-fde-agent 이고 lowyworkenv 는 운영 사본이다. 위 3건은 정본에 먼저 머지됐고(PR #373/#375/#378), 운영 이식은 정본 머지 이후 추적 항목이다.

### 13-5-2) 이슈별 40분 캡(timebox) — 종결 상태는 READY 로 되돌리지 않는다 (giip 6739)

> 근거 이슈: giip 6739 (https://giip.littleworld.net/ko/admin/giip-issues/6739) — 40분 캡 분기가 원본 이슈의
> 현재 DB 상태를 조회하지 않고 무조건 READY 로 되돌려, 세션이 완료 증거(머지된 PR·verify PASS)로 올린 DONE 을
> 지워버리던 결함. 실측: giip 6654 가 PR 4개 머지 · verify PASS · tKB 등록까지 끝내 DONE 이 된 뒤 6분 만에 READY 로 복귀.
> 코드: `scripts/gissue/lib/timebox-status-guard.ps1`(순수 판정), `scripts/gissue/run-gissue-claude.ps1`(40분 캡 분기).
> 테스트: `scripts/gissue/tests/test-timebox-guard.ps1`.

**배경**: 이슈 1건 처리가 40분 캡(`IssueEngineDeadlineMin`)을 초과하면 러너는 강제 정리한 뒤 **READY 로 되돌려**
다음 :07 실행이 이어받게 한다(giip #1565 의 TIMEBOX 관례 — 잔여 작업은 후속(캐리어오버) 이슈로 분리한다).
이 READY 전이는 예전에는 **원본 이슈의 현재 DB 상태를 조회하지 않고** 무조건 실행됐다. 그런데 큐가 돌려주는
`$issue.Status` 는 **큐 선택 시점의 라벨**(예: `STALE_IN_PROGRESS`)이라 DB 의 실제 상태가 아니다 — 이 값으로
종결 여부를 알 수 없다.

**규칙 (giip 6739)**:
1. READY 로 되돌리기 전에 원본 이슈의 **현재 DB 상태와 현재 제목**을 조회한다(`lib/only-isn.ps1` 의
   `Get-GissueIssueByIsn` — 큐가 아니라 전 상태를 조회하므로 DONE 도 보인다). 조회 실패(예외·행 없음·CSN 불일치)면
   fail-open 으로 큐 라벨을 대체값으로 쓴다.
2. 현재 상태가 **종결 상태**(`DONE`/`CANCELLED`/`CLOSED` — `lib/timebox-status-guard.ps1` 의 순수 판정)면
   **READY 로 되돌리지 않는다**(상태 전이 호출 자체를 하지 않는다). 사유 코멘트(`[TIMEBOX-DONE-PRESERVED]`)만 남긴다.
3. 종결 상태면 **후속(캐리어오버) 이슈도 등록하지 않는다** — 잔여 작업이 없고 이미 종결된 상태다.
4. 종결 상태가 아니면 기존 동작(후속 이슈 등록 + READY 복귀)을 유지한다. 다만 후속 이슈의 **제목과 본문은
   조회한 현재 제목·현재 상태**로 만든다(본문 라벨은 `원본 상태(캡 초과 시점, DB 실측)` — 큐 라벨이 아님을 드러낸다).
5. **조회 상태 목록은 보존 집합을 전부 담아야 한다 (giip 6814)** — 위 1번의 조회는 `lib/only-isn.ps1` 의
   `Get-GissueIssueByIsn` 이고, 그 조회 상태 목록은 `Get-GissueIssueLookupStatuses` 한 곳에서 나온다.
   목록에 없는 상태는 **조회 Row=null → fail-open → READY 복귀**가 되므로, 보존 집합에 있는 상태가
   조회 목록에 빠져 있으면 그 상태는 **보존되지 않는다**(규칙 2·3 은 "적용되지만 아무 효과가 없는" 상태).
   실측(giip 6814): 목록에 `CANCELLED`/`CLOSED` 가 없어, 규칙 2·3 이 보호한다고 선언한 종결 상태 3종 중
   **2종이 실제로는 READY 로 되돌려졌다**. 목록은 `PENDING,READY,IN_PROGRESS,REVIEW,TESTED,NEEDS_DECISION,DONE,CANCELLED,CLOSED` 다.
   불변식은 회귀 테스트 `tests/test-timebox-guard.ps1` G 절이 고정한다(보존 집합 ⊆ 조회 목록).

**왜 완료 위조성 하향인가**: DONE 은 세션이 완료 증거를 근거로 올린 종결 상태다. 캡 초과 처리가 이를 READY 로
덮어쓰면 사람이 보는 이슈 화면은 "처리 완료"에서 "대기"로 되돌아가 세션의 완료 보고와 모순된다
(rule 57 "완료 판정은 실행 결과로만" 의 반대편 — 완료 증거를 지우는 방향). 같은 계열 결함의 2시간 초과 NOSPLIT
경로 counterpart 는 위 §13-5 규칙 2 의 예외 조항(giip 5291)에 적었다.

**사용자 화면에서 보이는 것**: 이슈 코멘트에 `[TIMEBOX-DONE-PRESERVED]` 가 붙고, 이슈 상태는 원래 상태(DONE 등) 그대로다.
(그 전에는 `[TIMEBOX]` 코멘트와 함께 상태가 READY 로 되돌아가 있었다.)

**같은 규칙의 다른 분기·다른 레포 — 양방향 링크 (giip 6739 · giip 6762)**: 위 규칙은 **40분 캡 분기**의 것이고,
**2시간 초과 NOSPLIT 분기**(위 §13-5 규칙 2)도 **같은 "종결 상태를 READY 로 하향시키지 않는다" 규칙**을 갖는다.
두 분기·두 레포에 같은 규칙이 흩어져 **한쪽만 고쳐지는 사고**(giip 2440 선례)를 막기 위해 상호 참조한다.

| 방향 | 위치 | 상호 링크 |
| --- | --- | --- |
| 정본 → 이식본 | 이 문서(정본 `giip-fde-agent`) §13-5 규칙 2 · §13-5-2 | 이식본 규칙 문서 `lowyworkenv/.agent/rules/84_overtime_run_split_rule.md` §2 |
| 이식본 → 정본 | 이식본 규칙 문서 `lowyworkenv/.agent/rules/84_overtime_run_split_rule.md` §2 | 이 문서 §13-5 규칙 2 · §13-5-2 |

- **판정 로직은 한 벌이다**: 두 분기·두 레포 모두 `scripts/gissue/lib/timebox-status-guard.ps1` 의
  `Test-GissueTimeboxPreserveStatus` / `Get-GissueTimeboxStatusDecision` / `Format-GissueTimeboxPreservedComment` 를 쓴다.
  **심볼 이름과 마커(`[TIMEBOX-DONE-PRESERVED]`)는 양쪽에서 동일**하게 유지한다 — 이름이 어긋나면 한쪽만 고쳐진다.
- **알려진 지식**: [.agent/k_layer/notes/KNOW-060_timebox_cap_branch_must_not_downgrade_a_terminal_status_to_ready.md](../../.agent/k_layer/notes/KNOW-060_timebox_cap_branch_must_not_downgrade_a_terminal_status_to_ready.md)
  (판정 입력 함정·종결 상태 3종·fail-open·정적 검사의 탐욕적 통과 배제).
- **주의 — 한쪽만 고쳐지지 않으려면**: 이 규칙을 바꾸는 PR 은 **두 분기**(40분 캡 · 2시간 초과 NOSPLIT) 양쪽의
  배선을 함께 확인하고, 회귀 테스트(`scripts/gissue/tests/test-timebox-guard.ps1` · `scripts/gissue/tests/test-overtime-split.ps1`)를
  함께 돌린다. 판정 함수를 분기별로 따로 만들면 그때부터 한쪽만 고쳐지는 구조가 된다.

### 13-5-3) 시간 캡 후속(캐리어오버) 이슈를 종결하면 원본(체인 부모)도 종결한다 (giip 7261)

> 근거 이슈: giip 7261 (https://giip.littleworld.net/ko/admin/giip-issues/7261) — 40분 캡 초과로 남은 잔여본.
> 선례: giip 6806 / giip 6837 (분해본 종료 시 원본 giip 6806 을 함께 종결), giip 4429 (2시간 초과 분할 종결 · `[SPLIT-CLOSE]`).

**문제(실측)**: 40분 캡 분기(§13-5-2)는 잔여 작업을 후속(캐리어오버) 이슈로 등록하고 **원본을 READY 로 되돌린다**(§13-5-2 규칙 4).
그런데 READY 인 원본은 **다음 :07 이 다시 잡는다** — 그리고 또 40분을 넘기면 또 캡 초과가 되어 **또 다른 후속 이슈**가 만들어진다.
중복 방지 규칙은 *미해결* 후속이 있을 때만 새 등록을 멈춘다(rule 69-4 / giip 6679) → **후속이 종결된 뒤에는 새 후속이 또 생긴다.**
즉 **원본을 DONE 으로 닫지 않으면 잔여가 통째로 증식**한다.

**실측 증식 사례** — 하나의 40분 캡 결함 수정이 7노드로 늘었다.

| 순서 | 이슈 | 내용 | 종결 상태 |
| --- | --- | --- | --- |
| 1 | giip 6739 | 원본 결함 진단 | DONE |
| 2 | giip 6756 | 6739 의 캡 초과 잔여본 | DONE |
| 3 | giip 6762 | 정본 반영 지시 | READY (미종결 — 잔여 ①~④ 는 모두 종료) |
| 4 | giip 6764 | 6762 의 캡 초과 잔여본 (구현 PR #593 머지) | DONE |
| 5 | giip 6806 | 6762 의 2회 연속 캡 초과 분해본 | DONE |
| 6 | giip 6837 | 6806 의 캡 초과 잔여본 | DONE |
| 7 | giip 7261 | 6762 의 재캡 잔여본 (본 절의 유발점) | — |

giip 6806 과 giip 6837 은 종결할 때 **원본 giip 6806 까지 함께 닫았는데**(체인 1단계), giip 6762(조부모)는 닫히지 않아
2026-12-04 에 다시 캡 초과가 되어 giip 7261 이 생겼다 — **한 단계만 닫으면 그 위는 계속 증식한다.**

**규칙**:
1. **시간 캡 후속(캐리어오버) 이슈를 DONE 으로 종결할 때, 그 잔여의 원본(체인 부모)도 잔여 작업이 모두 종료됐다면 함께 종결한다.**
   후속만 닫고 원본을 READY 로 남기면 증식이 반복된다(위 표).
2. 원본을 종결할 때는 **첫 줄이 `[SPLIT-CLOSE]`** 인 코멘트를 남기고, 본문에 **"분할 이전"** 문구와 **서브(후속) 이슈 번호**를 반드시 적는다 —
   `scripts/gissue/gissue-audit-lib.ps1` 의 `Test-HasSplitCloseMarker` 가 이 3조건(첫 줄 마커 + "분할 이전" + 이슈 번호 참조)으로 감사 면제를 판정한다.
3. **원본에 미완료 잔여가 남아 있으면 원본을 종결하지 않는다** — 이 종결은 "잔여가 서브 이슈로 이전됨"을 뜻한다(rule 69-5 와 같은 의미).
4. 이 규칙은 2시간 초과 분할 경로(§13-5 규칙 4)의 `[SPLIT-CLOSE]` 관례와 **같은 마커 형식**을 쓴다 — 두 경로의 마커가 어긋나면 한쪽만 고쳐지는 사고(giip 2440)가 된다.

- **알려진 지식**: [.agent/k_layer/notes/KNOW-063_timebox_followup_chain_parent_must_be_closed_when_the_followup_completes.md](../../.agent/k_layer/notes/KNOW-063_timebox_followup_chain_parent_must_be_closed_when_the_followup_completes.md)
  (증식 사례·종결 순서·마커 3조건·한 단계만 닫으면 위가 계속 증식한다는 사실).
- **회귀 고정**: `scripts/gissue/tests/test-timebox-guard.ps1` H 절이 이 절과 KNOW-063 의 사라짐을 회귀 테스트로 고정한다(돌연변이 자기검증 포함).

### 13-5-4) 캡 초과 도돌이표 차단 — 연속 캡 초과 카운팅과 4시간 쿨다운 (giip 2667)

> 근거 이슈: giip 2667 (https://giip.littleworld.net/ko/admin/giip-issues/2667) — 캡 초과로 READY 로
> 되돌아간 이슈가 큐 정렬("오래 대기한 순") 때문에 다음 실행에 또 1순위로 뽑혀 캡을 반복 소모하는
> 도돌이표. 규칙 문서: lowyworkenv `.agent/rules/69_decompose_long_running_work.md`.
> 코드: lowyworkenv `scripts/gissue/timebox-guard.ps1`(순수 판정) + `scripts/gissue/run-gissue-claude.ps1`(배선).
> 테스트: lowyworkenv `scripts/gissue/tests/test-timebox-guard.ps1` · `test-skip-reason-suppression.ps1`.

**배경**: 40분 캡 처리(§13-5-2)는 캡을 넘긴 이슈를 READY 로 되돌려 다음 :07 이 이어받게 한다. 그런데
큐 정렬은 "오래 대기한 순"(`elapsed_min DESC`)이라, 되돌아간 그 이슈는 대기시간이 더 길어져 **또 1순위**로
뽑힌다. 캡 초과 1회당 가용 시간 중 40분을 태우고 후속 이슈만 1건씩 늘며 진행은 0이 된다.
실측(giip 2667, 2026-09-18): CSN 47 의 READY 백로그가 8시간 동안 49 → 56 으로 늘었고, isn=2523 은
약 71시간 동안 큐 머리를 점유한 채 매 실행 40분을 소모했다.

**규칙**:

1. **연속 캡 초과를 센다** — 캡을 초과할 때마다 그 이슈의 연속 초과 횟수(strikes)를 상태파일
   `scripts/gissue/logs/timebox_overrun_state.json` 에 기록한다(키=isn, 값=`Strikes` /
   `LastOverrunUtc` / `Overruns`(최근 10건) / `DecomposedAtUtc`).
2. **1회 초과하면 4시간 쿨다운** — strikes ≥ 1 이고 마지막 캡 초과로부터 **4시간**이 지나지 않았으면
   그 이슈를 이번 실행의 큐에서 제외한다. 제외 사실은 이슈 코멘트로 남긴다 —
   첫 줄 `[SKIP-REASON]`, 본문 "타임박스 쿨다운으로 이번 실행 큐에서 제외 — 연속 캡 초과 N회,
   마지막 초과 <시각> — 쿨다운 4시간 중 약 X시간 남음". 쿨다운 시간값은 러너의
   `$ReviewRecheckCooldownHours = 4` 를 REVIEW/TESTED 재검증 쿨다운(§18-4)과 함께 쓴다.
3. **2회 연속이면 쿨다운이 아니라 자동 분해** — 연속 캡 초과 2회 **또는** 게이트 누적 되돌림 2회가 되면,
   구현 세션 대신 **분해 세션**(15분 캡, 코드 수정 금지)이 원본을 독립 완료 가능한 작은 이슈들로 쪼개
   READY 로 등록한다(자식 제목에 `(원본 giip #<isn> 분해 <i>/<N>)` 마커). 임계값 2는
   `pr-gate-sweep.ps1` 의 사람 에스컬레이션 임계값(3)보다 작게 둬서, 사람에게 가기 전에 분해가 먼저
   시도되게 한다. 분해마저 실패했을 때만 NEEDS_DECISION 으로 올린다. 미해결 후속이 이미 있으면
   새 후속·자식을 만들지 않는다(rule 69-4).
4. **카운터 리셋** — 캡 이내 정상 완료 시, 자동 분해 완료 시 기록을 지운다. 분해 완료는
   `DecomposedAtUtc` 만 남겨 재분해를 막는다. 단, 재분해 방지의 정본은 상태파일이 아니라
   **DB 의 자식 이슈 존재 여부**다(rule 69-5 — 상태파일은 로그 디렉터리에 있어 유실될 수 있다).
5. **fail-open** — 기록이 없거나 마지막 초과 시각을 파싱할 수 없으면 쿨다운을 걸지 않고 처리 시도한다
   (기존 동작 유지).

**게이트 되돌림도 같은 도돌이표다**: PR 게이트가 REVIEW→READY 로 되돌리는 것도 캡과 별개로 도는
두 번째 재시도 루프다. 누적 되돌림 횟수는 상태파일이 아니라 **GIIP DB 코멘트를 매번 세어** 구하고
(마커 집계는 `CHARINDEX` — `LIKE` 는 대괄호를 문자클래스로 해석해 조용히 0건이 된다), 같은
임계값(2회)으로 분해 경로에 태운다.

**실측 사례 (2026-12-07, CSN 70442)**: giip 7695 가 07:34 캡 초과로 강제 정리돼 READY 로 복귀하고
후속 giip 7713 이 분리된 뒤, 두 이슈 모두 `[SKIP-REASON] 타임박스 쿨다운 (체인 루트 7695)` 으로
4시간 동안 큐에서 제외됐다 — 이 절의 규칙 2가 그대로 동작한 기록이다.

**구현 위치와 격차 (2026-12-07 대조)**: 이 규칙의 구현 정본은 **lowyworkenv 복사본**에만 있다
(giip 2667, lowyworkenv PR #808). 운영 호스트(lowy-dp01)의 러너는 그 복사본으로 돌고 있어 실제
동작은 이 절이 정본이다. **이 레포(giip-fde-agent)의 러너에는 아직 이식돼 있지 않다** — 이 레포의
`scripts/gissue/lib/timebox-status-guard.ps1` 은 이름이 비슷하지만 §13-5-2 의 종결 상태 보존 판정으로,
쿨다운 판정과는 다른 파일이다. 이 절은 그 격차를 숨기지 않고 기록해 둔 것이며, 이식 여부는 별도
판단으로 남긴다.

### 13-5-5) READY 복귀 구조화 기록 — 사유 코드와 시도 횟수 (giip 8428)

**배경 실측 (2026-12-17, giip 8429)**: 전이 기록 직접 집계로 2026-12-10 내지 12-16 CSN 47에서
착수 232건, READY 복귀 197건, DONE 전이 47건을 확인했다. 같은 이슈의 반복 왕복(3회 이상)은
4건뿐이고, 복귀의 본체는 선점한 세션이 죽어 IN_PROGRESS 가 방치됐다가 대량으로 복귀하는
패턴이었다(측정 시점 IN_PROGRESS 52건 중 34건이 최신 코멘트 90분 이상 경과한 죽은 선점).
복귀 경로마다 기록 형식이 달라 원인별 집계와 시도 횟수 파악이 안 되던 것이 구조 원인이다.

**규칙**: 스크립트가 이슈를 READY 로 되돌릴 때는 복귀 기록을 고정 형식으로 남긴다.

- 첫 줄: `[READY-RETURN] code=<사유 코드> attempt=<이번 복귀를 포함한 누적 횟수>`
- 사유 코드 집합: TIMEBOX_CAP, OVERTIME_NOSPLIT, DEAD_PREEMPT, AUTO_UNBLOCK,
  SESSION_INCOMPLETE, GATE_REVERT, AUDIT_REVERT, RESTORE, UNKNOWN
- 시도 횟수는 이슈 코멘트의 복귀 표식([READY-RETURN] + 기존 [TIMEBOX]/[OVERTIME-NOSPLIT])을
  세어 구한다. 조회·파싱에 실패하면 횟수를 지어내지 않고 구조화 기록만 건너뛴다(fail-open).
- 본문에는 사유, 진행 지점, 남은 항목 수, 후속 이슈 번호, 재개 안내를 필드로 남긴다.

**구현**: 순수 판정·집계·포매터는 `scripts/gissue/lib/ready-return-lib.ps1` 한 벌로 모으고,
회귀 테스트는 `scripts/gissue/tests/test-ready-return-lib.ps1` 이다. 같은 lib 에 죽은 선점
회수 판정(무활동 90분 기준, giip 8209 규격 — 종결 상태는 회수하지 않음)도 순수 함수로 둔다.
배선 현황: 40분 캡(TIMEBOX) 분기가 구조화 기록을 남긴다. 오버타임 NOSPLIT 분기는
giip 8428 체크리스트의 후속 단위다.

**죽은 선점 기계 회수 (giip 8428 단위 2)**: STALE_IN_PROGRESS 는 큐 우선순위 qprio 1 로
READY 전건 뒤에 있어, READY 가 수백 건 쌓이면 회차 예산 안에 [D] 세션 회수 구간까지 닿지
못하고 죽은 선점이 잔량으로 쌓인다. 그래서 러너는 큐 조회 직후·이슈 순회 전에 기계 회수
단계를 둔다.

- 후보: 큐 행 중 STALE_IN_PROGRESS 이면서 ElapsedMin 90 이상. ElapsedMin 은
  [USER-REQUEST] 이슈에서 등록 시각 기준이라 무활동을 과대평가할 수 있어 후보 필터로만 쓴다.
- 판정: 이슈 상세를 재조회해 현재 상태가 IN_PROGRESS 이고 최신 활동(최신 코멘트 시각,
  없으면 등록 시각) 기준 무활동 90분 이상일 때만 회수한다. 종결 상태는 회수하지 않는다.
- 실행: READY 전이를 먼저 하고, 성공했을 때만 `[READY-RETURN] code=DEAD_PREEMPT` 구조화
  기록(시도 횟수, 직전 활동 요약)을 게시한다. 전이·조회 실패는 fail-open — 큐 행을 그대로
  둬서 [D] 세션 회수가 이어받는다.
- 회수 성공 행은 이번 회차 큐에서 제거하고 다음 회차에 READY 최우선으로 재진입한다.
  무활동 60분 이상 90분 미만 구간은 종전대로 [D] 세션이 회수하므로, 같은 이슈를 두 경로가
  겹쳐 되돌리지 않는다.
- 회차당 상한 50건, 초과분은 다음 회차로 이월한다. 번호 지정 실행(-OnlyIsn)에서는
  회수 단계를 건너뛴다.

### 13-5-6) CSN별 상태 변경 로직의 GIIP 정본화 (Lowy님 지시 2026-12-17, giip 8428)

**원칙**: 지정한 CSN의 상태 변경 로직은 GIIP에서 보고 변경할 수 있어야 하고, GIIP에서
변경하면 그 CSN을 돌리는 모든 머신이 다음 실행부터 변경된 로직을 적용한다. 머신별
로컬 파일에 고정된 값이 정본이 아니다. 로직을 바꾸는 데 코드 배포가 필요하면 이 원칙을
어긴 것이다.

**정본 저장**: 로직 정의는 GIIP DB에 CSN 단위로 보관한다 (저장 위치 — 전용 테이블인지
기존 파라미터 테이블인지는 구현 단위에서 확정하고 이 절에 기록한다). 정의는 구조화
값(JSON)으로 두고, CSN마다 독립이다. 1차 적용 범위인 READY 복귀 로직의 항목은 다음과
같다.

- 죽은 선점 회수: 사용 여부, 무활동 임계값(분, 현행 90), 회차당 상한(현행 50)
- 보류 제외: 보류 표식이 있는 이슈와 결정 상태 이슈를 회수·복귀 대상에서 제외하는 규칙
- 복귀 상한: 같은 이슈의 누적 복귀 횟수 상한과 상한 도달 시 전이 대상
- 구조화 기록: 사유 코드 집합(§13-5-5)과 기록 사용 여부

**조회·변경 면**: 관리자 화면에서 CSN별로 현재 로직 정의를 보고 수정한다. 변경할 때는
변경자·시각·변경 전후 값을 GIIP에 이력으로 남긴다. 조회·저장은 기존 관리 API 패턴
(byAK/bySk SP)을 따른다.

**적용 경로**: 러너는 CSN 처리를 시작할 때 그 CSN의 로직 정의를 GIIP에서 읽고, 그
회차 전체에 읽은 정의를 적용한다. 실행 중인 회차는 시작 시점에 읽은 정의로 끝까지
처리하고, 변경은 다음 회차부터 적용된다. 어떤 정의로 처리했는지는 회차 실행 기록에
정의의 개정 번호를 남겨, GIIP에서 "언제 어떤 로직으로 처리됐는지"를 대조할 수 있게
한다.

**폴백**: GIIP 조회에 실패한 회차는 ① 직전 회차에 성공한 조회값의 로컬 캐시 →
② 코드 기본값 순으로 적용하고, 폴백을 쓴 사실과 단계를 실행 기록에 남긴다. 로직
정의가 없는 CSN은 코드 기본값으로 동작하며 러너는 멈추지 않는다.

**확장**: 첫 적용은 CSN 47의 READY 복귀 로직이다. 시간 캡·오버타임 분해 같은 다른
상태 변경 로직도 같은 틀로 옮긴다. CSN이 지정되지 않은 로직 항목은 종전대로 코드
기본값을 쓴다.

## 16) 처리 무소식 알람 — 처리 로그 신선도 점검 (giip 4411)

**실사고**: 스케줄 태스크가 이슈 처리 본체(`run-gissue-claude.ps1`)가 아닌 다른 스크립트를 가리키도록 일괄 변경돼,
처리 본체가 6일 넘게 한 번도 돌지 않았다. 태스크는 매시 2초 만에 정상 종료(`LastTaskResult=0`)라 아무도 몰랐다.
**"스케줄러가 돈다"는 사실은 Task Scheduler 결과코드로 알 수 없다 — 처리 산출물이 신선한지를 본다.**

| 항목 | 내용 |
|---|---|
| 용도 | CSN 별 처리 로그가 일정 시간 갱신되지 않으면 "무소식"으로 알린다 |
| 스크립트 | `scripts/gissue/check-gissue-liveness.ps1` (판정 함수는 `scripts/gissue/lib/gissue-liveness-lib.ps1`) |
| 읽는 곳 | `scripts/gissue/logs/gissue_csn<N>.log` 의 mtime, `gissue_csn<N>.lock`(`PID\|시작\|마지막로그`), 대상 CSN 은 `csn-projects.json` 의 `enabled` CSN(없으면 로그 파일명) |
| 쓰는 곳 | 기본은 **없음(읽기 전용)**. `-Notify -OpsCsn <csn>` 일 때만 giip 이슈 DB 의 `[OPS] gissue 처리 무소식 감지` 이슈 1건(= 무소식 에피소드)과 `logs/gissue_liveness_state.json`(에피소드 상태) |
| 소비처 | 종료코드(0 정상 / 1 무소식·판정 불가)는 점검 태스크의 `LastTaskResult`, `-Json` 은 대시보드·사람, `[OPS]` 이슈는 **사람이 보는 알림 채널**이지 작업 큐가 아니다(giip #4907 — §4 참고) |
| 등록 | `scripts/gissue/register-gissue-liveness-task.ps1` (매시 :37, 태스크명 `GIIP_GissueLiveness_Hourly`). **사람이 실행한다** — 스케줄러 변경은 자동화하지 않는다 |
| 이슈 도구 | `scripts/gissue/lib/liveness-ops-issue.js` (열린 이슈 찾기 / 진행 보고 코멘트 / 회복 시 DONE 닫기 / 최초 등록 — stdout 은 JSON 1줄, 실패는 `ok=false`+종료코드 1) |
| 테스트 | `scripts/gissue/tests/test-gissue-liveness.ps1` (가짜 로그 디렉터리 + mtime 픽스처 + 스텁 도구 주입 — 중복 방지·진행 보고·회복 종료·조회 실패 미등록·쓰기 CSN 계약·에피소드 외부 종료 가드), `scripts/gissue/tests/test-liveness-ops-issue.mjs` (제목 매칭·조회 후보 CSN·조회 SK 선택 규칙 + `find()` 조회 흐름 — 네트워크 주입으로 후보 CSN·SK 선택·응답 cSn 가드·실패 전파 고정), `scripts/gissue/tests/test-queue-ops-exclude.mjs` (자동 감지 `[OPS]` 이슈의 **작업 큐 제외** — 제목 접두사 판정 + `check-gissue-liveness.ps1` 의 `$title` 과의 커플링 + `--queue`/`--status` 두 경로의 출력 차이), `scripts/gissue/tests/test-ops-issue-title.ps1` (제목 **단일 출처** `lib/ops-issue-title.json` 와 세 소비처의 일치 + 러너 층 큐 재진입 방어 — giip 7238), `scripts/gissue/tests/test-runner-self-limit.ps1` (러너 자기 제한 시간 판정·사유 로그·멈춘 git 실측 — giip 7238) |

**판정**
- CSN 별: `OK`(최근 `-MaxSilentHours` 이내 로그 갱신, 기본 3h = 스케줄 1h + 긴 실행 상한 105분 여유) /
  `RUNNING`(살아있는 락 = 처리 중. 로그가 잠잠해도 오탐하지 않는다) /
  `SILENT`(로그가 기준보다 오래됨; 죽은 PID 락이나 `-StaleLockHours`(기본 2h) 이상 묵은 락이면 사유에 표시) /
  `NO_LOG`(로그 파일 없음).
- 전체: `OK` / `PARTIAL_SILENT`(일부 CSN 만 — 스케줄러는 도는데 해당 CSN 만 건너뜀) /
  `ALL_SILENT`(전부 — **스케줄러 자체 정지 의심**, 태스크 대상 스크립트부터 확인) /
  `NO_TARGETS`(대상 0건 — 판정 불가이며 정상으로 치지 않는다).
- 처리 본체는 CSN 마다 매 실행 `Write-Log` 를 남기므로(이슈 0건이어도) 정상 가동이면 로그는 매시 갱신된다.

**알림 정책(무소식 = 에피소드 1건)**: 기본은 출력만(`-Notify` 없음 = DRYRUN). `-OpsCsn`(또는 환경변수
`GISSUE_LIVENESS_OPS_CSN`)이 없으면 알림 없이 종료코드만 남긴다. 대상 CSN 은 이 배포가 쓰기 권한을 가진 작업 CSN
이어야 한다(남의 CSN 에 쓰지 않는다). 선례는 미매핑 CSN 가드(`GISSUE_CSNGUARD_OPS_CSN`)다.

- **열린 같은 제목 이슈가 있으면 새로 만들지 않는다.** 대신 그 이슈에 **진행 보고 코멘트**를 누적한다 —
  상태 서명(전체/일부 + 무소식 CSN 목록) · 침묵 중인 CSN 목록 · 침묵 시작 시각(추정) · 경과를 본문에 남긴다.
  조용히 생략하면 "침묵이 얼마나 이어졌는지"가 아무 데도 안 남는다.
- **에피소드 정체는 상태 파일의 에피소드 기록이 안다.**(`logs/gissue_liveness_state.json` 의 `episode`).
  에피소드 이슈가 **열려 있지 않으면**(처리 스케줄러가 가져가 종료했거나 사람이 닫은 경우) 침묵이 계속되는
  중에도 **새 이슈를 만들지 않는다** — 만들면 "한 침묵에 여러 이슈" 가 되어 중복 등록 사고(2026-11-11)가
  그대로 재발한다. 에피소드 기록은 **회복 시점에 정리**되므로, 그다음 침묵부터 새 에피소드가 시작된다.
- **회복(처리 흔적 복귀)이면 열린 이슈에 회복 코멘트를 달고 `DONE` 으로 닫는다.** 닫는 경로가 없으면
  `PENDING`·코멘트 0건 이슈가 계속 쌓인다. 이미 이 경로가 종료한 이슈(`closedIsns`)는 다시 건드리지
  않는다(사후감사 게이트가 `DONE` 을 되살려 "코멘트+종료" 가 매시간 반복되지 않게 하기 위한 안전장치).
- **진행 보고 주기**: 상태 서명이 바뀌면(침묵 CSN 이 늘/줄) 즉시, 같으면 `-CooldownHours`(기본 6h) 마다 1회.
- **목록 조회가 실패하면 등록하지 않는다**(`LIST-FAIL`). 중복 등록 방지 우선이 안전 쪽이다.
- **조회 후보가 불완전하면 등록하지 않는다.** 등록 주체(default) 계정에 `csn` 이 없으면 "홈 CSN" 을 알 수 없어
  클램프된 등록 결과까지 볼 수 없다 → 조회 없이 등록하면 중복이 된다. `default.csn` 을 실제 값으로 채워야 한다.

**★ 근본 원인 — 중복 등록이 뚫렸던 이유(2026-11-11, #4870 05:36 / #4874 12:37)**: 등록과 중복 조회가
**서로 다른 주체·CSN 스코프**를 쓰고 있었다.

| 경로 | 쓰던 주체/범위 | 결과 |
|---|---|---|
| 등록(이전 `register-issue.js`) | default 계정 SK(AK 경유), `csn=<OpsCsn>` 요청 | 서버(`pApiGiipIssuePutbyAK`)가 "요청자가 그 CSN 의 멤버가 아니면 **홈 CSN 으로 클램프**" → 이슈는 홈 CSN 에 생성됨 |
| 중복 조회(이전 `list-issues.js --csn <OpsCsn>`) | 그 CSN 의 SK, `i.cSn = <OpsCsn>` 인 줄만 | 홈 CSN 에 생긴 이슈는 **보이지 않음** → "같은 제목 이슈 없음" 으로 오판 |

⇒ 매 시간 "중복 없음" 으로 판단해 등록했다. 6h 쿨다운이 6시간 동안만 이 사실을 가려서 05:36(#4870) →
12:37(#4874) 로 7시간 간격(쿨다운 1회분)으로 드러났다. 제목 매칭 자체는 정상이었다(`[[]` 이스케이프 +
접두 일치). **조회 대상 CSN 과 등록 CSN 이 어긋난 것**이 원인이었다.

**수정**: 등록·조회·코멘트·종료를 **같은 주체(default 계정)** 로 수행하고(`lib/liveness-ops-issue.js`),
조회 후보 CSN 을 **{OpsCsn, default 계정의 csn}** 둘 다 본다. 응답 행의 실제 `cSn` 이 후보 밖이면 버린다
(남의 CSN 이슈에 손대지 않는다). 코멘트·상태변경은 **그 이슈가 실제 위치한 CSN 의 SK** 로만 한다
(`pApiGiipIssueCommentPutbyAK` 의 인가 게이트 = "이슈의 cSn = SK 의 CSN").
**조회에만** SK 폴백이 있다 — 그 CSN 의 계정이 없으면 등록 주체(default) 계정의 SK 로 조회한다. 서버가
"멤버가 아니면 홈 CSN 으로 클램프"하므로 홈 CSN(등록 결과가 놓이는 곳)의 이슈는 반드시 보이고, 멤버라면
클램프가 없어 그 CSN 의 이슈도 보인다. ⇒ 계정 항목이 없는 배포에서도 조회가 죽지 않는다(중복 위험은 없다 —
등록할 수 없는 CSN 이기 때문이다). **쓰기에는 폴백이 없다**(타 CSN 쓰기 금지 가드 유지).
제목·본문은 **파일**로 넘긴다(한글을 커맨드라인 인자로 주면 Windows PowerShell 5.1 콘솔 코드페이지로 깨진다).

**설계 원칙 — 감시자는 감시 대상과 독립 태스크여야 한다.** 이 점검을 `GIIP_Gissue_Claude` 에 끼우거나 `run-gissue-claude.ps1`
안에서 돌리면, 이번 사고처럼 처리 경로가 통째로 죽을 때 감시도 같이 죽어 아무도 알리지 못한다. 그래서 별도 태스크
(`GIIP_GissueLiveness_Hourly`)로 등록하고, 처리 본체(:07)와 30분 어긋난 :37 에 돌린다. 점검기는 처리 본체의 어떤 파일도
import 하지 않는다(로그·락 파일만 읽는다).

**사람이 하는 일(등록)**: 정상 체크아웃(worktree 아님)에서
`powershell -NoProfile -ExecutionPolicy Bypass -File scripts\gissue\register-gissue-liveness-task.ps1 [-OpsCsn <csn>]`.
해제는 `-Unregister`.

### 16-1) 이식 단위 = 스크립트 2종 — 부분 이식이 "조용한 퇴행"이 된다

**무소식 에피소드 관리(§16 "알림 정책")는 스크립트 2개가 한 쌍이다.** 한쪽만 이식하면 조용히 퇴행한다.

| 파일 | 역할 | 이식 시 |
|---|---|---|
| `scripts/gissue/check-gissue-liveness.ps1` | 판정 + 통지 오케스트레이션 | 필수 |
| `scripts/gissue/lib/liveness-ops-issue.js` | 이슈 등록 · 진행 보고 · 회복 종료 (node 도구) | **같이 복사** |

`lib/liveness-ops-issue.js` 없이 스크립트만 이식하면 **방향이 반대인 두 가지 침묵** 중 하나가 된다 — 둘 다 조용해서
사람이 알아채기 어렵다.

| 이식 상태 | 실제 동작 | 위험 |
|---|---|---|
| 구버전 스크립트 + 도구 없음 | 옛 경로(`list-issues.js` 중복 조회 + `register-issue.js` 등록)로 계속 등록 | **침묵 중 쿨다운(기본 6h)마다 새 `[OPS]` 이슈** — 2026-11 실제 6시간 간격 24건 누적 |
| 신버전 스크립트 + 도구 없음 | 도구 호출 실패 → `LIST-FAIL` → **등록 자체를 하지 않음** | 무소식 알림이 침묵(중복은 없지만 알림도 없음) |

구버전 스크립트는 등록을 `list-issues.js`(중복 조회) + `register-issue.js`(등록)로 나누어 호출하는데, 이 둘은
**서로 다른 주체·CSN 스코프**를 써서 "중복 없음" 을 잘못 판단한다(§16 "근본 원인"). 현행 스크립트는 두 경로를
`lib/liveness-ops-issue.js` 하나로 대체했다 — **따라서 "스크립트만 갱신"은 어느 방향으로도 안전하지 않다.**

**드리프트 확인 — 파일 단위로** (폴더 전체 비교는 "차이가 있으나" 까지만 좁혀지고, 어떤 파일이 무소식 등록 경로인지까지
는 가르지 못한다):

```powershell
# 배포 대상 경로에서 실행 (정본이면 scripts\gissue\ 아래)
(Select-String -Path scripts\gissue\check-gissue-liveness.ps1 -Pattern 'Get-LivenessEpisode' | Measure-Object).Count
Test-Path scripts\gissue\lib\liveness-ops-issue.js
```

- `Get-LivenessEpisode` **0회** + 도구 파일 **없음** → 구버전 **미이식**(중복 등록 위험 상태).
- 스크립트만 최신이고 도구만 없음(또는 그 반대)도 **부분 이식** — 어느 한쪽이 빠져도 1건 정책이 성립하지 않는다.

**반영 순서**: 정본 머지 → 배포 대상 소관자가 위 **2개 파일을 함께** 반영 → 위 명령으로 `Get-LivenessEpisode` ≥ 1회
+ 도구 파일 존재를 확인. 반영이 끝나기 전까지 새 `[OPS]` 이슈가 계속 등록될 수 있다 — 그것은 **새로운 사건이 아니라
미이식 상태의 증상**이다.

**스냅샷(2026-11-13)**: 정본은 반영 완료. 운영 사본(원본 저장소, §13-2)은 `Get-LivenessEpisode` 0회 · 도구 파일
없음 = **미이식 상태**. 반영은 운영 사본 소관 영역이므로 정본 세션이 대신 쓰지 않는다(타 CSN 쓰기 금지) — 반영
여부는 위 확인 명령으로 언제든 다시 확인한다.

### 16-2) "무소식"과 "러너 무응답"을 구분한다 — 강제 종료(id=329) 판별 절차 (giip 7238)

`[OPS] gissue 처리 무소식 감지` 이슈가 붙었다고 **항상** "어떤 CSN 의 큐가 정체"인 것은 아니다.
실측에서 두 번째 종류가 확인됐다 — **러너 프로세스 자체가 멈춘 것.** 둘은 원인이 다르고 조치도 다르므로
먼저 구분한다.

| 구분 | "큐 정체" | "러너 무응답" |
|---|---|---|
| 처리 로그 공백 | **일부** CSN 만 열려 있음 | **모든** CSN 이 **동시에** 열려 있음 |
| 다른 산출물 | CSN 로그만 멈춤 | 러너 공통 산출물(경보 로그·회전 기록·상태 파일)도 **같이** 멈춤 |
| 스케줄러 이벤트 | 강제 종료 기록 없음 | **id=329 강제 종료** 기록이 매시간 남음 |
| 조치 | 그 CSN 의 큐·락·이슈를 본다 | 러너 기동 초입의 무응답 구간을 본다 |

#### (1) 스케줄러 이벤트 로그에서 강제 종료(id=329) 확인

작업 스케줄러는 러너를 **외부에서 kill** 한다. 그래서 "왜 멈췄는가"는 러너가 남긴 로그가 아니라
스케줄러 이벤트 로그에 있다.

```powershell
# 처리 본체 태스크의 강제 종료(id=329) 기록 — 'terminated due to exceeding the time
# allocated for execution' 이 사유다. 시간 범위를 좁힐수록 빠르다(넓게 조회하면 몇 분 걸린다).
Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-TaskScheduler/Operational'; StartTime=(Get-Date).AddHours(-6)} |
  Where-Object { $_.Id -eq 329 -and $_.Message -like '*GIIP_Gissue_Claude*' } |
  Select-Object TimeCreated, Id
```

- 태스크 실행 제한(`ExecutionTimeLimit`)이 **프로세스 시작 시각** 기준이고, 러너의 자기 마감시각은
  잡 launch 시각 기준이라 둘이 어긋나면 외부 kill 이 먼저 온다(§13-5 "왜 필요한가" 1번).
- **`LastTaskResult` 는 실패 신호가 아니다.** `0x41306`(SCHED_S_TASK_TERMINATED)은 "스케줄러가 태스크를
  종료시켰다"는 뜻이지, 스케줄러가 뱉은 결과 코드가 아니다. §13-5 규칙(2)이 말하는 대로 **처리 산출물의
  신선도**로 판단한다.

#### (2) 락이 "죽은 프로세스의 것"인지 확인하는 방법 — 그리고 지우지 않는다

```powershell
# 라이브 로그 디렉터리에서 락 파일의 PID 와 프로세스 생존을 대조한다.
Get-ChildItem '<배포 디렉터리>/scripts/gissue/logs/*.lock' | ForEach-Object {
  $pid_ = (Get-Content -LiteralPath $_.FullName -Raw).Trim().Split('|')[0]
  [pscustomobject]@{ Lock = $_.Name; Pid = $pid_; Alive = [bool](Get-Process -Id $pid_ -ErrorAction SilentlyContinue) }
}
```

- **죽은 PID 의 락은 이미 회수되어 존재하지 않는다.** 무소식 이슈 본문이 "죽은 프로세스의 락 방치(PID nnn)"를
  지목해도, 그 PID 를 담은 락 파일이 **없으면 정리 대상이 없다** — 이미 회수된 것이다.
- **남의 락을 임의로 지우지 않는다.** 락은 "락의 PID 가 살아 있는가"로만 판단한다.

#### (3) 러너 기동 초입의 무응답 구간 — 자동 반영(자기 갱신)

처리 본체(`run-gissue-claude.ps1`)는 기동 초입에 **자동 반영(자기 갱신)** 을 먼저 돈다(§17-7).
그 구간의 `git fetch` / `git merge` 는 **네트워크에 닿는 호출**이라 멈출 수 있고, 멈춘 동안 러너는
**어떤 처리 로그에도 줄을 남기지 않는다**(CSN 별 처리 로그는 Phase 1 이후에만 적힌다).
그 결과가 위 표의 "러너 무응답"이다 — 모든 CSN 이 동시에 침묵하고, 스케줄러가 id=329 로 kill 한다.

⇒ 그래서 정본은 두 겹의 자기 제한 시간을 갖는다(giip 7238).

| 계층 | 정본 | 한도 | 초과 시 |
|---|---|---|---|
| 대기 구간(개별 호출) | `lib/bounded-process.ps1` 의 `GitNet` 종류 | 기본 300초 (`GISSUE_GIT_NET_CALL_TIMEOUT_SEC`) | 호출을 끊고 사유를 남긴다. 동기화 결과에 `TimedOut=true` 로 표시된다 |
| 러너 전체 | `lib/runner-self-limit.ps1` | 기본 105분 (`GISSUE_RUNNER_SELF_LIMIT_MIN`) | **사유 로그(`logs/gissue_ALERT.log`) + 종료 코드 3** 으로 자발적으로 종료한다 |

- 종료 코드 3 은 신규 값이다(0 = 정상, 2 = 설정 오류). 러너의 종료 코드로 분기하는 호출자는 없다 —
  작업 스케줄러는 결과 코드만 기록한다. 그래도 **사유가 남는 종료**가 강제 종료보다 낫다.
- **무응답(timeout)만 종료 대상**이고, 인증 오류·로컬 변경·대상 없음 같은 실패는 옛 코드로 계속한다
  (fail-open). 무응답은 "이 PC 의 원격 git 접근이 막혔다"는 사실이라 계속하면 낡은 코드로 세션을
  계속 도는 함정이 된다(§11).

#### (4) 자동 감지 이슈는 "작업"이 아니다 — 큐 재진입 방어

`[OPS] gissue 처리 무소식 감지` 는 감지 기록이지 작업이 아니다. 그래서 큐에 들어와도 에이전트 세션
1회분을 소모해서는 안 된다.

- **제목의 정본은 `scripts/gissue/lib/ops-issue-title.json` 한 파일이다.** 소비처가
  `list-issues.js` · `lib/only-isn.ps1` · `check-gissue-liveness.ps1` 세 곳이었고 각각 리터럴을 들고
  있었기에, 한쪽만 고치면 **조용히** 큐 제외가 깨졌다(규칙 48).
- 러너 층의 방어는 `lib/only-isn.ps1` 의 `Select-GissueWorkQueueIssues` 다 — **큐를 만드는 쪽이 무엇이든**
  (API 경로 / DB 직접접속 SQL 경로) 같은 순수 판정으로 한 번 더 거른다.
- 회귀 테스트: `scripts/gissue/tests/test-ops-issue-title.ps1`(단일 출처 · 소비처 일치 · 큐 제외),
  `scripts/gissue/tests/test-queue-ops-exclude.mjs`(큐에서 빠지고 상태 직접 조회에서는 보이는 두 경로의 출력 차이),
  `scripts/gissue/tests/test-runner-self-limit.ps1`(자기 제한 시간 판정·사유 로그·멈춘 git 실측).

## 17) 스케줄러 본체 비AI 원칙 + tKVS 시작/알람/리포트 (giip 5345)

### 17-1) 원칙 — 본체는 처음부터 AI 를 쓰지 않는다

- 스케줄러 본체(`run-gissue-claude.ps1`)는 기동 · 자기 갱신 · 큐 조회 · 잠금 · 감시 · 기록까지 전부 결정적 코드로 수행하고, AI(엔진 claude/MiniMax)는 **이슈 처리 단계에서만** 호출한다.
- 이유: 보고 · 알람 경로가 AI 를 거치면, 정작 알려야 할 순간 — limit 도달로 AI 가 죽은 순간 — 에 전송 자체가 불가능해진다. "AI 가 죽었다"는 사실은 AI 가 아닌 본체가 알려야 한다.
- 따라서 시작 로깅 · 알람 · 리포트는 전부 본체의 순수 코드 경로(`scripts/gissue/lib/kvs-report.ps1`)로 GIIP tKVS 에 직접 기록한다. 이 경로의 실패는 본 실행을 멈추지 않는다(fail-open — WARN 로그만 남긴다).

### 17-2) 기록 4종 + 기존 1종

전부 키 공간은 기존 실행 이력과 동일하게 `kType='lssn'`, `kKey=<LSSN>` 이고, 전송은 giipApiSk4 + `KVSPut` 이다(전송 본체의 정본은 `Send-GissueKvsPut` — 기존 `Send-GissueRunHistory` 도 이 경유로 전송한다).

| 시점 | kFactor | 내용 |
| :--- | :--- | :--- |
| 자기 갱신(self-pull) 직후 · 엔진 호출 전 | `scheduler_run_start` | runId, at, hostname, ips, csns, agentCommit, pid |
| CSN 잡 종료(Complete-Run) | `scheduler_run_report` | csn, status, processed/skipped/failed, runId, hostname, ips |
| 비정상 판정 시(Complete-Run) | `scheduler_alarm` | kind(`LIMIT`/`TIMEOUT`/`ZOMBIE`/`OVERTIME`/`RUN_FAIL`), csn, status, detail(500자 절단) |
| CSN 잡 종료(Complete-Run) | `scheduler_token_usage` (giip 5398) | csn, runId, hostname, ips, engines(모델별 calls/freshIn/cacheCreate/cacheRead/out) — 토큰 4분류 원형, 합산은 `lib/token-usage.ps1`, 설계는 [token-usage-metering.md](token-usage-metering.md) §3. `calls` 는 "4분류 중 하나라도 계수된 엔진 호출 수"(4분류 합계 0 인 로컬 생성 레코드 `<synthetic>` 제외 — §3.2), 합산 구간은 선택적 `-UntilUtc` 로 닫힌 구간 `[SinceUtc, UntilUtc)` 지정 |
| 실행 종료 집계(finally) | `scheduler_run_history` (기존, giip #2384) | 건수 + hostname + **ips + CSN별 내역** (5345 에서 확장) |

### 17-3) 머신 식별 — hostname + IP 를 항상 함께

같은 CSN 을 두 머신에서 실행하는 구성이 있으므로 모든 기록에 hostname 과 IP 목록을 함께 남긴다. 시작 기록의 `agentCommit` 으로는 "그 머신이 어느 코드로 돌았는가"까지 대조할 수 있다 — GitHub 에 올린 수정이 실제 머신에 닿았는지는, 시작 기록의 agentCommit 이 최신 main 과 같은지로 확인한다.

### 17-4) limit 알람 판정

- 판정의 정본은 `lib/kvs-report.ps1` 의 `Test-GissueLimitSignature` / `Get-GissueAlarmKind` 한 곳뿐이다(rule 48 — 판정을 복붙하지 않는다).
- Complete-Run 이 잡 출력에서 limit 서명(`429` · `rate limit` · `quota` · `usage limit` · `Token Plan` · `token revoked` · `사용량 한도` 등)을 검출하면, 종료 상태가 DONE 이어도 `kind=LIMIT` 알람을 남긴다. TIMEOUT/ZOMBIE/OVERTIME/그 외 비정상 종료도 각각 알람이 된다.
- 엔진 시도 내부의 폴백 판정(MiniMax → Claude)과는 목적이 다르다: 폴백은 "계속 일할 수 있는가"의 판정이고, 이쪽은 "GIIP 에 알릴 것인가"의 판정이다.

### 17-5) 최신 코드 수신(자기 갱신)과의 관계

- 러너는 시작 시 self-pull 로 에이전트 레포를 최신화하고(giip #2386), NOT-ON-MAIN 상태면 조건 충족 시 main 복귀를 시도한다. 실행 도중의 코드 변경은 code-freshness 가드(giip #2471)가 파괴적 작업을 다음 실행으로 미루는 방식으로 방어한다.
- 즉 GitHub main 에 머지된 수정은 다음 :07 실행부터 각 머신의 정본 체크아웃에 전파되고, 전파 여부는 §17-3 의 agentCommit 대조로 확인한다. 단 §11 의 함정(PR 머지 ≠ 즉시 반영)과 §13-2 의 복사본 배포 격차는 그대로 유효하다 — self-pull 대상은 정본 체크아웃에서 도는 러너뿐이다.

> **[giip #6214] 2026-11-23 정정 — 위 "시작 시 self-pull"은 문서에만 있었다.**
> 정본 러너에는 `main` 체크아웃에서 도는 **실제 pull 이 없었다**(유일한 `git pull` 이 NOT-ON-MAIN 복귀
> 경로 안에 있었고, 그 경로는 HEAD 가 `main` 이면 아무 것도 하지 않는다). 그래서 §17-3 의 agentCommit
> 대조는 "항상 옛 커밋"을 가리켰고, 호스트마다 사람이 pull 하는 구조가 남았다.
> 이제 러너 기동 초입에 자동 반영 단계가 실제로 돈다(§17-7). 위 문장의 "self-pull"은 이제 가시적인
> 동작이므로, 전파 여부는 §17-7 의 실행 기록(코드 버전)으로도 확인한다.

### 17-6) 테스트

- `scripts/gissue/tests/test-kvs-report.ps1` — 판정(limit 서명 · 알람 종류)과 페이로드(kType/kKey/kFactor/kValue, hostname/IP 포함)를 네트워크 없이 검증한다(전송 포트를 가짜로 교체). 게이트 기대 건수에 포함된다.

### 17-7) 자동 반영(자기 갱신) 단계 + 실행 기록 확장 (giip #6214)

**배선 위치** — 러너 기동 초입(어떤 CSN 잡도 시작하기 전). 순서 계약이 있다.

| 순서 | 하는 일 | 왜 이 위치인가 |
| :--- | :--- | :--- |
| 1 | `lib/code-sync.ps1`·`lib/run-summary.ps1` 적재 | 이후 단계가 쓰는 순수 로직 |
| 2 | **자동 반영** — 대상 결정 → 상태 조회 → `fetch` → `merge --ff-only` → 실행 위치 `scripts/gissue` 동기화 | `worktree-safety.ps1` 닷소싱과 code-freshness 스냅샷보다 **앞**이어야 한다. 뒤에 오면 새 코드가 메모리에 안 올라가고, 가드가 즉시 "낡음"으로 latch 된다 |
| 3 | `worktree-safety.ps1` 닷소싱 → `code-freshness.ps1` 초기화(기준 해시 스냅샷) | 스냅샷이 새 코드 기준이어야 가드가 오탐하지 않는다 |
| 4 | NOT-ON-MAIN 체크(기존) → tKVS 시작 기록 | 시작 기록의 `agentCommit` 은 **자동 반영 후** HEAD 다. 자동 반영 결과 자체도 `codeSync` 키로 함께 실린다 |

**자동 반영이 멈추는 경우(전부 fail-open — 실행은 계속되고 사실만 기록된다)**

| 상태 | 이유 | 다음 |
| :--- | :--- | :--- |
| `already-current` | 이미 최신 | — |
| `updated` | 원격 반영 완료 | 이번 실행은 새 코드로 돈다(러너 **본체**는 다음 회차부터 — 아래 "이번 회차 vs 다음 회차") |
| `skipped-dirty` | **추적(tracked) 파일**의 로컬 변경 있음 | **pull 하지 않는다**(사람의 작업 보존). 사람이 정리해야 한다 |
| `skipped-not-main` | HEAD 가 `main` 이 아님 | NOT-ON-MAIN 경로가 복귀를 시도한다(그 회차는 옛 코드로 돈다) |
| `failed` | fetch/merge 실패 | 옛 코드로 계속. 사유가 실행 기록에 남는다 |
| `skipped-no-target` | 정본 체크아웃을 찾지 못함 | `GIIP_FDE_REPO_ROOT` 를 지정하거나 정본 체크아웃에서 실행 |

- untracked 파일(로그 디렉터리·운영자가 채운 `csn-projects.json` 등)만 있는 상태는 **정상**이다 — pull 을 막지 않는다
  (`git status --porcelain --untracked-files=no` 로 **추적 파일만** "변경"으로 센다).
- **이번 회차 vs 다음 회차** — 러너 본체는 프로세스 기동 시점에 이미 파싱되어 메모리에 올라가므로, 그 실행
  중에 pull 로 내려받은 본체 코드는 **다음 회차부터** 반영된다. 기동 시점에 닷소싱되는 부분(정리 엔진·
  작업 라이브러리·잡이 읽는 `lib/*`)은 이번 회차에 새 코드로 돈다. 그래서 실행 기록의 코드 버전은
  "그 회차가 실제로 도는 코드"의 기준이 된다(머지 직후 회차의 버전이 옛 것이어도 오류가 아니다).

**설정값**

| 이름 | 기본 | 뜻 |
| :--- | :--- | :--- |
| `GIIP_FDE_REPO_ROOT` | (없음) | 자동 반영 대상 = 정본 체크아웃 경로. 러너가 체크아웃 밖의 복사본에서 돌 때 지정한다 |
| `GISSUE_GAIR_CSNS` / `GISSUE_GAIR` | 기존 값 | 엔진 경로(gair/종전) — §17-7 의 "엔진 경로 요약"이 이 결과다 |

**실행 기록 확장** — `SchedulerAgentRunEnd` 의 `@summary` 에 다음이 함께 들어간다(500자 절단).
정본과 상세는 [`./gissue-scheduler-run-history.md`](./gissue-scheduler-run-history.md) §"실행 기록 확장".

| 순서 | 항목 | 예시 |
| :--- | :--- | :--- |
| 1 | 종료 상태 | `DONE` |
| 2 | **기록 호출 실패** | `기록호출실패 2건(예: heartbeat: …)` |
| 3 | 실행 코드 버전 | `코드 abc1234(main)` — 실행 체크아웃의 HEAD 7자 + 브랜치 |
| 4 | 엔진 경로 요약 | `엔진경로 gair=3(실패=1) 종전=5 claude강제=2 \| 프로브 정비=성공,일반=성공 \| 폴백사유 gair호출실패=1` |
| 5 | 자동 반영 결과 | `자동반영 updated(aaaaaaa→bbbbbbb)` |

- **"기록 호출 실패"가 2번째인 이유** — 전체를 한꺼번에 자르면 뒤 항목이 통째로 사라진다. 그 신호가 잘리면
  "기록 실패"가 조용히 사라진다. 2번째에 두면 어떤 길이 제한에서도 살아남는다(항목별 길이 상한 있음).
- 엔진 경로 요약은 엔진이 이미 남기는 `[GAIR]`·`[ENGINE]` 줄을 **집계**해서 만든다(새 계측 지점을 만들지 않는다).
- 없는 값은 추정하지 않는다 — `알수없음` / `엔진경로 기록없음` / `없음` 으로 명시한다.
- 기록 호출 실패가 있으면 잡 로그의 `[SchedulerState][FAIL]` 줄과 실행 기록의 `기록호출실패 N건` 에 **둘 다** 남는다.
- **SK 자체가 없어 기록을 시도할 수 없었던 경우**도 실패로 드러난다(잡 출력의
  `[WARN][SchedulerState-<동작>] 실패: SK 없음 …`, 종료 시 `[SchedulerState-runEnd] 실패: SK 없음 …`).

**회귀 테스트**

- `scripts/gissue/tests/test-code-sync.ps1` — 자동 반영 판정·동기화·스크립트 디렉터리 복사(로컬 전용 파일 보존)·
  러너 소스의 순서 계약(자동 반영이 정리 엔진 닷소싱·가드 스냅샷보다 앞, `-FunctionsOnly` 에서 미실행).
  네트워크 없이 **로컬 bare 저장소를 "원격"으로** 쓴다.
- `scripts/gissue/tests/test-run-summary.ps1` — 마커 판정·집계·요약 문구·기록 실패 추출·러너 배선.

## 18) 이슈 번호 지정 실행 `-OnlyIsn` (giip 5544)

> 요약은 §3 실행 커맨드 템플릿의 `-OnlyIsn` 항목, **AI 인스턴스용 사용 가이드는 [`only-isn-ai-guide.md`](only-isn-ai-guide.md)** 를 본다. 이 절이 사양의 정본이다.

### 18-1) 목적

정기 실행(:07, 우선순위 큐)이 닿기까지 최대 1시간 걸리는 구조에서, 외부 감지기(예: 5분 간격 폴링)나 운영자가 "지금 이 이슈"를 지정해 즉시 처리시키기 위한 표준 진입점이다. 호스트 로컬 래퍼가 아니라 러너 본체 파라미터로 두어, 모든 배포 인스턴스가 self-pull 로 같은 동작을 받는다.

### 18-2) 파라미터

| 파라미터 | 형 | 기본값 | 의미 |
|---|---|---|---|
| `-OnlyIsn` | int | 0 (미지정) | 지정 실행할 이슈 번호(isn). 0이면 기존 정기 실행과 완전히 동일하게 동작한다 |
| `-OnlyCsn` | string | '' | 함께 쓰면 그 CSN만 대상으로 한다. 없이 쓰면 매핑된 전 CSN 중 지정 이슈가 보이는 CSN의 잡만 기동된다 |
| `-DryRun` | switch | — | 조합 가능. 잡을 띄우지 않고 CSN별 판정(`[DryRun][ONLYISN] … 판정=RUN/SKIP 사유=<코드>`)만 로그에 남긴다 |

### 18-3) 처리 흐름

1. **Phase 1 (기동 판정)** — CSN마다 지정 이슈를 단건 조회(`list-issues.js --status` 직접 조회)한다. 이슈가 보이지 않는 CSN은 잡을 띄우지 않고 `[ONLYISN] isn=<n> 이 CSN에서 찾지 못함 — 잡 미기동`을 로그에 남긴다. 응답 cSn이 그 CSN과 다르면 `[ONLYISN] … 소속 불일치` 로그 후 미기동. 스케줄러 비활성(`enabled: false`) CSN도 명시 지정 실행에서는 `-OnlyCsn`과 같은 면제를 받는다.
2. **잡 (큐 교체)** — 잡은 평소처럼 일반 큐를 조회한 뒤, 판정 정본 `lib/only-isn.ps1` 의 `Get-GissueOnlyIsnVerdict` 로 지정 1건의 RUN/SKIP을 판정한다. RUN이면 큐를 그 1건으로 교체하고, 이후 처리(프롬프트 선택·엔진 실행·상태별 시간 추적)는 일반 경로와 동일하다.
3. **종료** — 실행 이력(§17 표의 `scheduler_run_history`)에 `trigger`/`onlyIsn` 필드가 함께 기록된다(18-6).

### 18-4) 판정표 — 우회하는 것과 우회하지 않는 것

**우회**: 큐 우선순위 정렬. 큐에 없는 이슈를 행으로 만들어 실행하는 지점이 유일한 우회다. (READY 경과 조건은 2026-11-25 폐지 — giip #6328.)

**유지(안전 게이트)** — 아래 중 하나라도 걸리면 SKIP이며, 사유 코드가 판정의 정본이다:

| 사유 코드 | 조건 | 비고 |
|---|---|---|
| `CSN_MISMATCH` | 단건 조회의 응답 cSn ≠ 대상 CSN | giip #1053 가드. 실행하지 않는다 |
| `AUTO_OPS` | 제목이 `[OPS] gissue 처리 무소식 감지`와 정확히 같거나 그로 시작 | 자동 감지 기록은 작업이 아니다(giip #4907). 판정 문자열은 `list-issues.js`의 `AUTO_OPS_TITLE_PREFIX`와 커플링 — 한쪽만 바꾸면 테스트가 실패한다 |
| `NEEDS_DECISION` | 상태가 NEEDS_DECISION | 사람의 결정이 먼저다. 큐 포함 여부와 무관하게 게이트가 우선한다 |
| `IN_PROGRESS_ACTIVE` | IN_PROGRESS인데 일반 큐에 없음(=60분 미만 신선) | 다른 실행이 처리 중 — 중복 실행 금지. 60분 이상 정체 건은 큐 라벨 `STALE_IN_PROGRESS`로 일반 회수 경로를 탄다 |
| `REVIEW_NO_NEW_SIGNAL` | REVIEW/TESTED인데 큐에서 빠짐 | [ACTIONFLOW-TEST] dedup 또는 최대 경과 초과로 큐가 제외한 상태 |
| `STATUS_NOT_PROCESSABLE` | DONE 등 처리 대상 상태가 아님 | 대상 상태는 PENDING/READY/IN_PROGRESS/REVIEW/TESTED뿐 |
| `NOT_FOUND` | 대상 CSN 스코프에서 조회되지 않음 | 타 CSN 소속이거나 없는 번호 |
| `LOOKUP_ERROR` | 단건 조회 자체가 실패 | 잡 단계에서만 발생(Phase 1 실패는 잡 미기동으로 끝남) |

REVIEW/TESTED의 **재검증 쿨다운(기본 4시간)과 회차당 상한은 판정 대상이 아니다** — 큐에 들어온 행을 잡 루프의 기존 게이트가 그대로 판정한다. 즉 지정 실행으로도 쿨다운을 우회할 수 없다.

### 18-5) 로그와 운영 코멘트

- RUN: 잡 출력에 `[ONLYISN] isn=<n> 지정 실행 — 큐 우선순위·READY 경과 조건 우회(안전 게이트는 기존 경로 그대로 적용)`.
- SKIP: 잡 출력에 `[ONLYISN-SKIP] isn=<n> reason=<코드> status=<상태>`. 이슈가 대상 CSN에서 확인된 경우, 그 이슈에 운영 코멘트 `[ONLYISN-SKIP] isn=<n> 번호 지정 실행을 건너뜁니다 — <사유 설명>`도 남긴다(조용한 종료 금지). `NOT_FOUND`/`LOOKUP_ERROR`는 코멘트를 남길 대상을 확정할 수 없어 로그만 남긴다.
- 코멘트 문구의 정본은 `lib/only-isn.ps1` 의 `Get-GissueOnlyIsnSkipNote` 다.

### 18-6) 실행 이력 기록

종료 시 tKVS `scheduler_run_history` 값에 아래 필드가 추가된다(§17-2 표의 기존 필드와 함께):

| 필드 | 정기 실행 | 지정 실행 |
|---|---|---|
| `trigger` | `'schedule'` | `'onlyisn'` |
| `onlyIsn` | `0` | 지정한 isn |

### 18-7) 호출 예시

```powershell
# 특정 CSN의 이슈 1건을 즉시 처리
powershell.exe -File "<REPO_ROOT>/scripts/gissue/run-gissue-claude.ps1" -OnlyCsn 47 -OnlyIsn 5544

# CSN을 모를 때: 매핑된 CSN 중 이슈가 보이는 곳만 기동
powershell.exe -File "<REPO_ROOT>/scripts/gissue/run-gissue-claude.ps1" -OnlyIsn 5544

# 판정만 먼저 확인(잡 미기동)
powershell.exe -File "<REPO_ROOT>/scripts/gissue/run-gissue-claude.ps1" -DryRun -OnlyIsn 5544
```

동시 실행 주의: 지정 실행도 CSN별 lock을 쓰는 일반 실행과 같은 자원 경합 규칙을 따른다. 정기 실행이 같은 CSN을 처리 중이면 lock 대기로 밀릴 수 있고, 그 경우에도 지정 이슈가 신선한 IN_PROGRESS로 보이면 `IN_PROGRESS_ACTIVE`로 중복 실행되지 않는다.

### 18-8) 테스트

- `scripts/gissue/tests/test-only-isn.ps1` — 판정(RUN 5건·CSN 차단·게이트 유지 9건), 스킵 코멘트 문구, [OPS] 접두사와 `list-issues.js`의 커플링을 네트워크 없이 검증한다. 게이트 기대 건수에 포함된다.

## 19) 짧은 간격 CQE 체크 — 처리할 건이 있을 때만 스케줄러 기동 (giip 8042)

### 19-1 목적과 원칙
시간별 스케줄러와 별개로, 특정 CSN의 새 건을 짧은 간격(예: 5분)으로 회수하기 위한 **CQE 체크**다. 상시 폴링 스크립트나 호스트별 스케줄 작업을 새로 만들지 않고, 호스트에서 이미 도는 CQE 에이전트의 반복 실행에 얹는다.

- 트리거: CQE 반복 등록(주기 5분)이 `scripts/cqe/check-ready-and-launch.ps1`을 실행한다.
- 대상 CSN은 코드가 아니라 **CQE 등록 파라미터**(`-TargetCsn` 또는 환경변수 `GISSUE_READY_CHECK_CSN`)로 주입한다. 스크립트에 CSN 번호를 하드코딩하지 않으며, 같은 스크립트를 어떤 CSN에도 등록할 수 있다. 같은 사실을 두 곳에서 관리하지 않기 위해, 대상·주기의 정본은 CQE 등록 하나다.
- 체크아웃 경로는 `-RepoRoot` 또는 환경변수 `GISSUE_REPO_ROOT`로 주입한다. 이 경로가 가리키는 곳에서 **러너**(`run-gissue-claude.ps1`)를 찾는다.
- 배치 원칙: 이 레포의 스크립트는 **공통 템플릿**이다. 실제 호스트에 배치할 때는 스크립트를 **주 사용 레포**(그 호스트에서 실제로 도는 러너가 있는 레포)에 복사해 쓰고, 큐 조회 출처 같은 환경 고유 부분은 복사본에서 그 레포 기준으로 맞춘다 — 이 체크에서는 아래의 큐 제공자 주입(`-QueueProvider`)이 그 맞춤 지점이다. 공통 레포에는 호스트 맞춤 개조를 넣지 않는다 (2026-12-13 사용자 확정). 호스트 실측에서 템플릿의 큐 조회 방식이 라이브 러너의 큐 구현과 달라 등록이 차단된 것이 계기다 — 판정 출처는 실제로 도는 러너와 단일이어야 한다.
- **조회 CSN 과 인증 CSN 을 분리**한다 — `-AuthCsn`(환경변수 `GISSUE_READY_CHECK_AUTH_CSN`, 기본 = `-TargetCsn`). 대상 CSN 전용 SK 가 호스트 계정 파일에 없어도, sysadmin 계정의 SK 로 그 CSN 을 조회할 수 있다. 근거: `/api/giipIssues` 는 sysadmin(uLevel>=99) 계정의 키로 다른 CSN 의 이슈를 그대로 돌려준다(2026-12-12 실측 — sysadmin 계정 키로 다른 CSN 을 조회하면 응답의 `cSn` 이 **요청값과 일치**했다). `list-issues.js --auth-csn <M>` 이 이 분기를 구현한다(기본값이 같아 기존 호출은 그대로 동작).
- **큐 제공자 주입** — `-QueueProvider`(기본: 이 스크립트와 같은 폴더의 `scripts/cqe/get-issue-queue.ps1`). 제공자는 `-TargetCsn`/`-AuthCsn`을 받아 **JSON 배열만 표준출력**에 내고, 종료코드 0(성공·빈 큐 포함)/1(실패)로 신호한다. DB 직접조회 큐를 쓰는 배치는 이 경로만 바꿔서 끼워 넣는다 — 체크 스크립트는 수정하지 않는다.
- **러너 실행 여부 판정 주입** — `-RunnerRunningProbe`(선택). 기본은 이 스크립트가 CIM 으로 직접 조회한다. 주면 그 스크립트가 **러너 PID** 를 표준출력에 낸다(출력 없음 = 실행 중 아님).

### 19-2 동작
1. 체크 단기 락(10분 미만이면 이번 체크를 건너뜀) — CQE 반복이 겹쳐도 같은 판정을 두 번 실행하지 않는다.
2. 큐 제공자를 호출해 대상 CSN의 스케줄러 우선순위 큐를 조회한다(기본 제공자 = `get-issue-queue.ps1` → `list-issues.js --csn <대상> --auth-csn <인증> --queue --json`). **기동 트리거는 신규 작업 상태(READY·PENDING·STALE_IN_PROGRESS)만**이다 — REVIEW·TESTED 재검증 백로그만 있으면 기동하지 않는다(백로그만으로 기동하면 시간별 주기가 사실상 체크 주기로 바뀐다). 기동 대상이 0건이면 아무것도 하지 않는다. 주 사용 레포에 복사한 배치본에서는 그 레포 러너의 큐 구현을 제공자로 끼운다(§19-1 배치 원칙).
3. **그 CSN**이 이미 처리 중이면 새로 기동하지 않는다 — 판정은 CSN 단위다: 러너의 CSN 락 파일(`scripts/gissue/logs/gissue_csn<대상>.lock`)의 PID 생존 + 명령줄에 `-OnlyCsn <대상>`이 있는 러너 프로세스. 시간별 러너(전 CSN 대상)는 사실상 상시 살아 있어, 호스트 전체를 기준으로 보면 이 체크가 영영 기동하지 못한다(2026-12-11 실측). 러너의 CSN 락이 최종 방어선이다.
4. 처리할 건이 있고 실행 중이 아니면 `run-gissue-claude.ps1 -OnlyCsn <대상>`을 분리 실행으로 기동한다.

판정 결과는 `[READY-CHECK]` 접두사 + **ASCII 판정 코드**로 표준출력에 남긴다 — CQE 실행 로그가 정본 기록이다:
`LOCKED` / `NO_QUEUE` / `QUEUE_OK count=<n>` / `ALREADY_RUNNING` / `WOULD_LAUNCH` / `LAUNCHED` / `ERROR`.
(메시지 본문의 한글은 실행 환경의 코드페이지에 따라 `?` 로 깨질 수 있어, 기계 판정은 위 ASCII 코드만 근거로 삼는다.)

### 19-3 기동 형태로 정규 실행을 쓰는 이유
건별 `-OnlyIsn`은 큐를 지정 1건으로 교체하고 우선순위를 우회하는 "특정 이슈를 지금" 처리용(§18)이라, CSN의 처리 파이프라인 전체를 깨우는 이 체크의 목적과 맞지 않는다. `-OnlyCsn` 정규 실행은 그 CSN만 대상으로 하면서 큐·게이트(NEEDS_DECISION 제외·쿨다운·[OPS] 제외)·락을 일반 경로 그대로 적용한다.

### 19-4 중복 방지와 claim 제외
- "처리할 건" 판정이 스케줄러 자신의 큐라서, 신선한 IN_PROGRESS(claim 중)와 [OPS] 건은 큐에 없어 기동을 유발하지 않고, NEEDS_DECISION은 큐 상태가 아니다.
- 체크 락 + CSN 단위 실행 중 확인 + 러너 락의 3중 구조로 같은 이슈가 중복 실행되지 않는다.

### 19-5 실패 가시화
- 파라미터 없음·체크아웃 없음·러너 파일 없음·큐 제공자 파일 없음·큐 조회 실패(SK/AK 포함)는 `[READY-CHECK] ERROR` 출력과 종료코드 1로 남는다. CQE 실행 로그가 정본 기록이다 — 조용히 죽지 않는다.
- `-DryRun`은 판정만 하고 기동하지 않는다(등록 직후 검증용).
- `list-issues.js` 는 SK 를 못 찾으면 `[SK_NOT_FOUND]` ASCII 코드를 담은 오류를 낸다(메시지 한글은 코드페이지에 따라 깨질 수 있다).

### 19-6 호스트 등록(지금까지의 실측 — giip 8042)
- CQE 큐 행의 `csn` 은 **에이전트 SK 의 CSN** 이어야 한다. 픽업 SP(`pCQEQueueGetbySK`)의 조건이 `ms.csn = lwGetCSNbysk(@sk)` 이기 때문이다. 대상 CSN 을 큐 행의 csn 에 넣으면 에이전트가 집어가지 않고, 그 lssn 의 CQE 큐 전체가 영구 정지할 수 있다(giip #2557). ⇒ **대상 CSN 은 큐 행이 아니라 스크립트 파라미터**(`-TargetCsn`)로 넣는다.
- 등록 시 확인: `LsvrDetail` 로 대상 lssn 의 `tLSvr.CSn` 이 작업 CSN 과 같은지 본다(`.agent/rules/76_keep_working_csn.md`).

## 머지 집합 디스크 캐시 (gh-cache) — gh 중복 호출 제거

> **2026-12-08 갱신**: 머지판정은 giip 7881(커밋 9f62c5e)에서 이미 git(`lib/git-merged-branches.mjs`)으로 바뀌었고, 같은 날 사용자 지시로 스케줄러의 gh 가 전면 제거됐다.
> 아래 gh 호출·TTL 설명은 종전 설계다(rule 64 — 삭제하지 않고 남긴다). `lib/gh-cache.ps1` 은 git 머지 집합 결과를 캐시에 쓰는 데만 남아 있다.

머지판정(`worktree-safety.ps1` 의 `Get-GissueMergedBranchSet`)은 레포마다 `gh pr list --state merged --limit 1000` 를 부른다. 이 조회는 GitHub GraphQL 예산(계정 전체 공유)을 먹는데, 프로세스 내 캐시만으로는 매시 러너·CSN별 잡·스윕이 같은 레포를 각자 다시 조회한다. 예산이 소진되면 조회가 전부 실패해 머지판정이 fail-closed 로 닫히고 MANUAL-REVIEW 가 폭증한다.

- **구현**: `scripts/gissue/lib/gh-cache.ps1` — 성공한 조회 결과만 디스크에 남겨 프로세스 너머로 공유한다. 실패는 절대 캐시하지 않으므로 fail-closed 동작은 그대로다.
- **위치**: 레포당 1개 `<owner>__<repo>.merged.json` (`{ ownerRepo, fetchedAt, branches }`). 기본 디렉터리는 `<gissue 폴더>/logs/gh-cache`, 환경변수 `GISSUE_GH_CACHE_DIR` 로 재정의 가능.
- **TTL**: 기본 50분, 환경변수 `GISSUE_GH_CACHE_TTL_MIN`(양의 정수, 분)으로 재정의. 파일 없음·만료·JSON 손상·빈 집합은 예외 없이 미스로 처리하고 gh 재조회로 떨어진다.
- **쓰기**: 임시 파일에 쓴 뒤 원자적으로 교체한다. 쓰기 실패는 조용히 무시한다(캐시는 최적화일 뿐이다).
- **빈 집합 오염 방지(2026-11-26)**: `gh pr list` 가 종료코드 0 + 빈 stdout(또는 `[]`)으로 끝나면 그건 조회 실패이지 "머지 PR 0건"이 아니다. 실측: 02:07 회차가 정리 단계에서 03:18:53 이후 또 멈췄고, 로그에 처음 나타난 `[GH-CACHE] HIT LowyShin/Lowyworkenv (0 branches, age 6m)` 와 캐시 파일 실측(`branches: []`, fetchedAt 03:12:28Z)이 빈 집합이 디스크에 쓰여 50분간 전부 '미머지'로 처리됐음을 보였다. 같은 시각 직접 재현한 한도 초과 실패는 종료코드 1·빈 stdout·stderr `GraphQL: API rate limit already exceeded for user ID ...` 이며, 이 형태는 기존 실패 경로(캐시 미기록)로 처리된다 — 빈 캐시가 쓰인 경로는 종료코드 0 + 0개 파싱 결과(빈 stdout 또는 `[]`)인 성공 분기뿐이다(호출 지점은 그곳 하나뿐임을 코드 대조로 확인). 빈 stdout 이 생긴 gh 측 원인은 이 수정 범위를 벗어나며, 코드 측에서는 어떤 경우에도 빈 결과를 성공으로 취급하지 않게 막는다. 대책은 세 겹이다. ① `Write-GissueMergedBranchDiskCache` 가 빈 집합 쓰기를 거부한다($false 반환, 기존 파일 유지). ② `Get-GissueMergedBranchSet` 이 빈 결과를 조회 실패로 취급한다(WARN 로그, Ok=$false, 캐시 미기록). ③ `Read-GissueMergedBranchDiskCache` 가 디스크에 이미 있는 빈 집합 파일도 $null 로 거른다(오염 치유). 조회 실패 시에는 TTL이 지났어도 비어 있지 않은 마지막 유효 캐시를 `[GH-CACHE] STALE` 로 임시 사용한다(Read `-AllowStale`). 한도 초과 실패는 `[GH-RATE-LIMIT]` 으로 구분해 로그에 남긴다. 진짜로 머지 PR이 0건인 레포도 빈 결과를 캐시하지 않으므로 매번 gh 를 다시 부른다(정확성 우선, 드문 경우).
- **PS 5.1 배열 함정 — 브랜치 목록 붕괴와 오염 캐시(2026-11-25 실측, giip #6354)**: PowerShell 5.1 의 `ConvertFrom-Json` 은 JSON 배열을 "요소 N개" 가 아니라 **"배열 객체 1개"** 로 파이프에 흘린다(PS 6+ 와 다르다). 그래서 `@(<stdOut> | ConvertFrom-Json)` 은 **중첩 배열**(원소 1개 = Object[])이 되고, 순회 시 `$p` 가 배열이 되어 `$p.headRefName` 이 **멤버 열거**로 `String[]` 가 된다. `HashSet<string>.Add(<String[]>)` 는 PS 의 배열→문자열 변환(공백 결합)을 적용해 **브랜치 539개가 문자열 1개로 붕괴**한다(실측: `'feat/alpha fix/beta'`). 결과적으로 `Contains(<브랜치>)` 가 항상 false → **전 worktree 가 '미머지' 로 오판**되어 정리 대상이 0건이 되고(무한 누적 재현), 머지목록 디스크 캐시도 매 회차 같은 모양(공백 결합 문자열 1개짜리 배열)으로 쓰여 오염이 재생성된다. 실측 이력: 2026-11-25 20:13:45 까지 `[GH-CACHE] HIT ... (539 branches)` 로 정상이었으나 21:21:26 부터 `머지된 PR 브랜치 1개 조회 완료` 로 붕괴. 대책은 세 겹이다. ① `Get-GissueMergedBranchSet` 은 파이프라인을 `@()` 로 감싸지 않고 **변수에 직접 대입**한 뒤 순회한다(같은 규칙을 `pr-attribution-lib.ps1` 이 이미 문서화해 쓰고 있다). ② `Read-GissueMergedBranchDiskCache` 는 **공백이 든 항목이 하나라도 있으면** 그 파일을 깨진 파일로 보고 `$null` 로 거른다 — 이미 디스크에 있는 오염 파일은 호스트에서 손으로 지우지 않고 다음 조회에서 자동 무효화된다(#569 와 같은 precedent). ③ `Write-GissueMergedBranchDiskCache` 는 공백이 든 항목을 **거부**한다(fail-closed — 잘못된 캐시를 만들지 않는다). git ref 이름에는 공백이 들어갈 수 없으므로 이 판정은 안전하다.
- **무효화**: `merge-standing-prs.ps1` 이 PR 머지 성공 직후 그 레포의 캐시를 지운다. 러너의 busy 해제 판정(`run-gissue-claude.ps1`)도 같은 집합을 먼저 보며, 집합에 있을 때만 긍정 판정하고 없거나 실패면 기존 per-branch `gh pr list --head` 호출 그대로다.
- **로그**: 캐시 히트 시 `[GH-CACHE] HIT <owner/repo> (<n> branches, age <m>m)` 를 남긴다. 조회 실패 시 만료 캐시를 임시로 쓰면 `[GH-CACHE] STALE <owner/repo> (<n> branches, age <m>m) — 조회 실패로 만료된 캐시를 임시 사용` 을 남긴다. 한도 초과 실패 시 `[GH-RATE-LIMIT]` 을 남긴다.
- **테스트**: `scripts/gissue/tests/test-gh-cache.ps1` — 라운드트립·TTL·손상 JSON·Clear·캐시 히트 시 gh 미호출·빈 집합 오염 방지(F: 쓰기 거부·기존 파일 유지·빈 파일 Read $null·-AllowStale)·빈 결과 실패 처리와 STALE 폴백 및 한도 초과 구분(G)·PS 5.1 배열 함정(H: JSON 배열 2요소 파싱 붕괴 방지·캐시 파일 원소 수·공백 포함 항목 Write 거부·오염 캐시 Read $null 자동 치유)을 검증한다(51건).

## 외부 호출 타임아웃 (gh-call-timeout) — 정리 단계 hang 방지

2026-11-25 실측: 17:07 회차 CSN 33이 [WORKTREE-CLEANUP]에서 18:21:25 이후 31분간 침묵하다 예산 종료로 강제종료됐고, 종료 기록·슬롯 기록이 남지 않았다. 원인은 시간 한도(기본 180초, PR #560)가 레포·항목 경계에서만 검사되고, 항목 안의 동기 작업은 중간에 끊을 수 없다는 점이다. `Get-GissueMergedBranchSet` 의 `gh pr list --state merged --limit 1000` 호출이 그 안에서 멈추면 한도 검사에 도달하지 못한다. gh-cache(디스크 JSON)가 있어도 캐시 미스 시의 gh 호출 자체는 여전히 무한 대기였다.

- **구현**: `scripts/gissue/lib/bounded-process.ps1` — `Invoke-GissueBoundedProcess`(Start-Process + `WaitForExit(유한 대기)` + 한도 초과 시 Kill, 반환 `@{ Started; TimedOut; ExitCode; StdOut; StdErr }`)와 한도 해석 `Resolve-GissueBoundedCallTimeoutSec -Kind Gh|Git|Claude`. `worktree-safety.ps1` 의 `Invoke-GissueExternalCall` 이 이 헬퍼를 쓰고, 헬퍼 미가동(부분 체크아웃) 시에는 기존 직접 호출로 떨어진다. PS 5.1 호환(잡·스레드 미사용). `Invoke-GissueBoundedProcess` 의 **선택** `-StandardInputFile` 은 자식의 stdin 으로 넘길 파일을 지정한다(기본 `$null` 이면 종전 동작 그대로). 판정 LLM 호출(claude CLI)이 이 경로를 쓴다 — 프롬프트를 UTF-8 **BOM 없는** 파일로 만들어 stdin 으로 넣는다(종전 파이프 경로는 코드페이지에 종속돼 한글이 깨질 수 있었다).
- **★ 종료 코드 계약 (2026-11-26 정정)**: `ExitCode` 는 **자식의 실제 종료 코드 그대로** 돌아온다. .NET Framework(PS 5.1)에서는 프로세스 핸들을 캐시하지 않은 채 자식이 종료되면 `Process.ExitCode` 가 **항상 0(=성공)** 으로 읽힌다 — `Start-Process -PassThru` 직후 `$proc.Handle` 로 핸들을 한 번 만져 캐시해야 종료 코드가 정상 전달된다. 이 결함은 `Invoke-GissueBoundedProcess` 도입(2026-11-25, giip 6331) 때 함께 들어왔고, **fail-open 으로 번졌다**: 워크트리 정리 안전 판정(`Test-GissueWorktreeContentInMain`)이 `git merge-base --is-ancestor` 의 종료 코드로 "HEAD 가 origin/main 의 조상인가(=미반영 커밋 없나)"를 판정하는데, 비조상(종료 코드 1)이 0(=조상)으로 도착해 **미반영 커밋이 있는 `.claude/worktrees` 격리 worktree 가 삭제 대상**으로 넘어갔다(giip 5175 PR #428 의 안전 게이트가 무력화). 같은 원인으로 `git rev-parse --verify` 실패도 0(=존재)로 읽혀 "MainRef 없음 → 판정 불가(fail-closed)" 분기가 dead code가 되었다. → 핸들 캐시로 수정, 회귀 테스트 `A-6b` 가 "비조상 → 종료 코드 1 + InMain=false + 없는 MainRef → 판정 불가"를 고정한다(구 코드에서 3건 실패 확인).
- **한도**: gh 기본 60초(env `GISSUE_GH_CALL_TIMEOUT_SEC`), git 기본 30초(env `GISSUE_GIT_CALL_TIMEOUT_SEC`), claude(판정 LLM 호출) 기본 300초(env `GISSUE_CLAUDE_CALL_TIMEOUT_SEC`). 실측 건강 상태 gh 6초·git 2초 이내이며, 한도 소진 실패는 즉시 반환되므로 여유가 충분하다. 양의 정수가 아닌 env 값은 기본값으로 떨어진다. 판정 호출의 한도 근거와 실패 표면화 규칙은 [감사 사양](./hourly-issue-scheduler-audit.md) 의 "판정 호출 방식" 절에 있다.
- **범위**: WORKTREE-CLEANUP 경로의 외부 호출 전부 — `Get-GissueMergedBranchSet`(gh + `git remote get-url`), `Get-GissueWorktreeEntries`(`git worktree list`), `Get-GissueRepoIntegritySnapshot`(`rev-parse`/`remote get-url`), `Test-GissueGitObjectIsCommit`(`cat-file`), `Test-GissueJunctionTargetHealthy`(`rev-parse`/`remote get-url`), `Test-GissueWorktreeContentInMain`(`rev-parse`/`--verify`/`merge-base`), `Get-GissueWorktreeDirtyPaths`(`git status -uall`, `TimedOut` 필드 추가), 정리 엔진 본문(`worktree prune`·`status --porcelain`·`worktree remove [--force]`·`branch -D`·`ls-remote`/`push --delete`).
- **타임아웃 시 동작**: 전부 fail-closed — 로그에 `시간 초과` 를 남기고, 해당 레포·항목만 건너뛰고 다음으로 진행한다. 타임아웃으로는 삭제 판정을 내리지 않는다(MANUAL-REVIEW로 보류, #6228 fail-closed 게이트 유지). `worktree remove` 타임아웃 뒤에는 `--force` 재시도를 하지 않는다(멈춘 삭제의 상태를 알 수 없는데 강제하면 무엇이 지워졌는지 모른다). 타임아웃은 stall 마커를 쓰지 않는다 — 단계가 정상 종료되므로 기존 시간 한도·stall 마커 경로는 그대로 동작한다. 래퍼(`run-gissue-claude.ps1`) 변경은 없다 — 호출이 빨리 돌아오면 항목 경계 한도 검사가 설계대로 동작한다.
- **캐시와의 관계**: gh-cache HIT 경로는 gh 호출을 건너뛰므로 타임아웃과 함께 동작한다. 캐시 히트 시에도 `git remote get-url origin` 1회는 한다(owner/repo 도출용, 로컬 호출·타임아웃付き).
- **테스트**: `scripts/gissue/tests/test-bounded-process.ps1` (47건) — 빠른 성공·0 아닌 종료·없는 실행 파일·멈춘 명령의 한도 내 절단(실제 프로세스)·공백 인자 따옴표·한도 해석 기본값/env/무효값·멈추는 가짜 gh 에서의 머지판정 fail-closed·종단 정리 정상 반환+삭제 0건+MANUAL-REVIEW 보류를 검증한다. 바로 실패하는 gh(종료 1)의 실패 경로 출력 결합(C-6~C-9)과 머지+idle worktree의 실제 삭제 성공 경로(E-1~E-4)도 검증한다 — 2026-11-25 실측 회귀 참조: `@(...) | Where-Object { $_ } -join` 에 괄호가 없어 `-join` 이 Where-Object의 인자로 해석돼 `git worktree remove` 성공 직후 throw 하고 Removed 기록이 날아가는 회귀가 있었고, `test-stale-code-guard` B-1b가 잡아내 수정했다. `test-gh-cache.ps1` E 섹션은 Start-Process 경유에 맞춰 `function gh` 스텁에서 `Invoke-GissueExternalCall` 스텁으로 바꿨다(gh 미호출 + 외부 호출이 origin 조회 1회뿐임을 고정). 출력 배수(drain) 회귀 A-15: 유한 `WaitForExit` 만으로는 리다이렉트 출력이 파일에 다 쓰이기 전에 반환될 수 있어(Unix 파이프+펌프) `git remote get-url origin` 이 ExitCode=0 인데 stdout 이 비어 "origin remote 없음"·빈 worktree 목록 같은 가짜 실패가 간헐적으로 났다(구 코드 6회 중 3회 실패) — 파일을 읽기 전 인자 없는 `WaitForExit()` 로 펌프를 비우는 것으로 수정했고, A-15(20회 반복 호출 전건 온전한 stdout)는 구 코드에서 실패하고 수정 코드에서 6회 연속 44/44 통과로 확인했다. **A-6b (2026-11-26 추가)** — 종료 코드 계약 고정: 비조상 커밋의 `merge-base --is-ancestor` 가 1 로 도착하고, 그 결과 안전 판정이 `InMain=false`(삭제 금지)·없는 MainRef 는 판정 불가(fail-closed)로 내리는지 함께 검증한다(구 코드에서 3건 실패 확인). **A-14 정정** — git 은 Windows 에서도 경로를 정방향 슬래시로 출력하는데 기대값은 `Join-Path` 의 역슬래시라 비교가 항상 달랐던 Windows 전용 오탐이다. 검증 목적("공백 경로가 1개 인자로 전달됐는가")에 맞게 비교 전에 슬래시를 정규화한다.
- **후속(미구현)**: 고아/잔해 단계의 git 호출(`Invoke-GissueRemnantCleanup`·`Get-GissueOrphanWorktree`·`Get-GissueRegisteredWorktreePath` — 빈 집합 반환 시 등록 worktree 가 OrphanUnlisted 로 오판되므로 타임아웃 시 빈 집합이 아니라 판정 불가로 처리해야 한다), 러너 stillBusy 판정의 per-branch `gh pr list --head`(`run-gissue-claude.ps1`), REPO-MAINT 머지 게이트의 `gh pr list --state open`, 스윕들의 gh 호출(`merge-standing-prs`·`pr-attribution`·`review-done-audit`), 이식본의 `Invoke-GissueSelfWorktreeRemoval`.

## 잡 시작 스크립트 존재 확인 (job-init guard) — Get-Command 금지

호스트 실측(2026-11-25/26): 매시 회차가 시작 단계에서 5분 만에 `State=Failed` 로 죽고 이슈를 0건 처리했다. 로그는 `Running startup script threw an error: The term '...' is not recognized as the name of a cmdlet, function...` — 잡의 `InitializationScript` 에서 닷소싱한 라이브러리의 최상위 적재 가드가 `Get-Command <없는 함수> -ErrorAction SilentlyContinue` 로 존재를 확인했기 때문이다. `-ErrorAction SilentlyContinue` 는 표시만 억제할 뿐 오류는 `$Error` 에 남고, 잡 인프라는 시작 스크립트가 오류를 남기면 잡 전체를 시작 단계 실패로 만든다. 함수 자체는 존재했고 호출처도 가드로 보호돼 있었으며, 호스트 파일은 정본과 동일했다 — 가드 자체가 결함이었다.

- **규칙**: 라이브러리 최상위(닷소싱 시점에 실행되는 코드)에서 함수의 존재를 확인할 때는 `Get-Command` 를 쓰지 않는다. `Test-Path function:\<함수명>` 을 쓴다 — 없는 함수에도 오류를 남기지 않음을 실측으로 확인했다(`-ErrorAction Ignore` 도 `$Error` 에 남기지 않지만, `Test-Path function:` 이 더 직접적이다).
- **적용 범위**: 최상위 가드만 해당한다. 함수 안에서 호출 시점에 확인하는 `Get-Command` 는 정상 실행 중이라 잡을 죽이지 않으므로 그대로 둔다.
- **수정**: `scripts/gissue/gissue-audit-lib.ps1` 최상위 가드(`Test-GissueGairCsnAllowed` 존재 확인)를 `Test-Path function:` 으로 교체했다.
- **테스트**: `scripts/gissue/tests/test-job-init-audit-lib-guard.ps1` (3건) — A1: 잡 init 에서 audit-lib 닷소싱 후 잡이 완료되고 판정 함수가 적재된다. F1 [기대 FAIL 음성 대조군]: 구 `Get-Command` 가드가 잡 init 에 있으면 잡이 `Running startup script threw an error` 로 실패한다. C1: audit-lib 최상위 코드 줄에 `Get-Command` 존재 확인이 없다. 구 코드에서는 A1·C1이 실패하고 F1만 통과함을 확인했다(구 코드 A1 실패 문구가 호스트 로그의 오류와 일치한다).
- **후속(미구현)**: 같은 최상위 패턴이 있는 다른 라이브러리(`lib/unmapped-csn-guard.ps1:36,39`, `page-feedback-analyze.ps1:60` — 잡 init 경로가 아니라 스윕·독립 스크립트에서만 닷소싱됨)는 별도 이슈로 이관해 같은 방식으로 교체한다.

## 스케줄러 gh 제거 (2026-12-08, 사용자 지시)

**배경**: GitHub API 한도 소진이 반복돼 스케줄러가 마비됐다. 사용자 지시 2026-12-08: "스케줄러 gh 쓰는 것 전부 제거". 이어서 정정: **`gh pr create` 와 `gh pr merge` 두 가지만 허용**(slack-bot 의 PR 생성), 그 외 `gh pr list/view/checks/comment/close`·`gh api`·`gh auth status` 등은 전면 제거.
curl/Invoke-RestMethod/fetch 로 GitHub REST 를 직접 부르는 우회도 하지 않는다. 판정 불가 = 아무것도 하지 않는다(쓰기 오발동 금지). 정본 로그 문구: `[NO-GH] 사용자 지시 2026-12-08: 스케줄러 gh 제거 — 이 판정/작업은 수행하지 않음`(공통 헬퍼 `lib/no-gh.ps1` 의 `Write-NoGhLog`).

**호출 지점과 새 처리** (종전 본문은 커밋 c4aa58a):

| 파일 | 종전 gh 호출 | 새 처리 |
|---|---|---|
| `gissue-audit-lib.ps1` `Invoke-GhPrQuery` | `gh pr list/view` (레포·slug 별 PR 조회) | 기능 제거 — 항상 빈 목록 + `[NO-GH]`. 빈 목록을 "PR 없음"으로 쓰는 쓰기는 `Test-GissuePrJudgementAvailable`(항상 false)로 차단 |
| `gissue-audit-lib.ps1` `Get-LegacyIssuePrCandidates`/`Get-IssuePrAttribution` | 기대 브랜치·넓은 검색·조직 전 검색 | git 대체 — `Get-GitMergedEvidenceForIsn`(기준 브랜치 커밋 메시지의 `giip <isn>` 흔적 / 머지된 원격 브랜치: 조상·머지 커밋 부모·변경 파일 내용 동일). 양성 증거만 얻고 증거 0건은 "판정 불가"(`Known=$false`) |
| `gissue-audit-lib.ps1` `Get-IssuePrAttributionViaNode`·`Get-IssuePrInfoViaNode` | `pr-lookup-cli.mjs`(gh search/api) | 기능 제거 — 항상 `$null` |
| `gissue-audit-lib.ps1` `Get-PrDiffSummary` | clone 없을 때 `gh pr view --json files`·`gh pr diff` | 판정 불가 — 빈 값 + `[NO-GH]` (clone 이 있으면 종전대로 git) |
| `lib/pr-lookup.mjs` `execGh` | `spawnSync('gh', …)` | 기능 제거 — 주입기(테스트용 `setGhSpawn`)가 없으면 `ok:false` + `NO_GH_ERR`. `audit-review-prs.mjs` 는 `ok:false` 를 `undetermined` 로 분류해 "PR 없음 의심" 목록·코멘트에서 제외 |
| `pr-gate-sweep.ps1` | REVIEW 큐 PR 존재/diff 판정(→ READY 되돌림 등) | 기능 제거 — 진입 즉시 `[NO-GH]` 후 종료(상태·코멘트 변경 0건) |
| `review-done-audit.ps1` | `Test-IssueHasMergedPr/HasPr`(gh), `Get-PrUpdatedAtHours`(`gh pr list`) | git 대체(머지 증거 있으면 종전대로 PASS/FINAL) + 증거 없음은 `[NO-GH]` 로 판정 불가 → DONE→READY 되돌림 안 함. `Get-PrUpdatedAtHours` 는 -1 |
| `review-merged-presweep.ps1` | `Invoke-GhPrQuery`(merged PR 번호/URL) | git 대체 — 근거 코멘트에 PR 번호 대신 git 머지 증거를 적는다(번호는 모른다) |
| `pr-attribution-sweep.ps1`·`pr-attribution-lib.ps1` | `gh pr list/view/comment/close` | 기능 제거 — 진입 즉시 `[NO-GH]` 후 종료. `Get-CandidatePrs`=빈 목록, `Test-PrAlreadyAttributed`=`$true`(보수적) |
| `merge-standing-prs.ps1` | `gh api …/pulls?state=open` 후 git 머지 | 기능 제거 — 진입 즉시 `[NO-GH]` 후 `return`(머지 0건) |
| `run-gissue-claude.ps1` | PREFLIGHT gh 점검, `Get-GissueRepoMaintOpenPrs`(`gh pr list`), 프롬프트의 `gh pr view/list/checks/run view` 안내 | 점검 항목 삭제, 포트=항상 0건, 프롬프트의 PR 존재·CI 확인은 git ls-remote·로컬 재검증으로 대체하고 [E] 단계는 수행 안 함 |
| `slack-bot/task-manager.js`·`slack-bot-minimax/task-manager.js` | `gh pr list --head`(기존 PR 확인), `gh pr create`, `gh pr list`(열린 PR 충돌 게이트) | `gh pr create` 만 유지(기존 PR 이면 create 의 오류 출력에서 URL 파싱, 실패하면 compare URL 폴백). 충돌 게이트는 통과 + `[NO-GH]` |
| `slack-bot/tools/test-live-pipeline.js` | `gh auth status` | `git ls-remote origin HEAD` |

**사라지는 기능**: ① REVIEW/DONE 의 "PR 없음·미머지" 자동 되돌림, ② 열린 PR 자동 머지 스윕, ③ PR 동시 변경 귀속 코멘트·고아 PR 종료, ④ 정비 [0]/[E](PR 충돌·CI 실패 수정), ⑤ 봇의 열린-PR 충돌 게이트(**안전성 약화**: 같은 파일을 대상으로 한 미머지 PR 이 있어도 새 PR 이 만들어져 나중에 충돌할 수 있다), ⑥ GitHub CI 상태 확인.
**사람의 할 일**: PR 머지·CI 확인·충돌 해소는 PR 화면에서 직접 한다. slack-bot 이 올린 PR 이 compare URL 로 안내되면 사람이 연다. 미사용이 된 `lib/gh-cache.ps1`·`lib/pr-lookup-cli.mjs`·`lib/pr-lookup.mjs` 의 gh 기반 규칙(`prMatchesIsn` 등 순수 판정 규칙)은 삭제하지 않고 남긴다(rule 64).
**테스트**: `scripts/gissue/tests/test-no-gh.ps1` — 정적 스캔(허용 외 gh 호출 0건) + 픽스처(기대 FAIL) + stub 동작 확인.