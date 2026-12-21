# Audit report: pre-wake filter, IBKR order guard, pattern-kill guard

Three fixes, each reproduced by a failing regression test before the fix.

| Commit | Module | Defect reproduced | Proof |
|---|---|---|---|
| f7fc34f | scripts/pre_wake_filter.py | A mailbox row waiting in the coalescing window stayed pending after being acked, then was woken with the next batch | `test_16_acked_while_pending_not_woken` failed, then `python3 tests/test_pre_wake_filter.py` passed 16/16 |
| 263bfde | hooks/guards/pattern-kill-guard.py | `pkill -9 python3` and `pkill sshd` passed the guard because only `pkill -f` was matched | `pkill-name`/`pkill-plain` guard cases failed, then `bash tests/test-guards.sh` passed |
| 4fbbfa8 | hooks/guards/ibkr-order-guard.py | `curl --request=POST .../orders` bypassed the HTTP check; `place_order_async` and `modify_order_by_id` bypassed the action regex | new guard cases failed, then `bash tests/test-guards.sh` passed |

Commands that prove the changes:
- `python3 tests/test_pre_wake_filter.py` -> PASS (16/16)
- `bash tests/test-guards.sh` -> PASS
- `bash tests/test-pre-wake-filter.sh` -> PASS
- `bash tests/test-no-host-leaks.sh` -> PASS
- `shellcheck -S warning scripts/*.sh tests/*.sh` -> clean

Left: full suite was not completed within the run timeout; only the narrow tests above,
shellcheck and the host-leak check were run. Branch kept local, not pushed or merged.
