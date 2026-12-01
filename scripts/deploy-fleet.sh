#!/usr/bin/env bash
# Deploy or refresh the RunPod LLM fleet templates/endpoints.
# Requires: RUNPOD_API_KEY, curl, jq
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# RunPod REST API v2 (v1 at rest.runpod.io no longer resolves). Docs: https://docs.runpod.io/api-reference-v2
API="https://api.runpod.io/v2"

# Endpoint IDs default to the maintainer's account. Override from the environment to use your own:
#   CODING_ENDPOINT_ID=<id> ./scripts/deploy-fleet.sh coding
# or set one to the empty string to have the script create a new endpoint on your account
# (it prints the new ID; export it for later runs):
#   CODING_ENDPOINT_ID= ./scripts/deploy-fleet.sh coding
CODING_ENDPOINT_ID="${CODING_ENDPOINT_ID-h8ins1a7nls350}"
HA_ENDPOINT_ID="${HA_ENDPOINT_ID-0y3ptl2r9oachs}"
# chat-heretic endpoint (created via v2 API).
GEMMA_ENDPOINT_ID="${GEMMA_ENDPOINT_ID-m09zv8ron7qxpc}"

CODING_VLLM_IMAGE="runpod/worker-v1-vllm:v2.27.0"
HA_VLLM_IMAGE="runpod/worker-v1-vllm:v2.27.0"
GPU_TYPES='["NVIDIA L40", "NVIDIA L40S", "NVIDIA RTX A6000"]'
# v2 selects GPUs by pool (GET /v2/catalog/gpus). Same 48GB pools + exclusions as the other
# fleet endpoints; FP8 31B (~31GB weights) fits there. AMPERE_80 (A100 80GB) is the OOM fallback.
ENDPOINT_GPU_JSON='{"pools":["ADA_48_PRO","AMPERE_48","AMPERE_80"],"excludedTypes":["NVIDIA RTX 6000 Ada Generation","NVIDIA A40"],"count":1,"minCudaVersion":"12.0"}'

# endpoint-scaling.json keeps its flat (v1-era) keys; translate to the v2 request shape.
scaling_v2() {
  jq -c '{
    workers: {min: .workersMin, max: .workersMax, idleTimeout: .idleTimeout},
    scaling: {type: .scalerType, queueDelay: .scalerValue},
    flashboot: (if .flashboot then "FLASHBOOT" else "OFF" end),
    timeout: .executionTimeoutMs
  }' "$1"
}

require_key() {
  if [ -z "${RUNPOD_API_KEY:-}" ]; then
    echo "RUNPOD_API_KEY is not set. Export it and re-run:" >&2
    echo '  export RUNPOD_API_KEY="..."' >&2
    exit 1
  fi
}

auth() {
  curl -sS -H "Authorization: Bearer $RUNPOD_API_KEY" -H "Content-Type: application/json" "$@"
}

create_template() {
  local name="$1"
  local env_json="$2"
  local image="${3:-$CODING_VLLM_IMAGE}"
  local disk_gb="${4:-50}"
  local resp
  resp=$(auth -X POST "$API/templates" -d "{
    \"name\": \"$name\",
    \"image\": \"$image\",
    \"serverless\": true,
    \"disk\": $disk_gb,
    \"env\": $env_json
  }")
  if ! echo "$resp" | jq -e '.id' >/dev/null 2>&1; then
    echo "Template creation failed: $resp" >&2
    return 1
  fi
  echo "$resp" | jq -r '.id'
}

apply_endpoint_scaling() {
  local endpoint_id="$1"
  local scaling_file="$2"
  local patch
  patch=$(scaling_v2 "$scaling_file")
  echo "Applying serverless scaling from $scaling_file:"
  echo "$patch" | jq .
  auth -X PATCH "$API/serverless/$endpoint_id" -d "$patch" | jq .
}

# Print a RunPod API error response (they look like {"detail":..., "status":404, "title":...}).
api_fail() {
  echo "RunPod API error: $1" >&2
  echo "$2" >&2
}

