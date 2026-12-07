# Backend & Pure-Logic Delegation Guide

The coordinator agent (e.g., Antigravity, Claude Code) owns the overall architecture, API/data contract, and all frontend/UI/visual/copy code.
Codex owns independent backend implementation and extracted UI-free pure logic modules within that contract.

## 0. Dispatch Threshold (Do Not Delegate Small or Coupled Work)

- **Delegate to Codex**: Independent, contract-locked backend modules, APIs, database/migrations, algorithms, data processing, performance work, tough backend RCA, or **UI-free complex frontend logic** extracted into pure modules (state machines, sync/concurrency queues, offline caching, parsers).
- **Do directly in the coordinator (do NOT dispatch)**: Small edits (a few dozen lines), targeted fixes for review findings, or tightly coupled frontend-backend field adjustments where prompt-writing and diff-review overhead exceed the edit itself.

## 1. Pre-Dispatch Checklist (Coordinator)

Before invoking Codex:

1. Lock down **scope & writable paths** (e.g., `backend/` only; never touch `frontend/`).
2. Define a **minimal API / data contract** (endpoints, request/response shapes, status codes, error format) so Codex does not invent defensive fallbacks for unknown callers.
3. Pass `--scene backend` so `~/.codex-worker/config.toml` `[backend]` applies (built-in default: `high` for standard endpoints/CRUD/migrations); only pass explicit `--effort` when deviating:
   - `--effort xhigh` (or `max` only for the hardest race/algorithmic problems): complex architecture, concurrency/transactions, tricky root-cause debugging.
   - `--effort medium`: small targeted follow-ups and `resume` trim passes.
4. Set an explicit **test budget**:
   - `smoke-only`: prototype or small change — run existing checks + 1 happy-path smoke check.
   - `high-signal` (default for production features): core business rules, real boundary errors, and main integration path only.

## 2. Backend Prompt Template

Include the contract, ownership scope, and the **Anti-Bloat & Engineering Guardrails** block verbatim in every backend task:

```text
OWNERSHIP & SCOPE:
- You own the backend implementation under <backend_dir>. Do NOT modify frontend files or unrelated modules.
- Internal backend architecture and implementation choices are yours within the contract below.

CONTRACT:
<endpoints, schemas, auth/DB expectations, runtime/port>

ANTI-BLOAT & ENGINEERING GUARDRAILS (STRICT):
1. Single-boundary validation only: Validate and sanitize inputs ONLY at external boundaries (HTTP handlers, CLI args, external I/O). Internal services/helpers MUST trust typed inputs and fail fast — do NOT add repeated null-checks, speculative fallbacks, or silent try/except blocks that swallow errors.
2. Zero speculative abstraction: Do NOT create single-use factories, unnecessary wrapper classes, unused config flags, or backwards-compatibility shims for greenfield code.
3. High-signal test budget (<smoke-only OR max N focused tests>):
   - Do NOT write tests for language/framework behavior, trivial getters/setters, or heavy-mock tests that only assert mock return values.
   - Write ONLY concise, high-signal tests covering core business rules, real failure modes, and key end-to-end API behavior.
   - Keep total test code concise and proportional to production code.

HANDOFF REPORT (keep concise):
- Files created/modified
- Any necessary contract adjustments (highlight clearly)
- Exact start/verify and test commands with real pass/fail output
```

## 3. Post-Task Gatekeeping (Mandatory)

After the wrapper returns:

1. Run `git status --short` and `git diff --stat` (or inspect the worktree branch if `--worktree` was used).
2. **Check for bloat red flags**:
   - Unexpected new files outside the agreed backend/module scope
   - Test line count wildly exceeding implementation line count without justification
   - Repeated `if x is None` / `try/except Exception` wrappers inside internal helpers
3. **Act on bloat immediately**:
   - Small excess: trim directly before integrating.
   - Substantial excess or contract drift: call `<wrapper> --mode resume --scene backend --session <session_id> --cwd "<cwd_from_round_1>" --effort medium` with exact instructions on what to strip or align (pass the exact `cwd:` printed in Round 1 — i.e., the created worktree path if `--worktree` was used, never the main repo path).
4. Run the real backend + frontend integration check yourself before reporting completion to the user.
5. **Interrupted or missing-summary recovery**: If the wrapper exits `interrupted` or fails before writing `-o`, check the reported `cwd:` (worktree path), `session_id:`, and `--- WORKTREE CHANGES ---` (`git -C <cwd> diff --stat`) **before** re-running anything. If the code edits are already complete on disk, verify and review that diff directly instead of spending another Codex turn; if only partially done, resume with `--mode resume --scene backend --session <session_id> --cwd "<cwd>"` and explicitly tell Codex to inspect existing uncommitted changes first and finish only the remaining work without redoing completed edits.
