#!/usr/bin/env bash
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck disable=SC1090,SC1091
. "$ROOT/tests/lib/no-live-model.sh" || exit 1
cd "$ROOT" || exit 1
fail=0
for name in claude codex agy gemini opencode subq devin grok; do
  out=$("$name" -p x 2>&1); rc=$?
  [ "$rc" = 99 ] || { echo "FAIL shim $name exit $rc"; fail=1; }
  [ "$out" = "live model call in a test: $name" ] || { echo "FAIL shim $name output: $out"; fail=1; }
done
for key in ANTHROPIC_API_KEY OPENAI_API_KEY GEMINI_API_KEY; do
  [ "${!key+x}" != x ] || { echo "FAIL $key still set"; fail=1; }
done
patterns=(
  '(^|[^[:alnum:]_./-])claude[[:space:]]+-p([^[:alnum:]_-]|$)'
  '(^|[^[:alnum:]_./-])codex[[:space:]]+exec([^[:alnum:]_-]|$)'
  '(^|[^[:alnum:]_./-])opencode[[:space:]]+run([^[:alnum:]_-]|$)'
  '(^|[^[:alnum:]_./-])curl[[:space:]][^#]*api\.anthropic\.com'
)
for f in tests/*.sh scripts/*.sh; do
  [ "$f" = tests/test-no-live-model.sh ] && continue
  for re in "${patterns[@]}"; do
    hits=$(sed -E '/^[[:space:]]*#/d' "$f" | grep -vF "echo 'nohup agy codex exec setsid &'" | grep -vF "jcmd 'opencode run brief.md'" | grep -nE -- "$re" || true)
    [ -z "$hits" ] || { echo "FAIL $f: $hits [$re]"; fail=1; }
  done
done
[ "$fail" = 0 ] && { echo "test-no-live-model: PASS"; exit 0; }
echo "test-no-live-model: FAIL"
exit 1
