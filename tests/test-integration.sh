#!/usr/bin/env bash
# tests/test-integration.sh — Integration test for full plugin structure and end-to-end dry-run
set -euo pipefail

###############################################################################
# Test harness
###############################################################################
PASS_COUNT=0
FAIL_COUNT=0
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INTEGRATION_RESULTS_DIR="/tmp/teams-ollama-integration-test"

# Clean up test artifacts on exit
cleanup() {
  rm -rf "$INTEGRATION_RESULTS_DIR"
  rm -f /tmp/teams-ollama-integration-prompt-*.txt
}
trap cleanup EXIT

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
# Section 1: Plugin Structure — file existence checks
###############################################################################

echo "=== Section 1: Plugin Structure ==="
assert_file_exists ".claude-plugin/plugin.json exists" "$SCRIPT_DIR/.claude-plugin/plugin.json"
assert_file_exists "config/models.yaml exists"         "$SCRIPT_DIR/config/models.yaml"
assert_file_exists "scripts/spawn-qwen.sh exists"      "$SCRIPT_DIR/scripts/spawn-qwen.sh"
assert_file_exists "scripts/collect-results.sh exists"  "$SCRIPT_DIR/scripts/collect-results.sh"
assert_file_exists "hooks/hooks.json exists"            "$SCRIPT_DIR/hooks/hooks.json"
assert_file_exists "hooks/scripts/ollama-health-check.sh exists" "$SCRIPT_DIR/hooks/scripts/ollama-health-check.sh"

###############################################################################
# Section 2: Agent Definitions — file existence checks
###############################################################################

echo ""
echo "=== Section 2: Agent Definitions ==="
assert_file_exists "agents/qwen-coder.md exists"    "$SCRIPT_DIR/agents/qwen-coder.md"
assert_file_exists "agents/qwen-reviewer.md exists"  "$SCRIPT_DIR/agents/qwen-reviewer.md"
assert_file_exists "agents/qwen-tester.md exists"    "$SCRIPT_DIR/agents/qwen-tester.md"
assert_file_exists "agents/qwen-explorer.md exists"  "$SCRIPT_DIR/agents/qwen-explorer.md"

###############################################################################
# Section 3: Skills — file existence checks
###############################################################################

echo ""
echo "=== Section 3: Skills ==="
assert_file_exists "skills/qwen-delegate/SKILL.md exists" "$SCRIPT_DIR/skills/qwen-delegate/SKILL.md"

###############################################################################
# Section 4: End-to-End Dry Run
###############################################################################

echo ""
echo "=== Section 4: End-to-End Dry Run ==="

# Clean up any previous integration test artifacts
rm -rf "$INTEGRATION_RESULTS_DIR"
mkdir -p "$INTEGRATION_RESULTS_DIR"

# Step 1: Create a temp prompt file with some content
PROMPT_FILE="/tmp/teams-ollama-integration-prompt-$$.txt"
cat > "$PROMPT_FILE" <<'EOF'
Review the following code for security issues:

function login(user, pass) {
  const query = "SELECT * FROM users WHERE name='" + user + "'";
  return db.query(query);
}
EOF

# Step 2: Run spawn-qwen.sh in dry-run mode
SPAWN_SCRIPT="$SCRIPT_DIR/scripts/spawn-qwen.sh"
output=$("$SPAWN_SCRIPT" "code-review" "$PROMPT_FILE" --results-dir "$INTEGRATION_RESULTS_DIR" --dry-run 2>&1)

# Step 3: Extract the task_dir from spawn output ("Task created: <path>")
task_dir=$(echo "$output" | grep 'Task created:' | sed 's/^Task created: //')

# Step 4: Verify task.json was created
assert_file_exists "task.json was created in task dir" "$task_dir/task.json"

# Step 5: Verify output contains "DRY RUN" (case-insensitive check via fold)
output_upper=$(echo "$output" | tr '[:lower:]' '[:upper:]')
assert_contains "output contains DRY RUN" "DRY RUN" "$output_upper"

# Step 6: Add a fake result.md and meta.json to simulate a completed task
cat > "$task_dir/result.md" <<'RESULTEOF'
# Code Review Results

Found 1 critical security issue:

1. **SQL Injection** on line 3 — user input is concatenated directly into the SQL query.
   Fix: Use parameterized queries instead.
RESULTEOF

cat > "$task_dir/meta.json" <<'METAEOF'
{
  "status": "completed",
  "model": "qwen2.5-coder:14b",
  "duration_seconds": 12,
  "exit_code": 0,
  "fallback_used": false,
  "completed_at": "2026-03-01T12:00:12Z"
}
METAEOF

# Step 7: Run collect-results.sh on the task directory
COLLECT_SCRIPT="$SCRIPT_DIR/scripts/collect-results.sh"
collect_output=$("$COLLECT_SCRIPT" "$task_dir" 2>&1)
collect_exit_code=0
"$COLLECT_SCRIPT" "$task_dir" > /dev/null 2>&1 || collect_exit_code=$?

# Step 8: Verify the result is collected
assert_eq "collect-results.sh exits 0" "0" "$collect_exit_code"
assert_contains "collected output contains SQL Injection" "SQL Injection" "$collect_output"
assert_contains "collected output contains completed" "completed" "$collect_output"

###############################################################################
# Summary
###############################################################################
echo ""
echo "==============================="
echo "Integration Results: $PASS_COUNT passed, $FAIL_COUNT failed"
echo "==============================="

if [[ $FAIL_COUNT -gt 0 ]]; then
  exit 1
fi
