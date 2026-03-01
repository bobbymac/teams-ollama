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
