---
name: codex-worker
description: >-
  Pair your coding agent (e.g., Google Antigravity, Claude Code) with local OpenAI Codex CLI
  (`codex exec`) without mentioning "Codex" or adding global rules; complements
  refactoring/UX skills. Trigger on:
  (1) major architecture/schema trade-offs ("方案拿不准，先别写代码", "not sure on architecture")
      -> blind read-only planning + max 1-round critique;
  (2) features with substantial backend/API/DB/pure logic ("加上会员订阅和账单管理",
      "add subscription billing") -> FE/BE split + anti-bloat guardrails;
  (3) non-trivial multi-file edits before commit ("提交前查查有没有坑", "check before commit")
      -> L0-L3 read-only review (cap 2);
  (4) raster page artwork ("首页缺配图", "need hero illustrations") -> batched `imagegen`;
  (5) auditing past Codex runs ("审计回顾 Codex 记录", "audit Codex runs") -> local `audit_codex`.
metadata:
  version: "1.1.0" # x-release-please-version
---

# Codex Worker (Coding Agent × Codex CLI)

Pair your **coordinator agent** (e.g., Gemini in Antigravity, Claude in Claude Code) with **OpenAI Codex CLI** through explicit role ownership, a zero-noise wrapper script, anti-bloat guardrails, and strict diff gatekeeping — with zero always-on rules or daemon injection.

> **Composable & non-intrusive by design**: This skill runs on the **coordinator agent** side only (`run_codex.sh` mechanically blocks nested re-entry via `CODEX_WORKER_ACTIVE=1`). It respects the user's existing local rules, budgets, and workflows, and never hijacks refactoring, UX polish, or preflight skills. If another active workflow already schedules an equivalent independent planning or review pass, reuse that pass instead of running a duplicate Codex turn.

> **OS-based wrapper selection (`<wrapper>`)**: Select the native wrapper matching the active OS relative to this skill's installed directory (typically `~/.gemini/config/plugins/codex-worker/skills/codex-worker` for Antigravity plugin installs, `~/.gemini/config/skills/codex-worker`, `~/.claude/skills/codex-worker`, or `~/.agents/skills/codex-worker` for standalone global installs, `.agents/skills/codex-worker` for project-local installs, or the plugin directory Claude Code reports as this skill's base directory):
> - **macOS / Linux (Bash)**: `<skill_dir>/scripts/run_codex.sh`
> - **Windows (PowerShell 5.1 / 7+)**: `powershell -NoProfile -ExecutionPolicy Bypass -File <skill_dir>\scripts\run_codex.ps1` (or `pwsh -NoProfile -File ...`)
> Both wrappers share identical CLI flags, exit codes, guardrails, output format, and `~/.codex-worker/config.toml` lookup.

## Role Split

| Role | Owner | Authority |
| :--- | :--- | :--- |
| **Architect, Frontend & Visuals, Gatekeeper** | **Coordinator agent** (e.g., Antigravity, Claude Code) | Overall plan, API/data contract, all frontend/UI/UX/copy code, visual art direction, review finding verification & final diff cleanup |
| **Independent Co-Planner** | **Codex (Workhorse, `read-only`)** | Blind independent architecture & failure-mode plan on major designs ([plan.md](./references/plan.md)); never sees the coordinator's draft first |
| **Backend & Pure-Logic Lead** | **Codex (Workhorse)** | Contract-locked backend services/data logic and extracted UI-free pure frontend logic modules ([backend.md](./references/backend.md)) |
| **Independent Reviewer** | **Codex (L0–L3 tiered, `read-only`)** | Tiered code audit ([review.md](./references/review.md)); never modifies files during review |
| **Unified Raster Asset Engine** | **Codex (`imagegen`)** | Batched raster image generation and editing under the coordinator's visual brief when using this workflow's image pipeline ([imagegen.md](./references/imagegen.md)) |

## Core Rules

