#!/bin/bash
cd "$(dirname "$0")"
exec > run_all_real.log 2>&1
echo "=== START $(date -u) ==="
run_one() {
  local cname="$1" model="$2"
  echo "--- $cname ($model) $(date -u) ---"
  LLM_BASE_URL=http://localhost:11434/v1 LLM_MODEL="$model" LLM_API_KEY=ollama \
    timeout 900 python3 run.py --config "configs/real-${cname}.yaml" \
    --out "results/base-${cname}.jsonl" 2>&1 | tail -8
  echo "EXIT=$?"
}
run_one qwen25-3b qwen2.5:3b
run_one qwen25-7b qwen2.5:7b
run_one qwen3-8b qwen3:8b
echo "=== ALL DONE $(date -u) ==="
ls -la results/
