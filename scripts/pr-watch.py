#!/usr/bin/env python3
"""pr-watch: tell the operator when their open PRs change. Plain script for a systemd timer, no model tokens.

Lists open PRs by `@me` (`gh search prs`), reads each one's checks and review decision (`gh pr view`), compares with
the state file and calls the notify command once per change: new PR, checks red, checks green, review decision
changed, merged or closed. The first run only writes the state file. A gh failure exits 1 and sends nothing, and the
state file keeps its old content.
Env: PR_WATCH_STATE (default $XDG_STATE_HOME/crss/pr-watch.json), PR_WATCH_NOTIFY (default ~/.local/bin/notify-op).
"""
import json, os, subprocess, sys

H = os.path.expanduser("~")
STATE = os.environ.get("PR_WATCH_STATE") or f"{os.environ.get('XDG_STATE_HOME') or H + '/.local/state'}/crss/pr-watch.json"
NOTIFY = os.environ.get("PR_WATCH_NOTIFY") or f"{H}/.local/bin/notify-op"
CAP = 50

def gh(*a):
    p = subprocess.run(("gh",) + a, capture_output=True, text=True, timeout=60)
    if p.returncode:
        raise RuntimeError(f"gh {' '.join(a[:2])} exit {p.returncode}: {(p.stderr.strip().splitlines() or [''])[0]}")
    return json.loads(p.stdout or "null")

def checks(rollup):
    st = set()
    for c in rollup or []:
        v = (c.get("conclusion") or c.get("state") or c.get("status") or "").upper()
        st.add("red" if v in ("FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "STARTUP_FAILURE") else
               "green" if v in ("SUCCESS", "NEUTRAL", "SKIPPED") else "pending")
    return "red" if "red" in st else "pending" if "pending" in st else "green" if st else "none"

def snapshot():
    snap = {}
    for p in gh("search", "prs", "--author", "@me", "--state", "open", "--limit", str(CAP),
                "--json", "repository,number,title") or []:
        repo = p["repository"]["nameWithOwner"]
        v = gh("pr", "view", str(p["number"]), "-R", repo, "--json", "statusCheckRollup,reviewDecision") or {}
        snap[f"{repo}#{p['number']}"] = dict(title=p["title"], checks=checks(v.get("statusCheckRollup")),
                                             review=v.get("reviewDecision") or "none")
    return snap

def final_state(ref):
    repo, _, n = ref.rpartition("#")
    try:
        return (gh("pr", "view", n, "-R", repo, "--json", "state") or {}).get("state", "closed").lower()
    except (RuntimeError, ValueError, subprocess.SubprocessError):
        return "closed"

def changes(old, new):
    out = []
    for ref, n in new.items():
        o = old.get(ref)
        if o is None:
            out.append(f"New PR {ref}: {n['title']}"); continue
        if n["checks"] != o["checks"] and n["checks"] in ("red", "green"):
            out.append(f"{ref} checks went {n['checks']}: {n['title']}")
        if n["review"] != o["review"]:
            out.append(f"{ref} review {o['review'].lower()} -> {n['review'].lower()}: {n['title']}")
    for ref, o in old.items():
        if ref not in new:
            out.append(f"{ref} {final_state(ref)}: {o['title']}")
    return out

def main():
    try:
        new = snapshot()
        old = None
        if os.path.exists(STATE):
            with open(STATE) as f: old = json.load(f)
        msgs = changes(old, new) if old is not None else []
    except (RuntimeError, ValueError, OSError, subprocess.SubprocessError) as e:
        print(f"pr-watch: UNAVAILABLE: {type(e).__name__}: {e}", file=sys.stderr); return 1
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    tmp = STATE + ".tmp"
    with open(tmp, "w") as f: json.dump(new, f)
    os.replace(tmp, STATE)
    for m in msgs:
        subprocess.run([NOTIFY, m], check=False)
    print(f"pr-watch: {len(new)} open PRs, {len(msgs)} changes" + (" (first run, state written)" if old is None else ""))
    return 0

if __name__ == "__main__":
    sys.exit(main())
