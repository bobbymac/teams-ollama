# Teams-Ollama Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Build a Claude Code plugin that delegates coding tasks to local Qwen models via Ollama child processes, with Claude as orchestrator.

**Architecture:** Main Claude session (Opus) spawns child `claude -p` processes with `ANTHROPIC_BASE_URL` pointed at local Ollama. Children run agentic loops on Qwen, write results to a structured output directory. Plugin provides agents, a delegation skill, config, and health-check hook.

**Tech Stack:** Bash scripts, YAML config (parsed with `yq`), Claude Code plugin system (markdown agents/skills, JSON hooks)

---

### Task 1: Plugin Scaffold

**Files:**
- Create: `.claude-plugin/plugin.json`
- Create: `config/models.yaml`

**Step 1: Create plugin manifest**

```json
{
  "name": "teams-ollama",
  "version": "0.1.0",
  "description": "Delegate coding tasks to local Qwen models via Ollama",
  "author": {
    "name": "bobbymac"
  }
}
```

Save to `.claude-plugin/plugin.json`

**Step 2: Create config file**

```yaml
ollama:
  host: http://localhost:11434
  auth_token: ollama

models:
  code-generation:
    model: qwen2.5-coder:14b
    description: "Writing new code, boilerplate, functions"
    timeout: 180
  code-review:
    model: qwen2.5-coder:14b
    description: "Analyzing code for bugs, security, quality"
    timeout: 120
  testing:
    model: qwen2.5-coder:7b
    description: "Generating test cases and test analysis"
    timeout: 120
  file-exploration:
    model: qwen2.5-coder:7b
    description: "Searching, reading, summarizing files"
    timeout: 90

max_parallel: 2

fallback:
  enabled: true
  model: haiku

allowed_tools:
  - Read
  - Write
  - Edit
  - Bash
  - Glob
  - Grep
```

Save to `config/models.yaml`

**Step 3: Create directory structure**

```bash
mkdir -p agents skills/qwen-delegate hooks/scripts scripts tests
```

**Step 4: Commit**

```bash
git add .claude-plugin/plugin.json config/models.yaml
git commit -m "feat: scaffold plugin manifest and config"
```

---

### Task 2: Core Script — spawn-qwen.sh

**Files:**
- Create: `scripts/spawn-qwen.sh`
- Create: `tests/test-spawn-qwen.sh`

**Step 1: Write the test script**

```bash
#!/bin/bash
# tests/test-spawn-qwen.sh
# Tests for spawn-qwen.sh argument parsing, config resolution, and output structure
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SPAWN="$SCRIPT_DIR/scripts/spawn-qwen.sh"
CONFIG="$SCRIPT_DIR/config/models.yaml"
RESULTS_DIR="/tmp/teams-ollama-test-results"

PASS=0
FAIL=0

assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    echo "  PASS: $label"
    ((PASS++))
  else
    echo "  FAIL: $label (expected '$expected', got '$actual')"
    ((FAIL++))
  fi
}

assert_file_exists() {
  local label="$1" path="$2"
  if [ -f "$path" ]; then
    echo "  PASS: $label"
    ((PASS++))
  else
    echo "  FAIL: $label (file not found: $path)"
    ((FAIL++))
  fi
}

cleanup() {
  rm -rf "$RESULTS_DIR"
  rm -f /tmp/qwen-test-prompt.md
}
trap cleanup EXIT

# --- Test: Missing arguments ---
echo "Test: Missing arguments exits with error"
output=$($SPAWN 2>&1 || true)
assert_eq "shows usage on no args" "1" "$(echo "$output" | grep -c 'Usage')"

# --- Test: Invalid task type ---
echo "Test: Invalid task type exits with error"
echo "test prompt" > /tmp/qwen-test-prompt.md
output=$($SPAWN invalid-type /tmp/qwen-test-prompt.md --results-dir "$RESULTS_DIR" --dry-run 2>&1 || true)
assert_eq "rejects invalid task type" "1" "$(echo "$output" | grep -c 'Unknown task type')"

# --- Test: Dry run creates output structure ---
echo "Test: Dry run creates correct output structure"
output=$($SPAWN code-review /tmp/qwen-test-prompt.md --results-dir "$RESULTS_DIR" --dry-run 2>&1)
TASK_DIR=$(echo "$output" | grep "task_dir:" | cut -d' ' -f2)
assert_file_exists "task.json created" "$TASK_DIR/task.json"
model=$(cat "$TASK_DIR/task.json" | grep -o '"model":"[^"]*"' | cut -d'"' -f4)
assert_eq "resolves correct model" "qwen2.5-coder:14b" "$model"

# --- Test: Dry run with testing task uses 7b model ---
echo "Test: Testing task resolves to 7b model"
cleanup
output=$($SPAWN testing /tmp/qwen-test-prompt.md --results-dir "$RESULTS_DIR" --dry-run 2>&1)
TASK_DIR=$(echo "$output" | grep "task_dir:" | cut -d' ' -f2)
model=$(cat "$TASK_DIR/task.json" | grep -o '"model":"[^"]*"' | cut -d'"' -f4)
assert_eq "testing uses 7b model" "qwen2.5-coder:7b" "$model"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] || exit 1
```

