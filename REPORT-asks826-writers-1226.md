# ASKS 826 writers gate

Verdict: NOT (after this commit's automatic import fix; two ASKS.md writers still use the wrong lock).

Writers (6): ~/.local/bin/asks (asks.py) locks ASKS.md.lock, OPERATOR_TODO.md.lock, tgvnc/todo/lock and self-improve/ledger.lock; ~/.local/bin/asks-open --archive locks ASKS.md.lock; asks-loop appends ASKS.md + rewrites OPERATOR_TODO.md, locks the ASKS.md inode itself (not ASKS.md.lock), todo lock matches; xask.py (co-orch1221-xask.service) appends/edits ASKS.md in place, locks the inode itself (not ASKS.md.lock); self-improve/run.sh and orch-retro.sh edit operator-repeats.md through staged copies under self-improve/ledger.lock (matches rsi_lock). host-tools scripts mirror asks-loop/asks-open. No live db or live ledger file was written.

Rehearsal on copies (all pass after this commit; cases 1,3,4,5 previously refused until manual rebuild):
1. direct row edit in ASKS.md then `asks note` another: PASS (imported, both edits kept)
2. `asks note`, direct edit, `asks build` without --force: PASS (build accepts and keeps both)
3. append row in ASKS.md then `asks add`: PASS (appended row kept, add got 10000, no id collision)
4. real xask.py close path then `asks close` another: PASS (both closes kept)
5. edit OPERATOR_TODO.md and operator-repeats.md then `asks note`: PASS (all three kept)

Tests: `bash tests/test-asks-db.sh`, `shellcheck -S warning tests/test-asks-db.sh`, `bash tests/test-no-host-leaks.sh`. Not run: live migrate/switch, full shell suite. Convert asks-loop and xask.py to take ASKS.md.lock before switching.
