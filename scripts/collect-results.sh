#!/usr/bin/env bash
# scripts/collect-results.sh — Collect and display results from a spawned task
set -euo pipefail

###############################################################################
# Usage
###############################################################################
usage() {
  cat <<'EOF'
Usage: collect-results.sh <task-dir>

Collect and display results from a task spawned by spawn-qwen.sh.

Arguments:
  task-dir    Path to the task result directory

The task directory should contain:
  meta.json     Task metadata (status, model, duration, etc.)
  result.md     Task output (on success)
  stderr.log    Error output (on failure, optional)
EOF
  exit 1
}

###############################################################################
# JSON helpers (no jq dependency)
###############################################################################
json_get() {
  # Extract a string value for a given key from a JSON file
  # Usage: json_get <file> <key>
  local file="$1" key="$2"
  grep -o "\"${key}\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" "$file" \
    | head -1 \
    | sed "s/\"${key}\"[[:space:]]*:[[:space:]]*\"//" \
    | sed 's/"$//'
}

json_get_raw() {
  # Extract a raw (non-string) value for a given key from a JSON file
  # Usage: json_get_raw <file> <key>
  local file="$1" key="$2"
  grep -o "\"${key}\"[[:space:]]*:[[:space:]]*[^,}]*" "$file" \
    | head -1 \
    | sed "s/\"${key}\"[[:space:]]*:[[:space:]]*//" \
    | sed 's/[[:space:]]*$//'
}

###############################################################################
# Main
###############################################################################
main() {
  # --- Parse arguments ---
  if [[ $# -lt 1 ]]; then
    usage
  fi

  local task_dir="$1"

  # --- Validate directory exists ---
  if [[ ! -d "$task_dir" ]]; then
    echo "Error: Task directory not found: $task_dir" >&2
    exit 1
  fi

  # --- Validate meta.json exists ---
  local meta_file="$task_dir/meta.json"
  if [[ ! -f "$meta_file" ]]; then
    echo "Error: meta.json not found in: $task_dir" >&2
    exit 1
  fi

  # --- Read metadata ---
  local status model fallback_used duration exit_code
  status=$(json_get "$meta_file" "status")
  model=$(json_get "$meta_file" "model")
  fallback_used=$(json_get_raw "$meta_file" "fallback_used")
  duration=$(json_get_raw "$meta_file" "duration_seconds")
  exit_code=$(json_get_raw "$meta_file" "exit_code")

  # --- Handle based on status ---
  case "$status" in
    success|completed|dry-run)
      # Print status line
      echo "Status: $status"
      echo "Model: $model"
      if [[ "$fallback_used" == "true" ]]; then
        echo "Fallback: used"
      fi
      if [[ -n "$duration" ]]; then
        echo "Duration: ${duration}s"
      fi

      # Print result.md content if it exists
      local result_file="$task_dir/result.md"
      if [[ -f "$result_file" ]]; then
        echo ""
        echo "--- Result ---"
        cat "$result_file"
      fi

      exit 0
      ;;

    running)
      echo "Status: running"
      echo "Model: $model"
      echo "Task is still running. Check back later."
      exit 0
      ;;

    failed)
      echo "Status: failed" >&2
      echo "Model: $model" >&2
      if [[ -n "$exit_code" ]]; then
        echo "Exit code: $exit_code" >&2
      fi

      # Print error field if present
      local error
      error=$(json_get "$meta_file" "error" 2>/dev/null || true)
      if [[ -n "$error" ]]; then
        echo "Error: $error" >&2
      fi

      # Print tail of stderr.log if it exists
      local stderr_file="$task_dir/stderr.log"
      if [[ -f "$stderr_file" ]]; then
        echo "" >&2
        echo "--- stderr (last 20 lines) ---" >&2
        tail -20 "$stderr_file" >&2
      fi

      exit 1
      ;;

    *)
      echo "Error: Unknown status '$status' in meta.json" >&2
      exit 1
      ;;
  esac
}

main "$@"
