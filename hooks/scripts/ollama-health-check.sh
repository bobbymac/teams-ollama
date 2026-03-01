#!/usr/bin/env bash
# hooks/scripts/ollama-health-check.sh — SessionStart hook
# Checks Ollama availability and model readiness. Non-blocking (warnings only).
set -uo pipefail

###############################################################################
# Resolve config
###############################################################################
PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
CONFIG_FILE="$PLUGIN_ROOT/config/models.yaml"

if [[ ! -f "$CONFIG_FILE" ]]; then
  echo "[teams-ollama] Warning: config/models.yaml not found at $CONFIG_FILE"
  exit 0
fi

###############################################################################
# Parse Ollama host from config (simple grep — avoids yq dependency)
###############################################################################
OLLAMA_HOST=$(grep -E '^\s*host:' "$CONFIG_FILE" | head -1 | sed 's/^[[:space:]]*host:[[:space:]]*//' | tr -d '"'"'" | xargs)
OLLAMA_HOST="${OLLAMA_HOST:-http://localhost:11434}"

###############################################################################
# Check Ollama connectivity
###############################################################################
TAGS_RESPONSE=$(curl -s --connect-timeout 3 --max-time 5 "${OLLAMA_HOST}/api/tags" 2>/dev/null || true)

if [[ -z "$TAGS_RESPONSE" ]]; then
  echo "[teams-ollama] Ollama not running at ${OLLAMA_HOST}. Qwen delegation unavailable — Claude fallback only. Start with: ollama serve"
  exit 0
fi

echo "[teams-ollama] Ollama is running at ${OLLAMA_HOST}"

###############################################################################
# Parse configured model names from config (unique list)
###############################################################################
# Models appear as lines like:    model: qwen2.5-coder:14b (4-space indent under models section)
# Filter for deeply-indented model lines (skip fallback section) that look like Ollama models
CONFIGURED_MODELS=$(grep -E '^\s{4,}model:\s' "$CONFIG_FILE" \
  | sed 's/^[[:space:]]*model:[[:space:]]*//' \
  | tr -d '"'"'" \
  | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' \
  | sort -u)

if [[ -z "$CONFIGURED_MODELS" ]]; then
  echo "[teams-ollama] No models configured — skipping model check"
  exit 0
fi

###############################################################################
# Check each model against /api/tags response
###############################################################################
MISSING=0
while IFS= read -r model_name; do
  [[ -z "$model_name" ]] && continue
  # /api/tags returns JSON with "name" fields — simple substring check
  if echo "$TAGS_RESPONSE" | grep -qF "\"$model_name\""; then
    echo "[teams-ollama] Model $model_name — available"
  else
    echo "[teams-ollama] Model $model_name not found. Run: ollama pull $model_name"
    MISSING=$((MISSING + 1))
  fi
done <<< "$CONFIGURED_MODELS"

if [[ $MISSING -eq 0 ]]; then
  echo "[teams-ollama] All configured models are available"
fi

# Always exit 0 — this hook is advisory only
exit 0
