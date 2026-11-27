---
name: codex-worker
description: >-
  Pair Google Antigravity (Gemini) with locally installed OpenAI Codex CLI (`codex exec`)
  for high-signal dual-agent engineering with zero always-on injection.
  Use when:
  (1) running a blind independent architectural planning pass (`--sandbox read-only`) and
      optional 1-round cross-critique on major designs, schemas, or refactors
      ("双盲规划", "让 Codex 独立出个架构方案", "second opinion on architecture");
  (2) delegating contract-locked backend APIs, databases, server logic, or UI-free pure
      frontend logic modules while Antigravity owns overall plan, API contracts, all
      frontend/UI/visuals, and diff gatekeeping — skipping small/coupled edits
      ("让 Codex 写后端", "前后端分工", "delegate backend to codex");
  (3) running an L0–L3 tiered read-only code review (`codex exec review`) with verified
      fixes and a 2-round circuit breaker
      ("让 Codex 审查代码", "独立 review", "codex code review"); or
  (4) delegating ALL raster image generation or editing (single or batch) to Codex's
      built-in `imagegen` tool instead of Antigravity's built-in `image-generator` subagent
      ("生成配图/封面/插画", "generate raster images with codex").
---

# Codex Worker (Antigravity × Codex CLI)

Coordinate **Antigravity (Gemini)** and **OpenAI Codex CLI** with explicit role ownership, a zero-noise wrapper script, anti-bloat guardrails, and strict diff gatekeeping — with zero always-on rules or daemon injection.

> **Wrapper path convention**: Invoke `scripts/run_codex.sh` relative to this skill's installed directory (typically `~/.gemini/config/skills/codex-worker/scripts/run_codex.sh` for global Antigravity installs, or `.agents/skills/codex-worker/scripts/run_codex.sh` for project-local installs).

## Role Split

| Role | Owner | Authority |
| :--- | :--- | :--- |
| **Architect, Frontend & Visuals, Gatekeeper** | **Antigravity (Gemini)** | Overall plan, API/data contract, all frontend/UI/UX/copy code, visual art direction, review finding verification & final diff cleanup |
| **Independent Co-Planner** | **Codex (Workhorse, `read-only`)** | Blind independent architecture & failure-mode plan on major designs ([plan.md](./references/plan.md)); never sees Antigravity's draft first |
| **Backend & Pure-Logic Lead** | **Codex (Workhorse)** | Contract-locked backend services/data logic and extracted UI-free pure frontend logic modules ([backend.md](./references/backend.md)) |
| **Independent Reviewer** | **Codex (L0–L3 tiered, `read-only`)** | Tiered code audit ([review.md](./references/review.md)); never modifies files during review |
| **Unified Raster Asset Engine** | **Codex (`imagegen`)** | All raster image generation and editing under Antigravity's visual brief ([imagegen.md](./references/imagegen.md)) |

## Core Rules

