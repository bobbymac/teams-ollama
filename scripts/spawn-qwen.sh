#!/usr/bin/env bash
# scripts/spawn-qwen.sh — Core engine: spawn a Qwen model via Ollama for a task
set -euo pipefail

###############################################################################
# Constants
###############################################################################
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CONFIG_FILE="$PROJECT_ROOT/config/models.yaml"
VALID_TASK_TYPES=("code-generation" "code-review" "testing" "file-exploration")

###############################################################################
# Usage
###############################################################################
usage() {
  cat <<'EOF'
Usage: spawn-qwen.sh <task-type> <prompt-file> [OPTIONS]

Spawn a Qwen model via Ollama to perform a delegated task.

Task types:
  code-generation   Writing new code, boilerplate, functions
  code-review       Analyzing code for bugs, security, quality
  testing           Generating test cases and test analysis
  file-exploration  Searching, reading, summarizing files

Options:
  --timeout N        Override default timeout in seconds
  --results-dir DIR  Directory for task output (default: ./results)
  --dry-run          Create task structure without spawning child process

Environment:
  OLLAMA_HOST        Override Ollama host from config
EOF
  exit 1
}

###############################################################################
# Config parsing (grep/sed, no yq dependency)
###############################################################################
config_get_host() {
  local host
  # Match "  host: <value>" — use first colon-space after the key
  host=$(grep -A1 '^ollama:' "$CONFIG_FILE" | grep '^\s*host:' | sed 's/^[[:space:]]*host:[[:space:]]*//' | sed 's/[[:space:]]*$//')
  echo "${OLLAMA_HOST:-$host}"
}

config_get_task_section() {
  # Extract lines belonging to a task type section (4-space indented properties)
  local task_type="$1"
  # Print from "  <task_type>:" until the next line at 2-space indent (next sibling section) or blank line
  awk -v task="  ${task_type}:" '
    $0 == task { found=1; next }
    found && /^    / { print; next }
    found { exit }
  ' "$CONFIG_FILE"
}

config_get_model() {
  local task_type="$1"
  config_get_task_section "$task_type" \
    | grep '^\s*model:' | head -1 \
    | sed 's/^[[:space:]]*model:[[:space:]]*//' | sed 's/[[:space:]]*$//'
}

config_get_timeout() {
  local task_type="$1"
  config_get_task_section "$task_type" \
    | grep '^\s*timeout:' | head -1 \
    | sed 's/^[[:space:]]*timeout:[[:space:]]*//' | sed 's/[[:space:]]*$//'
}

config_get_max_parallel() {
  grep '^max_parallel:' "$CONFIG_FILE" | sed 's/^max_parallel:[[:space:]]*//' | sed 's/[[:space:]]*$//'
}

config_get_fallback_enabled() {
  awk '/^fallback:/{found=1; next} found && /^  /{print; next} found{exit}' "$CONFIG_FILE" \
    | grep '^\s*enabled:' | head -1 \
    | sed 's/^[[:space:]]*enabled:[[:space:]]*//' | sed 's/[[:space:]]*$//'
}

config_get_fallback_model() {
  awk '/^fallback:/{found=1; next} found && /^  /{print; next} found{exit}' "$CONFIG_FILE" \
    | grep '^\s*model:' | head -1 \
    | sed 's/^[[:space:]]*model:[[:space:]]*//' | sed 's/[[:space:]]*$//'
}

config_get_allowed_tools() {
  # Extract tools listed under allowed_tools: as a comma-separated string
  awk '/^allowed_tools:/{found=1; next} found && /^[[:space:]]*-/{print; next} found{exit}' "$CONFIG_FILE" \
    | sed 's/^[[:space:]]*-[[:space:]]*//' | sed 's/[[:space:]]*$//' \
    | paste -sd ',' -
}

###############################################################################
# Validation
###############################################################################
validate_task_type() {
  local task_type="$1"
  for valid in "${VALID_TASK_TYPES[@]}"; do
    if [[ "$task_type" == "$valid" ]]; then
      return 0
    fi
  done
  echo "Error: Unknown task type: $task_type" >&2
  echo "Valid types: ${VALID_TASK_TYPES[*]}" >&2
  exit 1
}

###############################################################################
# Health check
###############################################################################
health_check_ollama() {
  local host="$1"
  local url="${host}/api/tags"
  if ! curl -sf --max-time 5 "$url" > /dev/null 2>&1; then
    echo "Error: Ollama is not reachable at $host" >&2
    echo "Ensure Ollama is running: ollama serve" >&2
    exit 1
  fi
}

###############################################################################
# Concurrency check
###############################################################################
check_concurrency() {
  local results_dir="$1" max_parallel="$2"
  # Count directories that have a meta.json with status "running"
  local running=0
  if [[ -d "$results_dir" ]]; then
    running=$(find "$results_dir" -maxdepth 2 -name 'meta.json' -exec grep -l '"status": "running"' {} \; 2>/dev/null | wc -l)
  fi
  if [[ "$running" -ge "$max_parallel" ]]; then
    echo "Error: Max parallel tasks ($max_parallel) reached. $running task(s) running." >&2
    exit 1
  fi
}

###############################################################################
# JSON helpers (no jq dependency)
###############################################################################
json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\t'/\\t}"
  echo "$s"
}

