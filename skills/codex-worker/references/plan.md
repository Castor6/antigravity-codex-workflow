# Blind Independent Planning Guide (Read-Only)

Use Codex as an independent second architectural brain **before** writing code on major changes. The coordinator agent (e.g., Gemini in Antigravity, Claude in Claude Code) excels at product sense, UX synthesis, and clear communication; Codex excels at systems rigor and failure-mode analysis. Running both independently eliminates confirmation bias and exposes structural flaws before implementation starts.

## 1. When to Trigger (and When to Skip)

- **Trigger**: System architecture design, database/storage/schema selection, major refactors, complex state machines, async concurrency/sync boundaries, or hard-to-reverse external integrations.
- **Skip**: Routine features, localized UI/copy changes, small bugfixes, or any change whose design is already obvious and cheaply reversible.

## 2. Strict Blindness Rule (Anti-Anchoring)

1. Pass ONLY:
   - The **user's verbatim goal / requirements** and fixed constraints, plus
   - Relevant **repository paths / existing code facts**.
2. **Do NOT include the coordinator's own draft plan, preferred option, or leading bias.** Models naturally anchor on an existing draft instead of surfacing genuine blind spots.
3. Run strictly read-only (`--mode exec --sandbox read-only`) in the background while the coordinator drafts its own independent plan in parallel (see the Host Notes in SKILL.md for how to background a long call on your host).

## 3. Command & Prompt Template

Pass `--scene plan` so the wrapper reads `[plan]` from `~/.codex-worker/config.toml` (falling back to built-in `xhigh` effort and `$CODEX_WORKER_MODEL` / `~/.codex/config.toml`). Escalate with explicit **`--effort max`** for irreversible high-stakes foundations such as core DB schemas/live data migrations, auth/security boundaries, distributed sync protocols, or system-wide rewrites (`<wrapper>` is `scripts/run_codex.sh` on macOS/Linux or `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\run_codex.ps1` on Windows):

```bash
<wrapper> \
  --mode exec \
  --scene plan \
  --sandbox read-only \
  --cwd /path/to/repo \
  --prompt "..."
```

Prompt template:

```text
Perform a strict READ-ONLY architectural planning pass (do NOT modify any files).

USER REQUIREMENT (VERBATIM):
<paste user goal and fixed constraints only>

CONTEXT POINTERS:
<relevant repo paths / existing entry points / runtime constraints>

OUTPUT REQUIREMENTS (concise, high-signal):
1. Recommended architecture, data flow, and contract boundaries
2. Top 3-5 concrete failure modes, edge cases, or concurrency/migration risks grounded in the actual codebase
3. Key trade-offs and rejected alternatives (with reasons)
4. Explicitly separate [Verified in code] facts from [Assumption] items — never present guesses as facts
```

## 4. Optional 1-Round Cross-Critique (Only on Material Divergence)

Skip this step if both blind plans largely agree. Trigger it **only** when the two plans show a material structural disagreement or the decision is hard to reverse (core schema, sync protocol, major infra lock-in):

1. Reuse Codex's existing planning session with read-only locked (`--mode resume --scene plan --session <session_id> --sandbox read-only`) and pass the coordinator's independent plan, asking Codex strictly to **attack its flaws, hidden failure modes, and missed edge cases** (no polite agreement).
2. In parallel, the coordinator critiques Codex's plan against real codebase facts, product/UX fit, and over-engineering risk.
3. **Hard cap: max 1 critique round.** Never spiral into multi-round debates; synthesize immediately and let the user decide any remaining trade-off.

## 5. Merge & User Handoff (Coordinator)

After both blind plans (and optional 1-round critique) complete:

1. **Verify Codex's `[Assumption]` items and disputed claims against real source code** (never merge blindly).
2. Present ONE concise, human-readable proposal to the user with four clear sections:
   - **Shared consensus** (where both independent plans converge)
   - **Adopted from Codex** (concrete engineering or edge-case catches)
   - **Rejected / adjusted** (and why, e.g., over-engineering or UX mismatch)
   - **Open trade-offs for the user** (stated neutrally with concrete consequences)
