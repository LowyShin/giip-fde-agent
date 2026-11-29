# KNOW-061 — 게이트가 CI 에 결선돼 있어도 "게이트가 돌리는 코퍼스"가 전부가 아니면 그 코퍼스의 회귀는 CI 가 못 잡는다

> 근거: 2026-11-29 · giip 6822(원본 6804 → 6812) 세션 실측 · 발행: 2026-11-29 · 상태: 검증됨(실측)

## 요지

저장소 정본 게이트(`scripts/gissue/run-repo-gates.ps1`)와 CI 워크플로
(`.github/workflows/repo-gates.yml`)는 **이미 결선**돼 있었다(KNOW-006). 그런데 게이트가 돌리는
테스트 코퍼스는 `scripts/gissue/tests/test-*.ps1`·`test-*.mjs` **하나의 디렉터리**뿐이었다.
같은 저장소의 `slack-bot/tests/*.test.js`(8파일 · 100케이스)는 **게이트에도 CI 에도 없었다.**

→ PR #595 가 고친 "csn 언어 캐시 환경파일 영속화 계약"(성공 항목만 기록 · 깨진 타임스탬프는 만료
후 재조회)의 회귀 테스트가 **재발해도 CI 가 잡지 못하는 공백**이 있었다. 사람이 눈에는
"CI 가 초록 = 회귀가 잡힌다" 로 읽히지만 실제로는 **특정 코퍼스의 회귀만** 잡히고 있었다.

## 실측 (2026-11-29)

| 항목 | 측정값 |
|---|---|
| 게이트가 돌리던 ps1 회귀 테스트 | 68건 (`scripts/gissue/tests/test-*.ps1`) |
| 게이트가 돌리던 mjs 회귀 테스트 | 11건 (`scripts/gissue/tests/test-*.mjs`) |
| **게이트 밖** 회귀 테스트 | **8파일 · 100케이스** (`slack-bot/tests/*.test.js`) |
| `.github/workflows/` 전체의 `slack-bot` 문자열 | **0건** |
| `run-repo-gates.ps1` 안의 `slack-bot` 문자열 | **0건** |

## 원인 — "게이트가 있다" 와 "게이트가 전부를 돌린다" 는 다르다

게이트의 입력 범위는 **디렉터리 + 확장자 필터로 고정**돼 있다. 같은 저장소에 테스트 코퍼스가
둘 이상이면, 하나를 게이트에 넣는 순간 **나머지는 자동으로 따라오지 않는다.** 그래서
"게이트가 있다" 는 사실과 "그 코퍼스의 회귀를 CI 가 잡는다" 는 사실이 서로 다른 말이다.

## 조치

1. **판정 로직을 lib 1곳에 둔다**(rule 48): `scripts/gissue/lib/slackbot-suite-gate.ps1`
   - `Get-SlackBotSuiteGate` = 파일 목록 수집 + `node --test` 실행 + 요약 파싱 + 판정.
   - 게이트 러너와 CI 워크플로는 **진입점만** 부른다(YAML 에 판정 조건 복붙 금지).
2. **게이트에 단계 5 추가**: `run-repo-gates.ps1`(`-SkipSlackBotTests` 로 명시적 건너뛰기 가능).
   - **기대 파일 수 하한선**(8) — 파일이 조용히 사라지면 게이트가 잡는다(rule 42).
   - **요약 줄을 읽는다**: TAP 리포터(`--test-reporter=tap`)의 `# tests N` / `# fail N` 으로
     "몇 케이스를 돌았는지"를 증명한다. 기본 리포터는 요약 줄 형식이 달라 증명이 안 된다.
   - **0건 실행은 FAIL** — 아무것도 안 돌고 PASS 는 통과가 아니다.
3. **CI job 1개 추가**(`slackbot-suite-gates`) + 기존 2개 job 은 `-SkipSlackBotTests` 로 명시 →
   스위트는 CI 에서 **정확히 1회** 돈다(중복 실행 0).
4. **회귀 테스트** `scripts/gissue/tests/test-slackbot-suite-gate.ps1`(PASS 43 / FAIL 0):
   합성 트리로 기대 PASS 1건 + 기대 FAIL 1건을 실제로 구분하고(자기검증 포함), 러너·CI 배선을
   정적 검사하며, 기대 건수와 실재 건수의 불변식을 고정한다.

## 실수 하나 — `node --test <디렉터리>` 는 Node 24 에서 거짓 FAIL

`node --test slack-bot/tests/` 를 주면 **디렉터리를 모듈로 해석**해 `MODULE_NOT_FOUND` 로 죽는다
(KNOW-037). 게이트는 **파일 경로를 직접** 나열해 넘긴다 — 게이트가 스위트를 "파일 0건"으로
보내고 조용히 PASS 하는 사고도 같이 막힌다.

## 재발 방지

1. **저장소 안에 테스트 코퍼스가 둘 이상이면, 코퍼스 목록과 기대 건수를 게이트에 명시한다.**
2. **"CI 가 있다" 는 "CI 가 그 코퍼스를 돈다" 를 뜻하지 않는다.** 코퍼스를 늘리면 기대값도 올린다.
3. **실행 결과의 요약(몇 건을 돌았는지)을 읽지 않는 게이트는 통과를 증명하지 못한다**(rule 42).
4. **게이트가 돌리는 스위트가 저장소 파일을 쓰면 워킹트리가 오염된다** — 게이트는 읽기 전용이어야 한다.

## 관련

- [KNOW-006](KNOW-006_repo_gates_not_wired_to_ci.md) — 게이트가 CI 에 결선되지 않았던 시대(자동화 축의 출발점)
- [KNOW-037](KNOW-037_node24_test_directory_arg_false_negative_UNDETERMINED_verify_block.md) — `node --test <디렉터리>` 거짓 FAIL
- 규칙 42(실행 근거) · 48(single-source) · 35(커밋·푸시) · 36(WhatsNew)
