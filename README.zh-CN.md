<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/hero-zh-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="./assets/hero-zh-light.svg" />
    <img alt="antigravity-codex-workflow：面向 Google Antigravity 与 OpenAI Codex CLI 的双引擎协作 Skill" src="./assets/hero-zh-light.svg" width="100%" />
  </picture>
</p>

# antigravity-codex-workflow

[English](./README.md) | 简体中文

**一套零常驻注入的 Agent Skill，把 Google Antigravity（Gemini）与本地 OpenAI Codex CLI 磨合成高信噪比的双引擎工程协作流。**

它**不做**大而全的通用多 Agent 框架，只死磕这两套工具的极致配合：让 **Antigravity** 专注产品直觉、架构总控、全部前端/UI 视觉与最终 Diff 门禁，让 **Codex CLI** 专注系统严谨性、盲点排雷、后端/纯逻辑主力实现、分级只读审查与统一 `imagegen` 批量出图——零全局规则注入、零后台进程、零外部依赖。

---

## 快速开始（10 秒装好，不用敲任何命令）

**前置条件**：已安装 [Google Antigravity](https://antigravity.google/) + 本地已安装并登录 [OpenAI Codex CLI](https://github.com/openai/codex)（终端可执行 `codex --version`）。

把下面这句话直接发给 **Antigravity**：

```text
请帮我安装 https://github.com/jevonhou/antigravity-codex-workflow 里的 codex-worker Skill：克隆到本地合适目录，先运行 bash tests/run_codex.test.sh 确认零噪音封装脚本自测通过，再将 skills/codex-worker 软链到 ~/.gemini/config/skills/codex-worker（如果该路径已存在实体目录而非软链，先停下来询问我再决定是否替换）。
```

### 装完怎么用？（不用背参数，像平时聊天一样说人话就行）

纯按需触发，不需要往全局 Rules 塞任何常驻提示词：

- **大改动前双盲出方案**：*“这套同步架构先别急着写代码，让 Codex 并行跑一轮双盲独立规划——别把你的草稿给它看，完事对照源码合并成一份方案给我拍板。”*
- **前后端清爽分工**：*“先把接口契约定死，前端界面你来写，后端核心服务派给 Codex 带着防过度防御护栏去实现，最后你审 Diff 并联调。”*
- **收口独立审查**：*“跨模块重构刚做完，让 Codex 跑一轮只读 L2 审查，你逐条对照源码验真，只修真实 Bug。”*
- **统一批量生图**：*“把首屏主视觉和 3 张特性插画打包进一次 Codex imagegen 调用里生成，直接落到 `public/images/`，你实看验收后再接入前端。”*

<details>
<summary>进阶用户：手动命令行安装</summary>

```bash
git clone https://github.com/jevonhou/antigravity-codex-workflow.git && cd antigravity-codex-workflow

# 先运行零 Token 离线自测；自测未通过则中止安装
bash tests/run_codex.test.sh && {
  mkdir -p ~/.gemini/config/skills
  TARGET=~/.gemini/config/skills/codex-worker
  if [ -e "$TARGET" ] && [ ! -L "$TARGET" ]; then
    echo "目标路径已存在实体目录 $TARGET，请先手动备份或移走后再建软链。" >&2
    exit 1
  fi
  rm -f "$TARGET"
  ln -s "$(pwd)/skills/codex-worker" "$TARGET"
}

# 或单项目级安装（随仓库共享）
mkdir -p /path/to/your-repo/.agents/skills
cp -R skills/codex-worker /path/to/your-repo/.agents/skills/
```

</details>

---

## 死磕的 6 套核心机制

| # | 核心机制 | 解决什么真实痛点 | 规范入口 |
| :-: | :--- | :--- | :--- |
| **01** | **零噪音封装脚本（`run_codex.sh`）** | 把 Codex CLI 冗长的 MCP/Hook 启动日志隔离到临时文件，只向 Antigravity 输出 `-o` 洁净终稿，并自动提取 `session_id` / `tokens_used` 支持 `resume` 续跑与 `--worktree` 并发隔离。 | [`run_codex.sh`](./skills/codex-worker/scripts/run_codex.sh) |
| **02** | **双盲独立规划 + 高分歧 1 轮互批** | 只把用户原话与代码路径传给 Codex（严禁附带 Antigravity 草稿），彻底防锚定；仅在出现实质结构分歧时触发**至多 1 轮**互批，拒绝无限扯皮。 | [`plan.md`](./skills/codex-worker/references/plan.md) |
| **03** | **前后端分工 + 小活不派阈值** | Antigravity 统管契约、全部前端/UI/视觉与 Diff 门禁；Codex 负责契约锁死的后端与抽离出的无 UI 纯逻辑。几十行小改或紧耦合联调直接本地完成，避免沟通与审 Diff 成本高于改动本身。 | [`backend.md`](./skills/codex-worker/references/backend.md) |
| **04** | **防过度防御与测试预算护栏** | 强制单边界输入校验、零投机抽象、按 `smoke-only` / `high-signal` 控制测试预算；交付后必过 `git diff --stat` 门禁，发现冗余防御或水测试立刻裁剪或 `resume` 返修。 | [`backend.md`](./skills/codex-worker/references/backend.md) |
| **05** | **L0–L3 审查分级 + 2 轮熔断** | 按改动风险精准分配额度（`L0 跳过`、`L1 high`、`L2 xhigh/max`、`L3 须明确授权`），逐条对照源码验真后再并行零冲突修复，确认缺陷顺手固化为机械守卫，硬上限 2 轮熔断。 | [`review.md`](./skills/codex-worker/references/review.md) |
| **06** | **统一生图/修图委派（`imagegen`）** | Antigravity 掌控视觉方向、构图比例与排版留白，所有位图生成/修图统一打包交由 Codex `imagegen` 批量落盘，经 `file` 规格核验与实看验收后再接入代码。 | [`imagegen.md`](./skills/codex-worker/references/imagegen.md) |

---

## 模型档位与额度纪律

调用时务必显式传入 `--effort`（否则 `codex` 默认退回 `low`）。下列推荐型号对应当前 OpenAI Codex CLI 档位，可随时通过 `--model`、`CODEX_WORKER_MODEL` 覆盖，或留空沿用本地 `~/.codex/config.toml` 默认模型：

| 任务 / 审查档位 | 推荐模型档 | `--effort` | 适用场景与授权边界 |
| :--- | :--- | :--- | :--- |
| **轻量 / 裁剪 / 出图** | 主力档（`gpt-6.2-sol`） | `medium` | 小幅返修、`resume` 裁剪臃肿测试、批量 `imagegen` |
| **常规开发 / L1 审查** | 主力档（`gpt-6.2-sol`） | `high` | 标准后端接口、单模块 L1 审查 |
| **双盲规划 / 深度开发 / L2** | 主力档（`gpt-6.2-sol`） | `xhigh` / `max` | 双盲架构规划与 1 轮互批（默认 `xhigh`，不可逆核心迁移/鉴权/同步升 `max`）、并发难题、跨模块收口（`xhigh`）、鉴权/资金/发版脚本高风险审查（`max`） |
| **终审门禁 / L3 审查** | 旗舰档（`gpt-6.2-astra`） | `max` | 关键发版终审或 L2 未定位的疑难故障——**必须先获用户明确授权，绝不自动触发** |

---

## 封装脚本独立用法

`run_codex.sh` 也可以直接在终端或自动化脚本中独立调用（默认省略 `--model` 以沿用 `$CODEX_WORKER_MODEL` 或本地 `~/.codex/config.toml` 配置；仅在确认账户支持目标型号时再显式传入 `--model`）：

```bash
# 只读双盲架构规划（默认 xhigh；不可逆核心迁移/鉴权/同步架构升 max）
skills/codex-worker/scripts/run_codex.sh \
  --mode exec \
  --sandbox read-only \
  --effort xhigh \
  --cwd /path/to/repo \
  --prompt "Perform a read-only architecture and failure-mode analysis..."

# 在独立 Git worktree 中并发开发后端模块
skills/codex-worker/scripts/run_codex.sh \
  --mode exec \
  --sandbox workspace-write \
  --worktree \
  --effort high \
  --cwd /path/to/repo \
  --prompt "Implement backend/ under the agreed contract..."

# 内置范围只读 L2 审查（支持 --uncommitted / --base main / --commit <sha>，不传 --prompt）
skills/codex-worker/scripts/run_codex.sh \
  --mode review \
  --effort xhigh \
  --cwd /path/to/repo \
  --review-flag --uncommitted

# 带自定义检查清单的只读 L2 审计（同时指定范围与自定义要求时用 exec read-only）
skills/codex-worker/scripts/run_codex.sh \
  --mode exec \
  --sandbox read-only \
  --effort xhigh \
  --cwd /path/to/repo \
  --prompt "Audit uncommitted changes for real reproducible bugs, contract drift, and race conditions."

# 按 session_id 续跑（必须传 --session，防止无匹配会话时静默新开线程）
skills/codex-worker/scripts/run_codex.sh \
  --mode resume \
  --session "<session_id>" \
  --effort medium \
  --cwd /path/to/repo \
  --prompt "Keep the core fix, remove redundant internal null-checks."
```

也支持通过环境变量设置个人默认模型与推理强度（命令行参数优先级更高）：

```bash
export CODEX_WORKER_MODEL="gpt-6.2-sol"
export CODEX_WORKER_EFFORT="high"
```

---

## 仓库结构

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

## 开源协议与免责声明

本项目基于 [MIT 协议](./LICENSE)开源。

*免责声明：本项目为独立社区开源工作流 Skill，与 Google（Antigravity / Gemini）及 OpenAI（Codex）无隶属、合作或官方背书关系。文中涉及的产品名称与商标均归各自权利人所有。*
