# 정보 업데이트 이슈 등록 즉시 DONE 규약 반영 (사용자 지시 2026-12-09)

- 일시: 2026-12-09 13:45 JST (mochi)
- 지시: 단순 정보 업데이트(공지·정보 공유·인증 보고·Cc 게시물·경과 알림 등 대응이 필요 없는 기록성 건)는 상태 루트를 태우지 말고 등록 즉시 DONE. aqchat 채팅 경유 전파. 새 이슈는 만들지 않음.
- 읽은 파일: AI_MUST_READ.md, AGENTS.md, .agent/rules/00_core_principles.md, 39_conduct_toward_customers.md, 28_response_report_rule.md, 42_completion_by_execution_evidence.md, 41_issue_session_safety_index.md
- 정본(giip-fde-agent) 변경:
  - scripts/gissue/register-issue.js: 머리말에 등록 규약 명시 (정보 업데이트는 --status DONE, 작업 건만 기본 PENDING)
  - scripts/gissue/run-gissue-claude.ps1: [B] 정제 가드(정보 업데이트면 승격 없이 note + DONE 전이), 공통 절대 규칙에 등록 측 규약 bullet
  - docs/60-operations/hourly-issue-scheduler.md: 같은 규약을 문서에 명시
  - docs/WHATS_NEW.md 갱신
- 운용 복사본(lowyworkenv)도 같은 단위로 적용 — 그쪽 work_history 참조.
