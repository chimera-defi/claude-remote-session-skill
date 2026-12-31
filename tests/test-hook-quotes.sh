#!/usr/bin/env bash
# _hook: a <<WORD inside quotes is text, not a heredoc, so no command line is eaten.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail=0
check() { if "${@:2}"; then echo "PASS: $1"; else echo "FAIL: $1"; fail=1; fi; }

check "quoted <<WORD keeps the command lines around it" python3 -IB - "$ROOT" <<'PY'
import sys
sys.path.insert(0, sys.argv[1] + "/hooks/guards")
import _hook
cmd = 'echo "<<EOF"\necho keepme\nEOF\nbash -c "echo \\$x"\n'
out = _hook.drop_heredocs(cmd)
assert out == cmd, out
assert _hook.scripts(cmd) == ["echo $x"], _hook.scripts(cmd)
cmd2 = 'echo "cat <<EOF" stuff\nEOF\necho real\n'
assert _hook.drop_heredocs(cmd2) == cmd2
PY

check "real heredocs still drop or keep their bodies" python3 -IB - "$ROOT" <<'PY'
import sys
sys.path.insert(0, sys.argv[1] + "/hooks/guards")
import _hook
assert _hook.drop_heredocs("cat <<'EOF'\nx\nEOF\necho done") == "cat <<'EOF'\necho done"
assert _hook.drop_heredocs("bash <<EOF\npkill x\nEOF\n") == "bash <<EOF\npkill x\nEOF\n"
assert _hook.drop_heredocs("cat << \"EOF\"\nbody\nEOF\n") == "cat << \"EOF\"\n"
PY

[ "$fail" -eq 0 ] && echo "test-hook-quotes: PASS" || echo "test-hook-quotes: FAIL"
exit "$fail"