1. **Always run through the OS-appropriate wrapper (`run_codex.sh` on macOS/Linux, `run_codex.ps1` on Windows).** The wrapper mechanically enforces `--color never`, isolates noisy MCP/hook logs out of the coordinator's context, prints only the clean `-o` final report, extracts `session_id` and `tokens_used` (requiring strict UUID format on `resume`), resolves per-scene model/effort from `~/.codex-worker/config.toml`, blocks nested re-entry (`CODEX_WORKER_ACTIVE=1`), cancels Codex's entire process tree/group before emitting an interrupted recovery snapshot, and appends a fail-open local audit record to `~/.codex-worker/audit.jsonl` (auto-capturing the calling host and its conversation/session ID, timing, effective model/effort, and per-run `prompt.txt` / `output.md` snapshots without touching the target repository).
2. **Never blindly accept Codex output.** Always run post-task gatekeeping (`git status --short`, `git diff --stat`, key file/image inspection, real tests/checks) before integrating. For read-only reviews, verify every finding against actual source code first and only edit files when the user has authorized fixing.
3. **Prevent over-defensiveness and test bloat at the gate.** Include the anti-bloat guardrails from [backend.md](./references/backend.md) in every backend prompt. If Codex still adds redundant internal null-checks or mock-heavy tests, strip them before integrating or run `--mode resume --session <session_id>` to trim.
4. **Isolate concurrent edits (caller-enforced).** The wrapper prevents nested worker re-entry, while parallel edit isolation is owned by the coordinator: whenever the coordinator and Codex edit the same repository concurrently, pass `--worktree` (exec mode) or enforce strict disjoint file ownership (e.g., frontend vs backend/scripts). For planning or review, stay strictly read-only (`--sandbox read-only` or `--mode review`).
5. **Respect user quota, plan availability, and spend limits (agent-enforced).** Pass `--scene <plan|backend|review.l1|review.l2|review.l3|imagegen>` on standard calls and omit `--model`/`--effort` unless intentionally escalating or trimming, so the user's `~/.codex-worker/config.toml` applies cleanly (with built-in scene defaults when unset). If neither `config.toml` nor `$CODEX_WORKER_MODEL` pins a Workhorse model and `~/.codex/config.toml` defaults to a Frontier tier, pass an explicit Workhorse `--model` during routine dispatch. **Never auto-invoke `--scene review.l3` or a high-cost Frontier L3 model (such as `gpt-6.2-astra`) without explicit user approval or explicit user request.** Batch raster image requests into a single run.

## Mode Routing

Load only the reference file needed for the active task:

- **Blind independent planning (major architecture / schema / refactor)**: Read [plan.md](./references/plan.md). Pass ONLY the user's verbatim goal + repo pointers (zero coordinator draft), run read-only in parallel, run at most **1 cross-critique round** only on material structural divergence, then verify assumptions and merge into one clear proposal.
- **Backend / pure-logic implementation, refactoring, or tough RCA**: Read [backend.md](./references/backend.md). Check the dispatch threshold first (keep small or tightly coupled edits directly in the coordinator); lock the contract, dispatch with anti-bloat + test-budget guardrails, then audit `git diff`.
- **Independent code review**: Read [review.md](./references/review.md). Follow the L0–L3 tier matrix, apply strict Blocker vs Advisory rules and the **2-round circuit breaker**, verify every finding in source, and only edit files when fixes are authorized (with zero file overlap and mechanical guards).
- **Unified raster image generation / editing**: Read [imagegen.md](./references/imagegen.md). The coordinator owns art direction, aspect ratio, and layout negative space while automatically routing single or batched raster assets through Codex (`imagegen`). Respect explicit requests to use the coordinator's native image generator, and fall back gracefully if `codex` or `imagegen` is unavailable on the user's account.

## Model & Reasoning Effort Policy (`--scene`, `~/.codex-worker/config.toml`)

Users can optionally configure per-scene `model` and `effort` (plus `[default]`) in `~/.codex-worker/config.toml` (template: [config.example.toml](./config.example.toml); Windows path: `%USERPROFILE%\.codex-worker\config.toml`). Resolution priority:

- **Model**: CLI `--model` > `[scene].model` > `$CODEX_WORKER_MODEL` > `[default].model` > `~/.codex/config.toml`
- **Effort**: CLI `--effort` > `[scene].effort` > `$CODEX_WORKER_EFFORT` > `[default].effort` > built-in scene default > `~/.codex/config.toml`

Standard calls pass `--scene <name>` and omit `--model`/`--effort` so user config applies automatically; pass explicit `--effort` only for targeted overrides (e.g., `--effort max` on high-risk escalations or `--effort medium` on `resume` trims). Passing `--model` (or resolving one from config/env) in `--mode review` also overrides `review_model` so local Codex config cannot silently escalate tiers:

