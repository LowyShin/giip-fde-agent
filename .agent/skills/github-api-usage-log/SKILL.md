# github-api-usage-log — GitHub API 사용 이력 기록

GitHub API를 사용할 때마다 사용 이력을 남기고 CSN별 합산을 가능하게 하는 표준 절차와 도구다.

**사양서 (정본)**: giipprj-hub `wiki/specs/github-api-usage-tracking-spec.md` v1.0 — 기록 전에 이 사양을 따른다.

## 언제 쓰나

- gh CLI, GitHub 커넥터(MCP), REST/GraphQL 직접 호출 등 GitHub API를 호출하는 모든 작업의 직후.
- 조회·쓰기 구분 없이 기록한다. git으로 대체 가능한 조회는 API 자체를 쓰지 않는 것이 먼저다 (rule 62).

## 절차

1. 작업 직후 기록한다:
   ```
   python3 .agent/skills/github-api-usage-log/scripts/gh_usage_log.py add \
     --csn <CSN> --issue <GIIP 이슈번호> --route <gh|connector|api> --op "<수행한 작업>"
   ```
   - 로그 기본 경로: `~/workspace/github-api-usage/log.jsonl` (환경 변수 `GITHUB_API_USAGE_LOG`로 변경 가능). append-only, 수정·삭제 금지.
   - **한도 스냅샷(GraphQL·Core 사용량)은 기본 수집하지 않는다.** `gh api rate_limit` 실측을 금지하는
     호스트 정책이 있고, 반대로 실측 수치를 요구하는 호스트도 있으므로 양쪽을 모두 지원한다 —
     `GITHUB_API_USAGE_SNAPSHOT=1` 로 명시적으로 켠 호스트에서만 `gh api rate_limit` 를 호출하고,
     꺼져 있으면 snapshot 은 null 로 기록된다(수치를 지어내지 않는다).
   - 소급 기록은 op 끝에 `(소급 기록)`을 붙인다.
2. gh를 쓸 수밖에 없는 경우(git·커넥터로 안 되는 PR 생성 등 — 머지는 로컬 git이 기본이다)에는, 작업한 GIIP 이슈의 코멘트에도 그 시점의 한도 사용량을 남긴다.
   - 스냅샷 수집이 켜진 호스트: GraphQL 사용/한도·잔여·리셋, Core 사용/한도를 **숫자로** 적는다 (계정 합산이라 이슈별 분리가 아니라는 주석 포함).
   - `gh api rate_limit` 실측이 금지된 호스트: 수치를 만들 수 없으므로 **"측정 불가(호스트 정책)"** 라고 적는다 — 수치를 추정·지어내지 않는다.
3. 합산 확인: `gh_usage_log.py summary` — CSN별 × 경로별 건수와 관련 이슈, 최신 스냅샷을 출력한다. 게시본은 giipprj-hub `wiki/github-api-usage.md`이며 일일 리포트 주기로 갱신한다.
   경로 열은 gh·커넥터·api 3종이 기본이고, `route="api"` 행이 하나라도 있어도 KeyError 가 나지 않는다.

## 주의

- 한도(GraphQL 시간 5,000)는 계정 전체 합산이다. 기록분 합계와 스냅샷 총증가의 차이는 미기록 소비(다른 세션·호스트)를 뜻한다 — 합산 보고에 그 주석을 반드시 단다.
- 커넥터는 GitHub 앱 토큰이라 사용자 한도와 별도다. 건수만 세고 한도 소비로 합산하지 않는다.
- 도구 출력은 파이프로 소비될 수 있다 — 표준 출력 인코딩이 한글을 담지 못하는 환경에서는 표 라벨이 ASCII 로 나온다(행·건수 값은 동일).
