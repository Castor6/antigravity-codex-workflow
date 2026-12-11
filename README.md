<p align="center">
  <img alt="codex-worker: Pair Google Antigravity, Claude Code, and any coding agent with OpenAI Codex CLI" src="./assets/hero.png" width="100%" />
</p>

# codex-worker

English | [简体中文](./README.zh-CN.md)

**An on-demand Agent Skill and cross-platform wrapper for pairing your coding agent — Google Antigravity, Claude Code, or any Agent Skills client — with local OpenAI Codex CLI, routing each task so both models play to their strengths.**

### Highlights

- **Multi-host**: Ships as an Antigravity plugin (`agy plugin install` or one-command installer with a built-in MCP audit viewer), a skills-only Claude Code plugin (`codex-worker@castor6`), or a standalone Agent Skill (`npx skills add` / `--target`) for Cursor, Windsurf, OpenCode, Gemini CLI, and other clients.
- **Cross-platform native wrappers**: Feature-identical `run_codex.sh` (macOS/Linux Bash 3.2+) and `run_codex.ps1` (Windows PowerShell 5.1 / 7+) with zero runtime dependencies.
- **6 disciplined guardrails**: Clean-output log isolation (protects your agent's context), blind co-planning, FE/BE split + small-task threshold, anti-over-defense + test budget, L0–L3 read-only review with a 2-round breaker, and batched `imagegen`.
- **Per-scene quota config**: Optional `~/.codex-worker/config.toml` sets model and reasoning effort per scene (`plan`, `backend`, `review.l1`–`l3`, `imagegen`).
- **Local audit ledger & visual dashboard**: Fail-open `~/.codex-worker/audit.jsonl` plus a unified local browser UI (`audit_codex --serve`) and Antigravity MCP App with live session trace replay and visual `config.toml` model editing.
- **Minimal footprint**: No hooks, no always-on global rules, and no background daemons. Claude Code and standalone skill installs ship zero MCP servers; the Antigravity plugin adds only a single local stdio MCP App (`codex-worker_audit`) for the on-demand audit & config viewer.

### Why Not Raw `codex exec`?

If you use both a coordinator agent (Gemini in Antigravity, Claude in Claude Code) and Codex day to day, the pairing makes immediate sense: your coordinator excels at product feel, UI, and visual polish, while Codex excels at backend rigor and bug hunting. Yet calling raw `codex exec` directly quickly hits four headaches:

1. **Context pollution**: Verbose MCP/hook startup output and intermediate logs flood your coordinator's context window on every call.
2. **Polite agreement**: Show Codex your draft plan first and it anchors on it instead of surfacing real structural flaws.
3. **Defensive bloat & bad delegation**: Left unchecked, Codex pads internal helpers with redundant null-checks and mock-heavy tests — or you spend more time prompting and reviewing a 20-line edit than just making it locally.
4. **Runaway reviews & quota surprises**: Code reviews either spiral into endless nitpick loops or silently burn your most expensive Frontier model.

`codex-worker` solves those exact friction points with one on-demand `SKILL.md`, four focused reference guides, and zero-dependency native scripts.

---

## Quick Start (One Command to Install & Update)

**Prerequisites**: [Google Antigravity](https://antigravity.google/) or [Claude Code](https://claude.com/claude-code) (or another Agent Skills–compatible client), plus a locally installed and signed-in [OpenAI Codex CLI](https://github.com/openai/codex) (`codex --version`; wrappers tested on macOS system `/bin/bash 3.2`, Linux GNU Bash 5+, Windows PowerShell 5.1 / 7+, and Codex CLI `0.172.x` `exec`/`resume`/`review` flag contracts).

### Antigravity (Plugin — Skill + Built-in Audit Viewer)

Requires Node.js for the built-in Antigravity MCP audit viewer (or pass `--skill-only` below for a zero-Node standalone skill install).

**Option A — With Antigravity CLI (`agy`):**

```bash
agy plugin install https://github.com/Castor6/codex-worker
```

**Option B — Without `agy` CLI (Antigravity Desktop App / IDE, no `git clone` required):**

Run the OS-matching command below. It downloads the release archive, runs the zero-token offline self-test first, and installs the plugin into `~/.gemini/config/plugins/codex-worker` (never touching `~/.agents`). **Re-run the exact same command anytime to update in place** — unmanaged directories are never overwritten without `--force`, and `~/.codex-worker/config.toml` plus your audit ledger are always preserved:

**macOS / Linux:**

```bash
curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash
```

**Windows (PowerShell):**

```powershell
irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1 | iex
```

<details>
<summary>More Antigravity installer options (skill-only without Node.js, pin version, uninstall, local clone, or ask Antigravity)</summary>

**Install standalone skill only (no Node.js / no MCP server), pin a ref, or uninstall:**

```bash
# macOS / Linux
curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash -s -- --skill-only
curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash -s -- --ref v1.0.0
curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash -s -- --uninstall
```

```powershell
# Windows (PowerShell)
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1))) --skill-only
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1))) --ref v1.0.0
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1))) --uninstall
```

**Install from a local clone (or sync for plugin development):**

```bash
git clone https://github.com/Castor6/codex-worker.git && cd codex-worker

# Install plugin copy (or pass --link on macOS/Linux to symlink the plugin dir)
./install.sh

# Project-local plugin install (only inside one repository)
./install.sh --plugin --target /path/to/your-repo/.agents/plugins/codex-worker
```

```powershell
git clone https://github.com/Castor6/codex-worker.git
Set-Location codex-worker

# Install plugin copy (Antigravity ignores Windows junctions under plugins/)
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1

# Or for live UI iteration against this clone:
cd audit-app; npm run sync:local -- --dev-html
```

**Or let Antigravity inspect and run the installer for you:**

```text
Please install the codex-worker Antigravity plugin from https://github.com/Castor6/codex-worker using its install script (install.sh on macOS/Linux, install.ps1 on Windows) into ~/.gemini/config/plugins/codex-worker without touching ~/.agents, and confirm the offline self-test passes.
```

</details>

### Claude Code (Skills-Only Plugin)

Inside Claude Code, add this repository as a plugin marketplace and install the plugin (skills only: no hooks, MCP servers, or always-on rules):

```text
/plugin marketplace add Castor6/codex-worker
/plugin install codex-worker@castor6
```

Recent Claude Code versions also support one-step install: `/plugin install codex-worker --marketplace Castor6/codex-worker`. From a terminal, run `claude plugin marketplace add Castor6/codex-worker && claude plugin install codex-worker@castor6`. Update later with `claude plugin update codex-worker@castor6` (or the `/plugin` menu), and remove with `claude plugin uninstall codex-worker@castor6`; `~/.codex-worker/config.toml` and your audit ledger are always preserved.

Prefer a plain skill without the plugin system? Use the standalone skill options below with `--target ~/.claude/skills/codex-worker`.

### Other Agents (Cursor, Windsurf, OpenCode, Gemini CLI, etc. — Standalone Skill)

Any Agent Skills–compatible client can install `skills/codex-worker` directly (zero MCP servers, zero runtime dependencies for the wrapper scripts):

```bash
# Standard Agent Skills CLI (auto-detects supported clients)
npx skills add Castor6/codex-worker
```

Or use the zero-Node installer with `--target <dir>`:

```bash
# macOS / Linux
curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash -s -- --target /path/to/skills/codex-worker
```

```powershell
# Windows (PowerShell)
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1))) --target C:\path\to\skills\codex-worker
```

### How to Use It (You Don't Even Need to Mention "Codex")

No need to memorize terms like "anti-bloat guardrails" or "L2 audit", and no need to keep reminding your agent to call Codex or split frontend vs backend. Once installed, just talk normally — your agent automatically decides when to involve Codex and when to handle small work locally (while staying cleanly composable with your other refactoring, architecture, or UX skills):

- **Unsure about a new design**: *"I want to add offline sync, not sure on the best architecture yet — let's plan before coding."*
  *(Runs a blind parallel Codex pass without showing your agent's draft, caps cross-critique at 1 round, and merges verified trade-offs for you.)*
- **Ask for a real feature**: *"Add subscription billing and invoice history to the app."*
  *(Your agent locks the contract and owns all UI/visuals, delegates the independent backend with anti-bloat guardrails — or skips dispatch if it's just a small edit.)*
- **Pre-commit sanity check**: *"Just finished a big batch of changes — check carefully for real bugs before we commit."*
  *(Picks the right L0–L3 tier, enforces read-only review, verifies every finding against source code, and caps reviews at 2 rounds.)*
- **Need page illustrations**: *"The landing page still needs a few hero and feature illustrations — generate and wire them in."*
  *(Your agent sets art direction, ratios, and negative space, batches all raster assets in one Codex `imagegen` call, and inspects them before wiring up — falling back cleanly if unavailable or if you prefer the native generator.)*
- **Audit past Codex calls**: *"Audit my Codex usage from the past week and check whether any prompts leaked drafts or over-delegated small edits."*
  *(Summarizes locally via `audit_codex` without dumping raw logs into context, spot-checks specific `prompt.txt` / `output.md` snapshots, and links back to each originating chat via `conversation://` in Antigravity or `claude --resume <id>` in Claude Code.)*

---

## The 6 Guardrails Handled Under the Hood

| # | Mechanism | What Headache It Eliminates | Reference |
| :-: | :--- | :--- | :--- |
| **01** | **Cross-Platform Wrapper (`run_codex.sh` / `run_codex.ps1`)** | Auto-selects native Bash (macOS/Linux) or PowerShell (Windows): redirects MCP/hook startup spam to logs and returns only the clean `-o` final answer (protecting your coordinator's context), resolves `~/.codex-worker/config.toml`, validates strict UUID on `resume`, blocks nested re-entry (`CODEX_WORKER_ACTIVE=1`), supports `--worktree`, records a fail-open local audit ledger in `~/.codex-worker/audit.jsonl`, and terminates the entire child process group/tree before snapshotting dirty files. | [`run_codex.sh`](./skills/codex-worker/scripts/run_codex.sh) / [`run_codex.ps1`](./skills/codex-worker/scripts/run_codex.ps1) |
| **02** | **Blind Planning + Max 1-Round Critique** | Sends **only** your raw goal + repo pointers (never your agent's draft) so Codex challenges assumptions instead of agreeing. Runs at most 1 critique round only on material structural disagreement. | [`plan.md`](./skills/codex-worker/references/plan.md) |
| **03** | **Role Split + Small-Task Threshold** | Your agent owns overall plan, API contracts, all UI/visuals, and diff review; Codex owns contract-locked backend & UI-free pure logic. Small or tightly coupled edits stay local so dispatch never costs more than the edit. | [`backend.md`](./skills/codex-worker/references/backend.md) |
| **04** | **Anti-Over-Defense & Test Budget** | Enforces single-boundary validation, zero speculative abstractions, and proportional high-signal tests (`smoke-only` vs `high-signal`), backed by mandatory `git diff --stat` checks and `resume` trim passes. | [`backend.md`](./skills/codex-worker/references/backend.md) |
| **05** | **L0–L3 Tiered Review + 2-Round Breaker** | Skips trivial diffs (`L0`), scales effort to real risk (`L1 high`, `L2 xhigh/max`), always asks before using Frontier `L3`, verifies every finding in source first, and hard-caps reviews at 2 rounds. | [`review.md`](./skills/codex-worker/references/review.md) |
| **06** | **Unified Batched `imagegen`** | Keeps visual direction, aspect ratios, and text negative space with your agent while batching raster creation through Codex `imagegen` and inspecting every asset before using it in code. | [`imagegen.md`](./skills/codex-worker/references/imagegen.md) |

---

## Per-Scene Configuration & Quota Discipline (`~/.codex-worker/config.toml`)

All operating systems share one optional config file at **`~/.codex-worker/config.toml`** (Windows: `%USERPROFILE%\.codex-worker\config.toml`; template: [`config.example.toml`](./skills/codex-worker/config.example.toml)). **Every field is optional** — leave any key empty or omit the file completely to fall back automatically:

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

> **Enforcement boundary**: Both `run_codex.sh` and `run_codex.ps1` mechanically enforce argument/UUID validation, `~/.codex-worker/config.toml` scene resolution, explicit `-s read-only` in `review`, `review_model` override whenever a model is resolved, output collision safety, nested re-entry blocking, and process-group/tree cleanup on cancel. L3 approval gating, review round caps, file ownership isolation, and diff/image verification are workflow rules enforced by the coordinator agent.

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

## Local Audit Ledger & Visual Dashboard (`audit_codex.sh` / `audit_codex.ps1`)

Every wrapper invocation (whether `ok`, `failed`, or `interrupted`) appends a lightweight local record under `~/.codex-worker/` (**never touching the target repository**, Unix `0700`/`0600` permissions, fail-open so audit I/O errors never affect the main run):

- **`~/.codex-worker/audit.jsonl`**: One compact JSON line per run — automatically capturing the calling host (`antigravity`, `claude-code`, or `other`) with its `ANTIGRAVITY_CONVERSATION_ID` / `antigravity_conversation_title` or `CLAUDE_CODE_SESSION_ID` / `claude_session_title`, repo/branch, `scene`, `label`, requested vs effective `model` & `effort`, duration, Codex `session_id`, token usage, and a prompt preview.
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

### Visual Dashboard (Antigravity Plugin & `--serve`)

In **Antigravity with the plugin installed**, open the exact same viewer directly inside the app — from the left sidebar (**Plugins > Codex Worker**), the side panel **`+`** menu, or by asking Antigravity to open the Codex Worker audit viewer (`open_audit_viewer`).

Prefer browsing in a standalone browser (or using Claude Code / another Agent Skills client)? Launch the local Codex-style dashboard (paths below are for the Antigravity plugin install; with `--skill-only` use `~/.gemini/config/skills/codex-worker/scripts/`, with Claude Code ask it for the `codex-worker` skill path, or from a local clone use `skills/codex-worker/scripts/`):

```bash
# macOS / Linux (uses python3, or falls back automatically to node)
~/.gemini/config/plugins/codex-worker/skills/codex-worker/scripts/audit_codex.sh --serve
```

```powershell
# Windows (zero external dependencies)
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\plugins\codex-worker\skills\codex-worker\scripts\audit_codex.ps1" --serve
```

It opens `http://127.0.0.1:47815/` with four main views:

- **Codex-style session sidebar**: Groups initial runs and `resume` follow-ups by Codex `session_id` under **Recent** and collapsible per-repo **Projects**. Active calls from `~/.codex-worker/active/` (verified against live PIDs) display a spinning status icon, with multi-term search (`/` or `Ctrl/⌘+K`) and persistent filters (status, caller, recency, scene, model).
- **Live rollout chat view**: Incrementally replays turns from `$CODEX_HOME/sessions`, rendering prompts as bubbles, folding reasoning & tool calls into compact summaries (`Worked for 3m12s · 8 tool calls`), and live-following an open active turn every 2.5s while **Auto refresh** is enabled (falling back cleanly to saved `prompt.txt` / `output.md` or live `raw.log`).
- **Details panel (`ⓘ`)**: Inspects per-run metadata, copyable host links (`conversation://` for Antigravity, `claude --resume` for Claude Code), ready-to-run `--show` / `--session` commands, and raw `output.md` / `prompt.txt` / `raw.log` snapshots.
- **Overview analytics**: KPI cards (runs, success rate, session-deduplicated tokens, duration, L3 count, caller breakdown), stacked daily runs/tokens chart, clickable scene/model/repo bars, and a filterable, sortable run table — with light/dark themes, English/Chinese UI, and a top-bar **Auto refresh** toggle.

<details>
<summary>Dashboard flags, keyboard shortcuts & security model</summary>

- **Server options**: Reuses an existing dashboard instance on the default port range when the audit directory and `--no-sessions` setting match. Pass `--port <N>` to pin a port, `--no-open` to skip launching the browser, or `--no-sessions` to restrict reads strictly to the audit directory and disable rollout traces.
- **Keyboard shortcuts & deep links**: `/` or `Ctrl/⌘+K` opens the search palette; `j`/`k` switches sessions; `Esc` closes the details panel (press again to return to Overview); legacy `#run=<id>` URLs jump straight to the matching session.
- **Unified single-file bundle & model config**: The entire UI lives in one self-contained file ([`audit_viewer.html`](./skills/codex-worker/scripts/audit_viewer.html), shared with the Antigravity MCP App, no CDN) and supports editing `~/.codex-worker/config.toml` from the Models view (disabled automatically when `CODEX_WORKER_CONFIG` is empty).
- **Loopback security boundary**: Binds strictly to `127.0.0.1`, rejects foreign `Host` headers (DNS-rebinding guard), sends no CORS headers, protects `POST /api/config` with same-origin `Origin`, per-process `X-CW-Write-Token`, `Content-Type`, 16 KiB body limit, and ETag conflict checks, serves snapshot files only inside the audit directory, and (unless `--no-sessions` is set) reads only `rollout-*-<session_id>.jsonl` files inside `$CODEX_HOME/sessions` matching recorded or active `run_codex` UUIDs — rejecting symlinks/path traversal and stripping bulky `encrypted_content`/`world_state` fields.

</details>

---

## Repository Structure

```text
codex-worker/
├── .antigravity-plugin/
│   └── plugin.json
├── .claude-plugin/
│   ├── plugin.json
│   └── marketplace.json
├── assets/
│   ├── hero.png
│   ├── logo.svg
│   └── social-preview.png
├── audit-app/                # React + MCP App source (pre-built into scripts/)
├── scripts/
│   ├── mcp-server.mjs        # Bundled Antigravity stdio MCP server
│   └── audit-app.html        # Bundled single-file Audit UI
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
├── mcp_config.json
├── install.sh
├── install.ps1
├── README.md
├── README.zh-CN.md
└── LICENSE
```

## Credits, License & Disclaimer

Originally forked from [jevonhou/antigravity-codex-workflow](https://github.com/jevonhou/antigravity-codex-workflow) — thank you to the upstream project for establishing the core dual-agent methodology (blind co-planning, anti-bloat guardrails, L0–L3 tiered review, and clean-output wrapper design). This repository evolved independently as **codex-worker** with multi-host support, native Windows wrappers, per-scene configuration, and a local audit dashboard.

Released under the [MIT License](./LICENSE).

*Disclaimer: This is an independent community open-source workflow skill and is not affiliated with, endorsed by, or sponsored by Google (Antigravity / Gemini), Anthropic (Claude Code), or OpenAI (Codex). All product names and trademarks belong to their respective owners.*
