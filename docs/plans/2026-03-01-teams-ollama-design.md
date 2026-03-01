# Teams-Ollama: Claude Code Plugin for Local Qwen Delegation

**Date:** 2026-03-01
**Status:** Approved

## Purpose

A Claude Code plugin that delegates routine coding tasks to local Qwen models running on Ollama, keeping Claude (Opus/Sonnet) as the main orchestrator. Goals: reduce API costs and leverage Qwen's coding specialization for bulk work.

## Architecture

Main Claude session (Opus) spawns child `claude -p` processes configured to use the local Ollama endpoint. Child processes run full agentic loops (Read, Edit, Bash, etc.) powered by Qwen, write structured results to a shared output directory, and the main session spot-checks and acts on the results.

```
Main Claude (Opus, cloud API)
  │
  ├─ spawn-qwen.sh <task-type> <prompt-file>
  │    │
  │    └─ claude -p ... --model qwen2.5-coder:14b
  │         (ANTHROPIC_BASE_URL=localhost:11434)
  │         Full tool access, writes to results dir
  │
  ├─ collect-results.sh <task-id>
  │
  └─ Spot-checks, applies results, continues
```

## Plugin Structure

```
teams-ollama/
├── plugin.json
├── config/
│   └── models.yaml
├── agents/
│   ├── qwen-coder.md
│   ├── qwen-reviewer.md
│   ├── qwen-tester.md
│   └── qwen-explorer.md
├── skills/
│   └── qwen-delegate.md
├── hooks/
│   └── ollama-health-check.sh
└── scripts/
    ├── spawn-qwen.sh
    └── collect-results.sh
```

## Configuration — config/models.yaml

```yaml
ollama:
  host: http://localhost:11434
  auth_token: ollama

models:
  code-generation:
    model: qwen2.5-coder:14b
    description: "Writing new code, boilerplate, functions"
  code-review:
    model: qwen2.5-coder:14b
    description: "Analyzing code for bugs, security, quality"
  testing:
    model: qwen2.5-coder:7b
    description: "Generating test cases and test analysis"
  file-exploration:
    model: qwen2.5-coder:7b
    description: "Searching, reading, summarizing files"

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

### Hardware Constraints

- GPU: RTX 5060 16GB VRAM
- System RAM: 32GB
- 32B models do NOT fit — require 22-24GB VRAM
- 14B (Q4): ~8-10GB VRAM — primary workhorse
- 7B (Q4): ~4-5GB VRAM — light tasks, enables parallel runs
- Max parallel: one 14B + one 7B, or two 7B

## Agent Definitions

### qwen-coder
- **Triggers:** Code generation, writing functions, boilerplate, routine coding
- **Model:** qwen2.5-coder:14b
- **Behavior:** Main Claude formulates prompt with context (file contents, requirements, style). Child generates code, writes to results dir. Main spot-checks and applies.

### qwen-reviewer
- **Triggers:** Code review, security audit, code analysis
- **Model:** qwen2.5-coder:14b
- **Behavior:** Main identifies files to review. Child reads files, writes findings. Main summarizes and presents.

### qwen-tester
- **Triggers:** Test generation, test analysis, coverage checks
- **Model:** qwen2.5-coder:7b
- **Behavior:** Main identifies code under test + framework. Child generates tests. Main reviews, applies, runs them.

### qwen-explorer
- **Triggers:** Large codebase exploration, file summarization, search
- **Model:** qwen2.5-coder:7b
- **Behavior:** Main defines search criteria. Child reads/searches, writes summary. Main uses summary to continue.

## Core Scripts

### spawn-qwen.sh

```
spawn-qwen.sh <task-type> <prompt-file> [--timeout 120]

1. Read config/models.yaml → resolve model for task type
2. Health check Ollama (curl localhost:11434/api/tags)
3. Check parallel count vs max_parallel limit (queue if at limit)
4. Create output dir: ~/.claude/teams-ollama/results/<timestamp>-<task-type>/
5. Write task.json (input prompt, model, timestamp)
6. Spawn child: claude -p with Ollama env vars + resolved model
7. Write meta.json (exit code, duration, model)
8. On failure: retry with Claude Haiku if fallback enabled
```

### collect-results.sh

```
collect-results.sh <task-id>

Returns result.md content on success, error details + fallback on failure.
```

## Hook — ollama-health-check.sh

SessionStart hook:
1. Check Ollama is running (curl localhost:11434/api/tags)
2. Verify configured models are pulled
3. Non-blocking warnings if unavailable — Claude-only fallback still works

## Error Handling

- **Qwen fails:** Retry same task on Claude Haiku (cheapest API model)
- **Ollama down:** Warn at session start, all tasks route to Claude
- **Timeout:** Configurable per-task (default 120s), kills child process
- **Concurrency exceeded:** Queue task until a slot opens

## Routing — Hybrid Model

- **User-invoked:** Explicit slash commands or agent references
- **Claude auto-delegates:** Main Claude decides based on task type/complexity
- Claude handles: high-level orchestration, complex reasoning, multi-step planning
- Qwen handles: code generation, review, testing, file exploration

## Result Communication

Structured output directory:
```
~/.claude/teams-ollama/results/
├── <timestamp>-<agent-name>/
│   ├── task.json      # Input: what was asked
│   ├── result.md      # Output: Qwen's response
│   └── meta.json      # Status, model, duration, exit code
```
