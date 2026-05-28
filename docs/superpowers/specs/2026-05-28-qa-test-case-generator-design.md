# QA Test Case Generator Skill — Design

**Date:** 2026-05-28
**Status:** Approved (pending user review of this document)

## 1. Purpose

A self-contained skill that lets a developer say "Generate test cases for `<JIRA-ID>`" inside GitHub Copilot Chat (in VS Code) and end up with a reviewed set of manual test cases pushed to BrowserStack Test Management, tagged with the JIRA ID. The skill gathers context from JIRA, the parent epic's Confluence EDD/TDD documents, and the relevant source code in the workspace before generating any test case.

The skill is shipped as a **standalone prompt document** plus a few thin shell scripts. It is dropped into any workspace as a folder; no global install.

## 2. Scope

### In scope
- Generating positive, negative, and edge-case manual test cases for a single JIRA ticket per run.
- Fetching the JIRA ticket, its linked items, and its parent epic via the JIRA Cloud REST API.
- Pulling EDD and TDD content from Confluence pages linked on the parent epic via the "Confluence content" remote-links panel.
- Reading source code in the VS Code workspace to inform test design (current implementation, validation logic, error handling, existing test patterns).
- Writing two human-reviewable artifacts per run: a markdown file with full per-test-case detail and a CSV with a flat scan view.
- Pushing approved test cases to BrowserStack Test Management, tagged with the JIRA ID, after explicit user approval.

### Out of scope (anti-scope)
- Generating automated test code (Cypress, Playwright, Selenium, etc.). Different skill.
- Editing existing BrowserStack test cases. Create only.
- JIRA Server / Data Center. Atlassian Cloud only.
- Non-Confluence documents (Google Docs, SharePoint, etc.).
- Multi-ticket batch mode. One JIRA ID per run.

## 3. Architecture

The skill is a folder that lives inside a user's workspace:

```
qa-test-case-generator/
├── PROMPT.md                    # The skill prompt — pasted into Copilot or attached as custom instructions
├── README.md                    # Install, prerequisites, smoke tests, troubleshooting
├── config.example.yaml          # Template for credentials (committed)
├── config.yaml                  # Real credentials (git-ignored)
├── examples/
│   └── sample-testcase.json     # For verifying the BrowserStack push flow
└── scripts/
    ├── jira-get-ticket.sh       # Fetch a JIRA issue by key
    ├── jira-get-epic.sh         # Fetch parent epic + extract Confluence remote links
    ├── jira-fetch-doc.sh        # Fetch a Confluence page as plain text
    └── bstack-push-testcase.sh  # Create one BrowserStack test case
```

**Roles:**

- **`PROMPT.md`** is the brain. Copilot orchestrates the workflow, decides what to fetch, synthesizes context, generates test cases, and triggers pushes.
- **The shell scripts** are deterministic pipes for HTTP calls. Each one does a single API operation, takes simple positional arguments, and prints parseable output to stdout. The prompt never embeds curl commands or API JSON shapes — those are encapsulated in scripts so that an API change requires editing one file, not the prompt.
- **`config.yaml`** holds all credentials and a small set of defaults.

**Tech stack:** bash + `curl` + `jq` + `yq`. All standard or one-line installs on macOS and Linux. No language runtime required.

## 4. Configuration (`config.yaml`)

```yaml
jira:
  base_url: https://yourcompany.atlassian.net
  email: you@company.com
  api_token: <atlassian-api-token>

  # EDD/TDD live as Confluence remote links on the parent epic.
  epic_doc_sources:
    - remote_links
  remote_link_filter: "confluence"

confluence:
  # Same email + API token as JIRA (Atlassian Cloud unifies auth).
  base_url: https://yourcompany.atlassian.net/wiki

browserstack:
  base_url: https://api.browserstack.com/test-management/v2
  username: <bstack-username>
  api_key: <bstack-api-key>
  project_name: "My QA Project"     # resolved to project_id at runtime
  default_folder: null              # if null, skill creates/reuses a folder named after the JIRA ID

output:
  directory: test-cases
  markdown_filename: "{jira_id}-test-cases.md"
  csv_filename: "{jira_id}-test-cases.csv"
```

**Notes:**

- One Atlassian credential pair covers JIRA and Confluence because both sit on the same tenant.
- BrowserStack auth uses `username` + `api_key` (HTTP Basic).
- `project_name` is resolved to `project_id` on first push and cached for the session in `/tmp/bstack-project-<hash>.cache` for 24h to avoid re-resolving on every push.
- If `project_name` does not match exactly, the skill aborts the push with a clear error rather than guessing.

## 5. End-to-end flow

The prompt drives Copilot through five phases.

### Phase 0 — Pre-flight
1. Read `config.yaml`. Abort if missing.
2. Verify `jira.api_token`, `jira.email`, `jira.base_url` are non-empty. Abort if missing.
3. Verify BrowserStack creds are non-empty. If missing, warn but continue — the user might only want the local files.