| Scene (`--scene`) | Model Tier | Built-in Default Effort | Authorization & Rationale |
| :--- | :--- | :--- | :--- |
| `imagegen` | Workhorse | `medium` | Batched raster asset generation |
| `backend` | Workhorse | `high` | Standard backend features (pass `--effort xhigh` for hard concurrency, `--effort medium` for `resume` trims) |
| `review.l1` | Workhorse | `high` | Single-module routine review |
| `plan` | Workhorse | `xhigh` | Blind independent planning & 1-round critique (pass `--effort max` for irreversible migrations/auth/sync) |
| `review.l2` | Workhorse | `xhigh` | Cross-module / pre-commit deep review (pass `--effort max` for high-risk auth/billing/migrations/release scripts) |
| `review.l3` | Frontier | `max` | **Requires explicit user approval** (or explicit user model request); never auto-trigger |

## Quick Wrapper Usage

Replace `<wrapper>` with `<skill_dir>/scripts/run_codex.sh` (macOS/Linux) or `powershell -NoProfile -ExecutionPolicy Bypass -File <skill_dir>\scripts\run_codex.ps1` (Windows). Standard calls pass `--scene` so `~/.codex-worker/config.toml` and built-in scene defaults apply automatically, and may pass an optional short `--label "<task summary>"` (3–8 words, e.g. `"Backend: billing service"`) so audit lists and monitor panels stay scannable:

```bash
# 0. Blind independent planning (read-only; built-in xhigh, add --effort max for irreversible core migrations/auth/sync)
<wrapper> \
  --mode exec \
  --scene plan \
  --label "Plan: subscription billing architecture" \
  --sandbox read-only \
  --cwd /path/to/repo \
  --prompt "..."

# 1. Standard backend / pure-logic task (built-in high; add --effort xhigh for hard concurrency/architecture)
<wrapper> \
  --scene backend \
  --label "Backend: billing service" \
  --cwd /path/to/repo \
  --sandbox workspace-write \
  --prompt "..."

# 2. Resume previous session (requires --session; pass the exact `cwd:` printed in Round 1 —
#    if Round 1 used --worktree, pass that worktree path, never the main repo path)
<wrapper> \
  --mode resume \
  --scene backend \
  --session "<session_id>" \
  --cwd "<cwd_from_round_1>" \
  --effort medium \
  --prompt "Keep the core implementation, remove redundant internal null-checks and mock-heavy tests in ..."

# 3a. Built-in scoped review (uncommitted / --base main / --commit <sha>; no --prompt allowed by Codex CLI)
<wrapper> \
  --mode review \
  --scene review.l2 \
  --cwd /path/to/repo \
  --review-flag --uncommitted

# 3b. Custom-criteria read-only audit with explicit scope (use --scene review.l1 or review.l2; add --effort max for high-risk)
<wrapper> \
  --mode exec \
  --scene review.l2 \
  --sandbox read-only \
  --cwd /path/to/repo \
  --prompt "Audit uncommitted git changes for real reproducible bugs, contract drift, race conditions, and boundary failures."

# 4. L3 final-gate audit (ONLY after explicit user approval or explicit user request)
<wrapper> \
  --mode exec \
  --scene review.l3 \
  --sandbox read-only \
  --cwd /path/to/repo \
  --prompt "Perform a read-only L3 release/security audit of uncommitted changes..."
```

## Host Notes

Everything above applies to any coordinator agent; host-specific mechanics live only here.

- **Claude Code**
  - Codex calls routinely outlast the Bash tool's 2-minute default timeout (10-minute max). Run `plan`, `backend`, `imagegen`, and `review.l2` / `review.l3` calls with the Bash tool's `run_in_background: true`, keep working meanwhile (e.g., draft your own blind plan), and read the wrapper's stdout when the completion notification arrives instead of polling. A short `review.l1` may run in the foreground with `timeout: 600000`.
  - The wrapper records `caller: "claude-code"`, `CLAUDE_CODE_SESSION_ID` as `claude_session_id`, and (fail-open from the tail of `${CLAUDE_CONFIG_DIR:-~/.claude}/projects/*/<claude_session_id>.jsonl`, preferring `custom-title` over `ai-title`) `claude_session_title`. In audit reports, link a run back as `claude --resume <claude_session_id>` (run from the recorded `repo_root`).
  - When installed as a plugin, `<skill_dir>` is the base directory Claude Code reports when it loads this skill; never hard-code a versioned plugin cache path for the user.