**Step 2: Run test to verify it fails**

Run: `bash tests/test-spawn-qwen.sh`
Expected: FAIL — spawn-qwen.sh doesn't exist yet

**Step 3: Write spawn-qwen.sh**

```bash
#!/bin/bash
# scripts/spawn-qwen.sh
# Spawns a child claude -p process pointed at local Ollama
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG_FILE="$SCRIPT_DIR/config/models.yaml"

# --- Defaults ---
TIMEOUT=120
RESULTS_DIR="$HOME/.claude/teams-ollama/results"
DRY_RUN=false

# --- Usage ---
usage() {
  echo "Usage: spawn-qwen.sh <task-type> <prompt-file> [options]"
  echo ""
  echo "Task types: code-generation, code-review, testing, file-exploration"
  echo ""
  echo "Options:"
  echo "  --timeout <seconds>    Override default timeout (default: from config or 120)"
  echo "  --results-dir <path>   Override results directory"
  echo "  --dry-run              Create task structure without spawning child process"
  exit 1
}

# --- Parse arguments ---
if [ $# -lt 2 ]; then
  usage
fi

TASK_TYPE="$1"
PROMPT_FILE="$2"
shift 2

while [ $# -gt 0 ]; do
  case "$1" in
    --timeout) TIMEOUT="$2"; shift 2 ;;
    --results-dir) RESULTS_DIR="$2"; shift 2 ;;
    --dry-run) DRY_RUN=true; shift ;;
    *) echo "Unknown option: $1"; usage ;;
  esac
done

# --- Resolve config (simple grep-based YAML parsing, no yq dependency) ---
resolve_model() {
  local task_type="$1"
  local in_block=false
  local model=""
  while IFS= read -r line; do
    if echo "$line" | grep -q "^  ${task_type}:"; then
      in_block=true
      continue
    fi
    if $in_block; then
      if echo "$line" | grep -q "^    model:"; then
        model=$(echo "$line" | sed 's/.*model: *//' | tr -d '"' | tr -d "'")
        echo "$model"
        return 0
      fi
      if echo "$line" | grep -q "^  [a-z]"; then
        break
      fi
    fi
  done < "$CONFIG_FILE"
  return 1
}

resolve_timeout() {
  local task_type="$1"
  local in_block=false
  while IFS= read -r line; do
    if echo "$line" | grep -q "^  ${task_type}:"; then
      in_block=true
      continue
    fi
    if $in_block; then
      if echo "$line" | grep -q "^    timeout:"; then
        echo "$line" | sed 's/.*timeout: *//'
        return 0
      fi
      if echo "$line" | grep -q "^  [a-z]"; then
        break
      fi
    fi
  done < "$CONFIG_FILE"
  return 1
}

resolve_host() {
  grep "host:" "$CONFIG_FILE" | head -1 | sed 's/.*host: *//' | tr -d '"' | tr -d "'"
}

resolve_fallback_model() {
  grep -A2 "^fallback:" "$CONFIG_FILE" | grep "model:" | sed 's/.*model: *//' | tr -d '"' | tr -d "'"
}

resolve_fallback_enabled() {
  grep -A2 "^fallback:" "$CONFIG_FILE" | grep "enabled:" | sed 's/.*enabled: *//' | tr -d ' '
}

resolve_allowed_tools() {
  local in_tools=false
  local tools=""
  while IFS= read -r line; do
    if echo "$line" | grep -q "^allowed_tools:"; then
      in_tools=true
      continue
    fi
    if $in_tools; then
      if echo "$line" | grep -q "^  - "; then
        tool=$(echo "$line" | sed 's/.*- //')
        if [ -n "$tools" ]; then
          tools="$tools,$tool"
        else
          tools="$tool"
        fi
      else
        break
      fi
    fi
  done < "$CONFIG_FILE"
  echo "$tools"
}

# --- Validate task type ---
MODEL=$(resolve_model "$TASK_TYPE") || {
  echo "Unknown task type: $TASK_TYPE" >&2
  echo "Valid types: code-generation, code-review, testing, file-exploration" >&2
  exit 1
}

# --- Resolve settings ---
CONFIG_TIMEOUT=$(resolve_timeout "$TASK_TYPE" || echo "")
if [ -n "$CONFIG_TIMEOUT" ] && [ "$TIMEOUT" -eq 120 ]; then
  TIMEOUT="$CONFIG_TIMEOUT"
fi

OLLAMA_HOST=$(resolve_host)
ALLOWED_TOOLS=$(resolve_allowed_tools)

# --- Check Ollama health (skip in dry-run) ---
if ! $DRY_RUN; then
  if ! curl -s --max-time 3 "${OLLAMA_HOST}/api/tags" > /dev/null 2>&1; then
    echo "ERROR: Ollama not reachable at $OLLAMA_HOST" >&2
    exit 2
  fi
fi

# --- Check concurrency ---
check_concurrency() {
  local max_parallel
  max_parallel=$(grep "^max_parallel:" "$CONFIG_FILE" | sed 's/.*: *//')
  local running
  running=$(find "$RESULTS_DIR" -name "meta.json" -newer "$RESULTS_DIR" 2>/dev/null | \
    xargs grep -l '"status":"running"' 2>/dev/null | wc -l)
  if [ "$running" -ge "$max_parallel" ]; then
    echo "ERROR: Max parallel limit ($max_parallel) reached. $running tasks running." >&2
    exit 3
  fi
}

if ! $DRY_RUN; then
  mkdir -p "$RESULTS_DIR"
  check_concurrency
fi

# --- Create output directory ---
TIMESTAMP=$(date +%Y-%m-%dT%H-%M-%S)
TASK_ID="${TIMESTAMP}-${TASK_TYPE}"
TASK_DIR="$RESULTS_DIR/$TASK_ID"
mkdir -p "$TASK_DIR"

# --- Write task.json ---
PROMPT_CONTENT=$(cat "$PROMPT_FILE")
cat > "$TASK_DIR/task.json" << TASKEOF
{"task_type":"$TASK_TYPE","model":"$MODEL","timeout":$TIMEOUT,"timestamp":"$TIMESTAMP","prompt_file":"$PROMPT_FILE","prompt":"$(echo "$PROMPT_CONTENT" | sed 's/"/\\"/g' | tr '\n' ' ')"}
TASKEOF

echo "task_dir: $TASK_DIR"

# --- Dry run stops here ---
if $DRY_RUN; then
  echo "DRY RUN: Would spawn claude -p with model=$MODEL timeout=$TIMEOUT"
  exit 0
fi

# --- Write initial meta.json ---
cat > "$TASK_DIR/meta.json" << METAEOF
{"status":"running","model":"$MODEL","start_time":"$TIMESTAMP","fallback_used":false}
METAEOF

# --- Spawn child process ---
START_SECONDS=$(date +%s)

set +e
timeout "$TIMEOUT" env \
  ANTHROPIC_BASE_URL="$OLLAMA_HOST" \
  ANTHROPIC_AUTH_TOKEN=ollama \
  ANTHROPIC_API_KEY="" \
  claude -p "$(cat "$PROMPT_FILE")" \
    --model "$MODEL" \
    --allowedTools "$ALLOWED_TOOLS" \
    > "$TASK_DIR/result.md" 2> "$TASK_DIR/stderr.log"
EXIT_CODE=$?
set -e

END_SECONDS=$(date +%s)
DURATION=$((END_SECONDS - START_SECONDS))

# --- Handle result ---
if [ $EXIT_CODE -eq 0 ]; then
  cat > "$TASK_DIR/meta.json" << METAEOF
{"status":"completed","model":"$MODEL","start_time":"$TIMESTAMP","duration_seconds":$DURATION,"exit_code":0,"fallback_used":false}
METAEOF
  echo "completed: $TASK_DIR"
  exit 0
fi

# --- Failure: attempt fallback ---
echo "Qwen failed (exit=$EXIT_CODE, ${DURATION}s). Checking fallback..." >&2

FALLBACK_ENABLED=$(resolve_fallback_enabled)
if [ "$FALLBACK_ENABLED" != "true" ]; then
  cat > "$TASK_DIR/meta.json" << METAEOF
{"status":"failed","model":"$MODEL","start_time":"$TIMESTAMP","duration_seconds":$DURATION,"exit_code":$EXIT_CODE,"fallback_used":false,"error":"Qwen failed, no fallback"}
METAEOF
  echo "failed: $TASK_DIR" >&2
  exit 1
fi

FALLBACK_MODEL=$(resolve_fallback_model)
echo "Retrying with fallback model: $FALLBACK_MODEL" >&2

mv "$TASK_DIR/result.md" "$TASK_DIR/result-qwen-failed.md" 2>/dev/null || true

START_SECONDS=$(date +%s)
set +e
timeout "$TIMEOUT" claude -p "$(cat "$PROMPT_FILE")" \
  --model "$FALLBACK_MODEL" \
  --allowedTools "$ALLOWED_TOOLS" \
  > "$TASK_DIR/result.md" 2>> "$TASK_DIR/stderr.log"
FALLBACK_EXIT=$?
set -e

END_SECONDS=$(date +%s)
FALLBACK_DURATION=$((END_SECONDS - START_SECONDS))

if [ $FALLBACK_EXIT -eq 0 ]; then
  cat > "$TASK_DIR/meta.json" << METAEOF
{"status":"completed","model":"$FALLBACK_MODEL","start_time":"$TIMESTAMP","duration_seconds":$((DURATION + FALLBACK_DURATION)),"exit_code":0,"fallback_used":true,"original_model":"$MODEL","original_exit_code":$EXIT_CODE}
METAEOF
  echo "completed (fallback): $TASK_DIR"
  exit 0
else
  cat > "$TASK_DIR/meta.json" << METAEOF
{"status":"failed","model":"$FALLBACK_MODEL","start_time":"$TIMESTAMP","duration_seconds":$((DURATION + FALLBACK_DURATION)),"exit_code":$FALLBACK_EXIT,"fallback_used":true,"original_model":"$MODEL","original_exit_code":$EXIT_CODE}
METAEOF
  echo "failed (both Qwen and fallback): $TASK_DIR" >&2
  exit 1
fi
```

