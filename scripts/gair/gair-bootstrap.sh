#!/bin/bash
###############################################################################
# gair-bootstrap.sh — 이 PC의 Claude를 gair(giip ai api router) 경유로 붙인다.
#
# 정본 절차: docs/60-operations/gair-bootstrap.md
# 워크플로우: .agent/workflows/gair-bootstrap.md ("gair 붙여" / /gair-bootstrap)
#
# 하는 일 (멱등):
#   1) 전제 확인: 이 csn 계정의 SK 유무 / claude CLI
<<<<<<< HEAD
#   2) SK 확보: slack-bot/.secrets/giip-accounts.json 에서 이 csn 의 SK (값 미출력)
#   3) 별도 설정 디렉터리 준비: $HOME/.claude-gair-<csn> (기존 세션 불간섭)
#   4) 스모크 테스트: gair /v1/messages 직접 POST 1건 → 상태코드로 판정
#
# [giip 6268 정정, 2026-12-05] gair 인증은 **작업 CSN 의 SK 단독**이다.
#   - 호스트 함수 키를 주입하지 않는다(gair 라우터 authLevel=anonymous).
#   - SK 파생 AK 를 쓰지 않는다(SK 단독 200 / AK 503 대조 프로브). 계정 파일만 읽는다.
#
# 하드 규칙: SK 값(및 AK·함수 키)을 화면·파일·로그 어디에도 출력하지 않는다. 값은 변수로만.
=======
#   2) SK 확보: slack-bot/.secrets/giip-accounts.json 의 그 csn 계정 SK (값은 출력 안 됨)
#   3) 별도 설정 디렉터리 준비: $HOME/.claude-gair-<csn> (기존 세션 불간섭)
#   4) 스모크 테스트: gair /v1/messages 직접 POST 1건 → 상태코드로 판정
#
# [giip #6268] 인증 모델은 **프로젝트 SK + CSN 만**이다 — 함수 키(x-functions-key) 헤더는
#   싣지 않고(router authLevel=anonymous), AK 파생(AdminGetAK)도 하지 않는다.
#   Authorization: Bearer <SK> 로 보낸다(ANTHROPIC_AUTH_TOKEN).
#
# 하드 규칙: SK 값을 화면·파일·로그 어디에도 출력하지 않는다. 값은 변수로만.
>>>>>>> d2011df (wip(gissue): preserve uncommitted gair-only engine work (giip 6328))
#            이 스크립트는 상태코드·유무·마스킹된 요약만 찍는다.
#
# 사용:
#   scripts/gair/gair-bootstrap.sh <csn>
#   scripts/gair/gair-bootstrap.sh <csn> --config-only   # 설정 디렉터리까지만(스모크 생략)
#
# 종료코드: 0=스모크 성공(HTTP 200) / 2=전제 불충족 / 1=스모크 실패(401/503/기타)
###############################################################################
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
ACCOUNTS_FILE="${REPO_ROOT}/slack-bot/.secrets/giip-accounts.json"
GAIR_BASE_URL="https://giipfaw.azurewebsites.net/api/gair"
GAIR_MESSAGES_URL="${GAIR_BASE_URL}/v1/messages"

CSN="${1:-}"
MODE="${2:-}"
if [ -z "${CSN}" ]; then
  echo "사용법: $0 <csn> [--config-only]" >&2
  exit 2
fi

fail_prereq() { echo "❌ 전제 불충족: $1" >&2; echo "   조치: docs/60-operations/gair-bootstrap.md §3 참조" >&2; exit 2; }

echo "== gair bootstrap — CSN ${CSN} =="

# --- 1) 전제 확인 ---------------------------------------------------------
if [ ! -f "${ACCOUNTS_FILE}" ]; then
  fail_prereq "계정 파일 없음: slack-bot/.secrets/giip-accounts.json"
fi
# SK 확보(값은 변수에만 담고 화면에 찍지 않는다).
SK="$(node -e "
const fs=require('fs');
const j=JSON.parse(fs.readFileSync(process.argv[1],'utf8'));
const csn=Number(process.argv[2]);
const ch=Object.values(j.channels||j).find(a=>Number(a.csn)===csn);
<<<<<<< HEAD
process.stdout.write(ch && ch.sk ? 'yes' : 'no');
" "${ACCOUNTS_FILE}" "${CSN}")"
[ "${HAS_SK}" = "yes" ] || fail_prereq "csn ${CSN} 계정의 SK 없음 (giip-accounts.json .channels[*])"
echo "[ok] SK 존재: yes (값 미출력)"
=======
process.stdout.write(ch && ch.sk ? ch.sk : '');
" "${ACCOUNTS_FILE}" "${CSN}" 2>/dev/null || true)"
if [ -z "${SK}" ]; then
  fail_prereq "csn ${CSN} 계정의 SK 없음 (giip-accounts.json .channels[*])"
