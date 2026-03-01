# Architecture

## Overview

teams-ollama uses a delegation pattern where Claude (the main session) spawns child `claude -p` processes that run on local Qwen models via Ollama. This leverages Ollama v0.14+'s native Anthropic Messages API compatibility.

## Key Insight

Ollama v0.14+ exposes an endpoint compatible with the Anthropic Messages API. By setting environment variables on a child `claude -p` process, we redirect it to talk to Ollama instead of Anthropic's servers:

```bash
env \
  ANTHROPIC_BASE_URL="http://localhost:11434" \
  ANTHROPIC_AUTH_TOKEN="ollama" \
  ANTHROPIC_API_KEY="" \
  claude -p "<prompt>" --model qwen2.5-coder:14b --allowedTools "Read,Write,Edit,Bash,Glob,Grep"
```

The child process thinks it's talking to the Anthropic API, but it's actually running a local Qwen model. It has full agentic capabilities — tool use, multi-turn reasoning, file I/O.

## Components

### Delegation Flow

```
User Request
    │
    ▼
Claude (Opus/Sonnet) ─── decides to delegate
    │
    ▼
Agent (qwen-coder, qwen-reviewer, etc.)
    │  Runs on Haiku. Formulates prompt, gathers context.
    │
    ▼
spawn-qwen.sh
    │  Resolves model from config, checks concurrency,
    │  spawns child claude -p with Ollama env vars.
    │
    ▼
claude -p (child process on Ollama/Qwen)
    │  Full agentic loop: reads files, writes code,
    │  runs commands. Output → results/<task>/result.md
    │
    ▼
collect-results.sh
    │  Reads task directory, returns status + content.
    │
    ▼
Agent returns results to Claude
    │
    ▼
Claude spot-checks → presents to user
```

### Plugin Components

**Agents** (`agents/*.md`) — Thin orchestrators that run on Haiku. Each agent:
1. Gathers context (reads files, understands the request)
2. Writes a prompt file at `/tmp/qwen-prompt-<timestamp>.md`
3. Calls `spawn-qwen.sh` with the appropriate task type
4. Calls `collect-results.sh` to get the output
5. Returns results to the main Claude session

**spawn-qwen.sh** — Core engine. Responsibilities:
- Parses `config/models.yaml` for model, timeout, host settings
- Validates task type and arguments
- Checks concurrency against `max_parallel`
- Creates structured result directory
- Spawns child `claude -p` with Ollama env vars
- On failure with fallback enabled: retries on Claude Haiku (real API)
- Writes `meta.json` with execution metadata

**collect-results.sh** — Result reader. Handles all task states:
- `success` / `completed` — returns result.md content
- `running` — reports task still active
- `failed` — returns error info from stderr.log
- `dry-run` — reports dry-run structure

**Delegation skill** (`skills/qwen-delegate/SKILL.md`) — Teaches Claude's main session when and how to delegate. Loaded automatically by Claude Code's skill system.

**Health check hook** (`hooks/scripts/ollama-health-check.sh`) — Runs at session start. Checks Ollama is reachable and configured models are pulled. Advisory only (never blocks).

## Design Decisions

### Why child processes, not native subagents?

Claude Code's Agent tool only supports `sonnet`, `opus`, and `haiku` as model options. There's no way to specify a local model. Child `claude -p` processes with modified env vars bypass this limitation.

### Why Haiku for agents?

The agents are orchestrators, not workers. They formulate prompts and call scripts — work that doesn't need a large model. Haiku keeps orchestration costs minimal.

### Why pure bash config parsing?

The plugin avoids external dependencies (`yq`, `jq` for config). YAML parsing uses `grep`, `awk`, and `sed`. This means:
- Zero install requirements beyond Ollama and Claude Code
- Works on any system with bash 4+
- Trade-off: limited to flat/simple YAML structures

### Why a soft concurrency limit?

Two tasks spawning in the same second could both pass the `max_parallel` check (TOCTOU race). For v0.1.0, this is accepted as a soft limit. VRAM exhaustion causes Ollama to queue (not crash), so the worst case is slower execution.

### Why fallback to Haiku specifically?

Haiku is the cheapest Claude model. If Qwen fails, the fallback should still be cost-effective. The fallback deliberately doesn't set Ollama env vars — it uses the real Anthropic API.
