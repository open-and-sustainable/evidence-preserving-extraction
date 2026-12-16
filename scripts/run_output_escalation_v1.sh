#!/usr/bin/env bash
# output-escalation-v1: the escalation pass of output-policy-v2 for the development answers that
# output-cap-check-v1 still cut off, Gemma then Qwen. Each step starts only if the previous one
# completed. Safe to rerun after a stop: a model's run resumes itself.
set -euo pipefail
cd "$(dirname "$0")/.."
DATA="${WEATHER_EXTREMES_DATA:-$HOME/data/weather-extremes-corpus}"
CONFIG=config/diagnostics/output-escalation-v1.toml
[ "$(nvidia-smi --query-gpu=index --format=csv,noheader | wc -l)" = 2 ] || { echo "Both GPUs must be visible"; exit 1; }
completed() { [ -f "$1" ] && grep -q '^status = "completed"' "$1"; }
for model in gemma qwen; do
    manifest="sources/$model-output-escalation-v1.toml"
    completed "$manifest" && { echo "Already completed: $manifest"; continue; }
    resume=(); [ -d "$DATA/experiments/output-escalation-v1/runs/$model" ] && resume=(--resume)
    julia --project=. scripts/run_output_escalation_v1.jl "$DATA" "$CONFIG" "$model" "${resume[@]}"
    completed "$manifest" || { echo "Stopped: $manifest not completed"; exit 1; }
done