fi
echo "[ok] SK 확보: yes (값 미출력)"
>>>>>>> d2011df (wip(gissue): preserve uncommitted gair-only engine work (giip 6328))

if ! command -v claude >/dev/null 2>&1; then
  echo "[warn] claude CLI 미설치 — 직접 POST 스모크는 진행하되 Claude Code 왕복은 생략됨" >&2
fi

<<<<<<< HEAD
# --- 2) SK 확보 (계정 파일에서만 — 네트워크·AK 파생 금지) ------------------
echo "[..] SK 확보 중 (slack-bot/.secrets/giip-accounts.json, csn ${CSN})"
SK="$(node -e "
const fs=require('fs');
const j=JSON.parse(fs.readFileSync(process.argv[1],'utf8'));
const csn=String(process.argv[2]);
const entries=[...Object.values(j.channels||{}), ...(j.default?[j.default]:[])];
const m=entries.find(c=>String(c.csn)===csn);
process.stdout.write(m && m.sk ? String(m.sk) : '');
" "${ACCOUNTS_FILE}" "${CSN}" 2>/dev/null || true)"
if [ -z "${SK}" ]; then
  echo "❌ SK 확보 실패 — 계정 파일의 해당 csn 항목 확인" >&2
  exit 1
fi
echo "[ok] SK 확보 성공 (값 미출력)"

# --- 3) 별도 설정 디렉터리 (기존 세션 불간섭) ----------------------------
=======
# --- 2) 별도 설정 디렉터리 (기존 세션 불간섭) ----------------------------
>>>>>>> d2011df (wip(gissue): preserve uncommitted gair-only engine work (giip 6328))
GAIR_CONFIG_DIR="${HOME}/.claude-gair-${CSN}"
mkdir -p "${GAIR_CONFIG_DIR}"
echo "[ok] CLAUDE_CONFIG_DIR=${GAIR_CONFIG_DIR}"
echo ""
echo "이 PC에서 gair 경유로 claude 를 띄우려면(기존 세션 영향 없음):"
echo "  export CLAUDE_CONFIG_DIR=\"${GAIR_CONFIG_DIR}\""
echo "  export ANTHROPIC_BASE_URL=\"${GAIR_BASE_URL}\""
<<<<<<< HEAD
echo "  export ANTHROPIC_AUTH_TOKEN=\"<해당 csn 의 SK>\""
=======
echo "  export ANTHROPIC_AUTH_TOKEN=\"<이 CSN 의 SK — giip-accounts.json>\""
>>>>>>> d2011df (wip(gissue): preserve uncommitted gair-only engine work (giip 6328))
echo "  unset ANTHROPIC_API_KEY ANTHROPIC_MODEL"
echo "  claude -p 'ping이라고만 답해줘' --output-format json"
echo ""

if [ "${MODE}" = "--config-only" ]; then
  echo "[done] --config-only: 스모크 생략."
  exit 0
fi

# --- 3) 스모크 테스트 (직접 POST, 상태코드만) ----------------------------
echo "[..] 스모크: POST ${GAIR_MESSAGES_URL}"
HTTP_CODE="$(curl -sS -o /dev/null -w '%{http_code}' \
  -X POST "${GAIR_MESSAGES_URL}" \
  -H "Authorization: Bearer ${SK}" \
  -H "anthropic-version: 2023-06-01" \
  -H "Content-Type: application/json" \
  --data '{"model":"claude-sonnet-5-5","max_tokens":16,"messages":[{"role":"user","content":"ping이라고만 답해줘"}]}' \
  || echo "000")"

echo "[smoke] HTTP ${HTTP_CODE}"
case "${HTTP_CODE}" in
  2??)
    echo "✅ gair 스모크 성공 (HTTP ${HTTP_CODE}). 토큰 소비가 gair 를 거친다."
    exit 0 ;;
  401)
<<<<<<< HEAD
    echo "❌ HTTP 401 — 인증 실패(SK 미확보/만료/CSN 불일치). docs/60-operations/gair-bootstrap.md §6 형식으로 보고." >&2
=======
    echo "❌ HTTP 401 — SK 인증 실패. docs/60-operations/gair-bootstrap.md §6 형식으로 보고." >&2
>>>>>>> d2011df (wip(gissue): preserve uncommitted gair-only engine work (giip 6328))
    exit 1 ;;
  503)
    echo "❌ HTTP 503 — 웹콘솔 category=gair upstream key 미등록(전제 §3-1). 그 CSN 운영자에게 보고." >&2
    exit 1 ;;
  000)
    echo "❌ 네트워크 오류/타임아웃 — 엔드포인트 접근 확인." >&2
    exit 1 ;;
  *)
    echo "❌ 예기치 않은 HTTP ${HTTP_CODE} — 오류 전문을 §6 형식으로 보고(값 마스킹)." >&2
    exit 1 ;;
esac
