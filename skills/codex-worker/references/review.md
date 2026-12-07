# Independent Code Review Guide (L0–L3 Tiered Audit)

Use Codex as an independent, read-only second pair of eyes before closing out non-trivial changes. Match model tier and reasoning effort to actual risk so quota goes where audit yield is highest.

## 1. Tiered Review Matrix (L0–L3)

Pass `--scene review.l1`, `--scene review.l2`, or `--scene review.l3` so the wrapper reads the matching section from `~/.codex-worker/config.toml` (falling back to built-in defaults below). For high-risk L2 audits, add `--effort max`. If neither `config.toml` nor `$CODEX_WORKER_MODEL` pins a Workhorse model and `~/.codex/config.toml` defaults to Frontier, pass an explicit Workhorse `--model` for L1/L2:

| Tier & `--scene` | Model Tier & Default Effort | When to Trigger | Authorization |
| :--- | :--- | :--- | :--- |
| **L0 Skip** | None | Docs/copy edits, small CSS/UI tweaks, isolated single-file edits without state/contract/build risk | Self-check + normal verification |
| **L1 Routine (`review.l1`)** | Workhorse + `high` | Standard single-module feature, normal bugfix, medium localized change | Auto-trigger allowed |
| **L2 Deep (`review.l2`)** | Workhorse + `xhigh` | Cross-module or frontend+backend closeout, multi-file refactor, async/concurrency race conditions, pre-commit closeout after multi-round edits | Auto-trigger allowed |
| **L2 High-Risk (`review.l2` + `--effort max`)** | Workhorse + `max` | Auth/permissions, data persistence/migrations, billing/payments, build/release/signing scripts, complex cross-layer refactors | Auto-trigger allowed (strong audit yield at much lower cost than Frontier) |
| **L3 Final Gate (`review.l3`)** | Frontier + `max` | High-stakes release/security final audit, major branch merge, or tough bugs that L2 (`xhigh`/`max`) failed to uncover | **Must ask user first** (or run directly when user explicitly requests the Frontier model) |

## 2. Dispatch Rules

1. **Strictly read-only** (`<wrapper>` is `scripts/run_codex.sh` on macOS/Linux or `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\run_codex.ps1` on Windows):
   - For Codex's built-in scoped diff review, run `<wrapper> --mode review --scene review.l1|review.l2` with `--review-flag --uncommitted`, `--base <branch>`, or `--commit <sha>` (**without** `--prompt`, because `codex exec review` forbids combining scope flags with a custom prompt; the wrapper enforces `-s read-only` and overrides `review_model` whenever a model is resolved).
   - For custom review criteria (the template below) with explicit git diff / branch / file scope, run `<wrapper> --mode exec --scene review.l1|review.l2|review.l3 --sandbox read-only --prompt "..."` (or `--mode review --scene ... --prompt "..."` without `--review-flag`).
2. **State the tier in progress updates**: Tell the user which model and reasoning tier is running (e.g., `L2 read-only review: gpt-6.2-sol + xhigh`).
3. **Never let the reviewer edit files**: Findings come back as a structured report first; edits happen only after the coordinator verifies each item in real source code.

## 3. Review Prompt Template

Tailor focus areas to the diff, and keep the noise-suppression block so output stays high-signal:

```text
Perform a strict READ-ONLY audit of the current changes (do NOT modify any files).

FOCUS AREAS:
- Real, reproducible functional bugs, logic flaws, and unhandled failure paths
- Cross-layer contract drift (frontend/backend/API/IPC/schema compatibility)
- Async/state race conditions, stale closures, leaked credentials or resources
- Security, auth/permission boundaries, persistence/migrations, and build/release scripts
- Regressions or unintended side effects introduced by recent edits

NOISE SUPPRESSION (STRICT):
- Do NOT report style nitpicks, formatting preferences, or speculative "nice-to-have" refactors.
- Do NOT ask for redundant internal null-checks or defensive wrappers that violate single-boundary validation.

OUTPUT FORMAT (grouped by severity: Blocker [P0/P1] vs Advisory [P2]):
- **Blocker (must fix before closeout)** ONLY for concrete, reproducible issues that cause: wrong financial/core data, data loss/corruption, auth/permission bypass or secret leak, crash/broken primary flow, unintended external action/message, or build/release failure — MUST include exact trigger/reproduction path.
- **Advisory (non-blocking note)** for edge-case hardening or secondary concerns without a realistic trigger.
For each finding include:
1. File path + line range / symbol
2. Exact root cause and concrete trigger / reproduction condition
3. Minimal recommended fix
```

## 4. Post-Review Closed Loop (Mandatory)

1. **Verify every finding first (Coordinator)**:
   Read the actual source code for each reported item and classify it into:
   - **Confirmed Real Bug** — reproducible in source/runtime; fix if edits are authorized (if the user requested a read-only review only, present the verified findings and wait for approval before modifying files).
   - **External / Environment Dependency** — e.g., missing signing cert or external service; report clearly, do not fake a fix.
   - **False Positive / Over-Defensive** — discard and note briefly if helpful.
2. **Fix with zero file overlap when edits are authorized**:
   - If confirmed bugs split cleanly between frontend/UI and backend/scripts/config, the coordinator fixes frontend/UI while Codex fixes backend/scripts/config **with strictly disjoint file lists** (or `--worktree`).
   - For small or tightly coupled fixes, fix single-threaded in the coordinator without extra dispatch overhead.
3. **Ratchet confirmed bugs into mechanical guards**:
   When fixing a confirmed bug or user-corrected mistake, block the entire bug class in the same change by priority:
   1. **Mechanical check** (type constraint, lint rule, or 1 focused guard test with an actionable error message)
   2. **Structural constraint** (make invalid usage unrepresentable via API/module boundaries)
   3. **Prose rule** (only when mechanical prevention is genuinely impossible)
4. **Verify without infinite re-review loops (2-round circuit breaker)**:
   - Close out with real build, tests, and live UI/runtime checks.
   - **Do NOT automatically trigger a second full review** after fixing review findings unless the fix introduced substantial new architecture or touched high-risk boundaries.
   - **Hard cap: max 2 review rounds.** If round 2 still has unresolved blocker disputes or speculative corner-case spirals, stop immediately and present a concise risk summary so the user can decide whether to ship or iterate.
