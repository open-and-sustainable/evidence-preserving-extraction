#!/usr/bin/env bash
# development-long-v1: the 19 long development news documents, development-full-v5 protocol,
# output-policy-v2 (first pass, then one escalation of answers that reached their cap), Gemma
# then Qwen. Each step starts only if the previous one completed. Safe to rerun after a stop:
# a model's run resumes itself.
set -euo pipefail
cd "$(dirname "$0")/.."
DATA="${WEATHER_EXTREMES_DATA:-$HOME/data/weather-extremes-corpus}"
CONFIG=config/diagnostics/development-long-v1.toml
[ "$(nvidia-smi --query-gpu=index --format=csv,noheader | wc -l)" = 2 ] || { echo "Both GPUs must be visible"; exit 1; }
completed() { [ -f "$1" ] && grep -q '^status = "completed"' "$1"; }
for model in gemma qwen; do
    manifest="sources/$model-development-long-v1.toml"
    completed "$manifest" && { echo "Already completed: $manifest"; continue; }
    resume=(); [ -d "$DATA/experiments/development-long-v1/runs/$model" ] && resume=(--resume)
    julia --project=. scripts/run_development_long_v1.jl "$DATA" "$CONFIG" "$model" "${resume[@]}"
    completed "$manifest" || { echo "Stopped: $manifest not completed"; exit 1; }
done
