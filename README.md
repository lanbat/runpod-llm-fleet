# runpod-llm-fleet

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![IRC: #lanbat on Libera.Chat](https://img.shields.io/badge/IRC-%23lanbat%20on%20Libera.Chat-2f4bff.svg)](https://web.libera.chat/#lanbat)

Part of [LAN BAT](https://lanbat.github.io/), open home infrastructure you can read, fork and borrow from.

This repository contains configuration and test suites for LLMs hosted on RunPod serverless endpoints, organized by purpose.

## Architecture

Each LLM purpose has its own directory under `models/`:
- `models/coding-agent` - Qwen3.8-27B (official FP8)
- `models/home-assistant` - Qwen3-8B (AWQ)
- `models/uncensored-coder` - Huihui Qwen3-Coder-30B-A3B abliterated (FP8 on load)
- `models/chat-heretic` - Gemma 4 31B Heretic (abliterated, FP8 on the fly)

## Installation Instructions

### Prerequisites

1. **Required Tools**
   - `curl`
   - `python3` 
   - `sqlite3`
   - `npm` (for opencode)

2. **RunPod API key** — stored in `~/.config/envman/` (see
   [`docs/opencode-setup.md`](docs/opencode-setup.md))

### Setup Steps

1. **Clone Repository**
   ```bash
   git clone <repository-url>
   cd runpod-llm-fleet
   ```

2. **Install OpenCode + fleet config**
   ```bash
   npm install -g @opencode/cli
   echo 'export RUNPOD_API_KEY="rpa_..."' > ~/.config/envman/RUNPOD.env
   ./scripts/setup-opencode.sh
   ./scripts/validate-opencode.sh
   ```

   Full documentation: [`docs/opencode-setup.md`](docs/opencode-setup.md)

## Configuring a new RunPod endpoint

See [`docs/runpod-setup.md`](docs/runpod-setup.md) for standing up a new RunPod
serverless endpoint from scratch (template + endpoint creation via the REST API) —
needed when adding a new purpose to the fleet or rebuilding an existing endpoint.

## Running Tests

Navigate to a specific model directory and run the test suite:

```bash
cd models/coding-agent
./run_tests.sh
```

## Fleet Overview

| Purpose | Directory | Current Model | Consumer | Scaling |
|---------|-----------|---------------|----------|---------|
| Coding assistant backend | `models/coding-agent` | Qwen3.8-27B (FP8) | opencode | Scale-to-zero |
| Home Assistant conversation agent | `models/home-assistant` | Qwen3-8B (AWQ) | Home Assistant | Scale-to-zero |
| Uncensored coding model | `models/uncensored-coder` | Huihui Qwen3-Coder-30B-A3B abliterated (FP8) | any OpenAI client | Scale-to-zero |
| General / relationship-advice chat (uncensored) | `models/chat-heretic` | Gemma 4 31B Heretic (abliterated) | Any OpenAI client | Scale-to-zero |

### Deploy / refresh endpoints

```bash
export RUNPOD_API_KEY=<key>
./scripts/deploy-fleet.sh all      # deploy both + install opencode config + test
./scripts/deploy-fleet.sh coding   # coding endpoint only
./scripts/deploy-fleet.sh chat-heretic  # Gemma 4 31B Heretic (not in 'all'; creates endpoint on first run)
./scripts/deploy-fleet.sh verify   # smoke-test without redeploying
```

## Important Notes

- The RunPod endpoints are specific to this setup and may require different API keys
- All model test suites cost small amounts of RunPod GPU time
- **OpenCode** reads the API key from `~/.config/envman/RUNPOD.key` (not shell env) —
  see [`docs/opencode-setup.md`](docs/opencode-setup.md#api-key-why-a-file-not-an-env-var)
- Shell scripts (`deploy-fleet.sh`, `run_tests.sh`) use `RUNPOD_API_KEY` from the
  environment or `~/.config/envman/RUNPOD.env`
- For debugging agent behavior, check `~/.local/share/opencode/opencode.db`