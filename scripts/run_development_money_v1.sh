#!/usr/bin/env bash
# development-money-v1 (dollar-figure development articles, extraction-v2 plus the damage-field clarification v4): Gemma, then
# Qwen, then the NOAA comparison (development-money-evaluation-v1). Each step starts only
# if the previous one completed. Safe to rerun after a stop: a model's run resumes itself.
set -euo pipefail
cd "$(dirname "$0")/.."
DATA="${WEATHER_EXTREMES_DATA:-$HOME/data/weather-extremes-corpus}"
CONFIG=config/diagnostics/development-money-v1.toml
[ "$(nvidia-smi --query-gpu=index --format=csv,noheader | wc -l)" = 2 ] || { echo "Both GPUs must be visible"; exit 1; }
completed() { [ -f "$1" ] && grep -q '^status = "completed"' "$1"; }
for model in gemma qwen; do
    manifest="sources/$model-development-money-v1.toml"
    completed "$manifest" && { echo "Already completed: $manifest"; continue; }
    resume=(); [ -d "$DATA/experiments/development-money-v1/runs/$model" ] && resume=(--resume)
    # 1800 s covers the 8192-token output reserve at about 8 tokens/s (runtime only).
    julia --project=. scripts/run_development_money_v1.jl "$DATA" "$CONFIG" "$model" "${resume[@]}" --timeout-seconds=1800
    completed "$manifest" || { echo "Stopped: $manifest not completed"; exit 1; }
done
julia --project=. scripts/report_development_full.jl "$DATA" config/diagnostics/development-money-evaluation-v1.toml
