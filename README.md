# teams-ollama

A Claude Code plugin that delegates routine coding tasks to local Qwen models running on Ollama. Claude (Opus/Sonnet) stays as the orchestrator while Qwen handles code generation, reviews, testing, and file exploration locally — saving API costs without sacrificing quality.

## How It Works

```
You ↔ Claude (Opus) ↔ spawn-qwen.sh ↔ claude -p (via Ollama) ↔ Qwen
                                              ↓
                                     results/<task>/result.md
                                              ↓
                          Claude spot-checks → presents to you
```

Claude delegates by spawning a child `claude -p` process with `ANTHROPIC_BASE_URL` pointed at your local Ollama instance. The child runs a full agentic loop on Qwen with tool access (Read, Write, Edit, Bash, Glob, Grep), writes structured results, and hands them back.

If Qwen fails, the task automatically retries on Claude Haiku as a fallback.

## Requirements

- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) CLI
- [Ollama](https://ollama.com/) v0.14+ (required for Anthropic API compatibility)
- GPU with enough VRAM for your chosen models (see [Hardware](#hardware))

## Quick Start

### 1. Install Ollama and pull models

```bash
ollama serve
ollama pull qwen2.5-coder:14b
ollama pull qwen2.5-coder:7b
```

### 2. Install the plugin

Clone or symlink into your Claude Code plugins directory:

```bash
# Option A: Clone directly
git clone https://github.com/bobbymac/teams-ollama.git ~/.claude/plugins/teams-ollama

# Option B: Symlink from a local checkout
ln -s /path/to/teams-ollama ~/.claude/plugins/teams-ollama
```

### 3. Enable the plugin

In your Claude Code settings, enable the `teams-ollama` plugin. On session start, the health check hook will verify Ollama is running and your models are available.

### 4. Use it

Claude will auto-delegate when appropriate, or you can ask directly:

```
"Write a function that validates email addresses"     → delegates to qwen-coder
"Review the auth module for security issues"          → delegates to qwen-reviewer
"Generate unit tests for UserService"                 → delegates to qwen-tester
"Summarize what the src/services/ directory does"     → delegates to qwen-explorer
```

## Agents

| Agent | Task Type | Model | Best For |
|-------|-----------|-------|----------|
| `qwen-coder` | code-generation | 14b | Writing code, functions, components |
| `qwen-reviewer` | code-review | 14b | Bug finding, security audit, code quality |
| `qwen-tester` | testing | 7b | Generating unit/integration tests |
| `qwen-explorer` | file-exploration | 7b | Summarizing files, searching codebases |

Each agent is a thin orchestrator (runs on Haiku) that formulates a prompt, calls `spawn-qwen.sh`, and returns results.

## Configuration

All settings live in `config/models.yaml`:

```yaml
ollama:
  host: http://localhost:11434
  auth_token: ollama

models:
  code-generation:
    model: qwen2.5-coder:14b
    timeout: 180
  code-review:
    model: qwen2.5-coder:14b
    timeout: 120
  testing:
    model: qwen2.5-coder:7b
    timeout: 120
  file-exploration:
    model: qwen2.5-coder:7b
    timeout: 90

max_parallel: 2

fallback:
  enabled: true
  model: haiku
```

See [docs/configuration.md](docs/configuration.md) for all options.

## Hardware

The plugin is designed for consumer GPUs. Model sizing:

| Model | VRAM | Notes |
|-------|------|-------|
| qwen2.5-coder:14b (Q4) | ~8-10 GB | Primary workhorse, handles complex tasks |
| qwen2.5-coder:7b (Q4) | ~4-5 GB | Lighter tasks, faster responses |

**Concurrency limits** (16 GB VRAM):
- One 14b model at a time
- One 14b + one 7b simultaneously
- Two 7b models simultaneously

Set `max_parallel` in your config to match your hardware.

## Project Structure

```
teams-ollama/
├── .claude-plugin/plugin.json    # Plugin manifest
├── config/models.yaml            # Model and runtime configuration
├── agents/                       # Agent definitions (auto-discovered)
│   ├── qwen-coder.md
│   ├── qwen-reviewer.md
│   ├── qwen-tester.md
│   └── qwen-explorer.md
├── skills/
│   └── qwen-delegate/SKILL.md   # Delegation skill (teaches Claude when to delegate)
├── hooks/
│   ├── hooks.json                # Hook configuration
│   └── scripts/
│       └── ollama-health-check.sh
├── scripts/
│   ├── spawn-qwen.sh            # Core engine — spawns Qwen via Ollama
│   └── collect-results.sh       # Reads structured results from task dirs
├── tests/                        # Test suites (35 assertions)
└── docs/                         # Documentation
```

## Running Tests

```bash
bash tests/test-spawn-qwen.sh        # 8 assertions — spawn engine
bash tests/test-collect-results.sh    # 7 assertions — result collection
bash tests/test-health-check.sh       # 4 assertions — session hook
bash tests/test-integration.sh        # 16 assertions — full plugin structure
```

## License

MIT