### Phase 1 — Context gathering
1. `jira-get-ticket.sh <JIRA-ID>` → ticket JSON. Extract title, description, acceptance criteria, status, priority, labels, components, parent epic key, and linked issue keys.
2. For each linked issue (blockers, sub-tasks, "is related to", "depends on"), `jira-get-ticket.sh <KEY>` → one-line summary of relevance.
3. `jira-get-epic.sh <EPIC-KEY>` → epic JSON plus the list of Confluence URLs found in remote links.
4. For each Confluence URL, `jira-fetch-doc.sh <URL>` → page body as plain text.
5. Read repos in the workspace via Copilot's native file tools. Identify the service or module most affected by this ticket. Read its source files, validation logic, error handling, and existing tests. Note the test framework in use.

### Phase 2 — Synthesis (user checkpoint)
Copilot prints a structured analysis to chat (not to file):
- **Testable behaviors** (numbered, derived from acceptance criteria + EDD + TDD).
- **Risk areas** (where could the change regress existing behavior, integration points).
- **Boundary conditions** (every input field, parameter, or state with a range or constraint).
- **Test data requirements** (categories of valid users, invalid tokens, max-length strings, special characters, etc.).

The user reads the synthesis and either says "continue" or "you missed X" before any test cases are generated. Course correction here is cheap.

### Phase 3 — Test generation
Generate Positive, Negative, and Edge Case test cases. Per-test-case structure (preserved from the original prompt):

```
Test Case ID:        TC-<JIRA-ID>-<NNN>
Title:               One-line summary
Category:            Positive | Negative | Edge Case
Priority:            Critical | High | Medium | Low
Description:         2–3 sentences explaining what behavior this validates and why.
Prerequisites:       Environment, user roles, system state, feature flags.
Test Data:           Table — Field | Value | Notes
Test Steps:          Table — Step # | Action | Expected Result
Overall Expected Result
Post-conditions
Linked Requirement:  JIRA ticket ID + acceptance criterion number
```

Write two files to `<workspace>/test-cases/`:

- **`<JIRA-ID>-test-cases.md`** — full per-test-case detail, all cases stacked.
- **`<JIRA-ID>-test-cases.csv`** — one row per test case, columns: `ID, Title, Category, Priority, Linked Requirement, One-Line Description`.

### Phase 4 — Review and push (user checkpoint)
Copilot replies in chat with a summary like:

```
Generated 47 test cases for PROJ-1234.
- Positive: 18 — Negative: 21 — Edge: 8
- File: test-cases/PROJ-1234-test-cases.md
- Scan view: test-cases/PROJ-1234-test-cases.csv

Review the files, then reply:
- `push` to send all 47 to BrowserStack project "<name>" linked to PROJ-1234
- `push TC-PROJ-1234-001,TC-PROJ-1234-005,...` for a subset
- `skip` to keep the local files only
```

On `push` (or a subset list), Copilot loops `bstack-push-testcase.sh` per test case, captures success and failure, and prints a final report:

```
Pushed 45/47 test cases to BrowserStack.
Failed (review and retry):
- TC-PROJ-1234-018: HTTP 400 — "test case title exceeds 255 chars"
- TC-PROJ-1234-031: HTTP 429 — rate limited
```

The user has the local files as the audit trail and a clear list of which IDs need rework or retry.

## 6. Quality rules for generated test cases

These are baked into `PROMPT.md` and apply to every test case Copilot produces:

1. Every test step is atomic — one action, one verification.
2. Steps are reproducible by someone who has never seen the codebase.
3. Expected results are specific. Not "user sees an error" but "user sees error message: 'Invalid email format' below the email input field."
4. Test data is exact values, not placeholders like "[a valid email]".
5. Prerequisites are complete. If a test requires a specific database state, describe how to achieve it.
6. Each test case is independent and executable in isolation.
7. API test cases include the exact HTTP method, endpoint, headers, request body, and expected status code.
8. UI test cases include the exact navigation path, element identifiers (when discoverable from the codebase), and visible text to verify.

## 7. Helper script contracts

All scripts: read `config.yaml` for credentials, accept positional arguments, write JSON or text to stdout, exit non-zero with an error on stderr.

### `scripts/jira-get-ticket.sh`
```
Usage:  jira-get-ticket.sh <ISSUE_KEY>
Exit:   0 success | 1 auth/network | 2 not found
Output: Issue JSON from /rest/api/3/issue/<KEY>?expand=names,renderedFields
```

### `scripts/jira-get-epic.sh`
```
Usage:  jira-get-epic.sh <EPIC_KEY>
Exit:   0 success | 1 auth/network | 2 not found
Output: { "epic": {...}, "confluence_links": [{ "title", "url", "globalId" }, ...] }
```
Filters remote links where `application.type` contains `"confluence"` or `globalId` indicates a Confluence page reference.

### `scripts/jira-fetch-doc.sh`
```
Usage:  jira-fetch-doc.sh <CONFLUENCE_PAGE_URL>
Exit:   0 success | 1 auth/network | 2 not found | 3 URL not parseable
Output: Page title on line 1, blank line, body as plain text (stripped from storage format).
```

