#!/usr/bin/env bash
# tests/test-collect-results.sh — Unit tests for scripts/collect-results.sh
set -euo pipefail

###############################################################################
# Test harness
###############################################################################
PASS_COUNT=0
FAIL_COUNT=0
RESULTS_DIR="/tmp/teams-ollama-test-results"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COLLECT_SCRIPT="$SCRIPT_DIR/scripts/collect-results.sh"

# Clean up test artifacts on exit
cleanup() {
  rm -rf "$RESULTS_DIR"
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

###############################################################################
# Helpers
###############################################################################
setup() {
  rm -rf "$RESULTS_DIR"
  mkdir -p "$RESULTS_DIR"
}

###############################################################################
# Tests
###############################################################################

echo "=== Test 1: Successful result collection ==="
setup
TASK_DIR="$RESULTS_DIR/20260301-120000-code-review"
mkdir -p "$TASK_DIR"

# Create a fake result.md
cat > "$TASK_DIR/result.md" <<'EOF'
# Code Review Results

Found 2 security issues in auth.ts

1. SQL injection vulnerability on line 42
2. Missing input validation on line 87
EOF

# Create a fake meta.json with status: success
cat > "$TASK_DIR/meta.json" <<'EOF'
{
  "status": "completed",
  "model": "qwen2.5-coder:14b",
  "duration_seconds": 45,
  "exit_code": 0,
  "fallback_used": false,
  "completed_at": "2026-03-01T12:00:45Z"
}
EOF

output=$("$COLLECT_SCRIPT" "$TASK_DIR" 2>&1)
exit_code=0
"$COLLECT_SCRIPT" "$TASK_DIR" > /dev/null 2>&1 || exit_code=$?

assert_eq "exit code is 0 on success" "0" "$exit_code"
assert_contains "output contains security issues" "security issues" "$output"
assert_contains "output contains completed" "completed" "$output"

echo ""
echo "=== Test 2: Failed result collection ==="
setup
TASK_DIR="$RESULTS_DIR/20260301-120100-testing"
mkdir -p "$TASK_DIR"

# Create meta.json with status: failed
cat > "$TASK_DIR/meta.json" <<'EOF'
{
  "status": "failed",
  "model": "qwen2.5-coder:7b",
  "duration_seconds": 120,
  "exit_code": 124,
  "fallback_used": false,
  "error": "timeout"
}
EOF

# Create a stderr.log for the failure
cat > "$TASK_DIR/stderr.log" <<'EOF'
[2026-03-01 12:01:00] Starting task...
[2026-03-01 12:03:00] Error: Process timed out after 120 seconds
timeout
EOF

output=$("$COLLECT_SCRIPT" "$TASK_DIR" 2>&1 || true)
exit_code=0
"$COLLECT_SCRIPT" "$TASK_DIR" > /dev/null 2>&1 || exit_code=$?

assert_eq "exit code is non-zero on failure" "1" "$exit_code"
assert_contains "output contains failed" "failed" "$output"

echo ""
echo "=== Test 3: Missing directory ==="
setup
output=$("$COLLECT_SCRIPT" "$RESULTS_DIR/nonexistent-dir" 2>&1 || true)
exit_code=0
"$COLLECT_SCRIPT" "$RESULTS_DIR/nonexistent-dir" > /dev/null 2>&1 || exit_code=$?

assert_eq "exit code is non-zero for missing dir" "1" "$exit_code"
assert_contains "output contains not found" "not found" "$output"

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