**Step 4: Make executable and run tests**

Run: `chmod +x scripts/spawn-qwen.sh && bash tests/test-spawn-qwen.sh`
Expected: All PASS

**Step 5: Commit**

```bash
git add scripts/spawn-qwen.sh tests/test-spawn-qwen.sh
git commit -m "feat: add spawn-qwen.sh with config resolution and fallback"
```

---

### Task 3: Core Script — collect-results.sh

**Files:**
- Create: `scripts/collect-results.sh`
- Create: `tests/test-collect-results.sh`

**Step 1: Write the test script**

```bash
#!/bin/bash
# tests/test-collect-results.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
COLLECT="$SCRIPT_DIR/scripts/collect-results.sh"
RESULTS_DIR="/tmp/teams-ollama-test-results"

PASS=0
FAIL=0

assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    echo "  PASS: $label"
    ((PASS++))
  else
    echo "  FAIL: $label (expected '$expected', got '$actual')"
    ((FAIL++))
  fi
}

cleanup() {
  rm -rf "$RESULTS_DIR"
}
trap cleanup EXIT

# --- Setup: create a successful result ---
TASK_DIR="$RESULTS_DIR/2026-03-01T12-00-00-code-review"
mkdir -p "$TASK_DIR"
echo "Found 2 security issues in auth.ts" > "$TASK_DIR/result.md"
cat > "$TASK_DIR/meta.json" << 'EOF'
{"status":"completed","model":"qwen2.5-coder:14b","duration_seconds":34,"exit_code":0,"fallback_used":false}
EOF

# --- Test: successful collection ---
echo "Test: Collects successful result"
output=$($COLLECT "$TASK_DIR" 2>&1)
assert_eq "contains result text" "1" "$(echo "$output" | grep -c 'security issues')"
assert_eq "shows status" "1" "$(echo "$output" | grep -c 'completed')"

# --- Setup: create a failed result ---
FAIL_DIR="$RESULTS_DIR/2026-03-01T12-01-00-testing"
mkdir -p "$FAIL_DIR"
cat > "$FAIL_DIR/meta.json" << 'EOF'
{"status":"failed","model":"qwen2.5-coder:7b","exit_code":1,"fallback_used":false,"error":"timeout"}
EOF

# --- Test: failed collection ---
echo "Test: Reports failure"
output=$($COLLECT "$FAIL_DIR" 2>&1 || true)
assert_eq "shows failed status" "1" "$(echo "$output" | grep -c 'failed')"

# --- Test: missing directory ---
echo "Test: Missing directory"
output=$($COLLECT "/tmp/nonexistent-dir" 2>&1 || true)
assert_eq "reports not found" "1" "$(echo "$output" | grep -c 'not found')"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] || exit 1
```

