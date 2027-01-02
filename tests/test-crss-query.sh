#!/usr/bin/env bash
# Ledger query tools: crss fable, crss handoff show, cf2 now --claims.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
C="$ROOT/scripts/crss.sh"
CF2="$ROOT/scripts/cf2.py"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
F=0
fail() { echo "FAIL $1"; F=1; }
out=''; rc=0
run() { out=$("$@" 2>&1); rc=$?; }
has() { grep -q -- "$2" <<<"$out" || fail "$1: missing '$2'"; }
lacks() { grep -q -- "$2" <<<"$out" && fail "$1: unexpected '$2'"; }
lines() { [ "$(wc -l <<<"$out")" -eq "$2" ] || fail "$1: want $2 lines, got $(wc -l <<<"$out")"; }

# fable --uses
mkdir -p "$T/cfg"
: >"$T/cfg/crss.env"
cat >"$T/fable.md" <<'X'
# Fable ledger
Baseline 2026-12-01: prose is not a use row
| Date | Task | Why | Outcome |
| 2026-12-18 | old task | old reason | old result |
| 2026-12-19 | alpha task | alpha reason | alpha result |
- 12-20 20:35Z beta task | beta reason | beta result |
2026-12-20 21:00Z gamma task | gamma reason | gamma result |
X
cp "$T/fable.md" "$T/cfg/fable-usage.md"
export CRSS_NOW=2026-12-21
run "$C" fable --uses --since 12-19 --file "$T/fable.md"
[ "$rc" = 0 ] || fail "fable since 12-19 exit $rc: $out"
lines "fable since 12-19" 3
has "fable alpha" 'fable.md:5'
has "fable alpha text" 'alpha task | alpha reason | alpha result'
has "fable beta" '2026-12-20	20:35Z beta task | beta reason | beta result'
has "fable gamma" 'gamma task | gamma reason | gamma result'
lacks "fable old" 'old task'
lacks "fable prose" 'Baseline'
run "$C" fable --uses --since 2026-12-20 --file "$T/fable.md"
[ "$rc" = 0 ] || fail "fable since 2026-12-20 exit $rc"
lines "fable since 2026-12-20" 2
lacks "fable alpha excluded" 'alpha task'
run env CRSS_CONFIG="$T/cfg/crss.env" "$C" fable --uses --since 2026-12-20
[ "$rc" = 0 ] || fail "fable default ledger exit $rc: $out"
has "fable default ledger" 'beta task'
mkdir -p "$T/alt"; cp "$T/cfg/crss.env" "$T/alt/crss.env"; cp "$T/fable.md" "$T/alt/fable-old.md"
run env CRSS_CONFIG="$T/alt/crss.env" "$C" fable --uses --since 2026-12-20
[ "$rc" = 0 ] || fail "fable renamed ledger exit $rc: $out"
has "fable renamed ledger" 'fable-old.md:'
cp "$T/fable.md" "$T/alt/fable-two.md"
run env CRSS_CONFIG="$T/alt/crss.env" "$C" fable --uses --since 2026-12-20
[ "$rc" = 1 ] || fail "fable two candidate ledgers exit $rc: $out"
run "$C" fable --uses --since 12-99 --file "$T/fable.md"
[ "$rc" = 2 ] || fail "fable bad date exit $rc"
has "fable bad date msg" 'bad date'
run env CRSS_NOW=junk "$C" fable --uses --file "$T/fable.md"
[ "$rc" = 2 ] || fail "fable bad CRSS_NOW exit $rc"
has "fable bad CRSS_NOW msg" 'bad CRSS_NOW: junk'
run "$C" fable --uses --file "$T/nope.md"
[ "$rc" = 1 ] || fail "fable missing exit $rc"
run "$C" fable
[ "$rc" = 1 ] || fail "fable no --uses exit $rc"

# handoff show --section
cat >"$T/HANDOFF.md" <<'X'
# Demo handoff

## State
- one
### Detail
- nested
## Next
- later
X
run "$C" handoff show --section state "$T/HANDOFF.md"
[ "$rc" = 0 ] || fail "handoff state exit $rc: $out"
has "handoff heading" '^## State$'
has "handoff body" '^- one$'
has "handoff nested" '^- nested$'
lacks "handoff next" 'later'
run "$C" handoff show --section DETAIL "$T/HANDOFF.md"
[ "$rc" = 0 ] || fail "handoff detail exit $rc"
has "handoff detail" '^### Detail$'
lacks "handoff state excluded" '^- one$'
run "$C" handoff show --section nope "$T/HANDOFF.md"
[ "$rc" = 1 ] || fail "handoff unknown exit $rc"
has "handoff unknown msg" 'no section matching'
has "handoff lists sections" 'sections: Demo handoff, State, Detail, Next'
out=$(cd "$T" && "$C" handoff show --section next 2>&1); rc=$?
[ "$rc" = 0 ] || fail "handoff default file exit $rc: $out"
has "handoff default file" '^- later$'
mkdir -p "$T/state" "$T/proj"
cp "$T/HANDOFF.md" "$T/proj/HANDOFF.md"
printf 'DIR=%s\n' "$T/proj" >"$T/state/demo.env"
run env CRSS_STATE="$T/state" "$C" handoff show --section state demo
[ "$rc" = 0 ] || fail "handoff session exit $rc: $out"
has "handoff session" '^- one$'
run env CRSS_STATE="$T/state" "$C" handoff show demo --section state
[ "$rc" = 0 ] || fail "handoff session first exit $rc: $out"
has "handoff session first" '^- one$'
run "$C" handoff
[ "$rc" = 2 ] || fail "handoff no show exit $rc"
# settings made in crss.env, not exported, reach the helper
printf '{"lanes": {"alpha": {"cap": 7}}}\n' >"$T/routing.json"
printf 'CRSS_ROUTING=%s\n' "$T/routing.json" >"$T/cfg/crss.env"
run env -u CRSS_ROUTING CRSS_CONFIG="$T/cfg/crss.env" "$C" lanes
has "lanes: CRSS_ROUTING from crss.env" '^alpha *cap=7'

