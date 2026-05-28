#!/usr/bin/env bash
# bstack-push-testcase.sh — Push one test case to BrowserStack Test Management.
# Usage: bstack-push-testcase.sh <JIRA_ID> <TEST_CASE_JSON_FILE> [--dry-run]
# Exit:  0 success | 1 auth/network | 2 validation error | 3 rate limit

set -euo pipefail

if [[ "${1:-}" == "--help" || -z "${1:-}" || -z "${2:-}" ]]; then
  echo "Usage: bstack-push-testcase.sh <JIRA_ID> <TEST_CASE_JSON_FILE> [--dry-run]"
  echo ""
  echo "Pushes a single test case to BrowserStack Test Management."
  echo ""
  echo "Arguments:"
  echo "  JIRA_ID              The JIRA ticket key (used for folder name and tagging)"
  echo "  TEST_CASE_JSON_FILE  Path to a JSON file with the test case payload"
  echo "  --dry-run            Print the curl command without executing"
  echo ""
  echo "Exit codes:"
  echo "  0  Success"
  echo "  1  Authentication/network failure or project not found"
  echo "  2  Validation error (HTTP 4xx, not 401/403/429)"
  echo "  3  Rate limited (HTTP 429) after 3 retries"
  exit 0
fi

JIRA_ID="$1"
TC_FILE="$2"
DRY_RUN="${3:-}"

# Source config
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "${SCRIPT_DIR}/lib/config.sh"

# Validate BrowserStack creds
if [[ -z "$BSTACK_BASE_URL" || -z "$BSTACK_USERNAME" || -z "$BSTACK_API_KEY" ]]; then
  echo "ERROR: BrowserStack configuration incomplete." >&2
  echo "Ensure browserstack.base_url, username, and api_key are set." >&2
  exit 1
fi

if [[ ! -f "$TC_FILE" ]]; then
  echo "ERROR: Test case file not found: ${TC_FILE}" >&2
  exit 1
fi

# --- Resolve project_name → project_id (cached 24h) ---
CACHE_KEY=$(echo -n "$BSTACK_PROJECT_NAME" | shasum | cut -d' ' -f1)
CACHE_FILE="/tmp/bstack-project-${CACHE_KEY}.cache"
PROJECT_ID=""

if [[ -f "$CACHE_FILE" ]]; then
  # Check if cache is less than 24h old
  CACHE_AGE=$(( $(date +%s) - $(stat -f %m "$CACHE_FILE" 2>/dev/null || stat -c %Y "$CACHE_FILE" 2>/dev/null) ))
  if [[ "$CACHE_AGE" -lt 86400 ]]; then
    PROJECT_ID=$(cat "$CACHE_FILE")
  fi
fi

if [[ -z "$PROJECT_ID" ]]; then
  PROJ_RESPONSE=$(mktemp)
  PROJ_CODE=$(curl -s -o "$PROJ_RESPONSE" -w "%{http_code}" \
    -u "${BSTACK_USERNAME}:${BSTACK_API_KEY}" \
    -H "Accept: application/json" \
    "${BSTACK_BASE_URL}/projects")

  if [[ "$PROJ_CODE" != "200" ]]; then
    echo "ERROR: BrowserStack API returned HTTP ${PROJ_CODE} when listing projects." >&2
    cat "$PROJ_RESPONSE" >&2
    rm -f "$PROJ_RESPONSE"
    exit 1
  fi

  PROJECT_ID=$(jq -r --arg name "$BSTACK_PROJECT_NAME" \
    '.projects[] | select(.name == $name) | .id // empty' "$PROJ_RESPONSE" | head -1)

  rm -f "$PROJ_RESPONSE"

  if [[ -z "$PROJECT_ID" ]]; then
    echo "ERROR: BrowserStack project '${BSTACK_PROJECT_NAME}' not found." >&2
    echo "Verify browserstack.project_name in config.yaml." >&2
    exit 1
  fi

  echo "$PROJECT_ID" > "$CACHE_FILE"
fi

# --- Resolve or create folder ---
FOLDER_NAME="${BSTACK_DEFAULT_FOLDER:-$JIRA_ID}"
FOLDER_ID=""

# List existing folders
FOLDERS_RESPONSE=$(mktemp)
FOLDERS_CODE=$(curl -s -o "$FOLDERS_RESPONSE" -w "%{http_code}" \
  -u "${BSTACK_USERNAME}:${BSTACK_API_KEY}" \
  -H "Accept: application/json" \
  "${BSTACK_BASE_URL}/projects/${PROJECT_ID}/folders")

if [[ "$FOLDERS_CODE" == "200" ]]; then
  FOLDER_ID=$(jq -r --arg name "$FOLDER_NAME" \
    '.folders[]? | select(.name == $name) | .id // empty' "$FOLDERS_RESPONSE" | head -1)
