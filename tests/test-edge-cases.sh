#!/usr/bin/env bash
# Edge cases for the main entry points: missing option values, malformed state and command output, bad env knobs.
set -u
# shellcheck disable=SC1090,SC1091
. "$(dirname "$0")/lib/no-live-model.sh"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
check() { if "${@:2}"; then return; fi; echo "FAIL: $1"; fail=1; }
chkrc() { [ "$2" = "$3" ] || { echo "FAIL: $1 (exit $2, want $3)"; fail=1; }; }

# crss-compat: an option that needs a value must say so and exit 2, not die with an unbound variable.
mkdir -p "$T/bin"
for x in new-session session-send session-handoff session-doctor session-preserve; do
  ln -s "$ROOT/scripts/crss-compat.sh" "$T/bin/$x"
done
for opt in --alias --tier --task-type --task-file --launcher --tier-reason; do
  out=$("$T/bin/new-session" --dry-run proj workspace "$opt" 2>&1); rc=$?
  chkrc "new-session $opt missing value" "$rc" 2
  check "new-session $opt missing value message" grep -q -- "$opt needs a value" <<<"$out"
done
mkdir -p "$T/chome/workspace/proj"
printf 'victim\n' >"$T/cvictim"
mkdir -p "$T/chome/.sessions"
ln -s "$T/cvictim" "$T/chome/.sessions/session-starts.log"
printf '#!/bin/sh\ncase "$1" in ls) echo "[]" ;; spawn) exit 0 ;; esac\n' >"$T/bin/fake-crss"
chmod +x "$T/bin/fake-crss"
HOME="$T/chome" CRSS_BIN="$T/bin/fake-crss" "$T/bin/new-session" proj workspace --alias ctest >/dev/null 2>&1
check "new-session: starts log symlink not followed" [ "$(cat "$T/cvictim")" = victim ]
check "new-session: starts log is a regular file" bash -c "[ -f '$T/chome/.sessions/session-starts.log' ] && [ ! -L '$T/chome/.sessions/session-starts.log' ]"
check "new-session: starts log records session" grep -q 'session=ah_ctest-' "$T/chome/.sessions/session-starts.log"

# crss send: missing --file / --expect-identity operand is refused (2), never an unbound variable.
mkdir -p "$T/st"; : >"$T/st/x.env"
for opt in --file --expect-identity; do
  out=$(CRSS_STATE="$T/st" CRSS_CONFIG="$T/none" CRSS_TMUX="tmux -L no-sock-edge" bash "$ROOT/scripts/crss.sh" send x "$opt" 2>&1); rc=$?
  chkrc "crss send $opt missing value" "$rc" 2
  check "crss send $opt missing value message" grep -q -- "$opt needs a value" <<<"$out"
done

# pr-watch: a corrupted or wrong-shaped state file is UNAVAILABLE (exit 1) and left untouched.
mkdir -p "$T/pw/bin" "$T/pw/st"
printf '#!/bin/sh\necho "[]"\n' >"$T/pw/bin/gh"; chmod +x "$T/pw/bin/gh"
pw() { PATH="$T/pw/bin:$PATH" PR_WATCH_STATE="$1" PR_WATCH_DIGEST_CMD=true PR_WATCH_NOTIFY=true python3 "$ROOT/scripts/pr-watch.py"; }
i=0
for state in '[]' '"str"' '{"_deploy":"x"}' '{"_pending":"x"}' '{"o/r#1":"bad"}'; do
  i=$((i + 1)); f="$T/pw/st/bad$i.json"; printf '%s' "$state" >"$f"; cp "$f" "$T/pw/st/before$i"
  out=$(pw "$f" 2>&1); rc=$?
  chkrc "pr-watch malformed state $state" "$rc" 1
  check "pr-watch malformed state $state: UNAVAILABLE" grep -q UNAVAILABLE <<<"$out"
  check "pr-watch malformed state $state: no traceback" bash -c '! grep -q Traceback <<<"$1"' _ "$out"
  check "pr-watch malformed state $state: state untouched" cmp -s "$f" "$T/pw/st/before$i"