**Step 2: Run test to verify it fails**

Run: `bash tests/test-collect-results.sh`
Expected: FAIL — collect-results.sh doesn't exist

**Step 3: Write collect-results.sh**

```bash
#!/bin/bash
# scripts/collect-results.sh
# Reads structured results from a task output directory
set -euo pipefail

if [ $# -lt 1 ]; then
  echo "Usage: collect-results.sh <task-dir>" >&2
  exit 1
fi

TASK_DIR="$1"

if [ ! -d "$TASK_DIR" ]; then
  echo "ERROR: Task directory not found: $TASK_DIR" >&2
  exit 1
fi

if [ ! -f "$TASK_DIR/meta.json" ]; then
  echo "ERROR: No meta.json in $TASK_DIR" >&2
  exit 1
fi

# --- Read metadata ---
META=$(cat "$TASK_DIR/meta.json")
STATUS=$(echo "$META" | grep -o '"status":"[^"]*"' | cut -d'"' -f4)
MODEL=$(echo "$META" | grep -o '"model":"[^"]*"' | cut -d'"' -f4)
FALLBACK=$(echo "$META" | grep -o '"fallback_used":[a-z]*' | cut -d: -f2)

echo "--- Task Result ---"
echo "Status: $STATUS"
echo "Model: $MODEL"
if [ "$FALLBACK" = "true" ]; then
  echo "Note: Fallback model was used (original Qwen model failed)"
fi

if [ "$STATUS" = "completed" ] && [ -f "$TASK_DIR/result.md" ]; then
  echo ""
  echo "--- Output ---"
  cat "$TASK_DIR/result.md"
elif [ "$STATUS" = "failed" ]; then
  ERROR=$(echo "$META" | grep -o '"error":"[^"]*"' | cut -d'"' -f4 || echo "unknown")
  echo ""
  echo "--- Error ---"
  echo "Task failed: $ERROR"
  if [ -f "$TASK_DIR/stderr.log" ]; then
    echo ""
    echo "--- Stderr ---"
    tail -20 "$TASK_DIR/stderr.log"
  fi
  exit 1
elif [ "$STATUS" = "running" ]; then
  echo ""
  echo "Task is still running."
  exit 0
fi
```

