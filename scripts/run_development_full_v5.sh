#!/usr/bin/env bash
# development-full-v5 (extraction-v2 plus the damage-field clarification v4 and the evidence clarification (v5)): Gemma, then
# Qwen, then the NOAA comparison (development-full-evaluation-v13). Each step starts only
# if the previous one completed. Safe to rerun after a stop: a model's run resumes itself.
set -euo pipefail
cd "$(dirname "$0")/.."
DATA="${WEATHER_EXTREMES_DATA:-$HOME/data/weather-extremes-corpus}"
CONFIG=config/diagnostics/development-full-v5.toml
[ "$(nvidia-smi --query-gpu=index --format=csv,noheader | wc -l)" = 2 ] || { echo "Both GPUs must be visible"; exit 1; }
completed() { [ -f "$1" ] && grep -q '^status = "completed"' "$1"; }
for model in gemma qwen; do
    manifest="sources/$model-development-full-v5.toml"
    completed "$manifest" && { echo "Already completed: $manifest"; continue; }
    resume=(); [ -d "$DATA/experiments/development-full-v5/runs/$model" ] && resume=(--resume)
    julia --project=. scripts/run_development_full_v5.jl "$DATA" "$CONFIG" "$model" "${resume[@]}"
    completed "$manifest" || { echo "Stopped: $manifest not completed"; exit 1; }
done
julia --project=. scripts/report_development_full.jl "$DATA" config/diagnostics/development-full-evaluation-v13.toml
