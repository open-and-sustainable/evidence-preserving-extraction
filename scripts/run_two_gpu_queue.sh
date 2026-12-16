#!/usr/bin/env bash
# Runs queued for when both GPUs work again, one after another; each step
# starts only if the previous one completed. Safe to rerun after a stop: every
# step resumes its own recorded run instead of starting over.
#   1. Qwen, frozen baseline (prompt-v2): resume development-full-v1 (31/568 done).
#   2. Gemma, extraction-v2 (event and hazard fields): development-full-v2.
#   3. Qwen, extraction-v2: development-full-v2.
set -euo pipefail
cd "$(dirname "$0")/.."
DATA="${WEATHER_EXTREMES_DATA:-$HOME/data/weather-extremes-corpus}"
[ "$(nvidia-smi --query-gpu=index --format=csv,noheader | wc -l)" = 2 ] || { echo "Both GPUs must be visible"; exit 1; }
completed() { [ -f "$1" ] && grep -q '^status = "completed"' "$1"; }
step() { # runner config model manifest
    completed "$4" && { echo "Already completed: $4"; return; }
    resume=(); [ -d "$DATA/$(grep '^output_directory' "$2" | cut -d'"' -f2)/$3" ] && resume=(--resume)
    julia --project=. "$1" "$DATA" "$2" "$3" "${resume[@]}"
    completed "$4" || { echo "Stopped: $4 not completed"; exit 1; }
}
step scripts/run_development_full.jl    config/diagnostics/development-full-v1.toml qwen  sources/qwen-development-full-v1.toml
step scripts/run_development_full_v2.jl config/diagnostics/development-full-v2.toml gemma sources/gemma-development-full-v2.toml
step scripts/run_development_full_v2.jl config/diagnostics/development-full-v2.toml qwen  sources/qwen-development-full-v2.toml
