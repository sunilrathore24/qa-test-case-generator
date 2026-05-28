# Implementation Plan: QA Test Case Generator Skill

## Overview

Build a self-contained skill folder (`qa-test-case-generator/`) consisting of a prompt document, a YAML config template, four bash helper scripts, an example test-case JSON, and a README. The artifact is dropped into a workspace, configured with credentials, then driven from GitHub Copilot Chat to generate manual test cases for a JIRA ticket and push them to BrowserStack.

## Source

- Design spec: `docs/superpowers/specs/2026-05-28-qa-test-case-generator-design.md`
- Original prompt requirements: from the user's `/brainstorming` request that initiated the design

## Architecture decisions (locked by the spec)

- Skill ships as a folder with a prompt + scripts + config — no language runtime, no global install.
- Bash + `curl` + `jq` + `yq` only. One credential pair (`jira.email` + `jira.api_token`) covers JIRA and Confluence; BrowserStack uses its own `username` + `api_key`.
- Each script is a single-purpose pipe: positional args in, JSON or text on stdout, distinct exit codes for branching.
- A small shared `scripts/lib/config.sh` reads `config.yaml` once and exports the values the other scripts need. This avoids duplicating `yq` calls across four scripts.
- Two user checkpoints: synthesis review (Phase 2) and pre-push review (Phase 4). Both live in `PROMPT.md`, not in the scripts.

## Task list

### Phase 1: Foundation

#### Task 1: Scaffold the skill folder and config template

**Description:** Create the directory structure with empty placeholders so subsequent tasks have a home for their files. Write `config.example.yaml` matching the design's section 4. Add a `.gitignore` snippet line for `config.yaml`.

**Acceptance criteria:**
- [ ] `qa-test-case-generator/` folder exists with subfolders `scripts/`, `scripts/lib/`, `examples/`.
- [ ] `qa-test-case-generator/config.example.yaml` matches section 4 of the design exactly.
- [ ] `qa-test-case-generator/.gitignore` contains `config.yaml`.
- [ ] Empty `PROMPT.md` and `README.md` files exist as placeholders.

**Verification:**
- [ ] `ls qa-test-case-generator/` lists the expected files and folders.
- [ ] `cat qa-test-case-generator/config.example.yaml` matches section 4 of the design verbatim.

**Dependencies:** None

**Files likely touched:**
- `qa-test-case-generator/config.example.yaml`
- `qa-test-case-generator/.gitignore`
- `qa-test-case-generator/PROMPT.md` (empty)
- `qa-test-case-generator/README.md` (empty)

**Estimated scope:** XS

#### Task 2: Build shared config-reading helper (`scripts/lib/config.sh`)

**Description:** A sourceable bash file that locates `config.yaml`, validates the required sections exist, and exports environment variables for use by the four API scripts. Centralizes `yq` usage and produces consistent, named errors so scripts don't repeat parsing logic.

**Acceptance criteria:**
- [ ] Sourcing `scripts/lib/config.sh` exports `JIRA_BASE_URL`, `JIRA_EMAIL`, `JIRA_API_TOKEN`, `CONFLUENCE_BASE_URL`, `BSTACK_BASE_URL`, `BSTACK_USERNAME`, `BSTACK_API_KEY`, `BSTACK_PROJECT_NAME`, `BSTACK_DEFAULT_FOLDER`, `OUTPUT_DIR`, `OUTPUT_MD_FILENAME`, `OUTPUT_CSV_FILENAME`.
- [ ] Aborts with exit code 1 and a clear stderr message if `config.yaml` is missing.
- [ ] Aborts with exit code 1 if required JIRA fields (`base_url`, `email`, `api_token`) are missing or empty.
- [ ] Does NOT abort if BrowserStack fields are missing — exports them as empty strings; calling scripts decide whether to require them.
- [ ] Locates `config.yaml` by walking up from the script's own directory (so scripts work regardless of the user's `cwd`).

**Verification:**
- [ ] Smoke test: `source scripts/lib/config.sh && echo "$JIRA_BASE_URL"` from an arbitrary directory prints the configured base URL.
- [ ] With `config.yaml` deleted, sourcing fails with the documented message.
- [ ] With `jira.api_token` empty, sourcing fails with a JIRA-specific message.

**Dependencies:** Task 1

**Files likely touched:**
- `qa-test-case-generator/scripts/lib/config.sh`

**Estimated scope:** S

### Checkpoint: Foundation

- [ ] Folder structure exists.
- [ ] Config template matches the spec.
- [ ] Sourcing the config helper from any cwd produces correct exports or a documented error.

---

### Phase 2: JIRA helpers

#### Task 3: `scripts/jira-get-ticket.sh`

