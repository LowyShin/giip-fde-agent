---
name: timebox_cap_branch_must_not_downgrade_a_terminal_status_to_ready
description: "시간 캡(40분) 강제 정리 분기가 원본 이슈의 현재 DB 상태를 조회하지 않고 무조건 READY 로 되돌리면, 세션이 PR 머지·verify PASS 로 올린 DONE 이 스케줄러에 의해 하향된다. 실측(giip 6654): DONE 6분 만에 READY 로 복귀했다. 판정 입력도 잘못돼 있었다 — 큐가 돌려준 $issue.Status 는 큐 선택 시점의 라벨(예: STALE_IN_PROGRESS)이지 DB 실측 상태가 아니다. 40분 캡 분기와 2시간 초과 NOSPLIT 분기는 같은 순수 판정 함수를 써야 한쪽만 고쳐지는 사고(giip 2440 선례)가 생기지 않는다."
metadata:
  type: project
---

# KNOW-060 — 시간 캡 분기는 종결 상태를 READY 로 하향시키지 않는다 (giip-fde-agent 정본)

> 근거: giip 6806 (이번 작업 — 잔여 귀속·링크 정리) · giip 6764 (구현 PR #593 머지) · giip 6762 (선행 · 정본 반영 지시) · giip 6739 (원본 결함 진단) · giip 6654 (실측 피해 사례)
> 선례: giip 5291 (2시간 초과 NOSPLIT 경로의 DONE 보존) · giip 1565 (40분 캡 도입) · giip 2440 (한쪽만 고쳐지는 사고의 구조)
> 관련 파일: `scripts/gissue/lib/timebox-status-guard.ps1`(순수 판정) · `scripts/gissue/run-gissue-claude.ps1`(40분 캡 분기) ·
> `scripts/gissue/lib/overtime-split.ps1`(2시간 초과 NOSPLIT 분기) · `scripts/gissue/tests/test-timebox-guard.ps1`(회귀 테스트)
> 문서: `docs/60-operations/hourly-issue-scheduler-runtime.md` §13-5-2
> 번호(2026-11-29 KST): `origin/main` 기준 `.agent/k_layer/notes` 최대 KNOW-059 → **KNOW-060** 배정.

## 1. 사실 — 40분 캡 분기는 "무조건 READY 복귀"였다

1. **40분 캡 분기는 원본 이슈의 현재 DB 상태를 조회하지 않았다.** `scripts/gissue/run-gissue-claude.ps1` 의 캡 초과 분기는 캡 초과 사실을 기록하고 후속(캐리어오버) 이슈를 등록한 다음 `Set-GissueIssueStatusReady ... 'TIMEBOX'` 를 **무조건** 호출했다. 상태를 묻지 않았으니 종결 여부는 판단될 수 없었다.
2. **실측 피해**: giip 6654 가 PR 4개 머지 · verify PASS · tKB 등록까지 끝내 `DONE` 이 된 뒤, 40분 캡 분기가 **6분 만에 READY 로 되돌렸다** — 세션이 올린 완료 증거를 스케줄러가 지웠다. 완료가 하향되고 큐가 오염된다.
3. **판정 입력도 잘못돼 있었다.** 큐가 돌려주는 `$issue.Status` 는 **큐 선택 시점의 라벨**(예: `STALE_IN_PROGRESS`, `READY`)이지 DB 의 실제 상태가 아니다. `$issue.Title` 역시 큐 SQL 의 `LEFT(...,120)` **절단 스냅샷**이다 → 후속 이슈 제목·본문에도 그 잘린 제목이 실렸다.
4. **2시간 초과 NOSPLIT 경로에도 같은 계열 결함이 있었다.** giip 5291 에서 `DONE` 보존 가드를 넣었지만(rule 84), 그 가드는 **운영 이식본에만** 있었고 정본엔 없었다 — 한쪽만 고쳐지는 사고 구조(giip 2440 선례)였다.
5. **조회 실패는 fail-open 이다.** 상태를 못 읽으면(빈 값) 종결로 보지 않고 **기존 동작(READY 복귀 + 후속 등록)** 을 그대로 따른다 — 가드가 없던 때와 동일하게, 조회 장애로 처리가 멈추지 않는다.

## 2. 교훈

1. **"이 이슈는 지금 끝났나"를 물을 때는 큐 라벨이 아니라 DB 를 본다.** 큐 라벨은 "큐에 뽑혔을 때의 상태"이고, 세션이 이슈를 고치는 동안 그 값은 낡는다. 상태 판정 입력은 항상 **실측**이다(rule 57).
2. **같은 규칙이 여러 분기에 있으면 순수 함수 한 벌로 공유한다.** 40분 캡 분기와 2시간 초과 NOSPLIT 분기가 각각 자기 판정을 가지면 한쪽만 고쳐지는 사고가 된다(giip 2440). `scripts/gissue/lib/timebox-status-guard.ps1` 의 `Test-GissueTimeboxPreserveStatus` / `Get-GissueTimeboxStatusDecision` / `Format-GissueTimeboxPreservedComment` 가 그 한 벌이며, **심볼 이름과 마커(`[TIMEBOX-DONE-PRESERVED]`)는 정본·이식본에서 동일**하다.
3. **종결 상태 집합은 DONE 하나가 아니다.** `DONE` · `CANCELLED` · `CLOSED` 가 모두 종결이다. 대소문자·앞뒤 공백은 무시한다.
4. **교차 CSN 오염 방지를 위해 상태 조회 응답의 CSN 을 대조한다**(rule 76). 다른 CSN 의 행은 믿지 않고 fail-open 한다.
5. **종결 상태면 후속(캐리어오버) 이슈도 등록하지 않는다.** 잔여 작업이 없고 이미 종결된 상태다 — 잔여 작업이 있는 이슈에서만 분리한다.
6. **정적 검사도 "탐욕적 통과"가 되면 안 된다.** 러너를 실제로 돌리지 않고 소스에서 배선을 확인할 때, (a) 조회가 READY 전이보다 **앞**인지, (b) **보존 분기 블록 안**에 READY 전이·후속 등록이 없는지 — 를 함께 검사한다. `grep` 한 줄로 "READY 전이가 있다"만 확인하면, 보존 분기가 없는지 구분되지 않는다.

## 3. 구현 (정본 giip-fde-agent)

- `scripts/gissue/lib/timebox-status-guard.ps1` (신규) — 순수 판정 라이브러리. 파일·DB·네트워크에 닿지 않는다. 조회는 호출부가 하고 판정만 이 파일에 둔다 → 회귀 테스트가 러너와 **같은 코드**를 닷소싱해 검증한다.
- `scripts/gissue/run-gissue-claude.ps1` — 40분 캡 분기가 현재 상태·현재 제목을 조회(`lib/only-isn.ps1` 의 `Get-GissueIssueByIsn`)하고 종결이면 `[TIMEBOX-DONE-PRESERVED]` 사유 코멘트만 남긴다(READY 전이 없음 · 후속 등록 없음). 조회 실패·교차 CSN 응답은 fail-open.
- `scripts/gissue/lib/overtime-split.ps1` — NOSPLIT 경로의 종결 보존 판정을 공용 순수 함수로 위임(코멘트 표식 `[OVERTIME-NOSPLIT-KEEP]` 와 `DONE(preserved)` 의미는 유지). **정본에만 있던 결함**이 이식본의 가드로 메워진다.
- `scripts/gissue/tests/test-timebox-guard.ps1` (신규) — 순수판정 17 · 코멘트형식 5 · 러너배선 18 · 자기검증 3 · 규칙 문서 양방향 링크 8 · 캐리어오버 PR 귀속 규칙 6 · 조회 공급원 불변식 7 = **PASS 64 / FAIL 0**. 자기검증 절은 돌연변이 구현·문서본이 같은 검사에서 FAIL 로 잡히는지 확인해 거짓 PASS 를 배제한다.
- `scripts/gissue/tests/test-overtime-split.ps1` — NOSPLIT 경로의 DONE 보존 회귀 케이스(Shadow 모드 쓰기 0건 포함).
- `scripts/gissue/run-repo-gates.ps1` — ps1 테스트 기대값 67 → 68.

## 4. 정본·이식본 관계

- **정본은 이 레포(`giip-fde-agent`)다.** 운영 사본(lowyworkenv)은 별도 CSN 소유라 이 레포의 세션이 직접 커밋하지 않는다(rule 46) — 양방향 링크는 `docs/60-operations/hourly-issue-scheduler-runtime.md` §13-5-2 에 명시한다.
- 반대로 **정본에 없던 가드를 이식본이 갖고 있었던 경우**(이번 NOSPLIT 경로가 그랬다)에는 **역이식(back-port)** 으로 정본에 옮긴다. 한쪽만 고쳐진 상태를 남기면 또 다른 단방향 드리프트가 된다(KNOW-036).
- **양방향 링크의 위치(giip 6762)** — 같은 규칙이 **두 분기(40분 캡 · 2시간 초과 NOSPLIT) · 두 레포(정본 · 이식본)** 에 흩어져 한쪽만 고쳐지는 구조(giip 2440)를 막으려면, 규칙 문서가 서로를 알아야 한다:
  | 방향 | 위치 |
  | --- | --- |
  | 정본 → 이식본 | `docs/60-operations/hourly-issue-scheduler-runtime.md` §13-5 규칙 2 · §13-5-2 → 이식본 규칙 `lowyworkenv/.agent/rules/84_overtime_run_split_rule.md` §2 |
  | 이식본 → 정본 | 이식본 규칙 `lowyworkenv/.agent/rules/84_overtime_run_split_rule.md` §2 → 위 정본 두 절 + 이 노트(KNOW-060) |
  - **심볼·마커 동일성이 링크의 본질**이다 — `Test-GissueTimeboxPreserveStatus` / `Get-GissueTimeboxStatusDecision` / `Format-GissueTimeboxPreservedComment` 와 `[TIMEBOX-DONE-PRESERVED]` 마커는 두 레포에서 이름이 같아야 한쪽만 고쳐지지 않는다.
  - **이식본 → 정본 방향의 갱신은 이식본 CSN 세션 소관**이다(타 CSN 쓰기 금지 — rule 46). 정본 → 이식본 방향만 이 CSN 에서 건다.
- **이 노트와 같은 판정 규칙의 귀속(PR) 쪽 문서** — `docs/60-operations/hourly-issue-scheduler-audit.md` §13-3-1 "캐리어오버(분해) 이슈는 자기 PR 을 갖는다"(giip 6806). 40분 캡 분기가 만든 후속 이슈가 parent's PR 로는 귀속되지 않는 이유(`prMatchesIsn` 의 본문 폴백 제한)와, 후속 이슈가 **자기 PR 을 내야** 한다는 규칙이 거기 있다.

## 5. 잔여 결함 — "판정은 맞는데 판정 입력이 그 상태를 못 본다" (giip 6814)

- **사실**: 40분 캡 분기의 보존 가드는 **순수 판정만 정확**했다. 판정에 들어가는 값은
  `run-gissue-claude.ps1` 4292행 → `Get-GissueIssueByIsn`( `lib/only-isn.ps1` ) 의 조회 `Row.Status` 다.
  그런데 그 조회의 상태 목록이 `PENDING,READY,IN_PROGRESS,REVIEW,TESTED,NEEDS_DECISION,DONE` 로
  **`CANCELLED`/`CLOSED` 를 담고 있지 않았다** → 그 상태의 이슈는 조회 `Row=null` → **fail-open** →
  **READY 로 되돌려졌다**. 즉 §2-3 이 "보호한다"고 선언한 종결 상태 3종 중 **2종이 실제로는 보호되지 않았다**.
- **왜 못 봤나**: 회귀 테스트가 **순수 판정**(A-3 CANCELLED · A-9 CLOSED)만 검증하고,
  **판정 입력(조회)이 그 상태를 실제로 볼 수 있는지**는 검증하지 않았다 — rule 42(항상 PASS 하는 검사는
  통과와 구분되지 않는다)의 전형적인 형태. "코드는 보호한다"고 읽히지만 실효가 없는 구조였다.
- **조치**: `lib/only-isn.ps1` 에 조회 상태 목록 단일 출처 `Get-GissueIssueLookupStatuses` 를 세우고
  `CANCELLED`/`CLOSED` 를 포함시켰다. **불변식(보존 집합 ⊆ 조회 목록)** 을 `tests/test-timebox-guard.ps1`
  G 절(7건, 돌연변이 자기검증 포함)로 고정했다.
- **교훈 (교훈 목록에 추가)**: **"보호한다"고 선언한 상태마다, 그 상태를 실제로 관측할 수 있는 통로가
  있는지도 함께 고정한다.** 순수 판정 테스트만 통과한 가드는 "적용되지만 아무 효과가 없는" 가드다.
  판정 입력의 **관측 가능성**이 없으면 fail-open 은 그 상태를 그대로 통과시킨다.

## 6. 범위 밖으로 남긴 것

- 실제 40분 캡 초과를 만들어 내는 **종단 재현**은 하지 않았다 — 운영 환경에 부담이 된다. 판정 경로만 회귀 테스트로 고정한다.
- **운영 이식본 반영은 별도 세션 소관**이다(타 CSN 쓰기 금지). 정본 PR 이 머지된 뒤 이식이 필요하다는 사실은 §13-5-2 에 기록돼 있다.
