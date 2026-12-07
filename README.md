<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/hero-en-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="./assets/hero-en-light.svg" />
    <img alt="antigravity-codex-workflow: Focused dual-tool Agent Skill for Google Antigravity and OpenAI Codex CLI" src="./assets/hero-en-light.svg" width="100%" />
  </picture>
</p>

# codex-worker

English | [简体中文](./README.zh-CN.md)

**A focused Agent Skill for people who pair a coding agent — Google Antigravity (Gemini) or Claude Code — with OpenAI Codex CLI, so the two actually complement each other instead of getting in each other's way.**

If you use both day to day, you already know the pairing makes sense: your coordinator agent (Gemini in Antigravity, Claude in Claude Code) is great at product feel, UI, and visual polish; Codex is great at backend rigor and catching bugs. Yet calling raw `codex exec` from your agent quickly runs into four familiar headaches:
1. **Noisy logs**: MCP and hook startup spam floods your agent's context window on every call.
2. **Polite agreement**: Show Codex your draft plan first and it anchors on it instead of surfacing real structural flaws.
3. **Defensive bloat & bad delegation**: Left unchecked, Codex pads internal helpers with redundant null-checks and mock-heavy tests — or you waste more time prompting and reviewing a 20-line edit than just making it locally.
4. **Runaway reviews & quota surprises**: Code reviews either spiral into endless nitpick loops or silently burn your most expensive frontier model.

This repo is **not** a heavy multi-agent framework and injects **nothing** into global rules or background daemons. It packages one on-demand `SKILL.md` (shipped as a skills-only Claude Code plugin, or installed into Antigravity by script) and zero-dependency native wrappers (`run_codex.sh` for macOS/Linux Bash and `run_codex.ps1` for Windows PowerShell) to solve those exact friction points cleanly.

---

## Quick Start (One Command to Install & Update)