update_endpoint() {
  local endpoint_id="$1"
  local template_id="$2"
  local scaling_file="$3"
  local patch resp
  patch=$(scaling_v2 "$scaling_file" | jq -c --arg tid "$template_id" '. + {templateId: $tid}')
  echo "Updating endpoint $endpoint_id (template + serverless scaling):"
  echo "$patch" | jq .
  resp=$(auth -X PATCH "$API/serverless/$endpoint_id" -d "$patch")
  if ! echo "$resp" | jq -e '.id' >/dev/null 2>&1; then
    api_fail "could not update endpoint $endpoint_id" "$resp"
    if echo "$resp" | jq -e '.status == 404' >/dev/null 2>&1; then
      cat >&2 <<HINT

Endpoint $endpoint_id does not exist on this RunPod account (the script's defaults are the
maintainer's endpoints). Either point at one of your own:
  <NAME>_ENDPOINT_ID=<your endpoint id> $0 <command>
or have the script create a new endpoint by setting the ID to empty:
  <NAME>_ENDPOINT_ID= $0 <command>
where <NAME> is CODING, HA or GEMMA.
HINT
    fi
    return 1
  fi
  echo "  endpoint updated."
}

# create_endpoint <name> <template-id> <scaling-file>; prints the new endpoint ID on stdout.
create_endpoint() {
  local name="$1" template_id="$2" scaling_file="$3" body resp id
  body=$(scaling_v2 "$scaling_file" \
    | jq -c --arg n "$name" --arg tid "$template_id" --argjson gpu "$ENDPOINT_GPU_JSON" \
      '. + {name: $n, type: "QUEUE", templateId: $tid, gpu: $gpu}')
  resp=$(auth -X POST "$API/serverless" -d "$body")
  id=$(echo "$resp" | jq -r '.id // empty')
  if [ -z "$id" ]; then
    api_fail "endpoint creation failed" "$resp"
    return 1
  fi
  echo "$id"
}

# ensure_endpoint <ID-var-name> <name> <template-id> <scaling-file>
# Updates the endpoint in <ID-var-name>, or creates one when that variable is empty.
ensure_endpoint() {
  local var="$1" name="$2" template_id="$3" scaling_file="$4" id
  if [ -z "${!var}" ]; then
    id=$(create_endpoint "$name" "$template_id" "$scaling_file") || return 1
    printf -v "$var" '%s' "$id"
    echo "Created endpoint $id. Reuse it on later runs with:  export $var=$id"
  else
    update_endpoint "${!var}" "$template_id" "$scaling_file"
  fi
}

wait_for_worker() {
  # Scale-to-zero endpoints have no workers until a request arrives.
  # Trigger cold start via smoke test instead of polling idle endpoint state.
  local endpoint_id="$1"
  local model="$2"
  local timeout="${3:-900}"
  echo "Waking endpoint $endpoint_id (cold start via smoke request, timeout ${timeout}s)..."
  smoke_chat "$endpoint_id" "$model" "$timeout"
}

endpoint_health() {
  curl -sS --max-time 15 "https://api.runpod.ai/v2/${1}/health" \
    -H "Authorization: Bearer $RUNPOD_API_KEY"
}

smoke_chat() {
  local endpoint_id="$1"
  local model="$2"
  local timeout="${3:-600}"
  local base="https://api.runpod.ai/v2/${endpoint_id}/openai/v1/chat/completions"
  local start attempt resp content elapsed ready
  start=$(date +%s)
  attempt=0
  while true; do
    attempt=$((attempt + 1))
    elapsed=$(( $(date +%s) - start ))
    ready=$(endpoint_health "$endpoint_id" | jq -r '.workers.ready // 0' 2>/dev/null || echo 0)
    echo "  smoke attempt $attempt (${elapsed}s elapsed, ready=$ready)..."
    local extra=""
    # Thinking models spend max_tokens on reasoning before "pong"; turn it off for the smoke test.
    if [ "$model" = "qwen3-8b-ha" ] || [ "$model" = "qwen3.8-27b" ] || [ "$model" = "gemma-4-31b-heretic" ]; then
      extra=',"chat_template_kwargs":{"enable_thinking":false}'
    fi
    # Cold starts (scale-to-zero) can take several minutes — allow long per-attempt waits.
    local curl_timeout=180
    if [ "$ready" != "0" ]; then
      curl_timeout=90
    fi
    resp=$(curl -sS --max-time "$curl_timeout" "$base" \
      -H "Authorization: Bearer $RUNPOD_API_KEY" \
      -H "Content-Type: application/json" \
      -d "{\"model\":\"$model\",\"messages\":[{\"role\":\"user\",\"content\":\"Reply with exactly: pong\"}],\"max_tokens\":20${extra}}") || true
    content=$(echo "$resp" | jq -r '.choices[0].message.content // empty' 2>/dev/null || true)
    if [ "$content" = "pong" ]; then
      echo "  smoke OK (attempt $attempt): content=pong"
      return 0
    fi
    if [ "$elapsed" -ge "$timeout" ]; then
      echo "  smoke FAILED after ${timeout}s: $resp" >&2
      return 1
    fi
    sleep 10
  done
}

purge_queue() {
  local endpoint_id="$1"
  curl -sS -X POST "https://api.runpod.ai/v2/${endpoint_id}/purge-queue" \
    -H "Authorization: Bearer $RUNPOD_API_KEY"
}

deploy_coding_agent() {
  echo "=== Deploy coding-agent: Qwen/Qwen3.8-27B-FP8 ==="
  local env_json
  # Built in python so the JSON-valued args keep their quoting. VLLM_EXTRA_ARGS is
  # shlex-split by the worker; these two flags aren't in its env-var allowlist.
  env_json=$(python3 - <<'EOF'
import json
print(json.dumps({
    "MODEL_NAME": "Qwen/Qwen3.8-27B-FP8",
    # 131072 OOMs at startup on 48 GB (vLLM: "can serve about 128000 tokens").
    "MAX_MODEL_LEN": "122880",
    "GPU_MEMORY_UTILIZATION": "0.9",
    "MAX_NUM_SEQS": "8",
    "ENABLE_AUTO_TOOL_CHOICE": "true",
    "TOOL_CALL_PARSER": "qwen3_coder",
    "REASONING_PARSER": "qwen3",
    "SPECULATIVE_CONFIG": json.dumps({"method": "mtp", "num_speculative_tokens": 3}),
    "VLLM_EXTRA_ARGS": "--language-model-only --default-chat-template-kwargs '"
        + json.dumps({"reasoning_effort": "low"}) + "'",
    "OPENAI_SERVED_MODEL_NAME_OVERRIDE": "qwen3.8-27b",
}))
EOF
)
  local template_id
  template_id=$(create_template "coding-agent-vllm-$(date +%Y%m%d-%H%M%S)" "$env_json" "$CODING_VLLM_IMAGE" 80)
  if [ -z "$template_id" ]; then
    echo "Failed to create coding-agent template" >&2
    exit 1
  fi
  echo "Created template: $template_id"
  ensure_endpoint CODING_ENDPOINT_ID coding-agent "$template_id" "$ROOT/models/coding-agent/endpoint-scaling.json"
  purge_queue "$CODING_ENDPOINT_ID" | jq -r '.removed // 0' | xargs -I{} echo "Purged {} queued jobs"
  wait_for_worker "$CODING_ENDPOINT_ID" "qwen3.8-27b" 1800
  echo "Coding endpoint ready. Update models/coding-agent/README.md template id to: $template_id"
}

refresh_home_assistant() {
  echo "=== Refresh home-assistant: Qwen/Qwen3-8B-AWQ (best bang-for-buck for HA) ==="
  local env_json
  env_json=$(python3 -c "
import json, pathlib
template = pathlib.Path('$ROOT/models/home-assistant/qwen3_nonthinking.jinja').read_text()
print(json.dumps({
    'MODEL_NAME': 'Qwen/Qwen3-8B-AWQ',
    'QUANTIZATION': 'awq',
    'MAX_MODEL_LEN': '8192',
    'GPU_MEMORY_UTILIZATION': '0.9',
    'ENFORCE_EAGER': 'true',
    'ENABLE_AUTO_TOOL_CHOICE': 'true',
    'TOOL_CALL_PARSER': 'hermes',
    'OPENAI_SERVED_MODEL_NAME_OVERRIDE': 'qwen3-8b-ha',
    'CUSTOM_CHAT_TEMPLATE': template,
}))
")
  local template_id
  template_id=$(create_template "home-assistant-vllm-$(date +%Y%m%d-%H%M%S)" "$env_json" "$HA_VLLM_IMAGE")
  if [ -z "$template_id" ]; then
    echo "Failed to create home-assistant template" >&2
    exit 1
  fi
  echo "Created template: $template_id"
  ensure_endpoint HA_ENDPOINT_ID home-assistant "$template_id" "$ROOT/models/home-assistant/endpoint-scaling.json"
  wait_for_worker "$HA_ENDPOINT_ID" "qwen3-8b-ha" 900
  echo "HA endpoint ready. Update models/home-assistant/README.md template id to: $template_id"
}

deploy_chat_heretic() {
  echo "=== Deploy chat-heretic: coder3101/gemma-4-31B-it-heretic (FP8 on the fly) ==="
  local env_json template_id
  env_json=$(python3 - <<'PYEOF'
import json
print(json.dumps({
    "MODEL_NAME": "coder3101/gemma-4-31B-it-heretic",
    "QUANTIZATION": "fp8",
    # 64k fits a 48GB card only with an fp8 KV cache and a single sequence
    # (weights ~31GB + ~7GB bf16 KV for 64k; fp8 KV halves that). If vLLM refuses to start,
    # fall back to 49152, or switch the GPU pool to AMPERE_80 for 98k+.
    "MAX_MODEL_LEN": "65536",
    "KV_CACHE_DTYPE": "fp8",
    "GPU_MEMORY_UTILIZATION": "0.92",
    "MAX_NUM_SEQS": "1",
    # Gemma 4 is a *ForConditionalGeneration wrapper; load the text tower only.
    # gemma4 parser moves <|channel>thought...<channel|> into message.reasoning (opencode
    # renders that as a thinking block); thinking is on by default via the chat-template kwarg.
    "REASONING_PARSER": "gemma4",
    "ENABLE_AUTO_TOOL_CHOICE": "true",
    "TOOL_CALL_PARSER": "gemma4",
    "VLLM_EXTRA_ARGS": "--language-model-only --default-chat-template-kwargs '"
        + json.dumps({"enable_thinking": True}) + "'",
    "OPENAI_SERVED_MODEL_NAME_OVERRIDE": "gemma-4-31b-heretic",
}))
PYEOF
)
  template_id=$(create_template "chat-heretic-vllm-$(date +%Y%m%d-%H%M%S)" "$env_json" "$CODING_VLLM_IMAGE" 100)
  [ -n "$template_id" ] || { echo "Failed to create chat-heretic template" >&2; exit 1; }
  echo "Created template: $template_id"
  ensure_endpoint GEMMA_ENDPOINT_ID chat-heretic "$template_id" "$ROOT/models/chat-heretic/endpoint-scaling.json"
  wait_for_worker "$GEMMA_ENDPOINT_ID" "gemma-4-31b-heretic" 1800
  echo "chat-heretic ready. Update models/chat-heretic/README.md template id to: $template_id"
}

sync_scaling() {
  echo "=== Sync RunPod serverless scaling (no template redeploy) ==="
  apply_endpoint_scaling "$CODING_ENDPOINT_ID" "$ROOT/models/coding-agent/endpoint-scaling.json"
  apply_endpoint_scaling "$HA_ENDPOINT_ID" "$ROOT/models/home-assistant/endpoint-scaling.json"
  [ -z "$GEMMA_ENDPOINT_ID" ] || apply_endpoint_scaling "$GEMMA_ENDPOINT_ID" "$ROOT/models/chat-heretic/endpoint-scaling.json"
}

verify_only() {
  echo "=== Verify existing endpoints (no redeploy) ==="
  smoke_chat "$CODING_ENDPOINT_ID" "qwen3.8-27b" 1800
  smoke_chat "$HA_ENDPOINT_ID" "qwen3-8b-ha"
  [ -z "$GEMMA_ENDPOINT_ID" ] || smoke_chat "$GEMMA_ENDPOINT_ID" "gemma-4-31b-heretic" 1800
}

install_opencode_config() {
  echo "=== Install opencode config ==="
  "$ROOT/scripts/setup-opencode.sh"
}

run_tests() {
  echo "=== Run regression suites ==="
  (cd "$ROOT/models/home-assistant" && ./run_tests.sh)
  (cd "$ROOT/models/coding-agent" && ./run_tests.sh)
  if [ -n "$GEMMA_ENDPOINT_ID" ]; then
    (cd "$ROOT/models/chat-heretic" && GEMMA_ENDPOINT_ID="$GEMMA_ENDPOINT_ID" ./run_tests.sh)
  fi
}

usage() {
  cat <<EOF
Usage: $(basename "$0") [command]

Commands:
  all                 Deploy both endpoints + install opencode config + run tests
  coding              Deploy Qwen3.8-27B-FP8 to coding-agent endpoint
  home-assistant      Refresh Qwen3-8B-AWQ on home-assistant endpoint
  chat-heretic        Deploy Gemma 4 31B Heretic (creates the endpoint on first run; NOT part of 'all')
  verify              Smoke-test existing endpoints only
  scaling             Apply endpoint-scaling.json to RunPod (no redeploy)
  opencode            Install opencode config + sync RUNPOD.key
  test                Run model regression suites

Requires RUNPOD_API_KEY in the environment.
EOF
}

main() {
  require_key
  local cmd="${1:-all}"
  case "$cmd" in
    all)
      deploy_coding_agent
      refresh_home_assistant
      install_opencode_config
      run_tests
      ;;
    coding) deploy_coding_agent ;;
    home-assistant) refresh_home_assistant ;;
    chat-heretic) deploy_chat_heretic ;;
    verify) verify_only ;;
    scaling) sync_scaling ;;
    opencode) install_opencode_config ;;
    test) run_tests ;;
    -h|--help|help) usage ;;
    *) echo "Unknown command: $cmd" >&2; usage; exit 1 ;;
  esac
}

main "$@"