done
( cd "$T/pw" && PATH="$T/pw/bin:$PATH" PR_WATCH_STATE="rel-state.json" PR_WATCH_DIGEST_CMD=true PR_WATCH_NOTIFY=true python3 "$ROOT/scripts/pr-watch.py" >/dev/null 2>&1 )
check "pr-watch relative state path writes state" [ -f "$T/pw/rel-state.json" ]

# rook-report: bad clock and malformed command output fail cleanly, no traceback.
mkdir -p "$T/rb/bin" "$T/rb/led" "$T/rb/st" "$T/rb/proj"
printf '#!/bin/sh\necho "[]"\n' >"$T/rb/bin/crss"; chmod +x "$T/rb/bin/crss"
rr() { PATH="$T/rb/bin:$PATH" LAUNCHER_LEDGER="$T/rb/led" CRSS_STATE="$T/rb/st" CLAUDE_PROJECTS="$T/rb/proj" ROOK_REPORT_NOW=2027-01-02T00:00Z python3 "$ROOT/scripts/rook-report.py" "$@"; }
out=$(ROOK_REPORT_NOW=garbage python3 "$ROOT/scripts/rook-report.py" fleet 2>&1); rc=$?
chkrc "rook-report bad ROOK_REPORT_NOW" "$rc" 2
check "rook-report bad ROOK_REPORT_NOW message" grep -q 'bad ROOK_REPORT_NOW' <<<"$out"
printf '#!/bin/sh\necho "[1]"\n' >"$T/rb/bin/crss"; chmod +x "$T/rb/bin/crss"
out=$(rr fleet 2>&1); rc=$?
chkrc "rook-report malformed crss rows" "$rc" 1
check "rook-report malformed crss rows: UNAVAILABLE" grep -q UNAVAILABLE <<<"$out"
check "rook-report malformed crss rows: no traceback" bash -c '! grep -q Traceback <<<"$1"' _ "$out"
printf '#!/bin/sh\necho "[]"\n' >"$T/rb/bin/crss"; chmod +x "$T/rb/bin/crss"
printf '#!/bin/sh\necho "not json"\n' >"$T/rb/bin/systemctl"; chmod +x "$T/rb/bin/systemctl"
out=$(rr timers 2>&1); rc=$?
chkrc "rook-report malformed systemctl JSON" "$rc" 1
check "rook-report malformed systemctl JSON: UNAVAILABLE" grep -q UNAVAILABLE <<<"$out"
printf '#!/bin/sh\necho "[]"\n' >"$T/rb/bin/systemctl"; chmod +x "$T/rb/bin/systemctl"
printf '#!/bin/sh\necho '\''[{"repository":{},"number":"x","title":"t"}]'\''\n' >"$T/rb/bin/gh"; chmod +x "$T/rb/bin/gh"
out=$(rr prs 2>&1); rc=$?
chkrc "rook-report malformed gh PR rows" "$rc" 1
check "rook-report malformed gh PR rows: UNAVAILABLE" grep -q UNAVAILABLE <<<"$out"

# workspace-audit: bad numeric knobs exit 2; an empty proc root without uptime does not crash.
mkdir -p "$T/wa/bin" "$T/empty"
printf '#!/bin/sh\necho "[]"\n' >"$T/wa/bin/crss"; chmod +x "$T/wa/bin/crss"
wa() { PATH="$T/wa/bin:$PATH" CRSS_AUDIT_PROC="$T/empty" CRSS_AUDIT_CGROUP="$T/empty" CRSS_AUDIT_WORKSPACE="$T/empty" CRSS_AUDIT_SESSIONS="$T/empty" python3 "$ROOT/scripts/workspace-audit.py" --procs; }
out=$(CRSS_AUDIT_PROC_MIN_AGE=abc wa 2>&1); rc=$?
chkrc "workspace-audit bad CRSS_AUDIT_PROC_MIN_AGE" "$rc" 2
check "workspace-audit bad knob message" grep -q 'bad CRSS_AUDIT_PROC_MIN_AGE' <<<"$out"
out=$(CRSS_AUDIT_SAMPLE_S=abc wa 2>&1); rc=$?
chkrc "workspace-audit bad CRSS_AUDIT_SAMPLE_S" "$rc" 2
out=$(CRSS_AUDIT_SAMPLE_S=0 wa 2>&1); rc=$?
chkrc "workspace-audit empty proc root without uptime" "$rc" 0
check "workspace-audit empty proc root: no traceback" bash -c '! grep -q Traceback <<<"$1"' _ "$out"

