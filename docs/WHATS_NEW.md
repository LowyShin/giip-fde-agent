# 🆕 What's New — giip FDE Agent

> 최근 **7일 이내** 갱신 내용만 이 페이지에 유지합니다. 그보다 오래된 항목은 [HISTORY.md](./HISTORY.md)로 이관됩니다.
> Only updates from the **last 7 days** are kept here; older entries move to [HISTORY.md](./HISTORY.md).
> 直近 **7日以内** の更新のみを掲載します。それより古い項目は [HISTORY.md](./HISTORY.md) に移動します。
>
> *(EN/JP 독자는 각 항목을 AI 에이전트에 번역 요청하세요. / Ask your AI assistant to translate entries.)*

**기준일 (as of): 2026-12-29**

---

## 2026-12-29 — YouTube 채널 운영 스킬 11종 추가 (youtube-agent-skill)

- 오픈소스 프로젝트 Jakeschincariol/youtube-agent-skill (MIT)을 사용자 승인으로 가져와 `.agent/skills/`에 `yt-*` 스킬 11종을 추가했다: 스크립트(후크 공식 21개·점수화), 제목·썸네일 패키징, 편집 결정 목록, 시청 유지율 분석, Shorts 추출, 바이럴 아웃라이어 분석, 주간 계획, 댓글 분류, SEO, 챕터, 채널 감사.
- 무의존 파이썬 도구 6종(후크 점수·제목 검사·무음 구간·챕터 검증·유지율·아웃라이어 순위)이 함께 들어갔고, 가져오는 회차에 샘플 입력으로 전 도구 실행을 확인했다.
- 자동 게시는 없다. 모든 스킬은 작성까지만 하고 게시 여부 승인 질문으로 끝난다. voice 템플릿은 `.agent/templates/youtube-voice.md`에 뒀다. → [출처·라이선스 고지](../.agent/skills/youtube-agent-skill-NOTICE.md)

---

## 2026-12-25 — rule 40 정정: INDEX 강제 힌트 금지, NOLOCK은 가급적 필수

- 종전 rule 40 본문이 `NOLOCK`까지 쿼리 힌트 금지로 묶어 적고 있던 것을 사용자 기준(2026-12-25 직접 지시)에 맞춰 정정했다. 금지 대상은 `INDEX` 힌트처럼 실행계획을 강제로 고정하는 힌트다.
- `NOLOCK` 절(§5-1)을 신설했다: `NOLOCK`은 실행계획을 고정하지 않는 읽기 잠금 힌트라 금지 대상에서 제외하고, 조회에서는 가급적 필수로 하며, 정확한 정합성이 필요한 읽기와 잠금 기반 처리는 각 처리의 잠금 설계를 따르는 예외로 정했다.
- 기존 §6(ORM·동적 SQL)의 번호와 내용은 그대로 유지했다. → [규칙 40](../.agent/rules/40_no_query_hints_at_scale.md)

---

## 2026-12-23 — rule 71 신설: 배포·빌드 스크립트는 중단 안전하게 설계한다

- 배포 과정에서 이미지 tar 파일이 생성 직후 실행 중단으로 남아, 이후 모든 후속 배포가 같은 지점에서 수 시간 동안 실패한 사례를 일반화해 규칙으로 정했다 (buildah 의 docker-archive 대상은 기존 파일을 덮어쓰지 못하고 `docker-archive doesn't support modifying existing images` 로 실패한다).
- 신규 rule 71_deploy_script_interruption_safety.md: 고정 경로의 중간 산출물은 만들기 직전에 기존 파일을 삭제할 것, 실패 처리 경로에서도 정리할 것, 산출물을 만드는 명령의 stderr 를 버리지 않고 로그에 남길 것, 실행 중단 후 재실행이 스스로 회복되도록 설계할 것을 정했다.
- GEMINI 규칙 목록에 로드 경로를 등록했다. → [규칙 71](../.agent/rules/71_deploy_script_interruption_safety.md)

---

## 2026-12-22 — Actionflow 테스트 게이트를 기록 전용으로 전환

- Actionflow 검증 기능 자체의 오류가 잦아, 검증 실패가 곧 작업 실패로 이어지는 구조가 정상 작업을 반복해서 READY 로 되돌리는 문제가 확인됐다 (사용자 직접 지시 2026-12-22).
- `scripts/gissue/run-gissue-claude.ps1` 의 [C]/[D] 내장 판정을 개정했다: Actionflow 테스트는 실행해 `[ACTIONFLOW-TEST]` 기록을 남기되, 결과(SUCCESS 여부)는 완료 판정에 쓰지 않는다. Actionflow 결과를 근거로 한 READY 복귀와 attempt 횟수 기준 REVIEW 에스컬레이션을 폐지했다.
- 게이트 B(REVIEW→TESTED 승격)는 종전대로 유지한다 — SUCCESS 일 때만 승격하고 실패해도 상태를 악화시키지 않으므로 실패를 만드는 장치가 아니다.

---

## 2026-12-18 — rule 70 신설: 숫자는 범위를 고정하고 답한다

