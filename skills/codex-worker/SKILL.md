---
name: codex-worker
description: >-
  Automatically pair Google Antigravity (Gemini) with local OpenAI Codex CLI (`codex exec`)
  without requiring the user to mention "Codex" or inject global rules. Complements (never
  replaces) refactoring or UX skills. Trigger automatically when:
  (1) designing a major new architecture, schema, or hard technical trade-off ("方案拿不准，先别写代码",
      "not sure on the architecture yet") -> blind read-only planning + max 1-round critique;
  (2) building a feature that includes substantial backend, API, DB, or UI-free pure logic
      ("加上会员订阅和账单管理", "add subscription billing") -> automatic FE/BE split + anti-bloat guardrails;
  (3) finishing non-trivial multi-file edits before commit/ship ("提交前查查有没有坑",
      "check for real bugs before commit") -> L0-L3 read-only review (cap 2); or
  (4) creating real raster page artwork/illustrations ("首页还差几张配图", "need hero illustrations")
      -> batched Codex `imagegen` (fallback cleanly if unavailable or user prefers native).
---

# Codex Worker (Antigravity × Codex CLI)

Coordinate **Antigravity (Gemini)** and **OpenAI Codex CLI** with explicit role ownership, a zero-noise wrapper script, anti-bloat guardrails, and strict diff gatekeeping — with zero always-on rules or daemon injection.

> **Composable & non-intrusive by design**: This skill runs on the **Antigravity coordinator** side only (`run_codex.sh` mechanically blocks nested re-entry via `CODEX_WORKER_ACTIVE=1`). It respects the user's existing local rules, budgets, and workflows, and never hijacks refactoring, UX polish, or preflight skills (such as `craft-architecture` or `craft-ux-motion`). If another active workflow already schedules an equivalent independent planning or review pass, reuse that pass instead of running a duplicate Codex turn.

> **Wrapper path convention**: Invoke `scripts/run_codex.sh` relative to this skill's installed directory (typically `~/.gemini/config/skills/codex-worker/scripts/run_codex.sh` for global Antigravity installs, or `.agents/skills/codex-worker/scripts/run_codex.sh` for project-local installs).

## Role Split

| Role | Owner | Authority |
| :--- | :--- | :--- |
| **Architect, Frontend & Visuals, Gatekeeper** | **Antigravity (Gemini)** | Overall plan, API/data contract, all frontend/UI/UX/copy code, visual art direction, review finding verification & final diff cleanup |
| **Independent Co-Planner** | **Codex (Workhorse, `read-only`)** | Blind independent architecture & failure-mode plan on major designs ([plan.md](./references/plan.md)); never sees Antigravity's draft first |
| **Backend & Pure-Logic Lead** | **Codex (Workhorse)** | Contract-locked backend services/data logic and extracted UI-free pure frontend logic modules ([backend.md](./references/backend.md)) |
| **Independent Reviewer** | **Codex (L0–L3 tiered, `read-only`)** | Tiered code audit ([review.md](./references/review.md)); never modifies files during review |
| **Unified Raster Asset Engine** | **Codex (`imagegen`)** | Batched raster image generation and editing under Antigravity's visual brief when using this workflow's image pipeline ([imagegen.md](./references/imagegen.md)) |

## Core Rules

1. **Always run through [run_codex.sh](./scripts/run_codex.sh).** The wrapper mechanically enforces `--color never`, isolates noisy MCP/hook logs out of Antigravity's context, prints only the clean `-o` final report, extracts `session_id` and `tokens_used` (requiring strict UUID format on `resume`), blocks nested `run_codex.sh` re-entry (`CODEX_WORKER_ACTIVE=1`), and cancels Codex's entire dedicated process group (with bounded `TERM` → `KILL` escalation) before emitting an interrupted recovery snapshot.
2. **Never blindly accept Codex output.** Always run post-task gatekeeping (`git status --short`, `git diff --stat`, key file/image inspection, real tests/checks) before integrating. For read-only reviews, verify every finding against actual source code first and only edit files when the user has authorized fixing.
3. **Prevent over-defensiveness and test bloat at the gate.** Include the anti-bloat guardrails from [backend.md](./references/backend.md) in every backend prompt. If Codex still adds redundant internal null-checks or mock-heavy tests, strip them before integrating or run `--mode resume --session <session_id>` to trim.
4. **Isolate concurrent edits (caller-enforced).** `run_codex.sh` prevents nested worker re-entry, while parallel edit isolation is owned by the coordinator: whenever Antigravity and Codex edit the same repository concurrently, pass `--worktree` (exec mode) or enforce strict disjoint file ownership (e.g., frontend vs backend/scripts). For planning or review, stay strictly read-only (`--sandbox read-only` or `--mode review`).
5. **Respect user quota, plan availability, and spend limits (agent-enforced).** Always pass `--effort` explicitly in standard calls (omitting `--effort` inherits Codex CLI config / model defaults). Omitting `--model` inherits `$CODEX_WORKER_MODEL` or the user's `~/.codex/config.toml` (`model` / `review_model`) — `run_codex.sh` does not block a Frontier model already configured locally, so confirm the effective model before automatic dispatch and pass an explicit Workhorse `--model` if the user's local default is a Frontier tier. **Never auto-invoke a high-cost Frontier L3 model (such as `gpt-6.2-astra`) without explicit user approval or explicit user request.** Batch raster image requests into a single run.

## Mode Routing

Load only the reference file needed for the active task:

