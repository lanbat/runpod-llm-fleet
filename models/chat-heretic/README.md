# chat-heretic — Gemma 4 31B Heretic (abliterated)

**Purpose:** general and relationship-advice chat on a model with refusals removed.
Consumed by any OpenAI-compatible client.

## Status
Endpoint created 2026-11-29 via the RunPod REST v2 API (`./scripts/deploy-fleet.sh chat-heretic`).
Verified 2026-11-29: first cold start succeeded on `v2.27.0` with `--language-model-only` (the
`*ForConditionalGeneration` risk below did not materialize) and `run_tests.sh` passed 5/5; after the reasoning-parser redeploy it passes 8/8.

## Current model
`coder3101/gemma-4-31B-it-heretic` — a community build (not Google) made with Heretic
v1.2.0 using Arbitrary-Rank Ablation. Its card reports KL divergence 0.043 vs. the original
and refusals dropping from 99/100 to 15/100. Fallback with the same method:
`llmfan46/gemma-4-31B-it-uncensored-heretic`.

Served as `gemma-4-31b-heretic`, FP8 quantized at load (`QUANTIZATION=fp8`), 64k context (`MAX_MODEL_LEN=65536`, `KV_CACHE_DTYPE=fp8`, `MAX_NUM_SEQS=1`). Verified 2026-12-01: a 50,024-token prompt answered correctly on a 48GB card (cold start 4.5 min).

## Thinking and reasoning
Redeployed 2026-11-30 with `REASONING_PARSER=gemma4`, `ENABLE_AUTO_TOOL_CHOICE=true`,
`TOOL_CALL_PARSER=gemma4` and `--default-chat-template-kwargs '{"enable_thinking": true}'`.
- Before this, thoughts came back inline in `content` as `<|channel>thought … <channel|>`
  and opencode showed them as plain text. The parser moves them to `message.reasoning`, which
  opencode renders as a thinking block (`reasoning: true` on the model in `opencode.jsonc`).
- Thinking is **on by default**, so short `max_tokens` budgets get spent on reasoning and
  `content` comes back `null` with `finish_reason: length`. The smoke test and `run_tests.sh`
  send `chat_template_kwargs.enable_thinking=false` for one-word replies.
- Tool-call parsing is enabled on the endpoint. The opencode `gemma-advice` agent sends no tools
  (chat only); `build` can read/write files, but a session that re-reads large files is limited by
  the 64k window, so work one document at a time.

Context gotcha: vLLM returns HTTP 400 when prompt + `max_tokens` exceeds `MAX_MODEL_LEN`, and RunPod
reports that as "the worker failed this request". It was hit at the original 16k setting by
opencode's system prompt + tools; the fix is a tool-less opencode agent plus the larger (now 64k) context.

## Relationship-advice quality
No published eval compares abliterated/Heretic models on relationship advice or empathy.
Abliteration can shift behavior and capability unpredictably (reported capability changes
range from slight gains to double-digit losses depending on tool and architecture), and
removing refusals also removes safety behavior. The suite's `advice_quality` check only
verifies the model engages; read the printed reply to judge it, and A/B against another
fleet model for a real comparison.

## Scaling
Scale-to-zero (`workersMin 0`, `workersMax 1`, `idleTimeout 600`). Expect a multi-minute
cold start; see the sync-route gotcha in the root `CLAUDE.md`.

## Risks
- Gemma 4 is a `*ForConditionalGeneration` wrapper; an earlier Gemma-4 attempt crash-looped
  on `v2.25.1`. This uses `v2.27.0` with `--language-model-only`. If it never goes ready,
  submit an async `/run` job and read `startup_error` from `/status/<id>`.
- BF16 is ~62GB. FP8 weights (~31GB) plus an fp8 KV cache fit 48GB at 64k with a single sequence (confirmed); for 98k+ or more concurrency, or if it OOMs, drop `MAX_MODEL_LEN` or
  restrict the endpoint to the 80GB GPU types.

## Live RunPod resources
- Endpoint ID: `m09zv8ron7qxpc`
- Template ID: created 2026-11-30 by `deploy-fleet.sh chat-heretic` (reasoning/tool parsers; replaced `lfr1587b8u`) — read the current ID from the endpoint in the RunPod console
- Image: `runpod/worker-v1-vllm:v2.27.0`
- GPU pools: `ADA_48_PRO`, `AMPERE_48`, `AMPERE_80` (excluding RTX 6000 Ada and A40, as on the other endpoints)
- FlashBoot: **off** — the account's plan allows only 3 FlashBoot endpoints and 5 already use it

## Testing
```bash
export RUNPOD_API_KEY=<key>
cd models/chat-heretic
./run_tests.sh
```
