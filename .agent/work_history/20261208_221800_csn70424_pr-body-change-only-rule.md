# PR은 파일 본체가 실제로 바뀔 때만 — 러너 공통 절대 규칙 반영 (giip 7876 합류)

- 일시: 2026-12-08 22:11~ (JST)
- 지시: Lowy님 2026-12-08 22:09·22:11. caci-aqchat 채팅 경유 전파, 새 이슈 없이 CSN 70424 #7876에 합류 반영.
- 읽은 파일: `AI_MUST_READ.md`, `AGENTS.md`, rules `00_core_principles.md`·`39_conduct_toward_customers.md`·`28_response_report_rule.md`·`42_completion_by_execution_evidence.md`·`43_delegation_safety_block.md`·`55_information_lookup_order_and_feedback.md`·`59_documentation_sync_with_work.md`·`62_github_api_quota_discipline.md`.

## 변경

- `scripts/gissue/run-gissue-claude.ps1`의 $CommonAbsoluteRules에 항목 추가 (PR 작업 사이클 항목 바로 뒤): PR은 대상 파일의 본체가 실제로 바뀌는 변경에만 적용한다. 단순 보고는 기록 파일로 만들지 말고 GIIP 이슈 코멘트·본문으로만 남긴다. 부기성 변경만으로는 PR을 만들지 않는다. 이슈 1건당 기록 파일 1개+PR 1개 기계적 생성 금지.
- 같은 항목을 lowyworkenv 운용 복사본 `scripts/gissue/prompt-templates-lib.ps1`의 [공통 절대 규칙] 5곳에도 반영하고 로컬 git으로 머지했다 (main cebaeaa0).
- `docs/WHATS_NEW.md` 2026-12-08 항목 추가 (rule 36).
