#!/usr/bin/env bash
# Pre-wake filter: stdlib unit tests (dry-run default ON, no external deps).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
python3 "$ROOT/tests/test_pre_wake_filter.py"
