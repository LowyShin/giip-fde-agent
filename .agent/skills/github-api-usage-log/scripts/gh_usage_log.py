#!/usr/bin/env python3
"""GitHub API 사용 이력 기록·CSN별 합산 — 표준 도구 (사양서: giipprj-hub wiki/specs/github-api-usage-tracking-spec.md v1.0).
사용법:
  gh_usage_log.py add --csn <CSN> --issue <이슈번호> --route <gh|connector|api> --op "<수행한 작업>"
  gh_usage_log.py summary   # CSN별 합산 표 출력 (markdown)

한도 스냅샷(GraphQL/Core 사용량)은 **기본 수집하지 않는다** — `gh api rate_limit` 실측을 금지하는
호스트 정책이 있고, 반대로 실측 수치를 요구하는 호스트도 있으므로 양쪽을 모두 지원한다.
`GITHUB_API_USAGE_SNAPSHOT=1` 로 명시적으로 켠 호스트에서만 `gh api rate_limit` 를 호출하고,
꺼져 있으면 snapshot 은 null 로 기록된다(수치를 지어내지 않는다).
connector 경유는 --route connector (앱 토큰이라 한도가 별도 — 스냅샷은 참고용으로만 남긴다).
"""
import argparse, json, os, subprocess, sys
from collections import defaultdict
from datetime import datetime, timezone, timedelta

LOG = os.path.expanduser(os.environ.get("GITHUB_API_USAGE_LOG") or "~/workspace/github-api-usage/log.jsonl")
JST = timezone(timedelta(hours=9))
SNAPSHOT_ON = ("1", "true", "yes", "on")

MESSAGES = {
    "ko": {
        "gh": "gh 호출 기록", "connector": "커넥터 호출 기록", "api": "api 호출 기록",
        "issues": "관련 이슈", "unit": "건",
        "snap": "\n최신 스냅샷: GraphQL {g_used}/{g_limit} 사용 (잔여 {g_rem}) · Core {c_used}/{c_limit} 사용 — 계정 전체 합산값이며, 기록되지 않은 다른 세션·호스트의 소비가 포함된다.",
        "snap_err": "\n최신 스냅샷: 측정 실패 — {err}",
    },
    "en": {
        "gh": "gh calls", "connector": "connector calls", "api": "api calls",
        "issues": "issues", "unit": "",
        "snap": "\nlatest snapshot: GraphQL {g_used}/{g_limit} used (remaining {g_rem}) - Core {c_used}/{c_limit} used - account-wide total (includes consumption from other sessions and hosts)",
        "snap_err": "\nlatest snapshot: measurement failed - {err}",
    },
}


def stdout_encoding():
    """표준 출력의 인코딩. 알 수 없으면 UTF-8 로 가정한다."""
    return getattr(sys.stdout, "encoding", None) or "utf-8"


def encodable(text, enc):
    """text 를 enc 로 표현할 수 있는가."""
    try:
        text.encode(enc)
        return True
    except (UnicodeEncodeError, LookupError, TypeError):
        return False


def emit(text):
    """표준 출력에 쓴다 — 표현할 수 없는 문자는 이스케이프로 바꿔 크래시를 막는다."""
    if encodable(text, stdout_encoding()):
        print(text)
    else:
        print(text.encode("ascii", "backslashreplace").decode("ascii"))


def messages():
    """표 라벨과 메시지 — 표준 출력이 한글을 담을 수 없으면 ASCII 판으로 대체한다.

    왜: 이 도구 출력은 파이프로 소비된다(호출측이 자기 로케일 인코딩으로 디코드한다).
    한글 라벨을 cp932 로 그대로 출력하면 호출측 디코딩이 UnicodeDecodeError 로 죽고,
    반대로 UTF-8 로 강제 출력하면 cp932 호출측이 깨진다.
    → 표준 출력 인코딩이 표현 가능한 문자만 쓴다(ASCII 는 모든 로케일에서 안전).
    """
    return MESSAGES["ko"] if encodable("호", stdout_encoding()) else MESSAGES["en"]


def read_log_lines(path):
    """로그 파일을 줄 단위로 읽는다. UTF-8 로 읽히지 않는 줄은 cp932 로 다시 푼다.

    이 로그는 세대를 가로질러 남아 있다 — 옛 항목은 스크립트가 기본 인코딩(cp932)으로 써서
    cp932 바이트가 섞여 있고, 새 항목은 UTF-8 이다. 파일 전체를 한 인코딩으로 읽으면
    구 항목에서 UnicodeDecodeError 로 죽는다(실측).
    """
    if not os.path.exists(path):
        return []
    lines = []
    with open(path, "rb") as f:
        for raw in f:
            try:
                lines.append(raw.decode("utf-8"))
            except UnicodeDecodeError:
                lines.append(raw.decode("cp932", errors="replace"))
    return lines


def snapshot_enabled():
    """한도 스냅샷 수집 여부 — 기본 OFF."""
    return str(os.environ.get("GITHUB_API_USAGE_SNAPSHOT") or "").strip().lower() in SNAPSHOT_ON