# cf2 now --claims
{
  printf '# Demo now\n\n## First section\n\n'
  printf -- '- **1 · Alpha.** first claim text.\n'
  printf -- '  - **Nested claim.** nested text.\n'
  printf -- '- plain bullet is not a claim\n'
  for i in $(seq 3 25); do printf -- '- **%s · Claim %s.** gist text for %s.\n' "$i" "$i" "$i"; done
  printf '\n```\n- **Fenced claim.** not a claim\n```\n'
  printf '\n### Sub section\n\n- **26 · Sub claim.** sub text.\n'
} >"$T/NOW.md"
run "$CF2" now --claims --limit 20 --file "$T/NOW.md"
[ "$rc" = 0 ] || fail "cf2 claims exit $rc: $out"
lines "cf2 limit 20" 20
has "cf2 line ref" '^NOW.md:5'
has "cf2 section" 'First section'
has "cf2 nested" 'Nested claim'
lacks "cf2 plain bullet" 'plain bullet'
lacks "cf2 fenced" 'Fenced claim'
lacks "cf2 sub beyond limit" 'Sub claim'
run "$CF2" now --claims --limit 2 --file "$T/NOW.md"
[ "$rc" = 0 ] || fail "cf2 limit 2 exit $rc"
lines "cf2 limit 2" 2
run "$CF2" now --claims --limit 0 --file "$T/NOW.md"
[ "$rc" = 0 ] || fail "cf2 limit 0 exit $rc"
[ -z "$out" ] || fail "cf2 limit 0 not empty"
mkdir -p "$T/cf2root"
cp "$T/NOW.md" "$T/cf2root/NOW.md"
run env CF2_ROOT="$T/cf2root" "$CF2" now --claims --limit 1
[ "$rc" = 0 ] || fail "cf2 CF2_ROOT exit $rc: $out"
lines "cf2 CF2_ROOT" 1
run env CF2_NOW="$T/NOW.md" "$CF2" now --claims --limit 1
[ "$rc" = 0 ] || fail "cf2 CF2_NOW exit $rc"
lines "cf2 CF2_NOW" 1
mkdir -p "$T/fakehome/cf2root" "$T/cwd"
printf -- '- **From tilde root.** tilde claim\n' >"$T/fakehome/cf2root/NOW.md"
printf -- '- **From cwd.** cwd claim\n' >"$T/cwd/NOW.md"
tilde='~'
out=$(cd "$T/cwd" && HOME="$T/fakehome" CF2_ROOT="$tilde/cf2root" "$CF2" now --claims 2>&1); rc=$?
[ "$rc" = 0 ] || fail "cf2 tilde CF2_ROOT exit $rc: $out"
has "cf2 tilde CF2_ROOT" 'tilde claim'
lacks "cf2 tilde CF2_ROOT cwd" 'cwd claim'
run "$CF2" now --file "$T/NOW.md"
[ "$rc" = 2 ] || fail "cf2 no --claims exit $rc"
run "$CF2" now --claims --limit x --file "$T/NOW.md"
[ "$rc" = 2 ] || fail "cf2 bad limit exit $rc"
run "$CF2" now --claims --file "$T/nope.md"
[ "$rc" = 1 ] || fail "cf2 missing file exit $rc"
# headings: H3 without H2, closing #s, H1 resets the section
printf '# Top\n### Direct\n- **H3 only.** x\n## A ##\n- **In A.** y\n### Sub ###\n- **In sub.** z\n# New top\n- **After h1.** w\n' >"$T/heads.md"
run "$CF2" now --claims --file "$T/heads.md"
[ "$rc" = 0 ] || fail "cf2 headings exit $rc: $out"
has "cf2 h3 without h2" '^heads.md:3	Direct	H3 only'
has "cf2 closing hashes h2" '^heads.md:5	A	In A'
has "cf2 closing hashes h3" '^heads.md:7	A / Sub	In sub'
lacks "cf2 h1 resets" '^heads.md:9	A'

[ "$F" = 0 ] && { echo 'ok crss-query'; exit 0; }
exit 1
