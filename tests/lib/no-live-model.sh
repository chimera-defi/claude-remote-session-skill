#!/usr/bin/env bash
_no_live_model_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/no-live-model
unset ANTHROPIC_API_KEY OPENAI_API_KEY GEMINI_API_KEY
export PATH="$_no_live_model_dir:$PATH"
unset _no_live_model_dir
