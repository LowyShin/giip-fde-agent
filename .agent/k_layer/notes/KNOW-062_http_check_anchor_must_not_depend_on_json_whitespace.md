# KNOW-062 — HTTP_CHECK 의 `expectBodyContains` 앵커는 응답 직렬화 형식(콜론 뒤 공백)에 의존한다 — pretty 면 compact 본문에서 **거짓 FAIL** 난다

> 근거: 2026-11-29 · giip 6829(원본 6804 → 6812 → 6822) 세션 실측 · 발행: 2026-11-29 · 상태: 검증됨(재현)

## 요지

Actionflow `HTTP_CHECK` 는 응답 본문에 앵커 문자열이 **부분 문자열로** 들어 있는지만 본다
(`$content -like "*$anchor*"`). 앵커에 **콜론 뒤 공백**이 들어가면, 그 본문이
**pretty(들여쓰기) JSON 인지 compact JSON 인지**에 따라 매칭이 갈린다. GitHub API 는
**같은 URL이라도 `Accept` 헤더와 쿼리 파라미터에 따라 pretty/compact 를 갈라 준다.**

→ 앵커를 pretty 형식(`"conclusion": "success"`)으로 쓰고 본문이 compact
(`"conclusion":"success"`)면 **상태가 이미 올바른데도 FAIL** 한다. 게이트는
"실패" 를 보고 되돌리고, 되돌림은 다시 캡 초과로 이어져 **후속 이슈 체인이 길어진다.**

## 실측 (2026-11-29, github.com api)

같은 URL `GET /repos/LowyShin/giip-fde-agent/actions/runs?head_sha=<sha>` 에서:

| 요청 | 본문 직렬화 | 앵커 `"conclusion": "success"` | 앵커 `"conclusion":"success"` |
|---|---|---|---|
| `Accept: application/vnd.github+json` | **compact** | ✗ 불일치 | ✓ 일치 |
| 기본 `Accept` | **pretty** | ✓ 일치 | ✗ 불일치 |
| `Accept: application/vnd.github+json` + `&status=success` | **pretty** | ✓ 일치 | ✗ 불일치 |

→ **pretty/compact 는 URL·헤더 조합별로 달라진다.** "이 API 는 항상 pretty" 라는 가정은 성립하지 않는다.

## 실제 사고 (giip 6822 → 6829 체인)

- #6822 의 Actionflow attempt=1 이 **step 7** 에서 실패했다:
  `HTTP check failed: body did not contain '"conclusion": "success"'`
- 그런데 판정 대상 상태는 **이미 옳았다** — `Repo Gates` 워크플로 run(`run_number` 761,
  `head_sha` = 머지 커밋)은 `created_at 13:01:54Z` / `updated_at 13:05:42Z` 에
  `conclusion: success` 로 **이미 완료**돼 있었다. 판정 실행은 `13:09:46Z` 에 시작됐다
  (즉 **완료 4분 뒤** — 타이밍 문제도 아니다).
- 실측 재현: 같은 헤더로 같은 URL 을 받아보면 본문이 compact 였고, pretty 형 앵커는
  매칭되지 않는다. 즉 **CI 가 빨간불이어서가 아니라 앵커가 거짓 FAIL** 이었다.
- 이 거짓 FAIL → 캡 초과 → 캐리어오버 이슈(#6829) → 다시 판정이라는 **연쇄**가 3회 이어졌다.

## 조치 — 앵커를 직렬화 형식에 의존하지 않게 쓴다

1. **상태를 쿼리 파라미터로 필터링한다.** `.../actions/runs?head_sha=<sha>&status=success`
   는 성공한 run 만 담는다 → 응답에 run 이 없으면 `total_count: 0` 이 되어 **앵커가 실패**한다.
   (성공 여부를 앵커 문자열이 아니라 **쿼리 필터가 결정**하게 된다.)
2. **앵커는 콜론/공백 구분자를 쓰지 않는 형태로 쓴다.** JSON 본문이면 bare 토큰
   (`success`) 또는 `conclusion*success` 처럼 **구분자 공백에 의존하지 않는** 형태.
   YAML·소스 텍스트(예: `-SkipPs1Tests -SkipMjsTests -SkipLinkScan`, `Slack bot suite gates`)는
   원래 공백이 본문 일부이므로 그대로 써도 된다.
3. **판정 전에 앵커를 같은 코드 경로로 사전 검증한다.** 게이트를 돌리기 전에
   `Invoke-GiipJsonRequest`(Raw) + `-like` 로 각 스텝의 앵커를 미리 돌려 보면
   attempt 예산(3회)을 거짓 FAIL 에 쓰지 않는다. 이 검증으로 이번 세션은
   **11스텝 전부 사전 통과**를 확인한 뒤 1회 만에 SUCCESS(afSn=626, afExecSn=917)를 얻었다.

## 재발 방지

1. **JSON 응답을 앵커로 확인할 때는 콜론 뒤 공백을 넣지 않는다.** 넣을 거라면
   `*` 로 구분자 공백을 흡수하라(`conclusion*success`).
2. **상태 판정은 쿼리 파라미터 필터에 맡긴다.** 앵커는 "응답이 그 상태를 담았는가" 만 확인한다.
3. **게이트 스텝을 등록하기 전에 앵커 사전 검증을 거친다** — 동일 코드 경로(`Invoke-GiipJsonRequest` + `-like`)로.
4. **거짓 FAIL 은 "코드 실패" 와 구분한다.** 판정 시점에 대상 상태가 이미 맞는지
   (API 응답을 눈으로 확인) 먼저 보고, 그게 맞는데 스텝만 실패했다면 **앵커를 고쳐 재실행**한다.

## 관련

- [KNOW-061](KNOW-061_repo_gate_must_cover_every_test_corpus_in_the_repo.md) — 게이트가 CI 에 결선돼 있어도 코퍼스가 전부가 아니면 회귀를 못 잡는다
- [KNOW-055](KNOW-055_process_exitcode_needs_handle_cached_or_it_reads_zero.md) — 종료 코드를 제대로 읽지 않으면 통과를 실패로/실패를 통과로 오독한다
- [KNOW-037](KNOW-037_node24_test_directory_arg_false_negative_UNDETERMINED_verify_block.md) — 도구 호출 인자가 함정을 만들면 거짓 FAIL 이 난다
- 규칙 42(실행 근거) · 48(single-source)