# workspace-audit: the report replaces a symlink instead of following it, and malformed gh PR rows skip cleanly.
mkdir -p "$T/wa/ws" "$T/wa/sess"
printf 'victim\n' >"$T/wa/victim"; chmod 644 "$T/wa/victim"; ln -s "$T/wa/victim" "$T/wa/out.md"
printf '#!/bin/sh\necho "[]"\n' >"$T/wa/bin/gh"; chmod +x "$T/wa/bin/gh"
wa_full() { PATH="$T/wa/bin:$PATH" CRSS_AUDIT_PROC="$T/empty" CRSS_AUDIT_CGROUP="$T/empty" CRSS_AUDIT_WORKSPACE="$T/wa/ws" CRSS_AUDIT_SESSIONS="$T/wa/sess" CRSS_AUDIT_OUT="$T/wa/out.md" CRSS_AUDIT_SAMPLE_S=0 python3 "$ROOT/scripts/workspace-audit.py" --no-post; }
out=$(wa_full 2>&1); rc=$?
chkrc "workspace-audit report write" "$rc" 0
check "workspace-audit report replaces symlink not target" bash -c '[ ! -L "$1/out.md" ] && [ "$(cat "$1/victim")" = victim ] && [ "$(stat -c %a "$1/out.md")" = 600 ]' _ "$T/wa"
printf '#!/bin/sh\necho '\''[{"createdAt":"2020-01-01T00:00:00Z","headRefName":"dnm/x","repository":{"nameWithOwner":5},"title":"t","url":"u"}]'\''\n' >"$T/wa/bin/gh"; chmod +x "$T/wa/bin/gh"
out=$(wa_full 2>&1); rc=$?
chkrc "workspace-audit malformed PR row" "$rc" 0
check "workspace-audit malformed PR row: no traceback" bash -c '! grep -q Traceback <<<"$1"' _ "$out"
check "workspace-audit malformed PR row: PR check skipped" grep -q 'PR check skipped' "$T/wa/out.md"

# reap-idle-report: malformed crss ls --json is an error (1), not silent empty output.
mkdir -p "$T/rr/bin" "$T/rr/led" "$T/rr/proj"
rrp() { PATH="$T/rr/bin:$PATH" LAUNCHER_LEDGER="$T/rr/led" CLAUDE_PROJECTS="$T/rr/proj" bash "$ROOT/scripts/reap-idle-report.sh"; }
printf '#!/bin/sh\necho "not json"\n' >"$T/rr/bin/crss"; chmod +x "$T/rr/bin/crss"
out=$(rrp 2>&1); rc=$?
chkrc "reap-idle-report non-JSON output" "$rc" 1
check "reap-idle-report non-JSON message" grep -q 'did not return a JSON array' <<<"$out"
printf '#!/bin/sh\necho "[1]"\n' >"$T/rr/bin/crss"; chmod +x "$T/rr/bin/crss"
out=$(rrp 2>&1); rc=$?
chkrc "reap-idle-report malformed row" "$rc" 1
check "reap-idle-report malformed row message" grep -q 'did not return a JSON array' <<<"$out"

if [ "$fail" = 0 ]; then echo "test-edge-cases: PASS"; exit 0; fi
echo "test-edge-cases: FAIL"; exit 1