- 범위를 밝히지 않은 숫자를 전체 답처럼 말하고, 조회 범위를 바꾸면서 그 사실을 먼저 밝히지 않아 같은 질문에 대한 답이 번갈아 달라졌으며, 사용자가 낸 전제에 답변자의 기준을 끼워 넣어 대상을 줄여 답한 사례가 지적됐다 (사용자 직접 지시 2026-12-18).
- 신규 rule 70_fixed_scope_and_user_premise.md: 개수·수량은 세는 범위(대상 목록)를 숫자와 함께 먼저 고정하고 그 범위 안에서만 답할 것, 범위를 바꾸면 새 답 전에 변경 사실과 이유를 말할 것, 사용자가 낸 전제는 그대로 적용하고 자기 기준을 끼워 넣지 않을 것, 전제 안의 용어는 정본 목록으로만 확정하고 확정할 수 없으면 미확인으로 보고할 것, 보고 끝에 실제로 읽고 지킨 role·rule 파일을 명시(없으면 없다고 기재)할 것을 정했다.
- AI_MUST_READ 작업 전 체크리스트 10번과 GEMINI 규칙 목록에 로드 경로를 등록했다. → [규칙 70](../.agent/rules/70_fixed_scope_and_user_premise.md)

---

## 2026-12-17 — rule 69 신설: 목록은 서버 페이지 단위로 로딩한다

- 목록 화면에서 전체 데이터를 먼저 받아 클라이언트에서 잘라 보여주는 페이징이 여러 화면에 남아 있는 것을 확인하고, 전 프로젝트 공통 개발 기준으로 서버 페이지별 로딩만 허용하기로 했다 (사용자 직접 지시 2026-12-17).
- 신규 rule 69_server_side_pagination_only.md: 목록 API의 페이지 단위 조회(페이지/offset·페이지 크기·totalCount) 제공 의무, 페이지 이동·필터·검색의 서버 재요청 처리, 전체 수신 후 slice·필터·정렬과 폴백형 클라이언트 페이징 금지, 누적 표시의 구간 추가 요청 방식, 상한이 보장되는 고정 목록만 예외로 두는 조건, 페이지 이동 시 재요청 실측을 완료 증거로 요구하는 검증 기준을 정했다.
- AI_MUST_READ 작업 전 체크리스트 9번과 GEMINI 규칙 목록에 로드 경로를 등록했다. → [규칙 69](../.agent/rules/69_server_side_pagination_only.md)

---

## 2026-12-17 — 죽은 선점 기계 회수 배선: 큐 순회 전 READY 회수 + 구조화 기록 (giip 8428 단위 2)
- STALE_IN_PROGRESS 는 큐 우선순위가 READY 전건 뒤라, READY 가 쌓이면 회차 예산 안에 [D] 세션 회수 구간까지 닿지 못하고 죽은 선점이 잔량으로 쌓였다. 러너 큐 조회 직후·이슈 순회 전에 기계 회수 단계를 추가했다.
- 무활동 90분 이상(giip 8209 규격) IN_PROGRESS 를 이슈 상세 재조회로 다시 판정해(종결 상태 제외) READY 로 전이하고 `[READY-RETURN] code=DEAD_PREEMPT attempt=…` 구조화 기록을 남긴다. 전이·조회 실패는 fail-open으로 큐 행을 유지해 [D] 세션 회수가 이어받는다. 회수 성공 행은 이번 회차 큐에서 빼고 다음 회차 READY 최우선으로 재진입한다. 회차 상한 50건, 번호 지정 실행에서는 건너뛴다.
- lib에 후보 선정(Select-GissueDeadPreemptReclaimCandidates)과 최신 활동 시각 정규화(Get-GissueLatestActivityUtc)를 순수 함수로 추가하고, 회귀 테스트를 40건으로 늘렸다. 사양은 스케줄러 운용 문서 §13-5-5에 기록했다.

---

## 2026-12-17 — READY 복귀 구조화 기록: 사유 코드·시도 횟수·죽은 선점 회수 판정 (giip 8428)
- 전이 기록 실측(giip 8429: 2026-12-10 내지 12-16 CSN 47 착수 232건, READY 복귀 197건, DONE 47건)에서 복귀의 본체가 같은 이슈의 반복 왕복이 아니라 죽은 선점의 대량 복귀임을 확인하고, 복귀 기록 형식이 경로마다 달라 집계가 안 되던 구조를 공통 lib 로 정리했다.
- 신규 `scripts/gissue/lib/ready-return-lib.ps1`: 복귀 사유 코드 집합(TIMEBOX_CAP·OVERTIME_NOSPLIT·DEAD_PREEMPT 등 9종), 코멘트 표식 기반 시도 횟수 집계(신규 [READY-RETURN] + 기존 [TIMEBOX]/[OVERTIME-NOSPLIT]), 고정 형식 복귀 기록 포매터, 죽은 선점 회수 판정(무활동 90분·종결 상태 제외)을 순수 함수로 제공한다.
- 러너 40분 캡(TIMEBOX) 분기가 복귀 시 `[READY-RETURN] code=… attempt=…` 구조화 기록을 함께 남기도록 배선했다. 조회 실패 시 횟수를 지어내지 않고 기록만 건너뛴다.
- 회귀 테스트 `scripts/gissue/tests/test-ready-return-lib.ps1` 27건 신설, 사양은 스케줄러 운용 문서 §13-5-5에 기록했다.

---
