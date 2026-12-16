#!/usr/bin/env bash
# Sequential full development run: Gemma, then Qwen only if Gemma completed.
# Pass --resume to continue recorded runs explicitly.
set -euo pipefail
DATA="${WEATHER_EXTREMES_DATA:?set WEATHER_EXTREMES_DATA}"
cd "$(dirname "$0")/.."
CONFIG=config/diagnostics/development-full-v1.toml
julia --project=. scripts/run_development_full.jl "$DATA" "$CONFIG" gemma "$@"
grep -q '^status = "completed"' sources/gemma-development-full-v1.toml
julia --project=. scripts/run_development_full.jl "$DATA" "$CONFIG" qwen "$@"
