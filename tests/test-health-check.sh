#!/usr/bin/env bash
# tests/test-health-check.sh — Unit tests for hooks/scripts/ollama-health-check.sh
set -euo pipefail

###############################################################################
# Test harness
###############################################################################
PASS_COUNT=0
FAIL_COUNT=0
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK_SCRIPT="$SCRIPT_DIR/hooks/scripts/ollama-health-check.sh"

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

assert_not_empty() {
  local label="$1" value="$2"
  if [[ -n "$value" ]]; then
    echo "  PASS: $label"
    PASS_COUNT=$((PASS_COUNT + 1))
  else
    echo "  FAIL: $label (output was empty)"
    FAIL_COUNT=$((FAIL_COUNT + 1))
  fi
}

###############################################################################
# Tests
###############################################################################

echo "=== Test 1: Hook script exists and is executable ==="
if [[ -x "$HOOK_SCRIPT" ]]; then
  echo "  PASS: hook script is executable"
  PASS_COUNT=$((PASS_COUNT + 1))
else
  echo "  FAIL: hook script not found or not executable at $HOOK_SCRIPT"
  FAIL_COUNT=$((FAIL_COUNT + 1))
fi

echo ""
echo "=== Test 2: Hook produces output with CLAUDE_PLUGIN_ROOT set ==="
export CLAUDE_PLUGIN_ROOT="$SCRIPT_DIR"
# Pipe a SessionStart JSON event via stdin (hook may or may not read it)
SESSION_EVENT='{"type":"SessionStart","session_id":"test-123"}'
output=$(echo "$SESSION_EVENT" | bash "$HOOK_SCRIPT" 2>&1 || true)
assert_not_empty "hook produces output (warning or success)" "$output"

echo ""
echo "=== Test 3: Hook exits with code 0 (non-blocking) ==="
exit_code=0
echo "$SESSION_EVENT" | bash "$HOOK_SCRIPT" > /dev/null 2>&1 || exit_code=$?
assert_eq "exit code is 0 (non-blocking)" "0" "$exit_code"

echo ""
echo "=== Test 4: Output mentions Ollama status ==="
# Whether Ollama is up or down, output should reference it
assert_contains "output mentions ollama" "ollama" "$(echo "$output" | tr '[:upper:]' '[:lower:]')"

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