1. **Always run through [run_codex.sh](./scripts/run_codex.sh).** The wrapper isolates noisy MCP/hook logs out of Antigravity's context, prints only the clean `-o` final report, and extracts `session_id` and `tokens_used` so you can `resume` cleanly.
2. **Never blindly accept Codex output.** Always run post-task gatekeeping (`git status --short`, `git diff --stat`, key file/image inspection, real tests/checks) before integrating. For reviews, verify every finding against actual source code before editing.
3. **Prevent over-defensiveness and test bloat at the gate.** Include the anti-bloat guardrails from [backend.md](./references/backend.md) in every backend prompt. If Codex still adds redundant internal null-checks or mock-heavy tests, strip them before integrating or run `--mode resume` to trim.
4. **Isolate concurrent edits.** Whenever Antigravity and Codex edit the same repository concurrently, pass `--worktree` or enforce strict disjoint file ownership (e.g., frontend vs backend/scripts). For planning or review, stay strictly read-only (`--sandbox read-only` or `--mode review`).
5. **Respect user quota and spend limits.** Always pass `--effort` explicitly (`codex` defaults to `low` otherwise). Default routine/deep work to the **Workhorse** tier (`gpt-6.2-sol`, or user's configured default); **never auto-invoke the Frontier L3 model (`gpt-6.2-astra`) without explicit user approval or explicit user request**. Batch raster image requests into a single run.

## Mode Routing

Load only the reference file needed for the active task:

- **Blind independent planning (major architecture / schema / refactor)**: Read [plan.md](./references/plan.md). Pass ONLY the user's verbatim goal + repo pointers (zero Antigravity draft), run read-only in parallel, run at most **1 cross-critique round** only on material structural divergence, then verify assumptions and merge into one clear proposal.
- **Backend / pure-logic implementation, refactoring, or tough RCA**: Read [backend.md](./references/backend.md). Check the dispatch threshold first (keep small or tightly coupled edits directly in Antigravity); lock the contract, dispatch with anti-bloat + test-budget guardrails, then audit `git diff`.
- **Independent code review**: Read [review.md](./references/review.md). Follow the L0–L3 tier matrix, apply strict Blocker vs Advisory rules and the **2-round circuit breaker**, verify every finding in source, fix with zero file overlap, and ratchet confirmed bugs into mechanical guards.
- **Raster image generation / editing (ALL raster assets)**: Read [imagegen.md](./references/imagegen.md). Antigravity owns art direction, aspect ratio, and layout negative space; delegate single or batched raster generation/editing to Codex (`imagegen`) instead of Antigravity's built-in `image-generator` subagent.

## Model & Reasoning Effort Policy (`--model`, `--effort`)

Always pass `--effort` explicitly. Model tiers use current OpenAI Codex CLI recommendations and remain fully overridable via `--model`, `CODEX_WORKER_MODEL`, or omitting `--model` to inherit `~/.codex/config.toml` (`model` / `review_model`). In `--mode review`, passing `--model` also overrides `review_model` so local config cannot silently escalate tiers:

- **Workhorse tier** (default for planning, backend, imagegen, L1/L2 review): recommended `gpt-6.2-sol` (or `gpt-5.4` / `gpt-5.3-codex` / local default)
- **Frontier tier** (L3 release/high-stakes audit only): recommended `gpt-6.2-astra`

| Task / Review Tier | Model Tier | `--effort` | Authorization & Rationale |
| :--- | :--- | :--- | :--- |
| **Targeted fixes, `resume` diff-trimming, `imagegen`** | Workhorse (`gpt-6.2-sol`) | `medium` | Fast, economical, and focused |
| **Standard backend features, blind planning & L1 routine review** | Workhorse (`gpt-6.2-sol`) | `high` | Strong rigor without over-engineering |
| **Hard architecture / concurrency, complex blind planning & L2 cross-module review** | Workhorse (`gpt-6.2-sol`) | `xhigh` | Primary deep-audit tier for multi-file closeout |
| **High-risk L2 review** (auth, data migrations, billing, build/release/signing scripts, large refactors) | Workhorse (`gpt-6.2-sol`) | `max` | Direct escalation allowed; high audit yield at much lower cost than Frontier |
| **L3 final-gate audit** (high-stakes release, major merge, unsolved RCA after L2) | Frontier (`gpt-6.2-astra`) | `max` | **Requires explicit user approval** (or explicit user model request); never auto-trigger |

## Quick Wrapper Usage

Replace `<skill_dir>` with this skill's directory (e.g. `~/.gemini/config/skills/codex-worker`):

```bash
# 0. Blind independent planning (read-only; pass raw user goal, never Antigravity's draft)
<skill_dir>/scripts/run_codex.sh \
  --mode exec \
  --sandbox read-only \
  --model gpt-6.2-sol \
  --effort high \
  --cwd /path/to/repo \
  --prompt "..."

# 1. Standard backend / pure-logic task (use --effort xhigh for hard concurrency/architecture)
<skill_dir>/scripts/run_codex.sh \
  --cwd /path/to/repo \
  --model gpt-6.2-sol \
  --effort high \
  --sandbox workspace-write \
  --prompt "..."

# 2. Resume previous session (e.g. fix failing check or trim over-defensive code/tests)
<skill_dir>/scripts/run_codex.sh \
  --mode resume \
  --session "<session_id>" \
  --model gpt-6.2-sol \
  --effort medium \
  --cwd /path/to/repo \
  --prompt "Keep the core implementation, remove redundant internal null-checks and mock-heavy tests in ..."

# 3a. Built-in scoped review (uncommitted / --base main / --commit <sha>; no --prompt allowed by Codex CLI)
<skill_dir>/scripts/run_codex.sh \
  --mode review \
  --model gpt-6.2-sol \
  --effort xhigh \
  --cwd /path/to/repo \
  --review-flag --uncommitted

# 3b. Custom-criteria read-only audit with explicit scope (L1: high, L2: xhigh, L2 high-risk: max)
<skill_dir>/scripts/run_codex.sh \
  --mode exec \
  --sandbox read-only \
  --model gpt-6.2-sol \
  --effort xhigh \
  --cwd /path/to/repo \
  --prompt "Audit uncommitted git changes for real reproducible bugs, contract drift, race conditions, and boundary failures."

# 4. L3 final-gate audit (ONLY after explicit user approval or explicit user request)
<skill_dir>/scripts/run_codex.sh \
  --mode exec \
  --sandbox read-only \
  --model gpt-6.2-astra \
  --effort max \
  --cwd /path/to/repo \
  --prompt "Perform a read-only L3 release/security audit of uncommitted changes..."
```
