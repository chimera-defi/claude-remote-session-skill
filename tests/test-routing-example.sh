#!/usr/bin/env bash
# The shipped routing example parses and every kind names only lanes it defines.
set -euo pipefail
f="$(dirname "$0")/../examples/crss-overlay/routing.example.json"
python3 -I - "$f" <<'PY'
import json, os, sys
r = json.load(open(sys.argv[1]))
need = {"tool", "model", "gateway", "privacy", "cap", "time_limit_s", "cost"}
for k in ("lanes", "kinds", "repos", "quota", "schedule", "sandbox", "tick", "limits"):
    assert isinstance(r[k], dict), k
for n, l in r["lanes"].items():
    assert need <= set(l), n
    assert l["privacy"] in ("public", "safe", "any"), n
for kind, order in r["kinds"].items():
    assert set(order) <= set(r["lanes"]), kind
for k in ("workspace", "public", "safe", "private", "shared_dirs", "extra_private"):
    assert k in r["repos"], k
paths = [r["repos"]["workspace"], *r["repos"]["shared_dirs"], *r["repos"]["extra_private"]]
for rp in r["repos"]["public"] + r["repos"]["safe"] + r["repos"]["private"]:
    paths.append(r["repos"]["workspace"] + rp)
for p in paths:
    assert os.path.isabs(p) and not p.startswith("~"), p
print("ok routing example")
PY
