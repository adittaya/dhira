#!/usr/bin/env bash
# sync-codespace-url.sh
#
# Trigger the GitHub Action workflow in adittaya/dhira to update Cloudflare Pages
# with the current Codespace URL. This is called by a Codespace when its URL changes
# (or by Render when it detects a Codespace URL change via /worker/register).
#
# Usage:
#   ./scripts/sync-codespace-url.sh <new-codespace-url> [github-token]
#
# Required env vars (if GITHUB_TOKEN not passed as arg):
#   GITHUB_TOKEN — GitHub token with access to adittaya/dhira repo
#
# Required secrets in adittaya/dhira repo:
#   CLOUDFLARE_API_TOKEN — Cloudflare API token with Pages:Edit
#   CLOUDFLARE_ACCOUNT_ID — Cloudflare account ID
#   CLOUDFLARE_PAGES_PROJECT — Cloudflare Pages project name

set -euo pipefail

NEW_URL="${1:-}"
GITHUB_TOKEN="${2:-${GITHUB_TOKEN:-}}"

if [ -z "$NEW_URL" ]; then
  echo "Usage: $0 <new-codespace-url> [github-token]"
  echo ""
  echo "Example: $0 https://dhira-codespace-1-xxx.github.dev"
  exit 1
fi

if [ -z "$GITHUB_TOKEN" ]; then
  echo "❌ GITHUB_TOKEN not provided and not set in environment"
  echo "   Pass it as 2nd argument or set GITHUB_TOKEN env var"
  exit 1
fi

REPO_OWNER="adittaya"
REPO_NAME="dhira"
EVENT_TYPE="codespace-url-changed"

echo "📤 Triggering GitHub Action: $REPO_OWNER/$REPO_NAME"
echo "   Event: $EVENT_TYPE"
echo "   URL: $NEW_URL"

RESPONSE=$(curl -s -X POST "https://api.github.com/repos/$REPO_OWNER/$REPO_NAME/dispatches" \
  -H "Authorization: token $GITHUB_TOKEN" \
  -H "Accept: application/vnd.github+json" \
  -H "X-GitHub-Api-Version: 2022-11-28" \
  -d "{
    \"event_type\": \"$EVENT_TYPE\",
    \"client_payload\": {
      \"url\": \"$NEW_URL\"
    }
  }")

HTTP_CODE=$(echo "$RESPONSE" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('status','?'))" 2>/dev/null || echo "?")

if [ -z "$RESPONSE" ] || echo "$RESPONSE" | grep -q '"message"'; then
  echo "❌ Failed to trigger GitHub Action"
  echo "$RESPONSE"
  exit 1
fi

echo "✅ GitHub Action triggered successfully"
echo "   Cloudflare Pages will update VITE_API_BASE_URL and redeploy"
