#!/usr/bin/env bash
# jira-fetch-doc.sh — Fetch a Confluence page as plain text.
# Usage: jira-fetch-doc.sh <CONFLUENCE_PAGE_URL>
# Exit:  0 success | 1 auth/network | 2 not found | 3 URL not parseable

set -euo pipefail

if [[ "${1:-}" == "--help" || -z "${1:-}" ]]; then
  echo "Usage: jira-fetch-doc.sh <CONFLUENCE_PAGE_URL>"
  echo ""
  echo "Fetches a Confluence page and prints it as plain text."
  echo "Line 1: page title. Line 2: blank. Lines 3+: body text."
  echo ""
  echo "Supported URL shapes:"
  echo "  https://<host>/wiki/spaces/<SPACE>/pages/<ID>/<slug>"
  echo "  https://<host>/wiki/pages/viewpage.action?pageId=<ID>"
  echo ""
  echo "Exit codes:"
  echo "  0  Success"
  echo "  1  Authentication or network failure"
  echo "  2  Page not found (HTTP 404)"
  echo "  3  URL not parseable (cannot extract page ID)"
  exit 0
fi

PAGE_URL="$1"

# Source config
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "${SCRIPT_DIR}/lib/config.sh"

# --- Extract page ID from URL ---
PAGE_ID=""

# Pattern 1: /wiki/spaces/<SPACE>/pages/<ID>/...
if [[ "$PAGE_URL" =~ /pages/([0-9]+) ]]; then
  PAGE_ID="${BASH_REMATCH[1]}"
# Pattern 2: pageId=<ID>
elif [[ "$PAGE_URL" =~ pageId=([0-9]+) ]]; then
  PAGE_ID="${BASH_REMATCH[1]}"
fi

if [[ -z "$PAGE_ID" ]]; then
  echo "ERROR: Cannot extract page ID from URL: ${PAGE_URL}" >&2
  echo "Expected /pages/<ID>/ or pageId=<ID> in the URL." >&2
  exit 3
fi

# --- Fetch the page content ---
DOC_RESPONSE=$(mktemp)
DOC_CODE=$(curl -s -o "$DOC_RESPONSE" -w "%{http_code}" \
  -u "${JIRA_EMAIL}:${JIRA_API_TOKEN}" \
  -H "Accept: application/json" \
  "${CONFLUENCE_BASE_URL}/rest/api/content/${PAGE_ID}?expand=body.storage,title")

case "$DOC_CODE" in
  200) ;;
  401|403)
    echo "ERROR: Confluence authentication failed (HTTP ${DOC_CODE})." >&2
    echo "Check jira.email and jira.api_token in config.yaml." >&2
    rm -f "$DOC_RESPONSE"
    exit 1
    ;;
  404)
    echo "ERROR: Confluence page not found (HTTP 404). URL: ${PAGE_URL}" >&2
    rm -f "$DOC_RESPONSE"
    exit 2
    ;;
  *)
    echo "ERROR: Confluence API returned HTTP ${DOC_CODE}." >&2
    cat "$DOC_RESPONSE" >&2
    rm -f "$DOC_RESPONSE"
    exit 1
    ;;
esac

# --- Extract title and body, strip HTML tags ---
TITLE=$(jq -r '.title // "Untitled"' "$DOC_RESPONSE")
BODY=$(jq -r '.body.storage.value // ""' "$DOC_RESPONSE" | sed 's/<[^>]*>//g' | sed '/^$/d')

echo "$TITLE"
echo ""
echo "$BODY"

rm -f "$DOC_RESPONSE"
exit 0
