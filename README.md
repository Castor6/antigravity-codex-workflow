<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/hero-en-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="./assets/hero-en-light.svg" />
    <img alt="antigravity-codex-workflow: Focused dual-tool Agent Skill for Google Antigravity and OpenAI Codex CLI" src="./assets/hero-en-light.svg" width="100%" />
  </picture>
</p>

# antigravity-codex-workflow

English | [简体中文](./README.zh-CN.md)

**A focused Agent Skill for people who use both Google Antigravity (Gemini) and OpenAI Codex CLI — so the two tools actually complement each other instead of getting in each other's way.**

If you use both tools day to day, you already know the pairing makes sense: Gemini is great at product feel, UI, and visual polish; Codex is great at backend rigor and catching bugs. Yet calling raw `codex exec` from Antigravity quickly runs into four familiar headaches:
1. **Noisy logs**: MCP and hook startup spam floods Antigravity's context window on every call.
2. **Polite agreement**: Show Codex your draft plan first and it anchors on it instead of surfacing real structural flaws.
3. **Defensive bloat & bad delegation**: Left unchecked, Codex pads internal helpers with redundant null-checks and mock-heavy tests — or you waste more time prompting and reviewing a 20-line edit than just making it locally.
4. **Runaway reviews & quota surprises**: Code reviews either spiral into endless nitpick loops or silently burn your most expensive frontier model.

This repo is **not** a heavy multi-agent framework and injects **nothing** into global rules or background daemons. It packages one on-demand `SKILL.md` and a zero-dependency Bash wrapper to solve those exact friction points cleanly.

---

## Quick Start (10 Seconds, No Commands Needed)