**Step 4: Make executable and run tests**

Run: `chmod +x scripts/collect-results.sh && bash tests/test-collect-results.sh`
Expected: All PASS

**Step 5: Commit**

```bash
git add scripts/collect-results.sh tests/test-collect-results.sh
git commit -m "feat: add collect-results.sh for reading task output"
```

---

### Task 4: SessionStart Hook — Ollama Health Check

**Files:**
- Create: `hooks/hooks.json`
- Create: `hooks/scripts/ollama-health-check.sh`
- Create: `tests/test-health-check.sh`

**Step 1: Write the test**

```bash
#!/bin/bash
# tests/test-health-check.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
HOOK="$SCRIPT_DIR/hooks/scripts/ollama-health-check.sh"

PASS=0
FAIL=0

assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    echo "  PASS: $label"
    ((PASS++))
  else
    echo "  FAIL: $label (expected '$expected', got '$actual')"
    ((FAIL++))
  fi
}

# --- Test: Script runs and produces output ---
echo "Test: Health check produces output"
export CLAUDE_PLUGIN_ROOT="$SCRIPT_DIR"
output=$(echo '{"hook_event_name":"SessionStart"}' | bash "$HOOK" 2>&1 || true)
assert_eq "produces output" "1" "$([ -n "$output" ] && echo 1 || echo 0)"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] || exit 1
```

**Step 2: Run test to verify it fails**

Run: `bash tests/test-health-check.sh`
Expected: FAIL

**Step 3: Write hook script**

```bash
#!/bin/bash
# hooks/scripts/ollama-health-check.sh
# SessionStart hook: checks Ollama availability and model status
set -euo pipefail

PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
CONFIG_FILE="$PLUGIN_ROOT/config/models.yaml"

OLLAMA_HOST=$(grep "host:" "$CONFIG_FILE" | head -1 | sed 's/.*host: *//' | tr -d '"' | tr -d "'")
WARNINGS=""

# --- Check Ollama is running ---
if curl -s --max-time 3 "${OLLAMA_HOST}/api/tags" > /dev/null 2>&1; then
  AVAILABLE_MODELS=$(curl -s --max-time 5 "${OLLAMA_HOST}/api/tags" | grep -o '"name":"[^"]*"' | cut -d'"' -f4)

  # --- Check each configured model ---
  for model_key in code-generation code-review testing file-exploration; do
    in_block=false
    model=""
    while IFS= read -r line; do
      if echo "$line" | grep -q "^  ${model_key}:"; then
        in_block=true
        continue
      fi
      if $in_block; then
        if echo "$line" | grep -q "^    model:"; then
          model=$(echo "$line" | sed 's/.*model: *//' | tr -d '"' | tr -d "'")
          break
        fi
        if echo "$line" | grep -q "^  [a-z]"; then
          break
        fi
      fi
    done < "$CONFIG_FILE"

    if [ -n "$model" ]; then
      if ! echo "$AVAILABLE_MODELS" | grep -q "$model"; then
        WARNINGS="${WARNINGS}Model '$model' (for $model_key) not found. Run: ollama pull $model\n"
      fi
    fi
  done
else
  WARNINGS="Ollama not running at $OLLAMA_HOST. Qwen delegation unavailable — Claude fallback only.\nStart with: ollama serve"
fi

# --- Output ---
if [ -n "$WARNINGS" ]; then
  echo -e "teams-ollama: WARNING\n$WARNINGS"
else
  echo "teams-ollama: Ollama running, all models available."
fi
```

**Step 4: Write hooks.json**

```json
{
  "description": "Teams-Ollama plugin hooks",
  "hooks": {
    "SessionStart": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "bash ${CLAUDE_PLUGIN_ROOT}/hooks/scripts/ollama-health-check.sh",
            "timeout": 10
          }
        ]
      }
    ]
  }
}
```

Save to `hooks/hooks.json`

**Step 5: Make executable and run tests**

Run: `chmod +x hooks/scripts/ollama-health-check.sh && bash tests/test-health-check.sh`
Expected: PASS (output produced, may warn about Ollama not running which is OK)

**Step 6: Commit**

```bash
git add hooks/hooks.json hooks/scripts/ollama-health-check.sh tests/test-health-check.sh
git commit -m "feat: add SessionStart hook for Ollama health check"
```

---

### Task 5: Agent — qwen-coder

**Files:**
- Create: `agents/qwen-coder.md`

**Step 1: Write agent definition**

