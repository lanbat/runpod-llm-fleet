#!/usr/bin/env bash
# Install global + project opencode config for the RunPod Qwen3.8-27B fleet.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GLOBAL_CONFIG="${HOME}/.config/opencode/opencode.jsonc"
GLOBAL_RUNTIME="${HOME}/.config/opencode/opencode.json"

# opencode-config.jsonc ships the maintainer's endpoint ID. Set CODING_ENDPOINT_ID to use your own:
#   CODING_ENDPOINT_ID=<your endpoint id> ./scripts/setup-opencode.sh
DEFAULT_ENDPOINT_ID="h8ins1a7nls350"
ENDPOINT_ID="${CODING_ENDPOINT_ID:-$DEFAULT_ENDPOINT_ID}"

echo "=== RunPod opencode setup (endpoint $ENDPOINT_ID) ==="

if ! command -v opencode >/dev/null 2>&1; then
  echo "opencode CLI not found. Install with: npm install -g @opencode/cli" >&2
  exit 1
fi

echo "opencode $(opencode --version)"

mkdir -p "${HOME}/.config/opencode"
sed "s#/v2/${DEFAULT_ENDPOINT_ID}/#/v2/${ENDPOINT_ID}/#g" "$ROOT/opencode-config.jsonc" > "$GLOBAL_CONFIG"
echo "Installed $GLOBAL_CONFIG"
cp "$ROOT/opencode-runtime.json" "$GLOBAL_RUNTIME"
echo "Installed $GLOBAL_RUNTIME"

"$ROOT/scripts/sync-runpod-key.sh"

echo ""
echo "Checking RunPod endpoint auth..."
if curl -sf --max-time 30 \
  "https://api.runpod.ai/v2/${ENDPOINT_ID}/health" \
  -H "Authorization: Bearer $(cat "${HOME}/.config/envman/RUNPOD.key")" >/dev/null; then
  echo "RunPod health check: OK"
else
  echo "RunPod health check failed for endpoint $ENDPOINT_ID: the key may be invalid, the endpoint" >&2
  echo "may not be on this RunPod account (set CODING_ENDPOINT_ID to yours), or it is cold-starting." >&2
  exit 1
fi

echo ""
echo "Listing runpod models..."
opencode models runpod

echo ""
echo "Setup complete."
echo "  Global provider config: $GLOBAL_CONFIG"
echo "  Global runtime config:  $GLOBAL_RUNTIME"
echo "  Project defaults:       $ROOT/.opencode/opencode.json"
echo ""
echo "Usage (scale-to-zero — first request after idle cold-starts the GPU, 1–5+ min):"
echo "  cd $ROOT && opencode           # TUI with project defaults"
echo "  opencode run --model runpod/qwen3.8-27b \"your prompt\""
echo ""
echo "See docs/opencode-setup.md for full documentation."