- **Antigravity**
  - The wrapper records `caller: "antigravity"`, `ANTIGRAVITY_CONVERSATION_ID` as `antigravity_conversation_id`, and (fail-open via loopback `ConversationService/GetConversation` when `ANTIGRAVITY_LS_ADDRESS` and `ANTIGRAVITY_CSRF_TOKEN` are present) `antigravity_conversation_title`. Link runs back with `[<title_or_label>](conversation://<antigravity_conversation_id>)`.
  - When the Antigravity plugin is installed and exposes the `open_audit_viewer` MCP tool, call it directly (with optional `run_id`, `repo`, `days`, `caller`, or `conversation_id` filters) whenever the user asks to open or browse the visual audit dashboard, instead of asking them to run `<audit> --serve` in a terminal.
- **Other agents**: runs are recorded as `caller: "other"`; the workflow is otherwise identical.

## Audit & Review (`audit_codex.sh` / `audit_codex.ps1`)

Every wrapper call automatically records a local audit entry in `~/.codex-worker/audit.jsonl` (plus `prompt.txt` / `output.md` snapshots under `~/.codex-worker/runs/YYYY-MM/<run_id>/`, with `raw.log` kept on failure/interruption by default; configurable under `[audit]` in `~/.codex-worker/config.toml`).

When the user asks to audit, review, or inspect past Codex invocations:

1. **Never load `~/.codex-worker/audit.jsonl` wholesale into context.** Always filter and aggregate locally first using `<audit>` (`<skill_dir>/scripts/audit_codex.sh` on macOS/Linux or `powershell -NoProfile -ExecutionPolicy Bypass -File <skill_dir>\scripts\audit_codex.ps1` on Windows):
   ```bash
   <audit> --stats --days 7
   <audit> --repo . --recent 20
   <audit> --conversation "<host_conversation_or_session_id>"
   ```
2. **Spot-check specific runs on demand** with `<audit> --show <run_id>` (supports unique prefixes) to inspect the exact `prompt.txt` and `output.md` — e.g. verifying that `plan` runs stayed blind (no coordinator draft leaked), `backend` prompts carried anti-bloat guardrails, and `review` loops stayed within the 2-round cap.
3. **Link both sides in your audit report**:
   - Link each run back to the originating host conversation using the form in **Host Notes** (Antigravity `conversation://` link or Claude Code `claude --resume` command) so the user can jump straight back to it.
   - Reference `session_id` when drilling into Codex's own session rollout under `~/.codex/sessions/` for granular token breakdowns (`cached_input_tokens` / `reasoning_output_tokens`) or per-command tool traces.
4. **Snapshot pruning is opt-in** (default `retention_days = 0`, never auto-deleted): users can prune old `runs/` directories anytime via `<audit> --prune --days 30` (add `--dry-run` to preview; `audit.jsonl` is always preserved).
5. **Visual dashboard for humans**: when the user wants to browse or visualize audit history (or monitor an in-progress `run_codex` call and its intermediate Trace timeline) themselves:
   - In **Antigravity with the plugin installed** (when the `open_audit_viewer` MCP tool is available), call `open_audit_viewer` directly to open the interactive side-panel or full-page viewer inside Antigravity.
   - Otherwise (Claude Code, other clients, or standalone skill installs), tell them to run `<audit> --serve` in their own terminal. It is a foreground local web UI on `http://127.0.0.1:47815/` that shows active `run_codex` runs from `active/`, slimmed per-session rollout traces from `$CODEX_HOME/sessions` (pass `--no-sessions` to restrict reads strictly to the audit dir), and visual `config.toml` editing, reusing an already-running instance with matching audit dir and session setting (`--port <N>`, `--no-open`; the Bash version uses `python3` 3.8+ and falls back to `node` without triggering macOS Xcode CLT stub prompts). Do not start `--serve` yourself unless the user explicitly asks (and remind them to stop it with `Ctrl+C` when done), and never use the dashboard to pull audit data into your own context; use the CLI filters above for that.
