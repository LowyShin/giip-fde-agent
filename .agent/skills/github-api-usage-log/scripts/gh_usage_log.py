#!/usr/bin/env python3
"""GitHub API 사용 이력 기록·CSN별 합산 — 표준 도구 (사양서: giipprj-hub wiki/specs/github-api-usage-tracking-spec.md v1.0).
사용법:
  gh_usage_log.py add --csn 47 --issue 7856 --route gh --op "pr create giipfaw #325"
  gh_usage_log.py summary   # CSN별 합산 표 출력 (markdown)
add는 실행 시점의 gh api rate_limit 스냅샷(GraphQL/Core 사용·잔여)을 함께 기록한다.
connector 경유는 --route connector (앱 토큰이라 한도가 별도 — 스냅샷은 참고용으로만 남긴다).
"""
import argparse, json, os, subprocess, sys
from datetime import datetime, timezone, timedelta

LOG = os.path.expanduser(os.environ.get("GITHUB_API_USAGE_LOG") or "~/workspace/github-api-usage/log.jsonl")
JST = timezone(timedelta(hours=9))

def snapshot():
    try:
        out = subprocess.run(["gh", "api", "rate_limit"], capture_output=True, text=True, timeout=30)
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
    os.makedirs(os.path.dirname(LOG), exist_ok=True)
    with open(LOG, "a") as f:
        f.write(json.dumps(rec, ensure_ascii=False) + "\n")
    print("LOGGED", json.dumps(rec, ensure_ascii=False))

def summary(a):
    rows = [json.loads(l) for l in open(LOG)] if os.path.exists(LOG) else []
    from collections import defaultdict
    agg = defaultdict(lambda: {"gh": 0, "connector": 0, "issues": set()})
    for r in rows:
        agg[r["csn"]][r["route"]] += 1
        if r.get("issue"):
            agg[r["csn"]]["issues"].add(r["issue"])
    print("| CSN | gh 호출 기록 | 커넥터 호출 기록 | 관련 이슈 |")
    print("|---|---|---|---|")
    for csn in sorted(agg, key=lambda x: int(x)):
        v = agg[csn]
        iss = ", ".join("#" + str(i) for i in sorted(v["issues"], key=int)) or "-"
        print(f"| {csn} | {v['gh']}건 | {v['connector']}건 | {iss} |")
    snaps = [r["snapshot"] for r in rows if r.get("snapshot")]
    if snaps:
        s = snaps[-1]
        print(f"\n최신 스냅샷: GraphQL {s['graphql_used']}/{s['graphql_limit']} 사용 (잔여 {s['graphql_remaining']}) · Core {s['core_used']}/{s['core_limit']} 사용 — 계정 전체 합산값이며, 기록되지 않은 다른 세션·호스트의 소비가 포함된다.")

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