def snapshot():
    """한도 스냅샷(GraphQL/Core 사용량)을 읽는다.

    수집이 꺼져 있으면(None) **gh 를 아예 실행하지 않는다** — `gh api rate_limit` 실측을 금지하는
    호스트 정책에서는 gh 호출 자체가 정책 위반이 된다.
    켜져 있을 때만 호출하고, 실패하면 사유를 담은 객체를 돌려준다.
    """
    if not snapshot_enabled():
        return None
    try:
        out = subprocess.run(["gh", "api", "rate_limit"], capture_output=True, text=True,
                             encoding="utf-8", errors="replace", timeout=30)
        r = json.loads(out.stdout)["resources"]
        return {"graphql_used": r["graphql"]["limit"] - r["graphql"]["remaining"],
                "graphql_limit": r["graphql"]["limit"],
                "graphql_remaining": r["graphql"]["remaining"],
                "core_used": r["core"]["limit"] - r["core"]["remaining"],
                "core_limit": r["core"]["limit"]}
    except Exception as e:
        return {"error": str(e)}


def add(a):
    rec = {"ts": datetime.now(JST).strftime("%Y-%m-%d %H:%M:%S JST"),
           "csn": a.csn, "issue": a.issue, "route": a.route, "op": a.op,
           "snapshot": snapshot() if a.route in ("gh", "api") else None}
    d = os.path.dirname(LOG)
    if d:  # 상대 파일명이면 dirname 이 빈 문자열 → makedirs 가 FileNotFoundError 를 낸다
        os.makedirs(d, exist_ok=True)
    with open(LOG, "a", encoding="utf-8") as f:  # 로그 파일은 UTF-8 (기본 인코딩은 cp932 일 수 있다)
        f.write(json.dumps(rec, ensure_ascii=False) + "\n")
    line = "LOGGED " + json.dumps(rec, ensure_ascii=False)
    if not encodable(line, stdout_encoding()):
        line = "LOGGED " + json.dumps(rec, ensure_ascii=True)
    emit(line)
    if a.route in ("gh", "api") and not snapshot_enabled():
        emit("NOTE: quota snapshot not collected (enable with GITHUB_API_USAGE_SNAPSHOT=1; "
             "hosts that forbid 'gh api rate_limit' must keep it off)")


def _num_key(x):
    """숫자 문자열은 숫자 순, 그 외는 문자열 순 — 섞여 있어도 정렬이 죽지 않게."""
    s = str(x)
    return (0, int(s), "") if s.isdigit() else (1, 0, s)


def summary(a):
    rows = []
    for line in read_log_lines(LOG):
        line = line.strip()
        if not line:
            continue
        try:
            rows.append(json.loads(line))
        except Exception:
            continue  # 깨진 줄 하나가 전체 합산을 막지 않게 한다
    # route 별 계수는 임의의 route 값이 들어와도 KeyError 가 나지 않게 defaultdict(int) 로 센다.
    # ("gh"/"connector" 두 키만 미리 만들어 둔 구현은 route="api" 행이 하나라도 있으면 KeyError 로 죽는다.)
    agg = defaultdict(lambda: {"counts": defaultdict(int), "issues": set()})
    for r in rows:
        csn = r.get("csn")
        route = r.get("route")
        if csn is None or not route:
            continue  # 필드가 빠진 행은 합산에서 제외한다(행 하나가 전체를 막지 않게)
        agg[str(csn)]["counts"][route] += 1
        if r.get("issue"):
            agg[str(csn)]["issues"].add(r["issue"])
    base = ["gh", "connector", "api"]
    extra = sorted({rt for v in agg.values() for rt in v["counts"] if rt not in base})
    routes = base + extra
    m = messages()
    emit("| CSN | " + " | ".join(m.get(rt, rt) for rt in routes) + " | " + m["issues"] + " |")
    emit("|---|---|" + "---|" * len(routes))
    for csn in sorted(agg, key=_num_key):
        v = agg[csn]
        counts = v["counts"]
        iss = ", ".join("#" + str(i) for i in sorted(v["issues"], key=_num_key)) or "-"
        emit(f"| {csn} | " + " | ".join(f"{counts[rt]}{m['unit']}" for rt in routes) + f" | {iss} |")
    snaps = [r["snapshot"] for r in rows if r.get("snapshot")]
    if snaps:
        s = snaps[-1]
        if "graphql_used" in s:
            emit(m["snap"].format(g_used=s["graphql_used"], g_limit=s["graphql_limit"],
                                  g_rem=s["graphql_remaining"], c_used=s["core_used"],
                                  c_limit=s["core_limit"]))
        else:
            emit(m["snap_err"].format(err=s.get("error", "unknown")))


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    pa = sub.add_parser("add")
    pa.add_argument("--csn", required=True)
    pa.add_argument("--issue", type=int)
    pa.add_argument("--route", choices=["gh", "connector", "api"], required=True)
    pa.add_argument("--op", required=True)
    pa.set_defaults(fn=add)
    ps = sub.add_parser("summary")
    ps.set_defaults(fn=summary)
    a = p.parse_args()
    a.fn(a)