**Prerequisites**: [Google Antigravity](https://antigravity.google/) or [Claude Code](https://claude.com/claude-code), plus a locally installed and signed-in [OpenAI Codex CLI](https://github.com/openai/codex) (`codex --version`; wrappers tested on macOS system `/bin/bash 3.2`, Linux GNU Bash 5+, Windows PowerShell 5.1 / 7+, and Codex CLI `0.172.x` exec/resume/review flag contracts).

### Claude Code (plugin)

Inside Claude Code, add this repo as a plugin marketplace and install the plugin (skills only: no hooks, MCP servers, or always-on rules):

```text
/plugin marketplace add Castor6/codex-worker
/plugin install codex-worker@castor6
```

Recent Claude Code versions can also do it in one step: `/plugin install codex-worker --marketplace Castor6/codex-worker`. From a terminal, the same works as `claude plugin marketplace add Castor6/codex-worker && claude plugin install codex-worker@castor6`. Update later with `claude plugin update codex-worker@castor6` (or from the `/plugin` menu), and remove it with `claude plugin uninstall codex-worker@castor6`; `~/.codex-worker/config.toml` and the audit ledger are kept either way.

Prefer a plain skill without the plugin system? Use the installer below with `--target ~/.claude/skills/codex-worker`.

### Antigravity (installer)

No `git clone` or Node.js required — run the OS-matching command below. It downloads the skill archive, runs the zero-token offline self-test first, and installs directly into `~/.gemini/config/skills/codex-worker` (never touching `~/.agents`). **Re-run the exact same command anytime to update in place** (existing non-managed directories are never overwritten without `--force`, and `~/.codex-worker/config.toml` is always preserved):

**macOS / Linux:**

```bash
curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash
```

**Windows (PowerShell):**

```powershell
irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1 | iex
```

### How to Use It (You Don't Even Need to Mention "Codex")

No need to memorize terms like "anti-bloat guardrails" or "L2 audit", and no need to keep reminding your agent to call Codex or assign frontend vs backend. Once installed, just talk normally — your agent (Antigravity or Claude Code) automatically decides when to involve Codex and when to handle small work locally (while staying cleanly composable with refactoring or UX skills like [`coding-to-craft`](https://github.com/jevonhou/coding-to-craft)):

- **Unsure about a new design**: *"I want to add offline sync, not sure on the best architecture yet — let's plan before coding."*
  *(Automatically runs a blind parallel Codex pass without showing your agent's draft, caps cross-critique at 1 round, and merges verified trade-offs for you.)*
- **Ask for a real feature**: *"Add subscription billing and invoice history to the app."*
  *(No need to mention frontend/backend: your agent locks the contract and owns all UI/visuals, delegates the independent backend with anti-bloat guardrails — or skips dispatch if it's just a small edit.)*
- **Pre-commit sanity check**: *"Just finished a big batch of changes — check carefully for real bugs before we commit."*
  *(Automatically picks the right L0–L3 tier, enforces read-only review, verifies every finding against source code, and caps reviews at 2 rounds.)*
- **Need page illustrations**: *"The landing page still needs a few hero and feature illustrations — generate and wire them in."*
  *(Your agent sets art direction, ratios, and negative space, batches all raster assets in one Codex `imagegen` call, and inspects them before wiring up — falling back cleanly if unavailable or if you prefer the native generator.)*
- **Audit past Codex calls**: *"Audit my Codex usage from the past week and check whether any prompts leaked drafts or over-delegated small edits."*
  *(Your agent summarizes locally via `audit_codex` without dumping raw logs into context, spot-checks specific `prompt.txt` / `output.md` snapshots, and links straight back to each originating chat: clickable `conversation://` links in Antigravity, `claude --resume <id>` commands in Claude Code.)*

<details>
<summary>More Antigravity install options (pin version, uninstall, local clone / --link, or ask Antigravity)</summary>

**Pin a tag/branch or uninstall:**

```bash
# macOS / Linux: pin a ref or uninstall
curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash -s -- --ref v1.0.0
curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash -s -- --uninstall
```

```powershell
# Windows (PowerShell): pin a ref or uninstall
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1))) --ref v1.0.0
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1))) --uninstall
```

**Install or link from a local clone (recommended for development):**

```bash
git clone https://github.com/Castor6/codex-worker.git && cd codex-worker

# Copy install (or pass --link to symlink ~/.gemini/config/skills/codex-worker to this clone)
./install.sh --link

# Project-local install (only inside one repository)
./install.sh --target /path/to/your-repo/.agents/skills/codex-worker
```

```powershell
git clone https://github.com/Castor6/codex-worker.git
Set-Location codex-worker

# Copy install (or pass --link to create a Windows directory junction without admin rights)
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 --link
```

**Or let Antigravity inspect and run the installer for you:**

```text
Please install the codex-worker skill from https://github.com/Castor6/codex-worker using its install script (install.sh on macOS/Linux, install.ps1 on Windows) into ~/.gemini/config/skills/codex-worker without touching ~/.agents, and confirm the offline self-test passes.
```

</details>

---

## The 6 Guardrails Handled Under the Hood

| # | Mechanism | What Headache It Eliminates | Reference |
| :-: | :--- | :--- | :--- |
| **01** | **Cross-Platform Zero-Noise Wrapper (`run_codex.sh` / `run_codex.ps1`)** | Automatically selects native Bash (macOS/Linux) or PowerShell (Windows): mechanically strips MCP/hook spam, prints only `-o` output, resolves `~/.codex-worker/config.toml`, validates strict UUID on `resume`, blocks nested re-entry (`CODEX_WORKER_ACTIVE=1`), supports `--worktree`, records a fail-open local audit ledger in `~/.codex-worker/audit.jsonl`, and terminates the entire child process group/tree before snapshotting dirty files. | [`run_codex.sh`](./skills/codex-worker/scripts/run_codex.sh) / [`run_codex.ps1`](./skills/codex-worker/scripts/run_codex.ps1) |
| **02** | **Blind Planning + Max 1-Round Critique** | Sends **only** your raw goal + repo pointers (never your agent's draft) so Codex challenges assumptions instead of agreeing. Runs at most 1 critique round only on real structural disagreement. | [`plan.md`](./skills/codex-worker/references/plan.md) |
| **03** | **Role Split + Small-Task Threshold** | Your agent owns overall plan, API contracts, all UI/visuals, and diff review; Codex owns contract-locked backend & UI-free pure logic. Small or tightly coupled edits stay local so dispatch never costs more than the edit. | [`backend.md`](./skills/codex-worker/references/backend.md) |
| **04** | **Anti-Over-Defense & Test Budget** | Enforces single-boundary validation, zero speculative abstractions, and proportional high-signal tests (`smoke-only` vs `high-signal`), backed by mandatory `git diff --stat` checks and `resume` trim passes. | [`backend.md`](./skills/codex-worker/references/backend.md) |
| **05** | **L0–L3 Tiered Review + 2-Round Breaker** | Skips trivial diffs (`L0`), scales effort to real risk (`L1 high`, `L2 xhigh/max`), always asks before using Frontier `L3`, verifies every finding in source first, and hard-caps reviews at 2 rounds. | [`review.md`](./skills/codex-worker/references/review.md) |
| **06** | **Unified Batched `imagegen`** | Keeps visual direction, aspect ratios, and text negative space with your agent while batching raster creation through Codex `imagegen` and inspecting every asset before using it in code. | [`imagegen.md`](./skills/codex-worker/references/imagegen.md) |

---

## Per-Scene Configuration & Quota Discipline (`~/.codex-worker/config.toml`)

All operating systems share a unified optional config file at **`~/.codex-worker/config.toml`** (Windows: `%USERPROFILE%\.codex-worker\config.toml`; template: [`config.example.toml`](./skills/codex-worker/config.example.toml)). **Every field is optional** — leave any key empty or omit the file completely to fall back automatically:

```toml
# ~/.codex-worker/config.toml (all fields optional; leave empty to fall back)

[default]
model = ""
effort = ""

[plan]
model = ""
effort = ""       # built-in default: xhigh

[backend]
model = ""
effort = ""       # built-in default: high

[review.l1]
model = ""
effort = ""       # built-in default: high

[review.l2]
model = ""
effort = ""       # built-in default: xhigh

[review.l3]
model = ""
effort = ""       # built-in default: max (Frontier final gate; approval-gated)

[imagegen]
model = ""
effort = ""       # built-in default: medium

[audit]
mode = "full"             # off | index | full (default: full ledger + prompt.txt / output.md)
raw_log = "on-error"      # always | on-error | never (default: keep raw.log on error/interrupt)
retention_days = 0        # 0 = never auto-delete (prune manually via audit_codex --prune --days 30)
dir = ""                  # leave empty for ~/.codex-worker
```

Resolution priority:
- **Model**: CLI `--model` > `[scene].model` > `$CODEX_WORKER_MODEL` > `[default].model` > `~/.codex/config.toml`
- **Effort**: CLI `--effort` > `[scene].effort` > `$CODEX_WORKER_EFFORT` > `[default].effort` > built-in scene default > `~/.codex/config.toml`

> **Enforcement boundary**: Both `run_codex.sh` and `run_codex.ps1` mechanically enforce argument/UUID validation, `~/.codex-worker/config.toml` scene resolution, explicit `-s read-only` in `review`, `review_model` override whenever a model is resolved, output collision safety, nested re-entry blocking, and process-group/tree cleanup on cancel. L3 approval gating, review round caps, file ownership isolation, and diff/image verification are workflow rules enforced by the coordinator agent (Antigravity or Claude Code).

| Scene (`--scene`) | Recommended Tier | Built-in Default Effort | Typical Use & Policy |
| :--- | :--- | :--- | :--- |
| `imagegen` | Workhorse | `medium` | Batched raster asset generation |
| `backend` | Workhorse | `high` | Standard backend features (`--effort xhigh` for hard concurrency, `--effort medium` for `resume` trims) |
| `review.l1` | Workhorse | `high` | Single-module routine review |
| `plan` | Workhorse | `xhigh` | Blind architecture planning & 1-round critique (`--effort max` for irreversible migrations/auth/sync) |
| `review.l2` | Workhorse | `xhigh` | Cross-module / pre-commit closeout (`--effort max` for high-risk auth/billing/migrations/release scripts) |
| `review.l3` | Frontier | `max` | High-stakes release audit or unsolved RCA — **explicit user approval required, never auto-triggered** |

---

## Standalone Wrapper CLI Usage

`run_codex.sh` (macOS/Linux) and `run_codex.ps1` (Windows PowerShell) expose identical flags and can also be invoked directly from your terminal or scripts:

```bash
# Blind read-only architectural pass (reads [plan], built-in xhigh; add --effort max for high-risk designs)
skills/codex-worker/scripts/run_codex.sh \
  --mode exec \
  --scene plan \
  --sandbox read-only \
  --cwd /path/to/repo \
  --prompt "Perform a read-only architecture and failure-mode analysis..."

# Isolated backend implementation in a managed Git worktree (reads [backend], built-in high)
skills/codex-worker/scripts/run_codex.sh \
  --mode exec \
  --scene backend \
  --sandbox workspace-write \
  --worktree \
  --cwd /path/to/repo \
  --prompt "Implement backend/ under the agreed contract..."

# Built-in scoped read-only L2 review (uncommitted, --base main, or --commit <sha>; no --prompt)
skills/codex-worker/scripts/run_codex.sh \
  --mode review \
  --scene review.l2 \
  --cwd /path/to/repo \
  --review-flag --uncommitted

# Custom-criteria read-only L2 audit (combine explicit scope + custom checklist)
skills/codex-worker/scripts/run_codex.sh \
  --mode exec \
  --scene review.l2 \
  --sandbox read-only \
  --cwd /path/to/repo \
  --prompt "Audit uncommitted changes for real reproducible bugs, contract drift, and race conditions."

# Resume a previous session (--session is required; pass the exact `cwd:` printed in Round 1.
# If Round 1 used --worktree, pass that worktree path — never the main repo path.)
skills/codex-worker/scripts/run_codex.sh \
  --mode resume \
  --scene backend \
  --session "<session_id>" \
  --cwd "<cwd_from_round_1>" \
  --effort medium \
  --prompt "Keep the core fix, remove redundant internal null-checks."
```

On Windows PowerShell, pass the exact same flags to `run_codex.ps1`:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File skills/codex-worker/scripts/run_codex.ps1 `
  --mode review `
  --scene review.l2 `
  --cwd D:\path\to\repo `
  --review-flag --uncommitted
```

Optional environment overrides remain supported (and `CODEX_WORKER_CONFIG` overrides the config file path):

```bash
export CODEX_WORKER_MODEL="gpt-6.2-sol"
export CODEX_WORKER_EFFORT="high"
```

---

## Local Audit Ledger & Review (`audit_codex.sh` / `audit_codex.ps1`)

Every wrapper invocation (whether `ok`, `failed`, or `interrupted`) appends a lightweight local record under `~/.codex-worker/` (**never touching the target repository**, Unix `0700`/`0600` permissions, fail-open so audit I/O errors never affect the main run):

- **`~/.codex-worker/audit.jsonl`**: One compact JSON line per run — automatically capturing the calling host (`antigravity`, `claude-code`, or `manual`) with its `ANTIGRAVITY_CONVERSATION_ID` or `CLAUDE_CODE_SESSION_ID`, repo/branch, `scene`, requested vs effective `model` & `effort`, duration, Codex `session_id`, token usage, and a prompt preview.
- **`~/.codex-worker/runs/YYYY-MM/<run_id>/`**: Stores the exact `prompt.txt` and `output.md` snapshots (plus `raw.log` on errors/interrupts by default), kept indefinitely unless you configure `retention_days` or prune manually.

Query and summarize locally with zero external dependencies (use `audit_codex.ps1` on Windows):

```bash
# List recent runs (combinable with --repo . / --scene / --status / --caller / --days / --conversation / --session / --grep)
skills/codex-worker/scripts/audit_codex.sh --recent 20
skills/codex-worker/scripts/audit_codex.sh --repo . --days 7

# Aggregated stats by scene, model, and repo (deduplicates resumed Codex sessions; supports --json)
skills/codex-worker/scripts/audit_codex.sh --stats --days 7

# Inspect full metadata, prompt.txt, and output.md for one run (supports unique run_id prefix)
skills/codex-worker/scripts/audit_codex.sh --show 20261202T143245Z

# Prune old run snapshots while keeping audit.jsonl intact (add --dry-run to preview)
skills/codex-worker/scripts/audit_codex.sh --prune --days 30 --dry-run
```

### Visual Dashboard (`--serve`)

Prefer a browser? Start the local dashboard (the paths below are for the Antigravity installer; with the Claude Code plugin, ask Claude Code for the `codex-worker` skill directory or just ask it to start the dashboard; from a local clone, use `skills/codex-worker/scripts/`):

```bash
# macOS / Linux (uses python3, or falls back automatically to node)
~/.gemini/config/skills/codex-worker/scripts/audit_codex.sh --serve
```

```powershell
# Windows (zero external dependencies)
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\skills\codex-worker\scripts\audit_codex.ps1" --serve
```

It opens `http://127.0.0.1:47815/` (when the default port range is already in use by a dashboard with the same audit directory and `--no-sessions` setting, it reuses that instance; use `--port <N>` to pin a port, `--no-open` to skip launching the browser, `--no-sessions` to restrict reads strictly to the audit directory and disable session traces) with:

- **Codex-style session sidebar**: `run_codex.sh` / `run_codex.ps1` calls are grouped by Codex `session_id`, so a first run and its `resume` follow-ups show up as one session, listed under **Recent** and under per-repo **Projects** (collapsible, with "Show more"). Press `/` or Ctrl/⌘+K to open a search palette that matches title (prompt preview), repo path, branch, model, scene, run_id, session_id, Antigravity conversation id, or Claude Code session id; space-separated words must all match, and each result shows which field matched. The filter button opens a dialog that narrows the sidebar by status (including running), caller, last activity (24h / 7d / 30d), scene, or model; it applies on **Apply** and is remembered. A session's title is the first run's prompt preview, with any generic leading heading and Markdown markers removed. A running session shows a spinning refresh icon where its relative time would be. Running sessions come from `~/.codex-worker/active/` and are checked against a live PID.
- **Chat view**: selecting a session replays it turn by turn from its Codex rollout under `$CODEX_HOME/sessions`, slimmed and loaded incrementally.
  - The prompt appears as a bubble. Reasoning summaries, updates, and tool calls fold into one "Worked for 3m12s · 8 tool call(s)" line, and the final answer renders as Markdown.
  - The running turn stays expanded and, while **Auto refresh** is on, follows new steps every 2.5s as long as the tab is in the foreground. Only the open session is polled, and nothing else is read.
  - If no rollout is readable, the view falls back to each run's saved `prompt.txt` / `output.md`, or to the live `raw.log` while it waits for a `session_id`.
  - A read-only footer shows the repo, sandbox, model, token breakdown, and the `--mode resume --session` id.
- **Details panel (ⓘ)**: lists the session's runs and, for the selected run:
  - full metadata plus a copyable `conversation://` link (Antigravity) or `claude --resume` command (Claude Code)
  - `--show` / `--session` CLI commands
  - the `output.md`, `prompt.txt`, and `raw.log` snapshots

  Use `j`/`k` to switch sessions. `Esc` closes the panel, and a second `Esc` goes back to the overview. Old `#run=<id>` links open the matching session.
- **Overview** (shown when no session is selected):
  - KPI cards: run count, success rate, session-deduplicated tokens, total/average duration, Codex sessions & resumes, Frontier L3 count, and Antigravity / Claude Code / manual callers.
  - Activity chart: runs per day stacked by status, or deduplicated tokens per day.
  - Breakdowns by scene / model / repo: click any bar to filter.
  - Filterable, sortable run table: filter by time range, repo, scene, model, status, or caller, plus full-text search. Clicking a row opens its session.
- Light/dark themes, English/Chinese UI, and one **Auto refresh** switch in the top bar (on by default): it re-reads the ledger every 15s and live-follows the open running session; turn it off to freeze the page and refresh by hand. The overview also shows which ledger file is being read.

The dashboard is **read-only and bound to `127.0.0.1` only**. It rejects foreign `Host` headers (DNS-rebinding guard), never sends CORS headers, only serves snapshot files inside the audit directory, and (unless `--no-sessions` is passed) only reads `rollout-*-<session_id>.jsonl` files inside `$CODEX_HOME/sessions` (`~/.codex/sessions`) whose UUID belongs to a recorded or active `run_codex` run (rejecting symlinks/path traversal and stripping bulky `encrypted_content`/`world_state` fields). The page itself is a single self-contained file (`scripts/audit_viewer.html`, no CDN or build step). You can also open it directly and drop in an `audit.jsonl` for offline viewing.

---

## Repository Structure

```text
codex-worker/
├── .claude-plugin/
│   ├── plugin.json
│   └── marketplace.json
├── assets/
│   ├── hero-en-light.svg / hero-en-dark.svg
│   ├── hero-zh-light.svg / hero-zh-dark.svg
│   └── social-preview.png
├── skills/
│   └── codex-worker/
│       ├── SKILL.md
│       ├── config.example.toml
│       ├── references/
│       │   ├── plan.md
│       │   ├── backend.md
│       │   ├── review.md
│       │   └── imagegen.md
│       └── scripts/
│           ├── run_codex.sh
│           ├── run_codex.ps1
│           ├── audit_codex.sh
│           ├── audit_codex.ps1
│           └── audit_viewer.html
├── tests/
│   ├── install.test.sh
│   ├── install.test.ps1
│   ├── run_codex.test.sh
│   ├── run_codex.test.ps1
│   ├── audit_codex.test.sh
│   ├── audit_codex.test.ps1
│   └── plugin.test.sh
├── install.sh
├── install.ps1
├── README.md
├── README.zh-CN.md
└── LICENSE
```

## License & Disclaimer

Released under the [MIT License](./LICENSE).

*Disclaimer: This is an independent community open-source workflow skill and is not affiliated with, endorsed by, or sponsored by Google (Antigravity / Gemini), Anthropic (Claude Code), or OpenAI (Codex). All product names and trademarks belong to their respective owners.*
