#!/usr/bin/env bash
# Validate opencode + RunPod provider wiring.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KEY_FILE="${HOME}/.config/envman/RUNPOD.key"
GLOBAL_CONFIG="${HOME}/.config/opencode/opencode.jsonc"
failures=0

# Check the endpoint opencode will actually use: CODING_ENDPOINT_ID if set, else the one in the
# installed provider config, else the maintainer's default.
ENDPOINT_ID="${CODING_ENDPOINT_ID:-}"
if [ -z "$ENDPOINT_ID" ] && [ -f "$GLOBAL_CONFIG" ]; then
  ENDPOINT_ID=$(grep -o '/v2/[A-Za-z0-9]*/openai' "$GLOBAL_CONFIG" | head -1 | cut -d/ -f3 || true)
fi
ENDPOINT_ID="${ENDPOINT_ID:-h8ins1a7nls350}"

pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; failures=$((failures + 1)); }

echo "=== opencode validation ==="

if command -v opencode >/dev/null 2>&1; then
  pass "opencode CLI installed ($(opencode --version))"
else
  fail "opencode CLI not installed (npm install -g @opencode/cli)"
fi

if [ -f "$GLOBAL_CONFIG" ]; then
  pass "provider config exists ($GLOBAL_CONFIG)"
  if grep -q '{file:~/.config/envman/RUNPOD.key}' "$GLOBAL_CONFIG"; then
    pass "provider config uses file-based API key"
  else
    fail "provider config should use {file:~/.config/envman/RUNPOD.key} (not {env:...})"
  fi
else
  fail "provider config missing ($GLOBAL_CONFIG) — run scripts/setup-opencode.sh"
fi

GLOBAL_RUNTIME="${HOME}/.config/opencode/opencode.json"
if [ -f "$GLOBAL_RUNTIME" ]; then
  pass "global runtime config exists ($GLOBAL_RUNTIME)"
  if grep -q '"disable": true' "$GLOBAL_RUNTIME" && grep -q '"plan"' "$GLOBAL_RUNTIME"; then
    pass "plan agent is disabled globally"
  else
    fail "plan agent should be disabled in $GLOBAL_RUNTIME"
  fi
  if grep -q '"plan_enter": "deny"' "$GLOBAL_RUNTIME" && grep -q '"plan_exit": "deny"' "$GLOBAL_RUNTIME"; then
    pass "plan mode entry/exit denied globally"
  else
    fail "plan_enter/plan_exit should be deny in $GLOBAL_RUNTIME"
  fi
  if grep -q '"default_agent": "build"' "$GLOBAL_RUNTIME"; then
    pass "default agent is build (not plan)"
  else
    fail "default_agent should be build in $GLOBAL_RUNTIME"
  fi
else
  fail "global runtime config missing ($GLOBAL_RUNTIME)"
fi

MONOREPO_CONFIG="/home/traph/projects/lanbat/.opencode/opencode.json"
# Maintainer-only layout; skip on machines where the monorepo isn't checked out.
if [ -d "$(dirname "$(dirname "$MONOREPO_CONFIG")")" ]; then
  if [ -f "$MONOREPO_CONFIG" ]; then
    pass "lanbat monorepo config exists ($MONOREPO_CONFIG)"
  else
    fail "lanbat monorepo config missing ($MONOREPO_CONFIG)"
  fi
fi

if [ -f "$ROOT/.opencode/opencode.json" ]; then
  pass "project config exists ($ROOT/.opencode/opencode.json)"
  if grep -q '"mode": "subagent"' "$ROOT/.opencode/opencode.json"; then
    fail "default agent must not be a subagent — remove mode: subagent from build agent"
  else
    pass "project default agent is not a subagent"
  fi
  # Plan agent is intentionally enabled in this repo; the build agent must not be able to enter plan mode.
  if grep -q '"plan_enter": "deny"' "$ROOT/.opencode/opencode.json"; then
    pass "project build agent denies plan_enter"
  else
    fail "project build agent should deny plan_enter ($ROOT/.opencode/opencode.json)"
  fi
else
  fail "project config missing ($ROOT/.opencode/opencode.json)"
fi

if [ -f "$KEY_FILE" ]; then
  perms=$(stat -c '%a' "$KEY_FILE" 2>/dev/null || stat -f '%OLp' "$KEY_FILE")
  if [ "$perms" = "600" ]; then
    pass "API key file exists with mode 600 ($KEY_FILE)"
  else
    fail "API key file should be mode 600 (got $perms): chmod 600 $KEY_FILE"
  fi
else
  fail "API key file missing ($KEY_FILE) — run scripts/sync-runpod-key.sh"
fi

if [ -f "$KEY_FILE" ]; then
  http_code=$(curl -sS -o /tmp/runpod-health.json -w '%{http_code}' --max-time 30 \
    "https://api.runpod.ai/v2/${ENDPOINT_ID}/health" \
    -H "Authorization: Bearer $(cat "$KEY_FILE")" || echo "000")
  if [ "$http_code" = "200" ]; then
    pass "RunPod health endpoint returns 200 (endpoint $ENDPOINT_ID)"
  elif [ "$http_code" = "401" ]; then
    fail "RunPod returned 401 for endpoint $ENDPOINT_ID — key file is empty/invalid, or the endpoint isn't on this key's account (re-run setup-opencode.sh with CODING_ENDPOINT_ID=<your endpoint id>)"
  else
    fail "RunPod health check returned HTTP $http_code"
  fi
fi

if command -v opencode >/dev/null 2>&1; then
  if opencode models runpod 2>&1 | grep -q 'runpod/qwen3.8-27b'; then
    pass "opencode lists runpod/qwen3.8-27b"
  else
    fail "opencode does not list runpod/qwen3.8-27b"
  fi
fi

echo ""
if [ "$failures" -eq 0 ]; then
  echo "All checks passed."
  exit 0
else
  echo "$failures check(s) failed."
  exit 1
fi