- **Blind independent planning (major architecture / schema / refactor)**: Read [plan.md](./references/plan.md). Pass ONLY the user's verbatim goal + repo pointers (zero Antigravity draft), run read-only in parallel, run at most **1 cross-critique round** only on material structural divergence, then verify assumptions and merge into one clear proposal.
- **Backend / pure-logic implementation, refactoring, or tough RCA**: Read [backend.md](./references/backend.md). Check the dispatch threshold first (keep small or tightly coupled edits directly in Antigravity); lock the contract, dispatch with anti-bloat + test-budget guardrails, then audit `git diff`.
- **Independent code review**: Read [review.md](./references/review.md). Follow the L0–L3 tier matrix, apply strict Blocker vs Advisory rules and the **2-round circuit breaker**, verify every finding in source, and only edit files when fixes are authorized (with zero file overlap and mechanical guards).
- **Unified raster image generation / editing**: Read [imagegen.md](./references/imagegen.md). Antigravity owns art direction, aspect ratio, and layout negative space while automatically routing single or batched raster assets through Codex (`imagegen`). Respect explicit requests to use Antigravity's native generator, and fall back gracefully if `codex` or `imagegen` is unavailable on the user's account.

## Model & Reasoning Effort Policy (`--model`, `--effort`)

Standard calls pass `--effort` explicitly (when omitted, Codex inherits CLI config / model defaults). Default commands omit `--model` so `$CODEX_WORKER_MODEL` or `~/.codex/config.toml` (`model` / `review_model`) applies cleanly across plans — if a user's local config defaults to a Frontier tier, pass an explicit Workhorse `--model` during routine dispatch rather than silently inheriting Frontier. Passing `--model` in `--mode review` also overrides `review_model` so local config cannot escalate tiers:

- **Workhorse tier** (planning, backend, imagegen, L1/L2 review): default account Workhorse model (e.g., `gpt-6.2-sol` where available, or `gpt-5.4` / `gpt-5.3-codex`)
- **Frontier tier** (L3 release/high-stakes audit only): account Frontier model (e.g., `gpt-6.2-astra` where available) — **always approval-gated**

| Task / Review Tier | Model Tier | `--effort` | Authorization & Rationale |
| :--- | :--- | :--- | :--- |
| **Targeted fixes, `resume` diff-trimming, `imagegen`** | Workhorse (default) | `medium` | Fast, economical, and focused |
| **Standard backend features & L1 routine review** | Workhorse (default) | `high` | Strong rigor without over-engineering |
| **Blind planning (default), 1-round critique, hard architecture/concurrency & L2 cross-module review** | Workhorse (default) | `xhigh` | High-leverage default for parallel blind design and multi-file closeout |
| **High-risk blind planning & L2 review** (irreversible schema/migrations, auth/permissions, billing, distributed sync, release/signing scripts, large refactors) | Workhorse (default) | `max` | Direct escalation allowed where supported; high yield at much lower cost than Frontier |
| **L3 final-gate audit** (high-stakes release, major merge, unsolved RCA after L2) | Frontier (explicit `--model`) | `max` | **Requires explicit user approval** (or explicit user model request); never auto-trigger |

## Quick Wrapper Usage

Replace `<skill_dir>` with this skill's directory (e.g. `~/.gemini/config/skills/codex-worker`). Omit `--model` by default to inherit `$CODEX_WORKER_MODEL` or `~/.codex/config.toml` (pass `--model <name>` only when intentionally overriding):

```bash
# 0. Blind independent planning (read-only; default xhigh, escalate to max for irreversible core migrations/auth/sync)
<skill_dir>/scripts/run_codex.sh \
  --mode exec \
  --sandbox read-only \
  --effort xhigh \
  --cwd /path/to/repo \
  --prompt "..."

# 1. Standard backend / pure-logic task (use --effort xhigh for hard concurrency/architecture)
<skill_dir>/scripts/run_codex.sh \
  --cwd /path/to/repo \
  --effort high \
  --sandbox workspace-write \
  --prompt "..."

# 2. Resume previous session (requires --session; pass the exact `cwd:` printed in Round 1 —
#    if Round 1 used --worktree, pass that worktree path, never the main repo path)
<skill_dir>/scripts/run_codex.sh \
  --mode resume \
  --session "<session_id>" \
  --cwd "<cwd_from_round_1>" \
  --effort medium \
  --prompt "Keep the core implementation, remove redundant internal null-checks and mock-heavy tests in ..."

# 3a. Built-in scoped review (uncommitted / --base main / --commit <sha>; no --prompt allowed by Codex CLI)
<skill_dir>/scripts/run_codex.sh \
  --mode review \
  --effort xhigh \
  --cwd /path/to/repo \
  --review-flag --uncommitted

# 3b. Custom-criteria read-only audit with explicit scope (L1: high, L2: xhigh, L2 high-risk: max)
<skill_dir>/scripts/run_codex.sh \
  --mode exec \
  --sandbox read-only \
  --effort xhigh \
  --cwd /path/to/repo \
  --prompt "Audit uncommitted git changes for real reproducible bugs, contract drift, race conditions, and boundary failures."

# 4. L3 final-gate audit (ONLY after explicit user approval or explicit user request)
<skill_dir>/scripts/run_codex.sh \
  --mode exec \
  --sandbox read-only \
  --model <frontier_model> \
  --effort max \
  --cwd /path/to/repo \
  --prompt "Perform a read-only L3 release/security audit of uncommitted changes..."
```
