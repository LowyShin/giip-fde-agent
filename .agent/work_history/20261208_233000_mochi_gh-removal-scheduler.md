# 스케줄러 gh 호출 전부 제거 (giip 7862)

- 일시: 2026-12-08 23:00~23:40 JST (mochi)
- 지시: Lowy님 2026-12-08 22:34 "지워. 다지워." — 앞선 "잔류 허용" 전환 지시를 폐기하고 러너의 gh 호출 전부 제거. aqchat 채팅 경유 전달.
- 읽은 파일: AI_MUST_READ.md, .agent/rules/00·39·28·42·43·55·59·62, 스킬 github-api-usage-log, 사양서 v1.0 (giipprj-hub wiki/specs)
- 정본(giip-fde-agent) 변경:
  - run-gissue-claude.ps1: 기동 점검의 gh 항목 제거, [0]/[E]/사실 재확인 프롬프트의 gh 지시를 git-pr.mjs·로컬 재검증·커넥터 경로로 교체
  - merge-standing-prs.ps1: gh pr merge → 로컬 git squash 머지(깨끗한 트리·head sha 일치 전제)
  - pr-attribution-sweep.ps1: gh 함수 본문과 도달 불가 본 처리 삭제(비활성 유지), pr-attribution-lib.ps1: gh 조회 함수 2개 제거
  - pr-gate-sweep.ps1·review-done-audit.ps1·run-gate-escalation-recheck.ps1·worktree-safety.ps1: 지시·문구의 gh 제거
- 검증: 전수 검색(호출 형태 패턴, tests 제외) 실행 지점 0건. 테스트: pr-lookup 21/21, pr-lookup-org 36/36, git-merged-branches 통과, attribution 2종 통과, gh-cache 24/24, worktree-merge-gate 30/30, timebox-guard 78/78.
- 운용 복사본(lowyworkenv)도 같은 단위로 적용(REST 직접 호출 전환 포함) — 그쪽 work_history 참조.