**Description:** Fetch a JIRA issue by key and print the full JSON to stdout. The simplest of the four scripts and the one the prompt calls most often (once for the main ticket, once per linked item).

**Acceptance criteria:**
- [ ] Sources `scripts/lib/config.sh`.
- [ ] Accepts one positional arg: `<ISSUE_KEY>`.
- [ ] Calls `GET <jira.base_url>/rest/api/3/issue/<KEY>?expand=names,renderedFields` with HTTP Basic auth (email + api_token).
- [ ] Exit 0 on HTTP 200, prints the response body to stdout.
- [ ] Exit 1 on connection failure or HTTP 401/403, prints `JIRA authentication failed...` to stderr.
- [ ] Exit 2 on HTTP 404, prints `JIRA ticket <KEY> not found` to stderr.
- [ ] Supports `--help` flag printing usage.

**Verification:**
- [ ] `./scripts/jira-get-ticket.sh <real ticket key>` returns JSON containing a `summary` field.
- [ ] `./scripts/jira-get-ticket.sh BOGUS-9999999` exits 2 with the expected message.
- [ ] `./scripts/jira-get-ticket.sh --help` prints usage.

**Dependencies:** Task 2

**Files likely touched:**
- `qa-test-case-generator/scripts/jira-get-ticket.sh`

**Estimated scope:** S

#### Task 4: `scripts/jira-get-epic.sh`

**Description:** Fetch a JIRA epic plus its remote links and emit a combined JSON object. Filters remote links down to Confluence ones — the only kind the design cares about. Two HTTP calls, joined client-side with `jq`.

**Acceptance criteria:**
- [ ] Accepts one positional arg: `<EPIC_KEY>`.
- [ ] Calls `GET /rest/api/3/issue/<EPIC_KEY>` and `GET /rest/api/3/issue/<EPIC_KEY>/remotelink`.
- [ ] Output JSON shape: `{ "epic": {...full issue...}, "confluence_links": [{ "title", "url", "globalId" }, ...] }`.
- [ ] Filters remote links where `application.type` contains `"confluence"` OR `globalId` contains `pageId=`.
- [ ] Exit codes match Task 3 (0/1/2). Identical `--help`.

**Verification:**
- [ ] `./scripts/jira-get-epic.sh <real epic key>` returns JSON with both `epic.fields.summary` and a non-null `confluence_links` array.
- [ ] When run against an epic with zero Confluence links, `confluence_links` is `[]` (not null, not missing) and exit is still 0.

**Dependencies:** Task 2

**Files likely touched:**
- `qa-test-case-generator/scripts/jira-get-epic.sh`

**Estimated scope:** S

#### Task 5: `scripts/jira-fetch-doc.sh`

**Description:** Given a Confluence page URL, extract the page ID, fetch the page via the Confluence REST API, and emit plain text (title on line 1, blank line, body). Strips Confluence storage-format tags using `sed`/`jq` — perfect HTML-to-text conversion is not required since the consumer is an LLM that handles messy text fine.

**Acceptance criteria:**
- [ ] Accepts one positional arg: `<CONFLUENCE_PAGE_URL>`.
- [ ] Parses page ID from URLs of the shape `https://<host>/wiki/spaces/<SPACE>/pages/<ID>/<slug>` and the alternate `https://<host>/wiki/pages/viewpage.action?pageId=<ID>`.
- [ ] Calls `GET <confluence.base_url>/rest/api/content/<ID>?expand=body.storage,title`.
- [ ] Strips `<...>` tags from the body to plain text.
- [ ] Exit 0 on success; exit 1 on auth/network; exit 2 on 404; exit 3 on URL not parseable (with stderr message naming the URL).

**Verification:**
- [ ] `./scripts/jira-fetch-doc.sh <real Confluence URL>` prints the page title on line 1, blank line, body text.
- [ ] `./scripts/jira-fetch-doc.sh "https://not-a-confluence-url.com/foo"` exits 3 with the expected message.

**Dependencies:** Task 2

**Files likely touched:**
- `qa-test-case-generator/scripts/jira-fetch-doc.sh`

**Estimated scope:** S

### Checkpoint: JIRA path complete

- [ ] All three JIRA-side scripts pass their smoke tests against real tickets and pages.
- [ ] Auth failures surface a clear JIRA-specific message.
- [ ] The chain `jira-get-ticket → jira-get-epic → jira-fetch-doc` produces enough context for an LLM to understand a ticket's intent without further input.

---

### Phase 3: BrowserStack push

#### Task 6: `scripts/bstack-push-testcase.sh` with `--dry-run`

**Description:** The most complex script. Resolves project name to ID (caches for 24h), creates or reuses a folder named after the JIRA ID, and POSTs a single test case. Implementing `--dry-run` first lets us verify the request shape without writing real test cases to BrowserStack — important since deletes are tedious.

