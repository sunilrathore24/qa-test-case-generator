# QA Test Case Generator

A self-contained skill for GitHub Copilot Chat that generates exhaustive manual test cases from a JIRA ticket and pushes them to BrowserStack Test Management.

## Prerequisites

- **bash** (macOS/Linux default)
- **curl** (pre-installed on macOS/Linux)
- **jq** — JSON processor: `brew install jq`
- **yq** — YAML processor: `brew install yq`
- **JIRA API token** — [Generate here](https://id.atlassian.com/manage-profile/security/api-tokens)
- **BrowserStack credentials** — Username + Access Key from [BrowserStack Settings](https://www.browserstack.com/accounts/settings)

## Install

1. Copy the `qa-test-case-generator/` folder into your VS Code workspace root.
2. Create your config file:
   ```bash
   cp qa-test-case-generator/config.example.yaml qa-test-case-generator/config.yaml
   ```
3. Fill in your credentials in `config.yaml`.
4. Add `config.yaml` to your project's `.gitignore` (already handled by the skill's own `.gitignore`).
5. Make scripts executable:
   ```bash
   chmod +x qa-test-case-generator/scripts/*.sh
   ```

## Quick Test (Smoke Commands)

Run these from your workspace root to verify the setup:

```bash
# Test JIRA connection (replace with a real ticket key)
./qa-test-case-generator/scripts/jira-get-ticket.sh PROJ-1234

# Test epic + Confluence link extraction (replace with a real epic key)
./qa-test-case-generator/scripts/jira-get-epic.sh PROJ-100

# Test Confluence page fetch (replace with a real URL)
./qa-test-case-generator/scripts/jira-fetch-doc.sh "https://yourcompany.atlassian.net/wiki/spaces/X/pages/12345/My-Page"

# Test BrowserStack push (dry run — no real data written)
./qa-test-case-generator/scripts/bstack-push-testcase.sh DRY-1 qa-test-case-generator/examples/sample-testcase.json --dry-run
```

Each command should exit 0 and print output. If you see auth errors, double-check your `config.yaml` values.

## Usage

1. Open GitHub Copilot Chat in VS Code.
2. Paste the contents of `qa-test-case-generator/PROMPT.md` into the chat (or attach it as a custom instruction / agent file).
3. Say: **"Generate test cases for PROJ-1234"** (replace with your ticket ID).
4. Copilot will:
   - Fetch the JIRA ticket, linked issues, parent epic, and EDD/TDD from Confluence.
   - Analyze the relevant source code in your workspace.
   - Present a **synthesis** (testable behaviors, risks, boundaries, test data needs).
   - **Wait for your confirmation** before generating test cases.
5. After you say "continue", Copilot generates test cases and writes:
   - `test-cases/PROJ-1234-test-cases.md` (full detail)
   - `test-cases/PROJ-1234-test-cases.csv` (scan view for Excel)
6. Review the files, then reply:
   - `push` — send all test cases to BrowserStack
   - `push TC-PROJ-1234-001,TC-PROJ-1234-005` — push a subset
   - `skip` — keep local files only

## What This Does NOT Do

- **No automated test code.** Generates manual test cases only, not Cypress/Playwright/Selenium scripts.
- **No editing existing test cases.** Only creates new ones in BrowserStack.
- **No JIRA Server/Data Center.** Atlassian Cloud only.
- **No non-Confluence documents.** EDD/TDD must be linked as Confluence pages on the parent epic.
- **No multi-ticket batch mode.** One JIRA ID per run.

## Troubleshooting

| Problem | Cause | Fix |
|---------|-------|-----|
| `JIRA authentication failed (HTTP 401)` | Token expired or wrong email | Regenerate your [API token](https://id.atlassian.com/manage-profile/security/api-tokens) and update `config.yaml` |
| `JIRA ticket not found (HTTP 404)` | Wrong ticket key or no access | Verify the key and that your account can see the ticket |
| `Confluence page not found (HTTP 404)` | Page in a restricted space | Ask the space admin for access, or skip this page |
| `Cannot extract page ID from URL` | Unexpected Confluence URL format | Manually find the page ID and use the `pageId=` URL format |
| `BrowserStack project not found` | Typo in `project_name` | Check the exact project name in BrowserStack UI and update `config.yaml` |
| `BrowserStack HTTP 400` | Field too long or invalid value | Check BrowserStack's field limits (title max 255 chars) |
| `BrowserStack HTTP 429` | Rate limited | Script retries 3x automatically. If persistent, wait a few minutes. |
| `yq: command not found` | yq not installed | Run `brew install yq` |

## File Structure

```
qa-test-case-generator/
├── PROMPT.md                    # The skill prompt (paste into Copilot)
├── README.md                    # This file
├── config.example.yaml          # Template (committed to git)
├── config.yaml                  # Your credentials (git-ignored)
├── examples/
│   └── sample-testcase.json     # For smoke-testing the BrowserStack push
└── scripts/
    ├── lib/
    │   └── config.sh            # Shared config reader
    ├── jira-get-ticket.sh       # Fetch a JIRA issue
    ├── jira-get-epic.sh         # Fetch epic + Confluence links
    ├── jira-fetch-doc.sh        # Fetch a Confluence page as text
    └── bstack-push-testcase.sh  # Push one test case to BrowserStack
```

## Extending

- **Add xlsx output:** Write a small Python script using `openpyxl` that reads the CSV and produces a formatted Excel file.
- **Batch mode:** Wrap the Copilot prompt in a loop over multiple JIRA IDs.
- **JIRA Server support:** Modify the scripts to use JIRA Server's REST API (different auth, slightly different endpoints).
