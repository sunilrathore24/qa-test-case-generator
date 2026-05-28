#!/usr/bin/env bash
# jira-get-ticket.sh — Fetch a JIRA issue by key.
# Usage: jira-get-ticket.sh <ISSUE_KEY>
# Exit:  0 success | 1 auth/network | 2 not found

set -euo pipefail

if [[ "${1:-}" == "--help" || -z "${1:-}" ]]; then
  echo "Usage: jira-get-ticket.sh <ISSUE_KEY>"
  echo ""
  echo "Fetches a JIRA issue and prints the full JSON to stdout."
  echo ""
  echo "Exit codes:"
  echo "  0  Success"
  echo "  1  Authentication or network failure"
  echo "  2  Ticket not found (HTTP 404)"
  exit 0
fi

ISSUE_KEY="$1"

# Source config
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "${SCRIPT_DIR}/lib/config.sh"

# Make the API call
HTTP_RESPONSE=$(mktemp)
HTTP_CODE=$(curl -s -o "$HTTP_RESPONSE" -w "%{http_code}" \
  -u "${JIRA_EMAIL}:${JIRA_API_TOKEN}" \
  -H "Accept: application/json" \
  "${JIRA_BASE_URL}/rest/api/3/issue/${ISSUE_KEY}?expand=names,renderedFields")

case "$HTTP_CODE" in
  200)
    cat "$HTTP_RESPONSE"
    rm -f "$HTTP_RESPONSE"
    exit 0
    ;;
  401|403)
    echo "ERROR: JIRA authentication failed (HTTP ${HTTP_CODE})." >&2
    echo "Check jira.email and jira.api_token in config.yaml." >&2
    rm -f "$HTTP_RESPONSE"
    exit 1
    ;;
  404)
    echo "ERROR: JIRA ticket '${ISSUE_KEY}' not found (HTTP 404)." >&2
    rm -f "$HTTP_RESPONSE"
    exit 2
    ;;
  *)
    echo "ERROR: JIRA API returned HTTP ${HTTP_CODE}." >&2
    cat "$HTTP_RESPONSE" >&2
    rm -f "$HTTP_RESPONSE"
    exit 1
    ;;
esac
