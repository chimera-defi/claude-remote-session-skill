#!/usr/bin/env bash
# scripts/install-deps.sh updates the apt index, installs deps/apt.txt packages,
# and installs gh from GitHub's official apt repository instead of assuming it
# is in stock Debian/Ubuntu. PATH stubs log commands; nothing is installed.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
S="$TMP/stub"; mkdir -p "$S"
for c in bash dirname grep id env tee mkdir chmod rm mv; do ln -s "$(command -v "$c")" "$S/$c"; done
cat > "$S/root" <<'EOS'
#!/usr/bin/env bash
printf 'root %s\n' "$*" >> "$LOG"
exec "$@"
EOS
cat > "$S/apt-get" <<'EOS'
#!/usr/bin/env bash
printf 'apt-get %s\n' "$*" >> "$LOG"
EOS
cat > "$S/dpkg" <<'EOS'
#!/usr/bin/env bash
printf 'dpkg %s\n' "$*" >> "$LOG"
echo amd64
EOS
cat > "$S/curl" <<'EOS'
#!/usr/bin/env bash
printf 'curl %s\n' "$*" >> "$LOG"
printf 'KEYDATA\n'
EOS
chmod +x "$S/root" "$S/apt-get" "$S/dpkg" "$S/curl"
fail() { echo "FAIL $1"; exit 1; }

# The distro manifest must not assume gh is in stock apt.
! grep -qE '^[[:space:]]*gh[[:space:]]*$' "$ROOT/deps/apt.txt" || fail "deps/apt.txt lists gh"
grep -q '^tmux$' "$ROOT/deps/apt.txt" || fail "deps/apt.txt lacks tmux"

LOG="$TMP/log" PATH="$S" \
  CRSS_DEPS_ROOT_CMD="$S/root" \
  CRSS_DEPS_GH_KEYRING="$TMP/keyrings/githubcli-archive-keyring.gpg" \
  CRSS_DEPS_GH_SOURCES="$TMP/sources/github-cli.list" \
  bash "$ROOT/scripts/install-deps.sh" > "$TMP/out" 2> "$TMP/err"

log="$TMP/log"
[[ $(grep -c '^apt-get update' "$log") -ge 2 ]] || fail "apt index not updated twice (before base packages and after adding gh repo)"
first=$(grep -n '^apt-get ' "$log" | head -1)
case $first in *'apt-get update'*) ;; *) fail "first apt call is not update: $first" ;; esac
grep -q '^apt-get install -y .*tmux' "$log" || fail "base packages not installed from manifest"
grep -q '^apt-get install -y .*gh$' "$log" || fail "gh not installed via apt"
grep -q '^curl .*https://cli\.github\.com/packages/githubcli-archive-keyring\.gpg' "$log" || fail "gh key not fetched from official repo"
[[ $(cat "$TMP/keyrings/githubcli-archive-keyring.gpg") == KEYDATA ]] || fail "keyring not written"
grep -q '^deb \[arch=amd64 signed-by=.*/keyrings/githubcli-archive-keyring.gpg\] https://cli\.github\.com/packages stable main$' "$TMP/sources/github-cli.list" || fail "gh official apt source not written"
awk '
  /^apt-get update/ { n++; next }
  /^apt-get install -y .*gh$/ { if (n < 2) bad=1; seen=1 }
  END { exit !(seen && !bad) }
' "$log" || fail "gh installed before repo index update"

# deps/apt.txt is whitespace-separated (deps/README uses xargs): padded lines and
# multiple packages on one line must reach apt-get as separate trimmed arguments.
mkdir -p "$TMP/proj/scripts" "$TMP/proj/deps"
cp "$ROOT/scripts/install-deps.sh" "$TMP/proj/scripts/install-deps.sh"
printf '  tmux jq \r\n' > "$TMP/proj/deps/apt.txt"
cat > "$S/apt-get" <<'EOS'
#!/usr/bin/env bash
printf 'apt-get' >> "$LOG2"
for a in "$@"; do printf ' <%s>' "$a" >> "$LOG2"; done
printf '\n' >> "$LOG2"
EOS
chmod +x "$S/apt-get"
LOG2="$TMP/log2" LOG="$TMP/log" PATH="$S" \
  CRSS_DEPS_ROOT_CMD="$S/root" \
  CRSS_DEPS_GH_KEYRING="$TMP/keyrings/githubcli-archive-keyring.gpg" \
  CRSS_DEPS_GH_SOURCES="$TMP/sources/github-cli.list" \
  bash "$TMP/proj/scripts/install-deps.sh" > "$TMP/out2" 2> "$TMP/err2"
grep -qx 'apt-get <install> <-y> <tmux> <jq>' "$TMP/log2" || fail "whitespace-separated package line not split into arguments"
# Keyring and sources must not inherit a permissive umask (world/group writable apt config).
rm -f "$TMP/keyrings/githubcli-archive-keyring.gpg" "$TMP/sources/github-cli.list"
(umask 000; LOG="$TMP/log" LOG2="$TMP/log2" PATH="$S" \
  CRSS_DEPS_ROOT_CMD="$S/root" \
  CRSS_DEPS_GH_KEYRING="$TMP/keyrings/githubcli-archive-keyring.gpg" \
  CRSS_DEPS_GH_SOURCES="$TMP/sources/github-cli.list" \
  bash "$ROOT/scripts/install-deps.sh" > "$TMP/out3" 2> "$TMP/err3")
[[ $(stat -c %a "$TMP/keyrings/githubcli-archive-keyring.gpg") == 644 ]] || fail "keyring not mode 644"
[[ $(stat -c %a "$TMP/sources/github-cli.list") == 644 ]] || fail "gh sources not mode 644"
# A failed key download must not create or truncate the apt keyring.
printf 'OLDDATA\n' > "$TMP/keyrings/githubcli-archive-keyring.gpg"
cat > "$S/curl" <<'EOS'
#!/usr/bin/env bash
exit 22
EOS
chmod +x "$S/curl"
if LOG="$TMP/log" LOG2="$TMP/log2" PATH="$S" \
  CRSS_DEPS_ROOT_CMD="$S/root" \
  CRSS_DEPS_GH_KEYRING="$TMP/keyrings/githubcli-archive-keyring.gpg" \
  CRSS_DEPS_GH_SOURCES="$TMP/sources/github-cli.list" \
  bash "$ROOT/scripts/install-deps.sh" > "$TMP/out4" 2> "$TMP/err4"; then
  fail "install-deps succeeded with failing curl"
fi
[[ $(cat "$TMP/keyrings/githubcli-archive-keyring.gpg") == OLDDATA ]] || fail "failed curl truncated keyring"
[[ ! -e "$TMP/keyrings/githubcli-archive-keyring.gpg.new" ]] || fail "failed curl left temp keyring"
echo "ok install-deps"