fi
rm -f "$FOLDERS_RESPONSE"

# Create folder if it doesn't exist
if [[ -z "$FOLDER_ID" ]]; then
  CREATE_FOLDER_RESPONSE=$(mktemp)
  CREATE_FOLDER_CODE=$(curl -s -o "$CREATE_FOLDER_RESPONSE" -w "%{http_code}" \
    -u "${BSTACK_USERNAME}:${BSTACK_API_KEY}" \
    -H "Content-Type: application/json" \
    -H "Accept: application/json" \
    -X POST \
    -d "{\"name\": \"${FOLDER_NAME}\"}" \
    "${BSTACK_BASE_URL}/projects/${PROJECT_ID}/folders")

  if [[ "$CREATE_FOLDER_CODE" =~ ^2 ]]; then
    FOLDER_ID=$(jq -r '.id // .folder.id // empty' "$CREATE_FOLDER_RESPONSE")
  else
    echo "ERROR: Failed to create BrowserStack folder '${FOLDER_NAME}' (HTTP ${CREATE_FOLDER_CODE})." >&2
    cat "$CREATE_FOLDER_RESPONSE" >&2
    rm -f "$CREATE_FOLDER_RESPONSE"
    exit 2
  fi
  rm -f "$CREATE_FOLDER_RESPONSE"
fi

# --- Prepare the test case payload ---
# Ensure JIRA_ID is in tags and custom_fields
TC_PAYLOAD=$(jq --arg jira_id "$JIRA_ID" '
  .tags = ((.tags // []) + [$jira_id] | unique) |
  .custom_fields = ((.custom_fields // {}) + { jira_id: $jira_id })
' "$TC_FILE")

# --- Build the endpoint URL ---
PUSH_URL="${BSTACK_BASE_URL}/projects/${PROJECT_ID}/folders/${FOLDER_ID}/test-cases"

# --- Dry run mode ---
if [[ "$DRY_RUN" == "--dry-run" ]]; then
  echo "DRY RUN — would execute:"
  echo ""
  echo "curl -s -X POST \\"
  echo "  -u '${BSTACK_USERNAME}:***' \\"
  echo "  -H 'Content-Type: application/json' \\"
  echo "  -H 'Accept: application/json' \\"
  echo "  '${PUSH_URL}' \\"
  echo "  -d '$(echo "$TC_PAYLOAD" | jq -c .)'"
  exit 0
fi

# --- Push with retry on 429 ---
MAX_RETRIES=3
RETRY_DELAY=1

for (( attempt=1; attempt<=MAX_RETRIES; attempt++ )); do
  PUSH_RESPONSE=$(mktemp)
  PUSH_CODE=$(curl -s -o "$PUSH_RESPONSE" -w "%{http_code}" \
    -u "${BSTACK_USERNAME}:${BSTACK_API_KEY}" \
    -H "Content-Type: application/json" \
    -H "Accept: application/json" \
    -X POST \
    -d "$TC_PAYLOAD" \
    "$PUSH_URL")

  case "$PUSH_CODE" in
    200|201)
      # Success — extract test case ID and URL
      TC_ID=$(jq -r '.id // .test_case.id // "unknown"' "$PUSH_RESPONSE")
      TC_URL="${BSTACK_BASE_URL}/projects/${PROJECT_ID}/test-cases/${TC_ID}"
      jq -n --arg id "$TC_ID" --arg url "$TC_URL" '{ test_case_id: $id, url: $url }'
      rm -f "$PUSH_RESPONSE"
      exit 0
      ;;
    401|403)
      echo "ERROR: BrowserStack authentication failed (HTTP ${PUSH_CODE})." >&2
      echo "Check browserstack.username and browserstack.api_key in config.yaml." >&2
      rm -f "$PUSH_RESPONSE"
      exit 1
      ;;
    429)
      if [[ $attempt -lt $MAX_RETRIES ]]; then
        echo "Rate limited (429). Retrying in ${RETRY_DELAY}s... (attempt ${attempt}/${MAX_RETRIES})" >&2
        sleep "$RETRY_DELAY"
        RETRY_DELAY=$((RETRY_DELAY * 2))
        rm -f "$PUSH_RESPONSE"
      else
        echo "ERROR: BrowserStack rate limit (HTTP 429) after ${MAX_RETRIES} retries." >&2
        rm -f "$PUSH_RESPONSE"
        exit 3
      fi
      ;;
    *)
      echo "ERROR: BrowserStack returned HTTP ${PUSH_CODE}." >&2
      cat "$PUSH_RESPONSE" >&2
      rm -f "$PUSH_RESPONSE"
      exit 2
      ;;
  esac
done
