#!/usr/bin/env bash
# config.sh — Sourceable helper that reads config.yaml and exports credentials.
# Usage: source "$(dirname "$0")/lib/config.sh"

set -euo pipefail

# Locate config.yaml by walking up from this script's directory.
_CONFIG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
_CONFIG_FILE="${_CONFIG_DIR}/config.yaml"

if [[ ! -f "$_CONFIG_FILE" ]]; then
  echo "ERROR: config.yaml not found at ${_CONFIG_FILE}." >&2
  echo "Copy config.example.yaml and fill in credentials." >&2
  exit 1
fi

# Check yq is available
if ! command -v yq &>/dev/null; then
  echo "ERROR: 'yq' is required but not installed." >&2
  echo "Install with: brew install yq" >&2
  exit 1
fi

# --- JIRA ---
export JIRA_BASE_URL
JIRA_BASE_URL="$(yq '.jira.base_url // ""' "$_CONFIG_FILE")"
export JIRA_EMAIL
JIRA_EMAIL="$(yq '.jira.email // ""' "$_CONFIG_FILE")"
export JIRA_API_TOKEN
JIRA_API_TOKEN="$(yq '.jira.api_token // ""' "$_CONFIG_FILE")"

if [[ -z "$JIRA_BASE_URL" || -z "$JIRA_EMAIL" || -z "$JIRA_API_TOKEN" ]]; then
  echo "ERROR: JIRA configuration incomplete." >&2
  echo "Ensure jira.base_url, jira.email, and jira.api_token are set in config.yaml." >&2
  exit 1
fi

# --- Confluence ---
export CONFLUENCE_BASE_URL
CONFLUENCE_BASE_URL="$(yq '.confluence.base_url // ""' "$_CONFIG_FILE")"

if [[ -z "$CONFLUENCE_BASE_URL" ]]; then
  # Default to jira base_url + /wiki
  CONFLUENCE_BASE_URL="${JIRA_BASE_URL}/wiki"
fi

# --- BrowserStack (optional at load time) ---
export BSTACK_BASE_URL
BSTACK_BASE_URL="$(yq '.browserstack.base_url // ""' "$_CONFIG_FILE")"
export BSTACK_USERNAME
BSTACK_USERNAME="$(yq '.browserstack.username // ""' "$_CONFIG_FILE")"
export BSTACK_API_KEY
BSTACK_API_KEY="$(yq '.browserstack.api_key // ""' "$_CONFIG_FILE")"
export BSTACK_PROJECT_NAME
BSTACK_PROJECT_NAME="$(yq '.browserstack.project_name // ""' "$_CONFIG_FILE")"
export BSTACK_DEFAULT_FOLDER
BSTACK_DEFAULT_FOLDER="$(yq '.browserstack.default_folder // ""' "$_CONFIG_FILE")"

# --- Output ---
export OUTPUT_DIR
OUTPUT_DIR="$(yq '.output.directory // "test-cases"' "$_CONFIG_FILE")"
export OUTPUT_MD_FILENAME
OUTPUT_MD_FILENAME="$(yq '.output.markdown_filename // "{jira_id}-test-cases.md"' "$_CONFIG_FILE")"
export OUTPUT_CSV_FILENAME
OUTPUT_CSV_FILENAME="$(yq '.output.csv_filename // "{jira_id}-test-cases.csv"' "$_CONFIG_FILE")"
