# AI 필독 — 이 레포에서 작업하기 전에 가장 먼저 읽으십시오

> **어느 PC, 어느 AI 도구(Claude / Codex / Gemini / Copilot …)든 이 레포를 수정하는 모든 세션의 첫 번째 읽을 거리**입니다.
> 아래는 요약이며, 상세 정본은 링크된 규칙 파일입니다. 규칙 본문을 다른 곳에 복제하지 마십시오.

## 1. 이 레포는 PUBLIC 범용 에이전트입니다 — 특정 고객정보 금지

`giip-fde-agent` 는 누구나 볼 수 있는 공개 레포이며 고객 PC 에 설치되는 범용 제품입니다.
문서·코드·노트·work_history·예제·테스트·커밋·PR 어디에도 다음을 쓰지 않습니다.

- 고객/조직명, **CSN 번호**, 고객 환경의 호스트·계정·리소스 이름·URL, 고객 업무 내용·설정값, 고객을 식별할 수 있는 사례 서술

| 허용 | 금지 |
|---|---|
| 범용 지식, 일반화된 절차, `<csn>` `<host>` 같은 플레이스홀더, 제품 자체의 식별자 | 실제 CSN 숫자, 고객명, 고객 서버·URL, 식별 가능한 사례 |

이 레포 자신의 전용 CSN 은 고객정보가 아닙니다(단 이 문서·규칙 본문에는 번호 대신 `<csn>` 을 씁니다).
고객별 지식은 **해당 고객 CSN 의 tPrivateKB** 에 둡니다. 위반을 발견하면 **그 처리 단위에서 즉시 정정**합니다.
→ [`.agent/rules/54_generic_agent_no_customer_info.md`](.agent/rules/54_generic_agent_no_customer_info.md)

## 2. 정보 조회 순서: tPrivateKB → 사양서 → 코드

- 순서는 **탐색 순서**입니다. 문서가 코드·실측과 다르면 코드·실측이 기준이고 문서를 정정합니다.
- tPrivateKB 통신은 이 레포의 [`scripts/privatekb/privatekb.py`](scripts/privatekb/privatekb.py)(상세 [README](scripts/privatekb/README.md))로만 합니다.
- SK 는 자동 탐색하며 **사용자에게 되묻지 않고 어떤 출력·로그에도 남기지 않습니다.**
- tPrivateKB 에 없던 재사용 가능한 사실을 사양서/코드에서 찾았다면, 작업 후 **자기 작업 CSN 의 tPrivateKB 에 등록**(환류)합니다. 이 레포 문서에 쓰는 것이 아닙니다.
→ [`.agent/rules/55_information_lookup_order_and_feedback.md`](.agent/rules/55_information_lookup_order_and_feedback.md)

## 3. 작업 전 체크리스트

1. **공유 체크아웃을 직접 수정하지 않습니다.** 다른 세션이 쓰는 경우가 많으므로 전용 worktree/브랜치에서 작업합니다. 이 레포는 public 이라 레포 폴더 안에서 바로 작업하지 않는 것이 원칙입니다([README](README.md)). 그리고 **작업 종료가 확정되면(머지·종료 확인) 자기 worktree와 작업 브랜치를 정리합니다** — 미커밋 변경이 있으면 지우지 말고 보고합니다([`.agent/rules/57_worktree_cleanup_on_completion.md`](.agent/rules/57_worktree_cleanup_on_completion.md)).
2. **main 에 직접 push 하지 않고 PR 로 올립니다**([`35_commit_push_per_task.md`](.agent/rules/35_commit_push_per_task.md)).
3. 커밋 전, 변경(추가)한 줄에 CSN 번호·고객 문자열이 0건인지 `git grep`/`git diff` 로 확인합니다.
4. 의미 있는 변경은 [`docs/WHATS_NEW.md`](docs/WHATS_NEW.md) 를 갱신합니다([`36_whats_new_maintenance.md`](.agent/rules/36_whats_new_maintenance.md)).
5. 의뢰 결과물은 **문서면 `docs/` 하위, 소스면 GitHub Actions 로 배포되는 위치**에 둡니다(작성 전 `.github/workflows/` 확인, 보고에 경로·워크플로명 기재)([`56_deliverable_placement_docs_vs_deployable_source.md`](.agent/rules/56_deliverable_placement_docs_vs_deployable_source.md)).
6. 엔진 호출은 스크립트 우선·델타 패키지·effort medium 고정·usage 기록을 지킨다([`.agent/rules/58_engine_call_minimization.md`](.agent/rules/58_engine_call_minimization.md) 참고).
7. 나머지 규칙은 [`GEMINI.md`](GEMINI.md) 의 규칙 목록과 `.agent/rules/` 를 따릅니다.
8. **개발·기능 구현·기능 수정 작업은 코드를 고치기 전에 SDD 체크리스트를 만들어 제시하고, 같은 체크리스트를 갱신하면서 진행하며, 완수 조건 전 항목이 체크될 때만 완료로 합니다**([`.agent/rules/68_sdd_checklist_for_development.md`](.agent/rules/68_sdd_checklist_for_development.md), 템플릿 [`.agent/templates/sdd-checklist.template.md`](.agent/templates/sdd-checklist.template.md)).
9. **목록 화면은 서버 페이지 단위로 로딩합니다.** 전체를 받아 클라이언트에서 자르거나 거르는 페이징과, 그 형태로 숨기는 폴백은 전 프로젝트에서 금지입니다([`.agent/rules/69_server_side_pagination_only.md`](.agent/rules/69_server_side_pagination_only.md)).
10. **숫자는 범위를 고정하고, 사용자가 낸 전제는 그대로 적용해 답합니다.** 개수·수량은 세는 범위(대상 목록)를 숫자와 함께 먼저 고정하고, 범위를 바꾸면 답 전에 변경과 이유를 말하며, 전제에 자기 기준을 끼워 넣지 않습니다([`.agent/rules/70_fixed_scope_and_user_premise.md`](.agent/rules/70_fixed_scope_and_user_premise.md)).