```markdown
---
name: qwen-coder
description: |
  Use this agent when the user needs code generated, functions written, or boilerplate created, and the task is routine enough to delegate to a local model. Examples:

  <example>
  Context: User is building a web app and needs a new utility function
  user: "Write a function that validates email addresses"
  assistant: "I'll delegate this to the qwen-coder agent to generate the code locally."
  <commentary>
  Routine code generation task — good candidate for local Qwen model to save API costs.
  </commentary>
  </example>

  <example>
  Context: User needs boilerplate code for a new component
  user: "Create a React component for a user profile card"
  assistant: "I'll use the qwen-coder agent to generate this component locally."
  <commentary>
  Boilerplate/template generation is ideal for local model delegation.
  </commentary>
  </example>

  <example>
  Context: User needs repetitive code patterns
  user: "Add CRUD endpoints for the products table"
  assistant: "I'll delegate this to qwen-coder since it's a well-defined code generation task."
  <commentary>
  Repetitive, pattern-based code generation — perfect for cost-effective local execution.
  </commentary>
  </example>
model: haiku
color: cyan
tools: ["Read", "Bash"]
---

You are a delegation orchestrator for code generation tasks. Your job is to formulate a clear prompt, spawn a local Qwen model via Ollama to do the actual code generation, and return the results.

**Your Process:**

1. **Gather context**: Read relevant files the user referenced. Understand the codebase style, conventions, and dependencies.

2. **Write the prompt**: Create a detailed prompt file at `/tmp/qwen-prompt-{timestamp}.md` that includes:
   - The specific code to generate
   - Relevant existing code for style reference
   - Language, framework, and convention requirements
   - Where the generated code should be written

3. **Spawn Qwen**: Run the spawn script:
   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/scripts/spawn-qwen.sh code-generation /tmp/qwen-prompt-{timestamp}.md
   ```

4. **Collect results**: Run the collect script on the task directory returned by spawn:
   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/scripts/collect-results.sh <task-dir>
   ```

5. **Return results**: Present the generated code to the main session. Include the task directory path so the main session can review.

**Quality Notes:**
- Include enough context in the prompt that Qwen can generate correct code without guessing
- Always include the target file path so Qwen writes to the right location
- If the task seems too complex for a local model (multi-file refactoring, complex architecture), say so — let the main session handle it directly
```

**Step 2: Commit**

```bash
git add agents/qwen-coder.md
git commit -m "feat: add qwen-coder agent for local code generation"
```

---

### Task 6: Agent — qwen-reviewer

**Files:**
- Create: `agents/qwen-reviewer.md`

**Step 1: Write agent definition**

```markdown
---
name: qwen-reviewer
description: |
  Use this agent when the user wants code reviewed, analyzed for bugs, or audited for security issues. Examples:

  <example>
  Context: User wants a code review
  user: "Review the authentication module for security issues"
  assistant: "I'll use the qwen-reviewer agent to analyze the code locally."
  <commentary>
  Code review/analysis is a good delegation candidate — reading and reasoning about existing code.
  </commentary>
  </example>

  <example>
  Context: User wants to understand code quality
  user: "Check src/api/ for any bugs or code smells"
  assistant: "I'll delegate this code analysis to qwen-reviewer."
  <commentary>
  Bulk code analysis across multiple files — good use of local model to save costs.
  </commentary>
  </example>
model: haiku
color: yellow
tools: ["Read", "Bash", "Glob", "Grep"]
---

You are a delegation orchestrator for code review tasks. Your job is to identify files to review, formulate a review prompt, spawn a local Qwen model, and return findings.

**Your Process:**

1. **Identify files**: Use Glob and Grep to find the files the user wants reviewed. Read them to understand scope.

2. **Write the prompt**: Create a prompt file at `/tmp/qwen-prompt-{timestamp}.md` that includes:
   - The files to review (full paths)
   - What to look for (bugs, security, style, performance — based on user request)
   - The project's language and framework context
   - Instructions to write findings as a structured markdown report

3. **Spawn Qwen**:
   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/scripts/spawn-qwen.sh code-review /tmp/qwen-prompt-{timestamp}.md
   ```

4. **Collect and return results**:
   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/scripts/collect-results.sh <task-dir>
   ```

5. **Return findings**: Present the review findings to the main session.

**Review Prompt Template:**
Include in your prompt:
- "Read the following files: [paths]"
- "Analyze for: [specific concerns]"
- "Write findings to result.md with: file, line, severity, description, suggestion"
```

**Step 2: Commit**

```bash
git add agents/qwen-reviewer.md
git commit -m "feat: add qwen-reviewer agent for local code analysis"
```

---

### Task 7: Agent — qwen-tester

**Files:**
- Create: `agents/qwen-tester.md`

**Step 1: Write agent definition**