**Prerequisites**: [Google Antigravity](https://antigravity.google/) + a locally installed and signed-in [OpenAI Codex CLI](https://github.com/openai/codex) (`codex --version`; wrapper tested on macOS system `/bin/bash 3.2`, Linux GNU Bash 5+, and Codex CLI `0.172.x` exec/resume/review flag contracts).

Just send this one sentence to **Antigravity**:

```text
Please install the codex-worker skill from https://github.com/jevonhou/antigravity-codex-workflow: clone it to a clean local directory, run `bash tests/run_codex.test.sh` first to confirm the wrapper passes, then link skills/codex-worker into ~/.gemini/config/skills/codex-worker (if a non-symlink directory already exists there, stop and ask me first).
```

### How to Use It (You Don't Even Need to Mention "Codex")

No need to memorize terms like "anti-bloat guardrails" or "L2 audit", and no need to keep reminding Antigravity to call Codex or assign frontend vs backend. Once installed, just talk normally — Antigravity automatically decides when to involve Codex and when to handle small work locally (while staying cleanly composable with refactoring or UX skills like [`coding-to-craft`](https://github.com/jevonhou/coding-to-craft)):

- **Unsure about a new design**: *"I want to add offline sync, not sure on the best architecture yet — let's plan before coding."*
  *(Automatically runs a blind parallel Codex pass without showing Antigravity's draft, caps cross-critique at 1 round, and merges verified trade-offs for you.)*
- **Ask for a real feature**: *"Add subscription billing and invoice history to the app."*
  *(No need to mention frontend/backend: Antigravity locks the contract and owns all UI/visuals, delegates the independent backend with anti-bloat guardrails — or skips dispatch if it's just a small edit.)*
- **Pre-commit sanity check**: *"Just finished a big batch of changes — check carefully for real bugs before we commit."*
  *(Automatically picks the right L0–L3 tier, enforces read-only review, verifies every finding against source code, and caps reviews at 2 rounds.)*
- **Need page illustrations**: *"The landing page still needs a few hero and feature illustrations — generate and wire them in."*
  *(Antigravity sets art direction, ratios, and negative space, batches all raster assets in one Codex `imagegen` call, and inspects them before wiring up — falling back cleanly if unavailable or if you prefer the native generator.)*

<details>
<summary>Manual CLI installation (for advanced users)</summary>

```bash
git clone https://github.com/jevonhou/antigravity-codex-workflow.git && cd antigravity-codex-workflow

# Run zero-token offline self-test first; abort install if anything fails
bash tests/run_codex.test.sh && {
  mkdir -p ~/.gemini/config/skills
  TARGET=~/.gemini/config/skills/codex-worker
  if [ -e "$TARGET" ] && [ ! -L "$TARGET" ]; then
    echo "Existing directory found at $TARGET; back it up or remove it before linking." >&2
    exit 1
  fi
  rm -f "$TARGET"
  ln -s "$(pwd)/skills/codex-worker" "$TARGET"
}

# Or project-local install (shared inside a single repository)
mkdir -p /path/to/your-repo/.agents/skills
cp -R skills/codex-worker /path/to/your-repo/.agents/skills/
```

</details>

---

## The 6 Guardrails Handled Under the Hood

| # | Mechanism | What Headache It Eliminates | Reference |
| :-: | :--- | :--- | :--- |
| **01** | **Zero-Noise Wrapper (`run_codex.sh`)** | Mechanically strips MCP/hook spam, prints only `-o` output, validates strict UUID on `resume`, blocks nested re-entry (`CODEX_WORKER_ACTIVE=1`), supports `--worktree`, and terminates the entire child process group (`TERM` → bounded `KILL`) before snapshotting dirty files. | [`run_codex.sh`](./skills/codex-worker/scripts/run_codex.sh) |
| **02** | **Blind Planning + Max 1-Round Critique** | Sends **only** your raw goal + repo pointers (never Antigravity's draft) so Codex challenges assumptions instead of agreeing. Runs at most 1 critique round only on real structural disagreement. | [`plan.md`](./skills/codex-worker/references/plan.md) |
| **03** | **Role Split + Small-Task Threshold** | Antigravity owns overall plan, API contracts, all UI/visuals, and diff review; Codex owns contract-locked backend & UI-free pure logic. Small or tightly coupled edits stay local so dispatch never costs more than the edit. | [`backend.md`](./skills/codex-worker/references/backend.md) |
| **04** | **Anti-Over-Defense & Test Budget** | Enforces single-boundary validation, zero speculative abstractions, and proportional high-signal tests (`smoke-only` vs `high-signal`), backed by mandatory `git diff --stat` checks and `resume` trim passes. | [`backend.md`](./skills/codex-worker/references/backend.md) |
| **05** | **L0–L3 Tiered Review + 2-Round Breaker** | Skips trivial diffs (`L0`), scales effort to real risk (`L1 high`, `L2 xhigh/max`), always asks before using Frontier `L3`, verifies every finding in source first, and hard-caps reviews at 2 rounds. | [`review.md`](./skills/codex-worker/references/review.md) |
| **06** | **Unified Batched `imagegen`** | Keeps visual direction, aspect ratios, and text negative space in Antigravity while batching raster creation through Codex `imagegen` and inspecting every asset before using it in code. | [`imagegen.md`](./skills/codex-worker/references/imagegen.md) |

---

## Model Tiers & Quota Discipline

Standard skill calls pass `--effort` explicitly (when omitted, Codex inherits CLI config / model defaults). Default CLI examples omit `--model` to inherit `$CODEX_WORKER_MODEL` or `~/.codex/config.toml` — note that `run_codex.sh` does not block a Frontier model if your local config defaults to one, so set `CODEX_WORKER_MODEL` (or pass `--model <workhorse>`) when you want routine calls pinned to a Workhorse tier:

> **Enforcement boundary**: `run_codex.sh` mechanically enforces argument/UUID validation, explicit `-s read-only` in `review`, `review_model` override when `--model` is passed, output collision safety, nested re-entry blocking, and process-group cleanup on cancel. Model tier approval, review round caps, file ownership isolation, and diff/image verification are workflow rules enforced by the Antigravity coordinator.

| Tier | Recommended Model | `--effort` | Typical Use & Policy |
| :--- | :--- | :--- | :--- |
| **Fast / Trim** | Workhorse (e.g. `gpt-6.2-sol`) | `medium` | Targeted follow-ups, `resume` diff-trimming, batched `imagegen` |
| **Standard / L1** | Workhorse (e.g. `gpt-6.2-sol`) | `high` | Standard backend features, L1 routine review |
| **Deep / Blind Plan / L2** | Workhorse (e.g. `gpt-6.2-sol`) | `xhigh` / `max` | Blind architecture planning & 1-round critique (`xhigh` default; `max` for irreversible migrations/auth/sync), concurrency, cross-module closeout (`xhigh`), high-risk auth/billing/release scripts (`max`) |
| **Final Gate / L3** | Frontier (e.g. `gpt-6.2-astra`) | `max` | High-stakes release audit or unsolved RCA — **explicit user approval required, never auto-triggered** |

---

## Standalone Wrapper CLI Usage

You can also invoke `run_codex.sh` directly from your terminal or scripts (omit `--model` to inherit `$CODEX_WORKER_MODEL` or `~/.codex/config.toml`; pass `--model <name>` only when intentionally overriding for a model enabled on your account):

```bash
# Blind read-only architectural pass (default xhigh; escalate to max for irreversible core migrations/auth/sync)
skills/codex-worker/scripts/run_codex.sh \
  --mode exec \
  --sandbox read-only \
  --effort xhigh \
  --cwd /path/to/repo \
  --prompt "Perform a read-only architecture and failure-mode analysis..."

# Isolated backend implementation in a managed Git worktree
skills/codex-worker/scripts/run_codex.sh \
  --mode exec \
  --sandbox workspace-write \
  --worktree \
  --effort high \
  --cwd /path/to/repo \
  --prompt "Implement backend/ under the agreed contract..."

# Built-in scoped read-only L2 review (uncommitted, --base main, or --commit <sha>; no --prompt)
skills/codex-worker/scripts/run_codex.sh \
  --mode review \
  --effort xhigh \
  --cwd /path/to/repo \
  --review-flag --uncommitted

# Custom-criteria read-only L2 audit (combine explicit scope + custom checklist)
skills/codex-worker/scripts/run_codex.sh \
  --mode exec \
  --sandbox read-only \
  --effort xhigh \
  --cwd /path/to/repo \
  --prompt "Audit uncommitted changes for real reproducible bugs, contract drift, and race conditions."

# Resume a previous session (--session is required; pass the exact `cwd:` printed in Round 1.
# If Round 1 used --worktree, pass that worktree path — never the main repo path — so older and newer Codex CLIs stay isolated.)
skills/codex-worker/scripts/run_codex.sh \
  --mode resume \
  --session "<session_id>" \
  --cwd "<cwd_from_round_1>" \
  --effort medium \
  --prompt "Keep the core fix, remove redundant internal null-checks."
```

Optional environment defaults (CLI flags always take precedence):

```bash
export CODEX_WORKER_MODEL="gpt-6.2-sol"
export CODEX_WORKER_EFFORT="high"
```

---

## Repository Structure

```text
antigravity-codex-workflow/
├── assets/
│   ├── hero-en-light.svg / hero-en-dark.svg
│   ├── hero-zh-light.svg / hero-zh-dark.svg
│   └── social-preview.png
├── skills/
│   └── codex-worker/
│       ├── SKILL.md
│       ├── references/
│       │   ├── plan.md
│       │   ├── backend.md
│       │   ├── review.md
│       │   └── imagegen.md
│       └── scripts/
│           └── run_codex.sh
├── tests/
│   └── run_codex.test.sh
├── README.md
├── README.zh-CN.md
└── LICENSE
```

## License & Disclaimer

Released under the [MIT License](./LICENSE).

*Disclaimer: This is an independent community open-source workflow skill and is not affiliated with, endorsed by, or sponsored by Google (Antigravity / Gemini) or OpenAI (Codex). All product names and trademarks belong to their respective owners.*