## 4. 스케줄러·자동 실행의 시작 절차

스케줄러·크론·자동 감시처럼 사람이 지켜보지 않는 상태에서 도는 실행은, 각 작업 본문에 필독 목록을 복제하지 않습니다. 시작 절차의 정본은 이 절입니다.

1. 작업을 시작하기 전에 이 문서와 다음 룰 파일을 실제로 열어 읽습니다: `00_core_principles.md`, `28_response_report_rule.md`, `39_conduct_toward_customers.md`, `42_completion_by_execution_evidence.md`, `43_delegation_safety_block.md`, `55_information_lookup_order_and_feedback.md`, `59_documentation_sync_with_work.md`, `63_no_account_registry_access.md`. 파일 이름만 아는 것은 읽은 것이 아닙니다 (rule 63 5항·6항).
2. 보고에는 실제로 읽은 파일을 명시합니다. 적용한 게 없으면 없다고 적습니다.
3. 로그인 필수 조건: 세션 만료·로그인 불가에 부딪히면 실패로 보고하고 끝내지 않습니다. ① SK는 자동 탐색하며 사용자에게 되묻지 않습니다. ② 계정 정보는 rule 63대로 계정 정보 시트에서 찾아 입력합니다. ③ 다른 서비스용으로 저장된 계정을 엉뚱한 로그인에 제출하지 않습니다. ④ 복구를 시도한 뒤에도 남는 차단만 보고합니다.

## 5. 인증이 막혔을 때 — 과거에 성공했던 인증 방법을 먼저 쓴다

1. 인증(로그인·토큰·세션·자격증명)이 막히면, 새 인증 수단을 요청하거나 인증이 없는 다른 경로(브라우저 신규 로그인 등)를 열기 전에, 과거에 어떤 방법으로 인증에 성공했는지 먼저 확인합니다. 확인처는 프로젝트 매니저 롤 파일, 룰 파일, 메모리, 작업 이력입니다.
2. 과거에 성공했던 인증 방법을 그대로 씁니다. 기존 git 인증, 살아 있는 세션, 연결된 커넥터처럼 이미 동작하는 인증이 있으면 그 환경을 씁니다. 동작하는 인증을 놔두고 새 로그인을 사용자에게 요청하지 않습니다.
3. 과거 성공 방법으로 시도했는데 실패했을 때만 사용자에게 인증을 요청합니다. 요청할 때는 과거 성공 방법이 무엇이었고, 이번에 왜 실패했는지를 먼저 설명합니다. 과거 성공 기록 자체가 없으면 기록이 없다는 사실을 밝히고 요청합니다.
4. 계기: 2026-12-21 giipfaw PR 343 CI 확인에서 기존 git 인증이 동작하고 있는데도 브라우저 신규 로그인을 요청한 건 (Lowy님 지시로 신설).