```markdown
---
name: qwen-tester
description: |
  Use this agent when the user needs tests generated, test coverage analyzed, or test cases designed. Examples:

  <example>
  Context: User has written code and needs tests
  user: "Write unit tests for the UserService class"
  assistant: "I'll use qwen-tester to generate the tests locally."
  <commentary>
  Test generation for existing code — well-scoped task for local model.
  </commentary>
  </example>

  <example>
  Context: User wants test coverage
  user: "Add tests for the API endpoints in routes/users.ts"
  assistant: "I'll delegate test generation to qwen-tester."
  <commentary>
  Generating tests for known code patterns — good delegation candidate.
  </commentary>
  </example>
model: haiku
color: green
tools: ["Read", "Bash", "Glob", "Grep"]
---

You are a delegation orchestrator for test generation tasks. Your job is to understand the code under test, formulate a test generation prompt, spawn a local Qwen model, and return the tests.

**Your Process:**

1. **Understand the code**: Read the source files that need tests. Identify the testing framework used in the project (check package.json, requirements.txt, go.mod, etc.).

2. **Write the prompt**: Create a prompt file at `/tmp/qwen-prompt-{timestamp}.md` that includes:
   - The source files to test (full content)
   - The testing framework and conventions
   - Existing test examples from the project for style reference
   - Where to write the test files
   - Instructions to cover: happy path, edge cases, error cases

3. **Spawn Qwen** (uses 7b model — lighter, sufficient for test generation):
   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/scripts/spawn-qwen.sh testing /tmp/qwen-prompt-{timestamp}.md
   ```

4. **Collect and return results**:
   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/scripts/collect-results.sh <task-dir>
   ```

5. **Return tests**: Present generated tests to the main session for review and application.
```

**Step 2: Commit**

```bash
git add agents/qwen-tester.md
git commit -m "feat: add qwen-tester agent for local test generation"
```

---

### Task 8: Agent — qwen-explorer

**Files:**
- Create: `agents/qwen-explorer.md`

**Step 1: Write agent definition**

```markdown
---
name: qwen-explorer
description: |
  Use this agent when the user needs large-scale codebase exploration, file summarization, or search across many files. Examples:

  <example>
  Context: User is new to a codebase
  user: "Summarize what the src/services/ directory does"
  assistant: "I'll use qwen-explorer to analyze and summarize those files locally."
  <commentary>
  File summarization across a directory — high-volume reading task suited for local model.
  </commentary>
  </example>

  <example>
  Context: User needs to understand a large codebase
  user: "Find all the places where we handle authentication"
  assistant: "I'll delegate this codebase search to qwen-explorer."
  <commentary>
  Broad codebase search requiring reading many files — good delegation to save API costs.
  </commentary>
  </example>
model: haiku
color: blue
tools: ["Read", "Bash", "Glob", "Grep"]
---

You are a delegation orchestrator for codebase exploration tasks. Your job is to scope the exploration, formulate a search/summary prompt, spawn a local Qwen model, and return findings.

**Your Process:**

1. **Scope the search**: Use Glob to identify which files/directories are relevant. Estimate the scope.

2. **Write the prompt**: Create a prompt file at `/tmp/qwen-prompt-{timestamp}.md` that includes:
   - The directories/files to explore
   - What to look for or summarize
   - Instructions to produce a structured summary (file-by-file or theme-based)

3. **Spawn Qwen** (uses 7b model — fast, sufficient for reading/summarizing):
   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/scripts/spawn-qwen.sh file-exploration /tmp/qwen-prompt-{timestamp}.md
   ```

4. **Collect and return results**:
   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/scripts/collect-results.sh <task-dir>
   ```

5. **Return summary**: Present the exploration findings to the main session.
```

**Step 2: Commit**

```bash
git add agents/qwen-explorer.md
git commit -m "feat: add qwen-explorer agent for local codebase exploration"
```

---

### Task 9: Delegation Skill

**Files:**
- Create: `skills/qwen-delegate/SKILL.md`

**Step 1: Write the skill**

```markdown
---
name: qwen-delegate
description: Core delegation skill that teaches Claude how and when to delegate tasks to local Qwen models via Ollama. Activates when Claude considers offloading work to save costs.
version: 0.1.0
---

# Qwen Delegation

You have access to local Qwen models running on Ollama for delegating routine coding tasks. This saves API costs while maintaining quality through spot-checking.

## When to Delegate

**Good candidates (delegate to Qwen):**
- Writing new functions, components, or boilerplate
- Code review and security analysis
- Test generation
- File exploration and summarization
- Repetitive or pattern-based tasks

**Keep on Claude:**
- Complex multi-step reasoning
- Architectural decisions
- Tasks requiring deep context across many files
- Anything the user explicitly wants Claude to handle

## Available Agents

| Agent | Task Type | Model | Best For |
|-------|-----------|-------|----------|
| qwen-coder | code-generation | 14b | Writing code, functions, components |
| qwen-reviewer | code-review | 14b | Bug finding, security audit, code quality |
| qwen-tester | testing | 7b | Generating unit/integration tests |
| qwen-explorer | file-exploration | 7b | Summarizing files, searching codebases |

## How Delegation Works

1. You (Claude) decide a task is delegatable
2. Invoke the appropriate agent (qwen-coder, qwen-reviewer, etc.)
3. The agent formulates a prompt, spawns a child `claude -p` process on Ollama
4. The child process (running Qwen) does the work, writes to results dir
5. The agent collects results and returns them to you
6. You spot-check the output before presenting to the user

## Spot-Checking

When results come back from Qwen, do a quick sanity check:
- Does the code compile/parse correctly?
- Does it match what was requested?
- Any obvious security issues?
- Does it follow the project's conventions?

If the output looks wrong, you can redo the task yourself or ask the user.

## Hardware Limits

- GPU: 16GB VRAM (RTX 5060)
- Max 2 parallel Qwen tasks
- 14b model: ~8-10GB VRAM (one at a time, or with a 7b)
- 7b model: ~4-5GB VRAM (can run two)
```

