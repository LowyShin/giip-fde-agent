# KNOW-062 — HTTP_CHECK 의 `expectBodyContains` 앵커는 응답 직렬화 형식(콜론 뒤 공백)에 의존한다 — pretty 면 compact 본문에서 **거짓 FAIL** 난다

> 근거: 2026-11-29 · giip 6829(원본 6804 → 6812 → 6822) 세션 실측 · 발행: 2026-11-29 · 상태: 검증됨(재현)
> 추가(giip 6806 세션, 2026-11-29): "추가" 절 "게이트가 본 'main' 을 실제로 어디서 받아오느냐" — 앵커 형식 외에
> **운반 경로(rate limit · CDN staleness · 바이트 디코딩)** 가 같은 종류의 거짓 FAIL 을 만든다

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

## 추가 (giip 6806 세션, 2026-11-29) — 앵커 형식 밖의 함정: **운반 경로**가 거짓 FAIL 을 만든다

위 절들은 "앵커 문자열"의 함정을 다뤘다. 이 세션에서 **앵커는 완벽한데 게이트가 실패**하는
다른 축을 3건 실측했다. 모두 **판정 대상(코드)은 정상**인데 **검증 수단**이 못 본 형태다.

### 추가-1. `api.github.com` 무인증 core quota 소진 → **모든 스텝이 403** (양성·음성 대조군까지)

- `api.github.com` 무인증 core 한도는 **60회/시간/IP** 다. 소진되면 **404 여야 하는 음성 대조군까지**
  403 이 난다 → "파일 없다" 는 기대와 "quota 다졌다" 가 구분되지 않는다.
- 실측: `gh api rate_limit` → `core.remaining=0` · `used=60/60`. 이 상태에서 contents API 요청은 전부 403.
- **증거 없는 실패가 아니라 게이트 실행 자체가 죽은 상태**이므로, attempt 를 쓰기 전에
  `gh api rate_limit --jq .resources.core` 로 quota 를 확인한다.

### 추가-2. CDN(`raw.githubusercontent.com`) 은 **캐시가 낡으면** 거짓 FAIL 이 된다 — 그래서 **바이트 대조**로 먼저 검증한다

- `raw.githubusercontent.com` 은 contents API 와 달리 **quota 제한이 없다**(전용 CDN) →
  추가-1 이 발생해도 **계속 쓸 수 있다**. 그래서 게이트 스텝의 URL 을 CDN 으로 잡는 선택지가 생긴다.
- **대신 CDN 은 머지 직후 구 버전을 반환한다**(2026-11-29 별도 세션 실측). 즉 두 경로가 **서로 반대 방향으로**
  위험하다: contents API 는 **안 신선할 수 없고**(quota) CDN 은 **안 신선할 수 있다**(캐시).
- **해법 — CDN 으로 바꾸되, 스텝을 등록하기 전에 "CDN 본문 == 머지된 main 본문" 을 바이트로 대조한다.**
  대조는 **CRLF 정규화**를 적용해 양쪽(`curl` 결과 · `git show origin/main:<path>`)을 `tr -d '\r'` 로
  맞춘 뒤 `diff -q` 로 한다. 추가-1~추가-2 의 결합 검증: 같은 5개 대상 파일이 **모두 IDENTICAL** 이었다.
  → **신선함이 증명된 경우에만** CDN URL 을 스텝에 쓴다. 신선함을 확인 못 하면 contents API 로 돌아가고,
  그것도 quota 로 막혔으면 **attempt 를 쓰지 말고 quota 리셋을 기다린다.**

### 추가-3. 사전 검증은 **워커와 같은 코드 경로**로 해야 한다 — `Invoke-WebRequest` 로 돌리면 앵커가 100% 실패한다

- 워커의 HTTP_CHECK 본문 비교는 `$content -like "*<앵커>*"` 이고, `$content` 는
  `Invoke-GiipJsonRequest`(=`Invoke-WebRequest` + `Raw`) 가 **바이트를 디코딩해** 만든 문자열이다.
- PS 5.1 `Invoke-WebRequest` 를 `Accept: application/vnd.github.raw` 로 직접 호출하면
  `.Content` 가 **`System.Byte[]`** 로 돌아온다(문자열이 아님). 이걸 `[string]` 로 캐스팅하면
  `"239 187 191 35 32 116 104 105 109 101 120 ..."` 처럼 **바이트 값의 나열**이 되어
  `-like "*앵커*"` 가 **항상 False** 다.
- 실측: 같은 URL·같은 앵커를 (a) `Invoke-WebRequest` 직접 + (b) 워커와 같은
  `Invoke-GiipJsonRequest -Raw` 로 돌려 (a) 는 **11건 전부 FAIL**(상태코드는 200 으로 정상),
  (b) 는 **13건 전부 PASS** 했다. → **(a) 의 "FAIL" 은 앵커가 틀린 게 아니라 디코딩 경로가 틀린 것**이다.
- ★ **이 함정은 "검사가 실패했다" 는 신호가 아니라 "검사를 잘못 돌렸다" 는 신호**다. 게이트와 다른
  경로로 사전 검증하면 **진짜 앵커 오류를 놓치거나**(→ attempt 낭비) **잘된 앵커를 실패로 오판**한다.

### 추가-4. 조치 — 세 가지를 함께 지킨다

1. **quota 먼저 확인** — `gh api rate_limit --jq .resources.core` → `remaining=0` 이면
   contents API 스텝은 **실패가 아니라 실행 불가**다. attempt 를 쓰지 않는다.
2. **CDN 을 쓴다면 신선함을 바이트로 증명** — `git show origin/main:<path>` 와 `curl` 결과의
   **CRLF 정규화 후** `diff -q` 가 IDENTICAL 일 때만 그 URL 을 스텝에 쓴다.
3. **사전 검증은 워커와 같은 함수로** — `Invoke-GiipJsonRequest`(Raw) + `-like`.
   직접 `Invoke-WebRequest` 로 돌린 "실패" 는 **판정 근거가 아니다.**
   (이 세션 최종: 13스텝 사전 전부 PASS → attempt=2 SUCCESS `afSn=617`/`afExecSn=918`)

### 추가-5. 한계 — 이 장의 절차는 **세션의 관측**이다

추가-1~추가-3 은 2026-11-29 실측이다. quota 한도·CDN 캐시 정책은 GitHub 측 설정에 따라 바뀔 수 있다.
→ **매 세션 첫 단계로 quota 를 확인하고**(추가-4-1), CDN 을 쓸 때는 **매번 신선함을 대조**(추가-4-2)한다.
   "지난번에 이 방법이 됐으니 이번에도 된다" 는 가정은 금지.

## 관련

- [KNOW-061](KNOW-061_repo_gate_must_cover_every_test_corpus_in_the_repo.md) — 게이트가 CI 에 결선돼 있어도 코퍼스가 전부가 아니면 회귀를 못 잡는다
- [KNOW-055](KNOW-055_process_exitcode_needs_handle_cached_or_it_reads_zero.md) — 종료 코드를 제대로 읽지 않으면 통과를 실패로/실패를 통과로 오독한다
- [KNOW-037](KNOW-037_node24_test_directory_arg_false_negative_UNDETERMINED_verify_block.md) — 도구 호출 인자가 함정을 만들면 거짓 FAIL 이 난다
- 규칙 42(실행 근거) · 48(single-source)
