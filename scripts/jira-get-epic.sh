#!/usr/bin/env bash
# jira-get-epic.sh — Fetch a JIRA epic + extract Confluence remote links.
# Usage: jira-get-epic.sh <EPIC_KEY>
# Exit:  0 success | 1 auth/network | 2 not found

set -euo pipefail

if [[ "${1:-}" == "--help" || -z "${1:-}" ]]; then
  echo "Usage: jira-get-epic.sh <EPIC_KEY>"
  echo ""
  echo "Fetches a JIRA epic and its remote links, filters to Confluence"
  echo "links, and prints a combined JSON object to stdout."
  echo ""
  echo "Output shape:"
  echo '  { "epic": {...}, "confluence_links": [{ "title", "url", "globalId" }] }'
  echo ""
  echo "Exit codes:"
  echo "  0  Success"
  echo "  1  Authentication or network failure"
  echo "  2  Epic not found (HTTP 404)"
  exit 0
fi

EPIC_KEY="$1"

# Source config
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "${SCRIPT_DIR}/lib/config.sh"

# --- Fetch the epic issue ---
EPIC_RESPONSE=$(mktemp)
EPIC_CODE=$(curl -s -o "$EPIC_RESPONSE" -w "%{http_code}" \
  -u "${JIRA_EMAIL}:${JIRA_API_TOKEN}" \
  -H "Accept: application/json" \
  "${JIRA_BASE_URL}/rest/api/3/issue/${EPIC_KEY}?expand=names,renderedFields")

case "$EPIC_CODE" in
  200) ;;
  401|403)
    echo "ERROR: JIRA authentication failed (HTTP ${EPIC_CODE})." >&2
    rm -f "$EPIC_RESPONSE"
    exit 1
    ;;
  404)
    echo "ERROR: JIRA epic '${EPIC_KEY}' not found (HTTP 404)." >&2
    rm -f "$EPIC_RESPONSE"
    exit 2
    ;;
  *)
    echo "ERROR: JIRA API returned HTTP ${EPIC_CODE} for epic." >&2
    cat "$EPIC_RESPONSE" >&2
    rm -f "$EPIC_RESPONSE"
    exit 1
    ;;
esac

# --- Fetch remote links ---
LINKS_RESPONSE=$(mktemp)
LINKS_CODE=$(curl -s -o "$LINKS_RESPONSE" -w "%{http_code}" \
  -u "${JIRA_EMAIL}:${JIRA_API_TOKEN}" \
  -H "Accept: application/json" \
  "${JIRA_BASE_URL}/rest/api/3/issue/${EPIC_KEY}/remotelink")

CONFLUENCE_LINKS="[]"
if [[ "$LINKS_CODE" == "200" ]]; then
  # Filter to Confluence links: application.type contains "confluence"
  # or globalId contains "pageId="
  CONFLUENCE_LINKS=$(jq '[
    .[] | select(
      (.application.type // "" | ascii_downcase | contains("confluence")) or
      (.globalId // "" | contains("pageId="))
    ) | {
      title: (.object.title // "Untitled"),
      url: (.object.url // ""),
      globalId: (.globalId // "")
    }
  ]' "$LINKS_RESPONSE")
fi

# --- Combine and output ---
jq -n \
  --argjson epic "$(cat "$EPIC_RESPONSE")" \
  --argjson links "$CONFLUENCE_LINKS" \
  '{ epic: $epic, confluence_links: $links }'

# Cleanup
rm -f "$EPIC_RESPONSE" "$LINKS_RESPONSE"
exit 0
