<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/hero-en-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="./assets/hero-en-light.svg" />
    <img alt="antigravity-codex-workflow: High-signal dual-agent engineering skill for Google Antigravity and OpenAI Codex CLI" src="./assets/hero-en-light.svg" width="100%" />
  </picture>
</p>

# antigravity-codex-workflow

English | [简体中文](./README.zh-CN.md)

**A focused, zero-injection Agent Skill that turns Google Antigravity (Gemini) + OpenAI Codex CLI into a disciplined dual-agent engineering workflow.**

This is **not** a bloated, generic multi-agent framework. It is laser-focused on getting the highest engineering signal out of pairing **Antigravity** (product sense, architecture ownership, frontend/UI craft, visual QA) with **Codex CLI** (systems rigor, failure-mode hunting, backend/pure-logic execution, tiered code review, and unified raster `imagegen`) — with zero always-on context injection, zero MCP daemons, and zero external dependencies.

---

## Quick Start (10 Seconds, No Commands Needed)

**Prerequisites**: [Google Antigravity](https://antigravity.google/) + locally installed and signed-in [OpenAI Codex CLI](https://github.com/openai/codex) (`codex --version`).

Just copy this sentence and send it to **Antigravity**:

```text
Please install the codex-worker skill from https://github.com/jevonhou/antigravity-codex-workflow: clone the repo to a clean local directory, run `bash tests/run_codex.test.sh` first to verify the zero-noise wrapper passes, and then link skills/codex-worker into ~/.gemini/config/skills/codex-worker (if a non-symlink directory already exists there, stop and ask me before replacing it).
```

### How to Use After Installing (Just Talk Naturally)

Because the skill loads purely on demand from its `SKILL.md` triggers, you never need to paste global rules or memorize flags — just talk naturally:

- **Blind second opinion before a big design**: *"Before we code this sync engine, have Codex run a blind independent architecture plan in parallel with yours — don't show it your draft first."*
- **Clean frontend / backend split**: *"Lock down the API contract, you build the React UI, and delegate the backend service to Codex with anti-bloat guardrails."*
- **Tiered independent code review**: *"We just finished a cross-module refactor — run a read-only Codex L2 review, verify every finding against the source, and fix only real bugs."*
- **Unified raster assets**: *"Generate our hero artwork and 3 feature illustrations in one batched Codex imagegen run, save them to `public/images/`, and inspect them before wiring them up."*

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

## The 6 Core Mechanisms

| # | Mechanism | What Problem It Solves | Reference |
| :-: | :--- | :--- | :--- |
| **01** | **Zero-Noise Wrapper (`run_codex.sh`)** | Isolates noisy MCP/hook logs out of Antigravity's context, prints only the `-o` final report, extracts `session_id` & `tokens_used` for `resume`, and supports `--worktree` edit isolation. | [`run_codex.sh`](./skills/codex-worker/scripts/run_codex.sh) |
| **02** | **Blind Planning + Max 1-Round Critique** | Passes **only** verbatim user requirements + repo paths (never Antigravity's draft) so Codex surfaces real failure modes instead of anchoring. Runs at most 1 cross-critique round only on real structural divergence. | [`plan.md`](./skills/codex-worker/references/plan.md) |
| **03** | **Role Split + Small-Task Threshold** | Antigravity owns contracts, all frontend/UI/visuals, and diff gatekeeping; Codex owns contract-locked backend & UI-free pure logic. Small or tightly coupled edits stay directly in Antigravity so dispatch overhead never exceeds the fix. | [`backend.md`](./skills/codex-worker/references/backend.md) |
| **04** | **Anti-Over-Defense & Test Budget** | Enforces single-boundary input validation, zero speculative abstractions, and proportional high-signal tests (`smoke-only` vs `high-signal`), backed by mandatory `git diff --stat` gatekeeping and `resume` trim passes. | [`backend.md`](./skills/codex-worker/references/backend.md) |
| **05** | **L0–L3 Tiered Review + 2-Round Breaker** | Matches review effort to real risk (`L0 Skip`, `L1 high`, `L2 xhigh/max`, approval-gated `L3 Frontier max`), verifies every finding in source before fixing, ratchets real bugs into mechanical guards, and hard-caps reviews at 2 rounds. | [`review.md`](./skills/codex-worker/references/review.md) |
| **06** | **Unified Raster `imagegen` Delegation** | Keeps art direction, aspect ratios, and negative space in Antigravity while routing all raster generation/editing in batches through Codex `imagegen` — verified with `file` and visual inspection before integration. | [`imagegen.md`](./skills/codex-worker/references/imagegen.md) |

---

## Model Tiers & Quota Discipline

Always pass `--effort` explicitly (`codex` defaults to `low` otherwise). Model presets reflect current OpenAI Codex CLI recommendations and can be overridden anytime via `--model`, `CODEX_WORKER_MODEL`, or omitted to inherit your `~/.codex/config.toml` default:

| Tier | Recommended Model | `--effort` | Typical Use & Policy |
| :--- | :--- | :--- | :--- |
| **Fast / Trim** | Workhorse (`gpt-6.2-sol`) | `medium` | Targeted follow-ups, `resume` diff-trimming, batched `imagegen` |
| **Standard / L1** | Workhorse (`gpt-6.2-sol`) | `high` | Standard backend features, L1 routine review |
| **Deep / Blind Plan / L2** | Workhorse (`gpt-6.2-sol`) | `xhigh` / `max` | Blind architecture planning & 1-round critique (`xhigh` default; `max` for irreversible migrations/auth/sync), concurrency, cross-module closeout (`xhigh`), high-risk auth/billing/release scripts (`max`) |
| **Final Gate / L3** | Frontier (`gpt-6.2-astra`) | `max` | High-stakes release audit or unsolved RCA — **explicit user approval required, never auto-triggered** |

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

# Resume a previous session (--session is required to avoid silently starting a new thread)
skills/codex-worker/scripts/run_codex.sh \
  --mode resume \
  --session "<session_id>" \
  --effort medium \
  --cwd /path/to/repo \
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
