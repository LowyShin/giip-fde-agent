# GitHub API 사용 이력 기록 헬퍼를 정본 러너에 추가 (giip 7862 조사 합류)

- 일시: 2026-12-08 22:22~ (JST)
- 지시: Lowy님 2026-12-08 22:22. caci-aqchat 채팅 경유, 기록은 추적 이슈 CSN 47 #7862.
- 읽은 파일: `AI_MUST_READ.md`, `AGENTS.md`, rules `00_core_principles.md`·`39_conduct_toward_customers.md`·`28_response_report_rule.md`·`42_completion_by_execution_evidence.md`·`43_delegation_safety_block.md`·`55_information_lookup_order_and_feedback.md`·`59_documentation_sync_with_work.md`·`62_github_api_quota_discipline.md`, 스킬 `github-api-usage-log`, 사양서 v1.0.

## 변경

- `scripts/gissue/lib/gh-usage-log.ps1` 신설 — 러너 프로세스용 기록 헬퍼. 정본 도구(gh_usage_log.py)와 같은 JSONL 형식으로 남긴다. 스냅샷은 핫 패스에서 추가 API 호출을 만들지 않기 위해 null.
- `scripts/gissue/worktree-safety.ps1` — 헬퍼 닷소싱 + Get-GissueMergedBranchSet의 실제 gh 호출(머지 목록 조회) 직후 기록 1건. 캐시 히트 시에는 기록하지 않는다.
- 운용 복사본(lowyworkenv)에는 같은 반영에 더해 엔진용 기록 항목(프롬프트)과 정본 도구 사본 동봉까지 했다 (별도 머지).
- `docs/WHATS_NEW.md` 2026-12-08 항목 추가 (rule 36).

## 검증

- 헬퍼 단위 테스트 PASS (임시 로그 경로 기록→파싱→필드 대조), test-gh-cache.ps1 ALL PASS (51건).
