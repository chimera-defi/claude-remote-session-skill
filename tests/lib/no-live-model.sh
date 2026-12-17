#!/usr/bin/env bash
_no_live_model_dir=$(mktemp -d "${TMPDIR:-/tmp}/crss-no-live-model.XXXXXX") || return 1
for _no_live_model_name in claude codex agy gemini opencode subq devin grok; do
  cat >"$_no_live_model_dir/$_no_live_model_name" <<SH
#!/bin/sh
printf 'live model call in a test: %s\n' "$_no_live_model_name"
exit 99
SH
  chmod +x "$_no_live_model_dir/$_no_live_model_name"
done
unset ANTHROPIC_API_KEY OPENAI_API_KEY GEMINI_API_KEY
export PATH="$_no_live_model_dir:$PATH"
unset _no_live_model_dir _no_live_model_name
