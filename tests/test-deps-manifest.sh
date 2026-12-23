#!/usr/bin/env bash
# deps/apt.txt declares the binaries the scripts call that stock Debian/Ubuntu
# provides. gh is deliberately absent: scripts/install-deps.sh adds GitHub's
# official apt repository instead of assuming a distro package.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MANIFEST="$ROOT/deps/apt.txt"
fail=0

[[ -f "$MANIFEST" ]] || { echo "FAIL deps/apt.txt missing"; exit 1; }

# Keep the file xargs-friendly for the install line in deps/README.
if grep -qE '^[[:space:]]*(#|$)' "$MANIFEST"; then
  echo "FAIL deps/apt.txt has blank or comment lines; xargs would pass them to apt-get"
  fail=1
fi

for bin in tmux jq git python3 shellcheck curl; do
  grep -qx -- "$bin" "$MANIFEST" || { echo "FAIL deps/apt.txt lacks $bin"; fail=1; }
done

if grep -qx -- gh "$MANIFEST"; then
  echo "FAIL deps/apt.txt lists gh; use scripts/install-deps.sh (GitHub's apt repo)"
  fail=1
fi

(( fail == 0 )) || exit 1
echo "ok deps-manifest"
