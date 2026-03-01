# Troubleshooting

## Ollama Issues

### "Ollama not running" on session start

The health check couldn't reach Ollama.

```bash
# Start Ollama
ollama serve

# Verify it's running
curl http://localhost:11434/api/tags
```

If using a non-default port, update `config/models.yaml`:

```yaml
ollama:
  host: http://localhost:YOUR_PORT
```

### "Model not found. Run: ollama pull ..."

The configured model isn't downloaded locally.

```bash
# Pull the required models
ollama pull qwen2.5-coder:14b
ollama pull qwen2.5-coder:7b

# Verify
ollama list
```

### Ollama is running but tasks fail

Check Ollama version — you need **v0.14+** for Anthropic API compatibility:

```bash
ollama --version
```

If older, update Ollama:

```bash
curl -fsSL https://ollama.com/install.sh | sh
```

## Task Failures

### Task times out

The model took too long. Options:

1. **Increase timeout** in `config/models.yaml`:
   ```yaml
   models:
     code-generation:
       timeout: 300  # was 180
   ```

2. **Simplify the prompt** — large context windows slow local models significantly.

3. **Use a smaller model** — 7b is faster than 14b.

### Task falls back to Haiku

Check `meta.json` in the task result directory for the failure reason:

```bash
cat results/<task-dir>/meta.json
cat results/<task-dir>/stderr.log
```

Common causes:
- Ollama ran out of VRAM (too many parallel tasks)
- Model produced malformed responses
- Network timeout to Ollama

To disable fallback and see raw errors:

```yaml
fallback:
  enabled: false
```

### "Max parallel tasks reached"

Too many Qwen tasks are running. Either:
- Wait for current tasks to finish
- Increase `max_parallel` (if you have the VRAM)
- Kill stale tasks: check `results/` for stuck `running` directories

## VRAM Issues

### Out of memory / model won't load

Your GPU doesn't have enough VRAM for the configured models.

```bash
# Check GPU memory
nvidia-smi
```

**Solutions:**
- Reduce `max_parallel` to 1
- Switch to smaller models (7b instead of 14b)
- Close other GPU-using applications

### Performance is very slow

If models are running on CPU instead of GPU:

```bash
# Check if Ollama is using GPU
ollama ps
```

The `PROCESSOR` column should show your GPU. If it shows CPU, verify your GPU drivers and CUDA toolkit are installed.

## Plugin Issues

### Agents don't appear in Claude Code

1. Verify plugin is enabled in Claude Code settings
2. Check agent files exist in `agents/` directory
3. Restart Claude Code (plugins load at session start)

### Health check hook doesn't run

Hooks load at session start and can't be hot-swapped.

1. Verify `hooks/hooks.json` is valid JSON:
   ```bash
   cat hooks/hooks.json | python3 -m json.tool
   ```
2. Restart Claude Code
3. Run with debug mode: `claude --debug`

### Scripts aren't executable

```bash
chmod +x scripts/spawn-qwen.sh
chmod +x scripts/collect-results.sh
chmod +x hooks/scripts/ollama-health-check.sh
```

## Running Tests

If tests fail after modifications:

```bash
# Run all test suites
bash tests/test-spawn-qwen.sh
bash tests/test-collect-results.sh
bash tests/test-health-check.sh
bash tests/test-integration.sh
```

Tests use `--dry-run` mode and don't require Ollama to be running.
