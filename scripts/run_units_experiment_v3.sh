#!/usr/bin/env bash
# Damage-field test v3 on the one 16 GB GPU plus CPU (units-prompt-experiment-v3).
# First records units-prompt-experiment-v2 if its summary is missing (no new requests),
# since v3 reuses its outputs. Pass --resume to continue a stopped v3 run.
set -euo pipefail
cd "$(dirname "$0")/.."
DATA="${WEATHER_EXTREMES_DATA:-$HOME/data/weather-extremes-corpus}"
grep -q '^status = "completed"' sources/units-prompt-experiment-v2.toml 2>/dev/null || bash scripts/run_units_experiment_v2.sh --resume
julia --project=. scripts/run_units_experiment_v3.jl "$DATA" "$@"