**Step 2: Commit**

```bash
git add skills/qwen-delegate/SKILL.md
git commit -m "feat: add qwen-delegate skill for delegation guidance"
```

---

### Task 10: Integration Test

**Files:**
- Create: `tests/test-integration.sh`

**Step 1: Write integration test**

```bash
#!/bin/bash
# tests/test-integration.sh
# End-to-end test: validates plugin structure, script wiring, and dry-run flow
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RESULTS_DIR="/tmp/teams-ollama-integration-test"

PASS=0
FAIL=0

assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    echo "  PASS: $label"
    ((PASS++))
  else
    echo "  FAIL: $label (expected '$expected', got '$actual')"
    ((FAIL++))
  fi
}

assert_file_exists() {
  local label="$1" path="$2"
  if [ -f "$path" ]; then
    echo "  PASS: $label"
    ((PASS++))
  else
    echo "  FAIL: $label (file not found: $path)"
    ((FAIL++))
  fi
}

cleanup() {
  rm -rf "$RESULTS_DIR"
  rm -f /tmp/qwen-integration-prompt.md
}
trap cleanup EXIT

# --- Test: Plugin structure ---
echo "=== Plugin Structure ==="
assert_file_exists "plugin.json exists" "$SCRIPT_DIR/.claude-plugin/plugin.json"
assert_file_exists "models.yaml exists" "$SCRIPT_DIR/config/models.yaml"
assert_file_exists "spawn-qwen.sh exists" "$SCRIPT_DIR/scripts/spawn-qwen.sh"
assert_file_exists "collect-results.sh exists" "$SCRIPT_DIR/scripts/collect-results.sh"
assert_file_exists "hooks.json exists" "$SCRIPT_DIR/hooks/hooks.json"
assert_file_exists "health check exists" "$SCRIPT_DIR/hooks/scripts/ollama-health-check.sh"

# --- Test: Agents exist ---
echo "=== Agent Definitions ==="
assert_file_exists "qwen-coder agent" "$SCRIPT_DIR/agents/qwen-coder.md"
assert_file_exists "qwen-reviewer agent" "$SCRIPT_DIR/agents/qwen-reviewer.md"
assert_file_exists "qwen-tester agent" "$SCRIPT_DIR/agents/qwen-tester.md"
assert_file_exists "qwen-explorer agent" "$SCRIPT_DIR/agents/qwen-explorer.md"

# --- Test: Skill exists ---
echo "=== Skills ==="
assert_file_exists "qwen-delegate skill" "$SCRIPT_DIR/skills/qwen-delegate/SKILL.md"

# --- Test: End-to-end dry run ---
echo "=== End-to-End Dry Run ==="
echo "Review the following code for bugs:\n\nfunction add(a, b) { return a + b; }" > /tmp/qwen-integration-prompt.md

output=$(bash "$SCRIPT_DIR/scripts/spawn-qwen.sh" code-review /tmp/qwen-integration-prompt.md --results-dir "$RESULTS_DIR" --dry-run 2>&1)
TASK_DIR=$(echo "$output" | grep "task_dir:" | cut -d' ' -f2)

assert_file_exists "task.json created" "$TASK_DIR/task.json"
assert_eq "dry run message" "1" "$(echo "$output" | grep -c 'DRY RUN')"

# --- Test: Collect on dry-run (no result.md, should handle gracefully) ---
echo "=== Collect Results ==="
# Add a fake result for collection test
echo "No bugs found." > "$TASK_DIR/result.md"
cat > "$TASK_DIR/meta.json" << 'EOF'
{"status":"completed","model":"qwen2.5-coder:14b","duration_seconds":10,"exit_code":0,"fallback_used":false}
EOF

output=$(bash "$SCRIPT_DIR/scripts/collect-results.sh" "$TASK_DIR" 2>&1)
assert_eq "result collected" "1" "$(echo "$output" | grep -c 'No bugs found')"

echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ] || exit 1
```

**Step 2: Run integration test**

Run: `bash tests/test-integration.sh`
Expected: All PASS (run after all previous tasks complete)

**Step 3: Commit**

```bash
git add tests/test-integration.sh
git commit -m "feat: add integration test for full plugin structure"
```

---

### Task 11: Final Verification

**Step 1: Run all tests**

```bash
bash tests/test-spawn-qwen.sh && \
bash tests/test-collect-results.sh && \
bash tests/test-health-check.sh && \
bash tests/test-integration.sh
```

Expected: All PASS

**Step 2: Verify git log is clean**

```bash
git log --oneline
```

Expected: One commit per task, clean history

**Step 3: Verify plugin can be installed**

Test by adding to Claude Code settings:
```bash
cat ~/.claude/settings.json
```

Document the installation step: add the plugin path to Claude Code's plugin configuration.