### `scripts/bstack-push-testcase.sh`
```
Usage:  bstack-push-testcase.sh <JIRA_ID> <TEST_CASE_JSON_FILE> [--dry-run]
Exit:   0 success | 1 auth/network | 2 validation error | 3 rate limit
Output: { "test_case_id": "<bstack-id>", "url": "<bstack-url>" }
```

Test case JSON shape (the prompt writes one of these per case before invoking the script):

```json
{
  "name": "Login fails with invalid email format",
  "preconditions": "User on /login page; account exists",
  "test_steps": [
    { "step": "Enter 'not-an-email' in email field", "expected_result": "Field accepts the input" },
    { "step": "Click Submit", "expected_result": "Error 'Invalid email format' appears below email field" }
  ],
  "expected_result": "User remains on /login; no session cookie set",
  "priority": "high",
  "tags": ["PROJ-1234", "auth", "negative"],
  "custom_fields": { "category": "Negative", "jira_id": "PROJ-1234" }
}
```

The script:
1. Resolves `project_name` → `project_id` on first call (cached 24h).
2. Creates or reuses a BrowserStack folder named after `<JIRA_ID>` if `default_folder` is null.
3. POSTs the test case to `/projects/<project_id>/folders/<folder_id>/test-cases`.
4. Always tags with the JIRA ID and adds `jira_id` as a custom field for traceability.
5. With `--dry-run`, prints the resolved curl command and JSON body but does not execute.

## 8. Error handling

Pragmatic by default — abort only on credential or auth failures.

| Situation | Behavior |
|---|---|
| `config.yaml` missing or unreadable | Abort. Message: "config.yaml not found at <path>. Copy config.example.yaml and fill in credentials." |
| JIRA auth fails (401, 403) | Abort. Message: "JIRA authentication failed. Check `jira.email` and `jira.api_token` in config.yaml." |
| Confluence auth fails (401, 403) | Abort. Same kind of message, scoped to Confluence. |
| BrowserStack auth fails (401, 403) on push | Abort the push step. Local files are kept. User can retry. |
| Parent epic has no Confluence remote links | Continue. Add a banner to the markdown: `⚠️ EDD/TDD not found on parent epic — coverage may have gaps.` |
| A specific Confluence page returns 404 | Continue. Note in synthesis: `Could not fetch <url>: 404`. |
| BrowserStack push partial failure | Continue pushing the rest. Report failed IDs and reasons in the final summary. |
| BrowserStack 429 (rate limit) | Script retries with exponential backoff up to 3 times before giving up on that test case. |
| `project_name` not found in BrowserStack | Abort the push. Message: "BrowserStack project '<name>' not found. Verify `browserstack.project_name` in config.yaml." |

## 9. Testing the skill itself

The skill is a prompt + four scripts. There is no automated test runner — the smoke commands in the README are the test suite.

**Per-script smoke tests:**
- `./scripts/jira-get-ticket.sh <real ticket key>` → JSON containing `summary`.
- `./scripts/jira-get-epic.sh <real epic key>` → response with non-null `confluence_links`.
- `./scripts/jira-fetch-doc.sh <real Confluence URL>` → plain text starting with the page title.
- `./scripts/bstack-push-testcase.sh DRY-1 examples/sample-testcase.json --dry-run` → prints the would-be curl call without writing to BrowserStack.

**Prompt-level verification:** the user runs the full skill once on a low-stakes JIRA ticket and reviews both files plus the BrowserStack push result.

## 10. README outline

```
README.md
├── What this is (2 sentences)
├── Prerequisites (bash, curl, jq, yq, JIRA token, BrowserStack creds)
├── Install (copy folder, copy config.example.yaml → config.yaml, gitignore, chmod)
├── Quick test (the four smoke commands above)
├── Usage (paste PROMPT.md into Copilot, ask it to generate test cases)
├── What this does NOT do (the anti-scope list)
├── Troubleshooting (auth errors, restricted Confluence spaces, BrowserStack 400s, rate limits)
└── Where to file issues / extend
```

## 11. Open questions and follow-ups

None blocking. Items the user may want to revisit later:

- Adding a true `.xlsx` output via a Python helper for teams that prefer Excel over CSV.
- Adding a multi-ticket batch wrapper if the single-ticket flow becomes routine.
- Supporting JIRA Server / Data Center if the org migrates off Cloud.

## 12. File outputs at runtime

After a successful run for `PROJ-1234` in a workspace `~/dev/myrepo/`:

```
~/dev/myrepo/
└── test-cases/
    ├── PROJ-1234-test-cases.md     # full per-test-case detail
    └── PROJ-1234-test-cases.csv    # flat scan view
```

And, on push approval, N test cases created in BrowserStack Test Management under the configured project, in a folder named `PROJ-1234` (unless `default_folder` is set), each tagged with `PROJ-1234`.