**Acceptance criteria:**
- [ ] Accepts positional args: `<JIRA_ID> <TEST_CASE_JSON_FILE>` and optional `--dry-run`.
- [ ] Reads BrowserStack creds from sourced config; aborts with exit 1 if any are empty.
- [ ] On first call: `GET <bstack.base_url>/projects?q=<project_name>`, picks the exact-name match, caches `project_id` to `/tmp/bstack-project-<sha1(project_name)>.cache` with a 24h TTL.
- [ ] Resolves or creates a folder named `<JIRA_ID>` inside the project (only if `bstack.default_folder` is null; otherwise uses `default_folder`).
- [ ] Reads `<TEST_CASE_JSON_FILE>`, augments it: ensures `<JIRA_ID>` is in `tags` and `custom_fields.jira_id`.
- [ ] POSTs to `/projects/<project_id>/folders/<folder_id>/test-cases`.
- [ ] On success (HTTP 2xx): prints `{ "test_case_id": "...", "url": "..." }` to stdout, exit 0.
- [ ] On HTTP 401/403: exit 1 with BrowserStack-specific auth error message.
- [ ] On HTTP 4xx (validation): exit 2, prints status + response body to stderr.
- [ ] On HTTP 429: retry with exponential backoff (1s, 2s, 4s) up to 3 attempts before exiting 3.
- [ ] If `project_name` not found: exit 1 with the documented message.
- [ ] `--dry-run`: prints the resolved curl command and JSON body to stdout, makes no HTTP write calls. (Project resolution call may still happen.)

**Verification:**
- [ ] `./scripts/bstack-push-testcase.sh DRY-1 examples/sample-testcase.json --dry-run` prints a curl command with the right URL, headers, and body.
- [ ] Real run with a sample test case creates one BrowserStack test case in the configured project, in a folder named `DRY-1`, tagged `DRY-1`.
- [ ] Re-running within 24h does NOT re-resolve the project ID (cache file exists, stat times match).

**Dependencies:** Task 2

**Files likely touched:**
- `qa-test-case-generator/scripts/bstack-push-testcase.sh`
- `qa-test-case-generator/examples/sample-testcase.json` (created here so the smoke test has input)

**Estimated scope:** M

#### Task 7: Sample test case fixture

**Description:** A realistic `examples/sample-testcase.json` matching the shape documented in section 7 of the design. Used by the smoke test in Task 6 and by users following the README's quick-test step.

**Acceptance criteria:**
- [ ] File exists at `qa-test-case-generator/examples/sample-testcase.json`.
- [ ] Matches the JSON shape from design section 7 exactly (keys: `name`, `preconditions`, `test_steps`, `expected_result`, `priority`, `tags`, `custom_fields`).
- [ ] Test steps are atomic and follow the design's quality rules (specific expected results, exact data values).
- [ ] `tags` and `custom_fields.jira_id` use placeholder `DRY-1` so the file is safe to push as a smoke test.

**Verification:**
- [ ] `jq . examples/sample-testcase.json` parses without error.
- [ ] `bstack-push-testcase.sh DRY-1 examples/sample-testcase.json --dry-run` accepts it without complaint.

