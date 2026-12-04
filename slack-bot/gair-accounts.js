/**
 * gair-accounts.js — gair(giip ai api router, giip #5671)를 채팅 1순위 실행 경로로 쓰기 위한 pseudo-account.
 * CSN 70424 #5858. minimax-accounts.js 와 같은 자리(ANTHROPIC_BASE_URL/API_KEY 바꿔치기)에 앉는다.
 *
 * 설계 (Lowy님 지시 2026-11-19):
 *  - 봇은 모델을 고정하지 않는다. 엔드포인트·인증만 gair 로 바꾸고, 모델 선택은 gair 의
 *    JEV 판정 + 프로파일 매핑에 맡긴다. 그래서 envFor 는 ANTHROPIC_MODEL 을 제거하고,
 *    호출측은 --model 을 붙이지 않는다.
 *  - 단, 콘솔의 shadow_mode 가 켜져 있으면 gair 는 요청 모델을 그대로 쓰므로, 실제 라우팅이
 *    걸리려면 해당 CSN 의 시스템 파라미터(category=gair)에 shadow_mode=false 가 필요하다.
 *
 * 인증 (giip 6268 · D-2026-11-24-001, 2026-11-25 정정): gair 호출 토큰은 **SK 그대로**다.
 *   같은 요청을 SK 단독과 SK 파생 AK 로 보낸 대조 프로브에서 SK 단독 200, AK 503 이었다
 *   (AK 는 토큰 주인의 소속 CSN 설정으로 풀려 업스트림 키 없는 CSN 을 고른다, giip 6294).
 *   gair 라우터는 SK 를 먼저 bySK 로 해석해 그 CSN 설정을 쓴다(giipfaw GairAuth.ps1).
 *   라우터 authLevel 은 function -> anonymous 이고 함수 키(x-functions-key)는 더 이상 쓰지 않는다
 *   — 그래서 함수 키는 어디에도 저장하지 않고, 이 모듈도 그 헤더를 싣지 않는다.
 *   ★ 종전 구현(AdminGetAK 로 AK 파생 + GIIP_AZURE_CODE + x-functions-key 헤더)은 운영본체
 *     lowyworkenv/slack-bot 과 어긋나던 2축 괴리의 축1 이었고, 여기서 제거한다.
 *
 * 폴백 (giip #6229, Lowy님 지시 "전부 gair을 사용할 수 있게 해주고 gair을 실제 도입해줘"):
 *   Q&A 는 gair 단일 경로다 — 직접 MiniMax·Claude 폴백은 없다(종전 fail-soft 폴백은 제거).
 *   계정 없음·쿨다운·gair 호출 실패 시 resolve() 가 null 이 되고 호출측이 오류로 표면화한다.
 *   ★ 이것이 2축 괴리의 축2 였다 — 운영본체는 이미 gair 단일 경로인데 이 사본만 폴백이 남아 있었다.
 */

const giipAccounts = require('./giip-accounts');

const GAIR_BASE_URL = 'https://giipfaw.azurewebsites.net/api/gair';
const DEFAULT_COOLDOWN_MS = 10 * 60 * 1000; // gair 실패 시 재시도 간격(기본 10분, GAIR_COOLDOWN_MS 로 조정)

let cooldownUntil = 0;

/**
 * 계정 1개의 gair 호출 토큰. giip 6268: SK 를 그대로 쓴다 — AK 파생(AdminGetAK)은 부르지 않는다.
 * 종전 구현: AdminGetAK(SK+uloginid) → AK. 그 AK 는 gair 에서 503 이라 폐기했다.
 */
async function deriveAk(account) {
  if (!account || !account.sk) return null;
  return String(account.sk);
}

/**
 * 채널에 대한 gair pseudo-account 해석. 비활성(GAIR_CHAT=0)·쿨다운·계정 없음이면 null
 * (호출측은 오류로 표면화한다 — #6229로 직접 폴백 제거).
 * 채널에 매핑된 계정이 없으면 gairService 전용 계정으로 한 번 더 시도한다.
 */
async function resolve(channelId) {
  if (String(process.env.GAIR_CHAT || '').trim() === '0') return null;
  if (cooldownUntil && cooldownUntil > Date.now()) return null;
  const account = giipAccounts.resolve(channelId);
  let used = account;
  let ak = await deriveAk(account);
  if (!ak) {
    const svc = typeof giipAccounts.resolveGairService === 'function'
      ? giipAccounts.resolveGairService()
      : null;
    if (svc && svc.login_id !== (account && account.login_id)) {
      ak = await deriveAk(svc);
      if (ak) used = svc;
    }
  }
  if (!ak) {
    if (account) noteFailure();
    return null;
  }
  return { name: 'gair', provider: 'gair', ak, csn: used.csn ?? null, login_id: used.login_id };
}

/** claude CLI spawn 용 env. 모델은 고정하지 않는다(ANTHROPIC_MODEL 제거 — 라우터가 정한다). */
function envFor(account) {
  const env = { ...process.env };
  delete env.CLAUDE_CONFIG_DIR; // minimax-accounts 와 동일: OAuth 세션 혼선 방지
  delete env.ANTHROPIC_MODEL; // 모델 고정 금지 — gair 의 라우팅(JEV+프로파일 매핑)이 정한다
  env.ANTHROPIC_BASE_URL = GAIR_BASE_URL;
  env.ANTHROPIC_API_KEY = account.ak; // gair 는 x-api-key / Bearer 양쪽을 받는다
  // 함수 키 헤더는 싣지 않는다(giip 6268 · D-2026-11-24-001): 호스트 키 없이 SK 만으로 호출한다.
  // 상속될 수 있는 헤더만 제거한다.
  delete env.ANTHROPIC_CUSTOM_HEADERS;
  return env;
}

/** gair 호출 실패 시 쿨다운 설정 — 그동안 resolve() 가 null 이라 Q&A 는 오류로 표면화된다(#6229). */
function noteFailure() {
  const ms = Number(process.env.GAIR_COOLDOWN_MS) || DEFAULT_COOLDOWN_MS;
  cooldownUntil = Date.now() + ms;
  console.log(`[gair-accounts] gair 실패 감지 → cooldown ${Math.round(ms / 60000)}분 (직접 폴백 없음 — #6229)`);
}

module.exports = { resolve, envFor, noteFailure, GAIR_BASE_URL };
