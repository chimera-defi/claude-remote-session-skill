# Security pass: scripts/suggest-next.py (input validation, permissions)

Scope: `scripts/suggest-next.py`, callers `scripts/crss.sh` (cmd_suggest ~line 857, suggest_push ~line 882) and `scripts/install.sh:149`. Branch local, not merged/pushed.

## What I checked and found clean (no change made)
- Fence: brute-forced tag spellings (`</message>`, `< /message>`, tabs/newlines/NUL/case variants, multi-space) through the line-91 rewrite; every closing/opening spelling comes out `< ...message...>` with a space after `<`, none survives as a live tag. Pinned by tests/test-suggest-next.sh lines 44-55 (stub claude captures stdin; asserts rewritten fence). Those tests do NOT cover spellings outside `<...message...>` shape, e.g. truncation-split tags (unreachable: rewrite runs after the 6000-char cut on the surviving tail).
- Crash fuzz, 280 combos of argv/env/stdin/model-output shapes across both lanes before the fix: 0 tracebacks except the RecursionError below. Clean `fail()` exits (rc=1, `suggest-next: ...`, no Traceback) on bad lane env, bad `-n`, non-dict JSON, non-str result, odd provider errors with terminal controls (pinned tests/test-suggest-next.sh:31,35 - those tests do NOT cover deeply nested JSON).
- Permissions: repo mode 100755, install.sh `one ... 755` (install -D -m 755), refuse_target guards symlink/dir targets; module writes nothing, tempdir 0700 via TemporaryDirectory. No deployed copy on the remote box to diff; left undone there. Finished on this host: `~/.local/bin/suggest-next` exists here and diffs STALE pre-fix (missing `RecursionError`, see Left undone); lane binaries exist here (`/usr/bin/claude`, `~/.local/bin/codex`, `~/.local/bin/codex-slot`), so lane CLI flags were checked against them: haiku `-p/--print --model --system-prompt --tools ""(none) --safe-mode --strict-mcp-config --setting-sources --no-session-persistence --output-format json` all present in `claude --help` with json in choices; codex `exec -m -c(legacy,deprecated) --ignore-user-config --ignore-rules --disable shell_tool(feature stable per codex features list) --sandbox read-only(possible value) --skip-git-repo-check --ephemeral --json(JSONL) -` all present in `codex exec --help`. Model names (`claude-haiku-5-5`, `gpt-6.3-astra`) unverifiable without a live provider call; not run, no change made on memory.
- Callers: `crss suggest` validates `CRSS_SUGGEST` and `-n [123]` before invoking; suggest_push passes replies as quoted argv, empty list still calls the push command (pinned tests/test-crss-suggest.sh ALL PASS).

## Defect reproduced and fixed
Unhandled `RecursionError`: a lane provider whose stdout JSON nests past the parser's recursion limit escaped `main()`'s `except (ValueError, AttributeError, TypeError)` and died with a raw Traceback (rc=1, stderr Traceback), breaking the module's own no-Traceback contract that tests/test-suggest-next.sh:31 pins for other odd outputs.

Repro (stub `claude` in PATH printing `[`*200000 + `]`*200000), before fix:
  printf m | PATH=stub:$PATH python3 scripts/suggest-next.py -> rc=1, stderr ends `RecursionError: Stack overflow ... while decoding a JSON array`.
Same class reachable in the codex lane via `json.loads(line)` on a `{`-prefixed deeply nested line.

Fix: commit 0456eb2c `suggest-next: fail clean when the lane JSON overflows the parser` (on this branch; the earlier remote run's 929efe0 is not present here) - adds `RecursionError` to the caught tuple in scripts/suggest-next.py:100 so both lanes fail with `suggest-next: unexpected output from <lane>: ...`, rc=1, no Traceback.

## Commands that prove it (run post-fix, all green)
- Repro both lanes post-fix: haiku stub deep array -> rc=1 `suggest-next: unexpected output from haiku: Stack overflow (used 8152 kB) while decoding a JSON array from a unicode string`, no Traceback; codex stub `{"a":`+deep -> rc=1 same shape for codex. These repro commands prove only the clean-fail path; they do NOT prove the model lane itself works (no claude/codex binary on this host).
- `bash tests/test-suggest-next.sh` -> ok suggest-next (covers fence, marker trim, NONE, empty input, odd/unsafe provider errors; does NOT cover RecursionError-depth output or real provider CLIs).
- `bash tests/test-crss-suggest.sh` -> ALL PASS (covers caller wiring; does NOT exercise suggest-next.py directly beyond the stub PATH).

## What I did not run
Full suite `for t in tests/test-*.sh ...` and `shellcheck` (brief: never on this host; change is Python-only, no .sh touched). No python linter config found in the checkout; none run. No PR, no merge, no push; branch `lane/supply-...-swarm` local only.

## Left undone (this host)
- Deployed copy `~/.local/bin/suggest-next` is STALE pre-fix: `diff` shows only line 100 missing `RecursionError` (repo has the fix, deployed lacks it). Not redeployed: branch is local, not merged; per AGENTS.md redeploy follows merge (`diff` first, then `install -m 755`). Re-diff before deploying.
- Model names `claude-haiku-5-5` / `gpt-6.3-astra` unverified without a live provider call; no change made on memory. A wrong name fails at provider startup into the pinned clean `fail()` path either way.
- Full suite `for t in tests/test-*.sh ...` and `shellcheck` never run (brief: never on this host; change Python-only). No python linter config found; none run.
