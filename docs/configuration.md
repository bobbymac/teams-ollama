# Configuration

All plugin configuration lives in `config/models.yaml`. The file is parsed at runtime by `spawn-qwen.sh` using pure bash (no external YAML tools required).

## Ollama Connection

```yaml
ollama:
  host: http://localhost:11434
  auth_token: ollama
```

| Field | Default | Description |
|-------|---------|-------------|
| `host` | `http://localhost:11434` | Ollama server URL. Change if running on a different port or remote host. |
| `auth_token` | `ollama` | Passed as `ANTHROPIC_AUTH_TOKEN`. Ollama doesn't validate this but the env var must be set. |

**Remote Ollama**: If Ollama runs on another machine (e.g., a GPU server), set `host` to that machine's address:

```yaml
ollama:
  host: http://192.168.1.50:11434
```

## Model Mapping

Each task type maps to a specific Ollama model:

```yaml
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
```

| Field | Description |
|-------|-------------|
| `model` | Ollama model tag. Must be pulled locally (`ollama pull <model>`). |
| `description` | Human-readable label. Used in logs and documentation only. |
| `timeout` | Max seconds for the task. The child process is killed if it exceeds this. |

### Changing Models

You can use any Ollama model that supports the Anthropic Messages API. For example:

```yaml
models:
  code-generation:
    model: deepseek-coder-v2:16b
    timeout: 240
```

Run `ollama list` to see your available models.

### Valid Task Types

The four task types are hardcoded in `spawn-qwen.sh`:
- `code-generation`
- `code-review`
- `testing`
- `file-exploration`

## Concurrency

```yaml
max_parallel: 2
```

Controls how many Qwen tasks can run simultaneously. This is a soft limit — checked at spawn time by counting active task directories.

**Guidelines by VRAM:**

| VRAM | Recommended `max_parallel` | Model Mix |
|------|---------------------------|-----------|
| 8 GB | 1 | One 7b only |
| 12 GB | 1 | One 14b, or two 7b |
| 16 GB | 2 | One 14b + one 7b, or two 7b |
| 24 GB+ | 3 | Two 14b, or one 14b + two 7b |

## Fallback

```yaml
fallback:
  enabled: true
  model: haiku
```

| Field | Default | Description |
|-------|---------|-------------|
| `enabled` | `true` | When `true`, failed Qwen tasks retry on Claude's API. |
| `model` | `haiku` | The Claude model used for fallback. Uses the real Anthropic API (not Ollama). |

When fallback triggers, `spawn-qwen.sh` runs `claude -p` **without** the Ollama environment variables, so it hits the Anthropic API directly.

Set `enabled: false` to disable fallback and fail immediately on Qwen errors.

## Allowed Tools

```yaml
allowed_tools:
  - Read
  - Write
  - Edit
  - Bash
  - Glob
  - Grep
```

The tools passed to the child `claude -p` process via `--allowedTools`. These determine what the Qwen model can do during its agentic loop.

Remove tools to restrict what delegated tasks can do. For example, to make delegation read-only:

```yaml
allowed_tools:
  - Read
  - Glob
  - Grep
```

## Results Directory

Task results are written to a structured directory:

```
results/
└── <timestamp>-<task-type>/
    ├── task.json      # Task metadata (type, model, prompt path)
    ├── result.md      # Qwen's output
    ├── meta.json      # Execution metadata (status, duration, exit code)
    └── stderr.log     # Error output (if any)
```

The default location is `./results/` relative to the plugin root. Override per-invocation with `--results-dir`:

```bash
bash scripts/spawn-qwen.sh code-generation prompt.md --results-dir /tmp/my-results
```