**Dependencies:** Task 6 (depends on knowing the script's expected shape)

**Files likely touched:**
- `qa-test-case-generator/examples/sample-testcase.json`

**Estimated scope:** XS

### Checkpoint: Push path verified

- [ ] `--dry-run` proves the request shape against BrowserStack's API expectations.
- [ ] One real test case has been pushed end-to-end and verified in the BrowserStack UI.
- [ ] Project ID caching works (no repeated resolve calls).

---

### Phase 4: The prompt

#### Task 8: Write `PROMPT.md`

**Description:** The skill's brain. A self-contained markdown document the user pastes into Copilot Chat (or attaches as custom instructions). Encodes role, the five phases, the test-case output format, the quality rules, the error-handling matrix, and the script reference table.

**Acceptance criteria:**
- [ ] Sections in this order: Role & guarantees → Inputs the user provides → Phases 0–4 → Output format spec → Quality rules → Error handling → Script reference table.
- [ ] Phase 2 (synthesis) explicitly instructs Copilot to print to chat and stop for user confirmation before proceeding to Phase 3.
- [ ] Phase 4 explicitly instructs Copilot to write the two files (markdown + CSV), summarize in chat, and stop for user input before any push call.
- [ ] Output format section reproduces the per-test-case template from design section 5 verbatim, plus the CSV column list.
- [ ] Quality rules section reproduces the eight rules from design section 6 verbatim.
- [ ] Script reference table lists each script's name, purpose, args, and exit codes — so Copilot doesn't need to read the scripts to know how to call them.
- [ ] Error handling section reproduces the table from design section 8.
- [ ] No curl commands or API JSON shapes appear in `PROMPT.md` — those are owned by the scripts.

**Verification:**
- [ ] Manual read-through against the design doc, section by section.
- [ ] Pasted into a Copilot Chat with a sample JIRA ID, the prompt reaches Phase 2 (synthesis output) and stops for input — no auto-generation of test cases.
- [ ] On `continue` after Phase 2, the prompt produces the two files and stops for input again at Phase 4.

**Dependencies:** Tasks 3, 4, 5, 6 (the prompt's script reference table needs final script contracts)

**Files likely touched:**
- `qa-test-case-generator/PROMPT.md`

**Estimated scope:** M

### Checkpoint: Skill is functional

- [ ] End-to-end run on a real low-stakes JIRA ticket produces a synthesis, then two files, then (on push approval) BrowserStack test cases.
- [ ] Both user checkpoints (Phase 2 and Phase 4) actually pause and wait.

---

### Phase 5: Documentation and release

#### Task 9: Write `README.md`

**Description:** Install, prerequisites, smoke tests, usage, anti-scope, troubleshooting. The reference for someone (including future-you) installing the skill into a new workspace.

**Acceptance criteria:**
- [ ] Sections match the outline in design section 10.
- [ ] Prerequisites lists `bash`, `curl`, `jq`, `yq` with one-line install commands for macOS (Homebrew).
- [ ] Install section is exactly the four steps from the design.
- [ ] Quick-test section lists the four smoke commands from design section 9.
- [ ] Anti-scope section lists the five out-of-scope items from design section 2.
- [ ] Troubleshooting section covers: 401/403 auth errors, 404 on Confluence, BrowserStack 400 (validation), 429 (rate limit), `project_name` not found.

**Verification:**
- [ ] Following the README from a fresh clone produces a working install on macOS.
- [ ] Each smoke command in the README runs without modification.

**Dependencies:** Tasks 1–8 (everything else has to exist first)

**Files likely touched:**
- `qa-test-case-generator/README.md`

**Estimated scope:** S

#### Task 10: Final integration smoke test and commit

**Description:** Run the complete skill once on a real JIRA ticket. Capture any rough edges. Commit the whole skill folder.

**Acceptance criteria:**
- [ ] One real JIRA ticket processed end-to-end: synthesis → markdown + CSV → BrowserStack push → final summary.
- [ ] Generated `<JIRA-ID>-test-cases.md` and `<JIRA-ID>-test-cases.csv` reviewed and look correct.
- [ ] BrowserStack project shows the test cases in the right folder, tagged with the JIRA ID.
- [ ] All discovered rough edges either fixed or documented as known issues in the README.
- [ ] Git commit covering the full `qa-test-case-generator/` folder, with a message referencing the design spec.

**Verification:**
- [ ] `git log` shows the commit.
- [ ] `git status` is clean.

**Dependencies:** Tasks 1–9

**Files likely touched:**
- Any of the skill files for late fixes.
- README troubleshooting section may grow.

**Estimated scope:** S

### Checkpoint: Complete

- [ ] All tasks checked off.
- [ ] One real ticket has been run through end-to-end.
- [ ] The skill folder is portable: copying it into any workspace plus filling in `config.yaml` is sufficient setup.

## Risks and mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| BrowserStack Test Management v2 API field names differ from what the spec assumes | High — wrong JSON shape, all pushes fail with HTTP 400 | Implement `--dry-run` in Task 6 first and verify the request body against BrowserStack's published schema before any real push |
| Confluence page IDs not extractable from a URL shape we didn't anticipate | Medium — that one page is skipped | Task 5 returns exit 3 for unparseable URLs; the prompt logs and continues. README troubleshooting includes the two known URL shapes |
| Atlassian Cloud rate limits during heavy linked-issue traversal | Medium — synthesis is incomplete | Linked issues are summarized into one line each, not fetched in parallel; if 429 hits, the prompt notes the gap and continues |
| `yq` not installed on user's machine | Low — config helper fails on first use | README prerequisites list and a clear error message from `scripts/lib/config.sh` |
| User pastes `PROMPT.md` into Copilot but the model doesn't pause at Phase 2/4 | High — silent over-generation or accidental push | Phase 2 and Phase 4 explicitly include `STOP. Wait for user reply before proceeding.` instructions verbatim |

## Open questions

None blocking implementation. The following are intentionally deferred to post-v1:

- Whether to add a true `.xlsx` output via a Python helper.
- Whether to add a multi-ticket batch wrapper.
- Whether to support JIRA Server / Data Center.
