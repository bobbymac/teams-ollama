#!/usr/bin/env bash
# tests/test-spawn-qwen.sh — Unit tests for scripts/spawn-qwen.sh
set -euo pipefail

###############################################################################
# Test harness
###############################################################################
PASS_COUNT=0
FAIL_COUNT=0
RESULTS_DIR="/tmp/teams-ollama-test-results"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SPAWN_SCRIPT="$SCRIPT_DIR/scripts/spawn-qwen.sh"

# Clean up test artifacts on exit
cleanup() {
  rm -rf "$RESULTS_DIR"
  rm -f /tmp/teams-ollama-test-prompt-*.txt
}
trap cleanup EXIT

assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    echo "  PASS: $label"
    PASS_COUNT=$((PASS_COUNT + 1))
  else
    echo "  FAIL: $label"
    echo "    expected: $expected"
    echo "    actual:   $actual"
    FAIL_COUNT=$((FAIL_COUNT + 1))
  fi
}

assert_contains() {
  local label="$1" needle="$2" haystack="$3"
  if echo "$haystack" | grep -qF "$needle"; then
    echo "  PASS: $label"
    PASS_COUNT=$((PASS_COUNT + 1))
  else
    echo "  FAIL: $label"
    echo "    expected to contain: $needle"
    echo "    actual output:       $haystack"
    FAIL_COUNT=$((FAIL_COUNT + 1))
  fi
}

assert_file_exists() {
  local label="$1" filepath="$2"
  if [[ -f "$filepath" ]]; then
    echo "  PASS: $label"
    PASS_COUNT=$((PASS_COUNT + 1))
  else
    echo "  FAIL: $label (file not found: $filepath)"
    FAIL_COUNT=$((FAIL_COUNT + 1))
  fi
}

###############################################################################
# Helpers
###############################################################################
setup() {
  rm -rf "$RESULTS_DIR"
  mkdir -p "$RESULTS_DIR"
}

make_prompt_file() {
  local f="/tmp/teams-ollama-test-prompt-$$.txt"
  echo "Test prompt: review this code" > "$f"
  echo "$f"
}

###############################################################################
# Tests
###############################################################################

echo "=== Test 1: Missing arguments shows usage and exits non-zero ==="
setup
output=$("$SPAWN_SCRIPT" 2>&1 || true)
exit_code=0
"$SPAWN_SCRIPT" > /dev/null 2>&1 || exit_code=$?
assert_eq "exit code is non-zero" "1" "$exit_code"
assert_contains "output contains usage" "Usage:" "$output"

echo ""
echo "=== Test 2: Invalid task type exits with error ==="
setup
PROMPT_FILE=$(make_prompt_file)
output=$("$SPAWN_SCRIPT" "invalid-task" "$PROMPT_FILE" --dry-run 2>&1 || true)
exit_code=0
"$SPAWN_SCRIPT" "invalid-task" "$PROMPT_FILE" --dry-run > /dev/null 2>&1 || exit_code=$?
assert_eq "exit code is non-zero" "1" "$exit_code"
assert_contains "output contains Unknown task type" "Unknown task type" "$output"

echo ""
echo "=== Test 3: Dry run with code-review creates correct structure ==="
setup
PROMPT_FILE=$(make_prompt_file)
output=$("$SPAWN_SCRIPT" "code-review" "$PROMPT_FILE" --results-dir "$RESULTS_DIR" --dry-run 2>&1)
# Find the created task directory
TASK_DIR=$(find "$RESULTS_DIR" -maxdepth 1 -type d -name '*-code-review' | head -1)
assert_file_exists "task directory created" "$TASK_DIR/task.json"
# Verify model in task.json
model=$(grep -o '"model":[[:space:]]*"[^"]*"' "$TASK_DIR/task.json" | sed 's/.*"model":[[:space:]]*"\([^"]*\)"/\1/')
assert_eq "model is qwen2.5-coder:14b for code-review" "qwen2.5-coder:14b" "$model"

echo ""
echo "=== Test 4: Dry run with testing resolves to 7b model ==="
setup
PROMPT_FILE=$(make_prompt_file)
output=$("$SPAWN_SCRIPT" "testing" "$PROMPT_FILE" --results-dir "$RESULTS_DIR" --dry-run 2>&1)
TASK_DIR=$(find "$RESULTS_DIR" -maxdepth 1 -type d -name '*-testing' | head -1)
assert_file_exists "task directory created" "$TASK_DIR/task.json"
model=$(grep -o '"model":[[:space:]]*"[^"]*"' "$TASK_DIR/task.json" | sed 's/.*"model":[[:space:]]*"\([^"]*\)"/\1/')
assert_eq "model is qwen2.5-coder:7b for testing" "qwen2.5-coder:7b" "$model"

###############################################################################
# Summary
###############################################################################
echo ""
echo "==============================="
echo "Results: $PASS_COUNT passed, $FAIL_COUNT failed"
echo "==============================="

if [[ $FAIL_COUNT -gt 0 ]]; then
  exit 1
fi
