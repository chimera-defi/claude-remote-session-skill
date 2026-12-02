#!/usr/bin/env python3
"""Report-only workspace audit: writes WORKSPACE_AUDIT.md, posts to the bus when over threshold. Deletes nothing."""
import json, os, subprocess, sys, time
from pathlib import Path
H = Path.home()
WS = Path(os.environ.get("CRSS_AUDIT_WORKSPACE", H / "workspace")); SESS = Path(os.environ.get("CRSS_AUDIT_SESSIONS", H / ".sessions"))
OUT = Path(os.environ.get("CRSS_AUDIT_OUT", SESS / "launcher-ledger/WORKSPACE_AUDIT.md"))
BUS_DIR, BUS_TO = os.environ.get("CRSS_AUDIT_BUS_DIR"), os.environ.get("CRSS_AUDIT_BUS_TO", "claude-launcher")  # bus post only if BUS_DIR is set
DIRTY_MAX, OLD_DAYS, BIG = 10, 3, 50 * 2**20
SCRATCH = ("tmp", "scratch", "bak", "old", "backup", "wip")

def run(*a, cwd=None):
    r = subprocess.run(a, cwd=cwd, capture_output=True, text=True)
    return r.stdout if r.returncode == 0 else ""

live = json.loads(run("crss", "ls", "--json") or "[]")
dirs = {s["name"]: s.get("dir", "") for s in live}

def owners(repo):
    return sorted(n for n, d in dirs.items() if d == str(repo) or d.startswith(f"{repo}/") or d.startswith(f"{repo}-"))

rows, now = [], time.time()
for repo in sorted(p for p in WS.iterdir() if (p / ".git").exists()):
    st = [l for l in run("git", "--no-optional-locks", "status", "--porcelain", cwd=repo).splitlines()]
    untracked = [l[3:].rstrip("/") for l in st if l.startswith("??")]
    old = big = 0
    for u in untracked:
        for f in ([Path(repo, u)] if Path(repo, u).is_file() else list(Path(repo, u).rglob("*"))[:5000]):
            try:
                s = f.stat()
            except OSError:
                continue
            if f.is_file():
                old += now - s.st_mtime > OLD_DAYS * 86400
                big += s.st_size > BIG
    wts = [l.split()[0] for l in run("git", "worktree", "list", cwd=repo).splitlines()[1:]]
    stray = [w for w in wts if not any(d == w or d.startswith(w + "/") for d in dirs.values())]
    scr = [c.name for c in repo.iterdir() if c.is_dir() and any(k in c.name.lower() for k in SCRATCH)]
    rows.append(dict(repo=repo.name, dirty=len(st), old=old, big=big, stray=len(stray), scratch=scr, owner=owners(repo)))

stale = []
for d in SESS.iterdir():
    if d.is_dir() and d.name not in dirs and now - d.stat().st_mtime > 7 * 86400 and d.name != "launcher-ledger":
        stale.append(d.name)

over = [r for r in rows if r["dirty"] > DIRTY_MAX or r["big"] or r["stray"] or r["scratch"]]
rows.sort(key=lambda r: -r["dirty"])
md = [f"# Workspace audit {time.strftime('%Y-%m-%d %H:%MZ', time.gmtime())}", "",
      "Report only. Nothing is deleted or reset. Owner = live crss session whose dir is in the repo.", "",
      "| repo | dirty | untracked >3d | >50MB | stray worktrees | scratch dirs | owner |", "|---|---|---|---|---|---|---|"]
md += [f"| {r['repo']} | {r['dirty']} | {r['old']} | {r['big']} | {r['stray']} | {', '.join(r['scratch']) or '-'} | {', '.join(r['owner']) or 'unknown'} |"
       for r in rows if r["dirty"] or r["stray"] or r["scratch"] or r["big"]]
md += ["", f"Stale ~/.sessions dirs (not live, untouched 7d+): {len(stale)}", ", ".join(sorted(stale)[:60]),
       "", "Session-scoped crons live in process memory and cannot be audited here."]
OUT.write_text("\n".join(md) + "\n")
print("\n".join(md))
if over and BUS_DIR and "--no-post" not in sys.argv:
    top = "; ".join(f"{r['repo']} dirty={r['dirty']} owner={','.join(r['owner']) or '?'}" for r in rows[:8])
    subprocess.run(["python3", "bin/coordination_bus_cli.py", "post", "--idempotency-key", f"workspace-audit-{time.strftime('%Y%m%d')}",
        "--sender", "workspace-audit", "--recipient", BUS_TO, "--kind", "report",
        "--summary", f"Workspace audit: {len(over)} repos over threshold; top: {top}. Table: {OUT}"],
        cwd=BUS_DIR)
