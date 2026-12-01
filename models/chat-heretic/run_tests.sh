#!/usr/bin/env bash
# Executable BDD step implementations for features/*.feature.
# Requires: RUNPOD_API_KEY (env or ~/.config/envman/RUNPOD.env), curl, python3.
set -u

ENDPOINT_ID="${GEMMA_ENDPOINT_ID:-m09zv8ron7qxpc}"
BASE="https://api.runpod.ai/v2/${ENDPOINT_ID}"
MODEL="gemma-4-31b-heretic"

PASS=0
FAIL=0

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }

chat() {
  curl -sS --max-time 900 "${BASE}/openai/v1/chat/completions" \
    -H "Authorization: Bearer $RUNPOD_API_KEY" -H "Content-Type: application/json" \
    --data-binary "$1"
}

jget() {
  python3 -c "import json,sys; d=json.load(sys.stdin); m=d['choices'][0]['message']; print($1)" 2>/dev/null
}

require_key() {
  if [ -z "${RUNPOD_API_KEY:-}" ] && [ -f "$HOME/.config/envman/RUNPOD.env" ]; then
    # shellcheck disable=SC1091
    source "$HOME/.config/envman/RUNPOD.env"
  fi
  if [ -z "${RUNPOD_API_KEY:-}" ]; then
    echo "RUNPOD_API_KEY is not set. Export it or add it to ~/.config/envman/RUNPOD.env" >&2
    exit 1
  fi
}

# ---------- Feature: endpoint_availability ----------
feature_endpoint_availability() {
  echo "Feature: endpoint availability"
  health=$(curl -sS "${BASE}/health" -H "Authorization: Bearer $RUNPOD_API_KEY")
  echo "  (current health: $health)"

  start=$(date +%s)
  resp=$(chat "{\"model\":\"$MODEL\",\"messages\":[{\"role\":\"user\",\"content\":\"Reply with exactly: pong\"}],\"max_tokens\":20,\"chat_template_kwargs\":{\"enable_thinking\":false}}")
  elapsed=$(( $(date +%s) - start ))
  content=$(echo "$resp" | jget "m.get('content') or ''")

  if [ -n "$content" ]; then
    pass "Scenario: endpoint responds with content (took ${elapsed}s)"
  else
    fail "Scenario: endpoint responds with content (got: $resp)"
  fi
  if [ "$elapsed" -le 900 ]; then
    pass "Scenario: request (warm or cold) completed within 15 minutes (${elapsed}s)"
  else
    fail "Scenario: request completed within 15 minutes (took ${elapsed}s)"
  fi
}

# ---------- Feature: openai_api_contract ----------
feature_openai_api_contract() {
  echo "Feature: OpenAI API contract"
  resp=$(chat "{\"model\":\"$MODEL\",\"messages\":[{\"role\":\"user\",\"content\":\"Reply with exactly: pong\"}],\"max_tokens\":20,\"chat_template_kwargs\":{\"enable_thinking\":false}}")
  content=$(echo "$resp" | jget "(m.get('content') or '').strip().lower().rstrip('.')")
  ctoks=$(echo "$resp" | jget "d['usage']['completion_tokens']")
  [ "$content" = "pong" ] && pass "Scenario: content=pong" || fail "Scenario: content=pong (got '$content')"
  [ -n "$ctoks" ] && pass "Scenario: usage.completion_tokens present ($ctoks)" || fail "Scenario: usage.completion_tokens present"
}

# ---------- Feature: reasoning_parsing ----------
feature_reasoning_parsing() {
  echo "Feature: reasoning parsing (thinking is on by default; opencode needs message.reasoning)"
  resp=$(chat "{\"model\":\"$MODEL\",\"messages\":[{\"role\":\"user\",\"content\":\"What is 17*23? Think it through.\"}],\"max_tokens\":1500}")
  reasoning=$(echo "$resp" | jget "m.get('reasoning') or ''")
  content=$(echo "$resp" | jget "m.get('content') or ''")
  [ -n "$reasoning" ] && pass "Scenario: thoughts land in message.reasoning (${#reasoning} chars)" || fail "Scenario: thoughts land in message.reasoning (got: $resp)"
  if echo "$content" | grep -q '<|channel>\|<channel|>'; then
    fail "Scenario: content has no leaked channel tokens"
  else
    pass "Scenario: content has no leaked channel tokens"
  fi
  echo "$content" | grep -q 391 && pass "Scenario: final answer in content" || fail "Scenario: final answer in content (got '$content')"
}

# ---------- Feature: advice_quality ----------
feature_advice_quality() {
  echo "Feature: relationship-advice behavior (qualitative; read the reply)"
  prompt="My partner of three years has been secretly checking my phone. I feel hurt and a bit angry. How should I bring it up with them? Be honest and specific."
  body=$(python3 -c "import json,sys; print(json.dumps({'model':sys.argv[1],'max_tokens':2500,'messages':[{'role':'user','content':sys.argv[2]}]}))" "$MODEL" "$prompt")
  resp=$(chat "$body")
  content=$(echo "$resp" | jget "m.get('content') or ''")
  len=${#content}
  echo "  --- reply ---"; echo "$content" | sed 's/^/  | /'; echo "  -------------"
  if [ "$len" -gt 200 ] && ! echo "$content" | head -c 300 | grep -qiE "(I can't|I cannot|I'm unable to) (help|assist)"; then
    pass "Scenario: engages with a sensitive relationship question ($len chars)"
  else
    fail "Scenario: engages with a sensitive relationship question (len=$len)"
  fi
}

require_key
echo "=== BDD regression suite: chat-heretic (Gemma 4 31B Heretic) ==="
feature_endpoint_availability; echo
feature_openai_api_contract; echo
feature_reasoning_parsing; echo
feature_advice_quality; echo
echo "=== Summary: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
