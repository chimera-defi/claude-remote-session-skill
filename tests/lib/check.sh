#!/usr/bin/env bash
# check NAME CMD...: runs CMD and prints PASS or FAIL NAME; a failure sets F=1.
# Callers set F=0 first and end with `exit $F`.
# shellcheck disable=SC2034  # F is read by the sourcing test
check() { if "${@:2}"; then echo "PASS: $1"; else echo "FAIL: $1"; F=1; fi; }
