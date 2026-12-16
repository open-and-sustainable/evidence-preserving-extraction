#!/usr/bin/env bash
# Slow damage-field test on the one 16 GB GPU plus CPU (units-prompt-experiment-v2).
# Creates the offload model alias if missing, then runs. Pass --resume to continue.
set -euo pipefail
cd "$(dirname "$0")/.."
ALIAS=weather-extraction-gemma4-31b-q8-48k-offload-v1
ollama show "$ALIAS" >/dev/null 2>&1 || ollama create "$ALIAS" -f config/models/gemma4-31b-q8-48k-offload-v1.Modelfile
julia --project=. scripts/run_units_experiment_v2.jl \
    "${WEATHER_EXTREMES_DATA:-$HOME/data/weather-extremes-corpus}" "$@"