write_task_json() {
  local filepath="$1" task_type="$2" model="$3" prompt_file="$4" timeout="$5" host="$6" allowed_tools="$7" fallback_model="$8"
  local prompt_content
  prompt_content=$(json_escape "$(cat "$prompt_file")")

  cat > "$filepath" <<JSONEOF
{
  "task_type": "$task_type",
  "model": "$model",
  "prompt_file": "$prompt_file",
  "prompt": "$prompt_content",
  "timeout": $timeout,
  "host": "$host",
  "allowed_tools": "$allowed_tools",
  "fallback_model": "$fallback_model",
  "created_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
JSONEOF
}

write_meta_json() {
  local filepath="$1" status="$2" model="$3" duration="$4" exit_code="$5" fallback_used="$6"
  cat > "$filepath" <<JSONEOF
{
  "status": "$status",
  "model": "$model",
  "duration_seconds": $duration,
  "exit_code": $exit_code,
  "fallback_used": $fallback_used,
  "completed_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
JSONEOF
}

###############################################################################
# Main
###############################################################################
main() {
  # --- Parse arguments ---
  if [[ $# -lt 1 ]]; then
    usage
  fi

  local task_type="${1:-}"
  local prompt_file="${2:-}"
  shift 2 2>/dev/null || {
    usage
  }

  local timeout_override=""
  local results_dir="$PROJECT_ROOT/results"
  local dry_run=false

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --timeout)
        timeout_override="$2"
        shift 2
        ;;
      --results-dir)
        results_dir="$2"
        shift 2
        ;;
      --dry-run)
        dry_run=true
        shift
        ;;
      *)
        echo "Error: Unknown option: $1" >&2
        usage
        ;;
    esac
  done

  # --- Validate ---
  validate_task_type "$task_type"

  if [[ ! -f "$prompt_file" ]]; then
    echo "Error: Prompt file not found: $prompt_file" >&2
    exit 1
  fi

  if [[ ! -f "$CONFIG_FILE" ]]; then
    echo "Error: Config file not found: $CONFIG_FILE" >&2
    exit 1
  fi

  # --- Resolve config ---
  local model host timeout max_parallel fallback_enabled fallback_model allowed_tools
  model=$(config_get_model "$task_type")
  host=$(config_get_host)
  timeout=$(config_get_timeout "$task_type")
  max_parallel=$(config_get_max_parallel)
  fallback_enabled=$(config_get_fallback_enabled)
  fallback_model=$(config_get_fallback_model)
  allowed_tools=$(config_get_allowed_tools)

  # Apply timeout override
  if [[ -n "$timeout_override" ]]; then
    timeout="$timeout_override"
  fi

  # --- Health check (skip in dry-run) ---
  if [[ "$dry_run" == false ]]; then
    health_check_ollama "$host"
    check_concurrency "$results_dir" "$max_parallel"
  fi

  # --- Create output directory ---
  local timestamp
  timestamp=$(date +%Y%m%d-%H%M%S)
  local task_dir="$results_dir/${timestamp}-${task_type}"
  mkdir -p "$task_dir"

  # --- Write task.json ---
  write_task_json "$task_dir/task.json" "$task_type" "$model" "$prompt_file" "$timeout" "$host" "$allowed_tools" "$fallback_model"

  echo "Task created: $task_dir"

  # --- Dry run: stop here ---
  if [[ "$dry_run" == true ]]; then
    write_meta_json "$task_dir/meta.json" "dry-run" "$model" 0 0 false
    echo "Dry run complete. No child process spawned."
    return 0
  fi

  # --- Real run: spawn claude with Ollama env vars ---
  local start_time exit_code duration
  start_time=$(date +%s)

  # Write initial running meta
  write_meta_json "$task_dir/meta.json" "running" "$model" 0 -1 false

  exit_code=0
  env \
    ANTHROPIC_BASE_URL="$host" \
    ANTHROPIC_AUTH_TOKEN="ollama" \
    ANTHROPIC_API_KEY="" \
    timeout "$timeout" \
    claude -p "$(cat "$prompt_file")" \
      --model "$model" \
      --allowedTools "$allowed_tools" \
      > "$task_dir/result.md" 2>"$task_dir/stderr.log" \
    || exit_code=$?

  local end_time
  end_time=$(date +%s)
  duration=$((end_time - start_time))

  # --- Handle success ---
  if [[ $exit_code -eq 0 ]]; then
    write_meta_json "$task_dir/meta.json" "success" "$model" "$duration" 0 false
    echo "Task completed successfully in ${duration}s"
    return 0
  fi

  # --- Handle failure: try fallback ---
  echo "Primary model failed (exit code $exit_code)." >&2

  if [[ "$fallback_enabled" == "true" ]]; then
    echo "Retrying with fallback model: $fallback_model" >&2
    local fb_exit_code=0
    local fb_start_time
    fb_start_time=$(date +%s)

    timeout "$timeout" \
      claude -p "$(cat "$prompt_file")" \
        --model "$fallback_model" \
        --allowedTools "$allowed_tools" \
        > "$task_dir/result.md" 2>>"$task_dir/stderr.log" \
      || fb_exit_code=$?

    local fb_end_time
    fb_end_time=$(date +%s)
    duration=$(( (fb_end_time - fb_start_time) + (end_time - start_time) ))

    if [[ $fb_exit_code -eq 0 ]]; then
      write_meta_json "$task_dir/meta.json" "success" "$fallback_model" "$duration" 0 true
      echo "Fallback succeeded in ${duration}s (total)"
      return 0
    else
      write_meta_json "$task_dir/meta.json" "failed" "$fallback_model" "$duration" "$fb_exit_code" true
      echo "Fallback also failed (exit code $fb_exit_code)." >&2
      return "$fb_exit_code"
    fi
  else
    write_meta_json "$task_dir/meta.json" "failed" "$model" "$duration" "$exit_code" false
    echo "Fallback disabled. Task failed." >&2
    return "$exit_code"
  fi
}

main "$@"
