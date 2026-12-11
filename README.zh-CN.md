<p align="center">
  <img alt="codex-worker：让 Google Antigravity、Claude Code 及其他编码 Agent 与 OpenAI Codex CLI 高效配合的协作 Skill" src="./assets/hero.png" width="100%" />
</p>

# codex-worker

[English](./README.md) | 简体中文

**一套按需加载的 Agent Skill 与跨平台封装脚本，用来把你的主编码 Agent（Google Antigravity、Claude Code 或其他兼容 Agent Skills 的客户端）与本地 OpenAI Codex CLI 搭配起来——按场景自动分工，让两边在各自擅长的环节发挥模型能力。**

### 核心特性

- **多宿主支持**：提供 Antigravity 完整插件（`agy plugin install` 或一行安装脚本，自带内置 MCP 审计面板）、Claude Code 纯 Skill 插件（`codex-worker@castor6`），也支持通过 `npx skills add` 或 `--target` 装进 Cursor、Windsurf、OpenCode、Gemini CLI 等其他兼容 Agent Skills 的客户端。
- **跨平台零依赖封装**：功能完全对等的 `run_codex.sh`（macOS/Linux Bash 3.2+）与 `run_codex.ps1`（Windows PowerShell 5.1 / 7+），无需 Node.js 或额外运行环境。
- **6 条开箱护栏**：隔离刷屏日志只回传干净终稿（省主 Agent 上下文）、双盲独立规划、前后端分工与小活不派阈值、防过度防御与测试预算、L0–L3 分级只读审查（2 轮熔断），以及统一批量 `imagegen` 出图。
- **按场景配置额度**：可选的 `~/.codex-worker/config.toml` 统一管理各场景（`plan`、`backend`、`review.l1`–`l3`、`imagegen`）的模型与推理强度。
- **本地审计账本与可视化面板**：每次调用自动静默记账到 `~/.codex-worker/audit.jsonl`，配套统一的单文件本地浏览器面板（`audit_codex --serve`）与 Antigravity 插件视图，支持按会话实时回放 rollout 轨迹与可视化编辑 `config.toml` 模型配置。
- **极简低侵入**：不带 Hook、不修改全局 Rules，也不留后台常驻进程；Claude Code 与纯 Skill 安装零 MCP，Antigravity 插件仅按需提供一个本地 stdio MCP App（`codex-worker_audit`）用于内置审计与模型配置界面。

### 为什么不直接调 `codex exec`？

很多双工具用户都有类似体验：主控端 Agent（Antigravity 里的 Gemini、Claude Code 里的 Claude）擅长产品理解、前端界面与审美，Codex 擅长写硬核后端和挑代码毛病，但直接裸调 `codex exec` 很快就会踩到 4 个坑：

1. **上下文刷屏**：一调 Codex，MCP/Hook 启动信息和过程输出会把主控 Agent 的上下文灌爆。
2. **一给草稿就顺着说**：先把自己的设计发给 Codex 看，它经常客气附和，根本挑不出真正的结构硬伤。
3. **写代码爱加戏**：让它写后端，动不动塞一堆多余判空和凑数的 Mock 测试；改几十行小活也派出去，写需求加审 Diff 比自己改还累。
4. **审查容易跑偏**：要么为了风格细节来回拉扯死循环，要么一不留神直接烧掉最贵的旗舰档额度。

`codex-worker` 用一份按需加载的 `SKILL.md`、四份精简场景指引和跨平台原生封装脚本，把这 4 个痛点一次性堵住。

---

## 效果预览

<p align="center">
  <img alt="端到端演示：在 Antigravity 中一句话唤起 Codex Worker 并出图，侧边栏实时流式回放 Codex 过程轨迹，完成后直接预览生成结果" src="./assets/demo.webp" width="100%" />
</p>

<p align="center">
  <em>在 Antigravity 中一句话提需求：自动打开内置 Codex Worker 侧边栏、实时流式回放 Codex 执行轨迹、向对话回传洁净摘要，并直接点开预览生成的图片。</em>
</p>

---

## 快速开始

**前置**：本地已安装并登录 [OpenAI Codex CLI](https://github.com/openai/codex)（`codex --version`）。Antigravity 内置审计面板需本机有 Node.js。

### Antigravity（插件：Skill + 内置审计面板）

```bash
# macOS / Linux（重跑即可原地更新）
curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash

# Windows（PowerShell）
irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1 | iex

# 或使用 Antigravity CLI
agy plugin install https://github.com/Castor6/codex-worker
```

### Claude Code（纯 Skill 插件）

```text
/plugin marketplace add Castor6/codex-worker
/plugin install codex-worker@castor6
```

### 其他 Agent（Cursor / Windsurf / OpenCode / Gemini CLI 等）

```bash
npx skills add Castor6/codex-worker
```

<details>
<summary>更多选项（自定义目录、更新与卸载、本地开发、或让 Antigravity 帮装）</summary>

- **卸载 Antigravity 插件**（保留 `~/.codex-worker/config.toml` 与审计记录）：
  - macOS / Linux：`curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash -s -- --uninstall`
  - Windows：`& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1))) --uninstall`
- **仅装纯 Skill 或自定义目录**（零 Node.js、项目级安装或其他客户端）：在 `install.sh` / `install.ps1` 后追加 `--skill-only` 或 `--target <目录>`（如需项目级 Antigravity 插件，可加 `--plugin --target .agents/plugins/codex-worker`）。
- **Claude Code 终端管理**：`claude plugin update codex-worker@castor6` / `claude plugin uninstall codex-worker@castor6`。
- **本地克隆与开发联调**：执行 `./install.sh`（Windows 执行 `powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1`），或运行 `cd audit-app && npm run sync:local -- --dev-html` 做 UI 实时联调。
- **直接让 Antigravity 帮你安装**：
  > 帮我用 https://github.com/Castor6/codex-worker 里的安装脚本（macOS/Linux 用 `install.sh`，Windows 用 `install.ps1`）把 `codex-worker` 插件装到 `~/.gemini/config/plugins/codex-worker`（不要碰 `~/.agents`），并确认离线自测通过。

</details>

### 装完怎么用？（全程不用提 “Codex” 两个字）

不用背什么“双盲”“L2”“防过度防御”，也不用每次开口都提醒“叫上 Codex”或手动分活——装好 Skill 后，照常提需求，Agent 会自己判断什么时候该拉 Codex 出手、什么时候留在本地直接做（也不会抢重构、架构或 UI 打磨等其他 Skill 的活，可无缝叠加使用）：

- **新方案拿不准**：*“想给应用加离线同步，但拿不准怎么设计靠谱，先别写代码。”*
  *(自动拉 Codex 并行双盲出方案——不给草稿防附和，真有大方向分歧才互批 1 轮，最后对照源码合并给你拍板。)*
- **直接提产品需求**：*“帮我加上会员订阅和账单管理。”*
  *(不用提“前后端”：Agent 自动定契约、包揽界面与视觉，把独立后端带着防过度防御护栏派给 Codex；要是发现只是几十行小改，直接本地顺手做完不折腾。)*
- **改完一大片怕有坑**：*“刚改完一大片代码，提交前帮我仔细查查有没有坑。”*
  *(按改动风险自动挑 L0–L3 强度、锁死只读审查，逐条对照源码验真，最多 2 轮熔断不套娃。)*
- **页面缺配图**：*“首页还差几张配图，帮我一起画出来放上去。”*
  *(Agent 定好风格、比例和留白，自动打包一次 Codex `imagegen` 落盘并实看验收；若你明确指定原生生图或账号未开通则平滑回退。)*
- **事后审计复盘**：*“帮我审计回顾一下最近一周调用 Codex 的记录。”*
  *(通过 `audit_codex` 在本地聚合统计，再定点抽查 `prompt.txt` / `output.md`——绝不把整本原始日志灌进上下文，并在复盘报告里附上跳回原对话的入口：Antigravity 为 `conversation://` 链接，Claude Code 为 `claude --resume <id>` 命令。)*

---

## Skill 在背后帮你守住的 6 件事

| # | 机制 | 实际帮你省什么心 | 对应文件 |
| :-: | :--- | :--- | :--- |
| **01** | **跨平台调用封装（`run_codex.sh` / `run_codex.ps1`）** | 按系统自动选择 Bash 或 Windows PowerShell 原生脚本：把 MCP/Hook 启动与过程刷屏截流到日志、只将 `-o` 干净终稿回传给主 Agent（省上下文）、`resume` 严格校验 UUID、读取 `~/.codex-worker/config.toml`、通过 `CODEX_WORKER_ACTIVE=1` 阻止嵌套套娃、支持 `--worktree` 隔离、自动记账留痕到 `~/.codex-worker/audit.jsonl`，并在取消时清理整个子进程树/进程组后再输出工作树快照。 | [`run_codex.sh`](./skills/codex-worker/scripts/run_codex.sh) / [`run_codex.ps1`](./skills/codex-worker/scripts/run_codex.ps1) |
| **02** | **双盲独立规划 + 至多 1 轮互批** | 只把你的原始需求和代码路径给 Codex（绝不给它看 Agent 自己的草稿），避免客气附和；两边大方向真打架时才互挑 1 轮刺，绝不吵个没完。 | [`plan.md`](./skills/codex-worker/references/plan.md) |
| **03** | **前后端分工 + 小活不派** | Agent 管整体方案、接口契约、全部前端界面和 Diff 验收；Codex 专攻后端与无 UI 纯逻辑。几十行小改或紧耦合联调直接自己干，省得派活比干活还慢。 | [`backend.md`](./skills/codex-worker/references/backend.md) |
| **04** | **防过度防御 + 测试预算** | 约束 Codex 只在外层入口做参数校验，内部代码直来直去、不乱加无用抽象和水测试；交付必查 `git diff --stat`，臃肿就直接裁剪或续跑返修。 | [`backend.md`](./skills/codex-worker/references/backend.md) |
| **05** | **L0–L3 分级审查 + 2 轮熔断** | 小改动跳过审查，常规用 `high`，跨模块用 `xhigh`，高危用 `max`，旗舰档 L3 必须先问你同意；每条审查意见都先核对源码再动，最多审 2 轮就收口。 | [`review.md`](./skills/codex-worker/references/review.md) |
| **06** | **统一批量出图（`imagegen`）** | 需要走 Codex 画图时，由 Agent 把关审美、比例和排版留白，多张图打包一次生成直落目标目录，看图验过再上页面。 | [`imagegen.md`](./skills/codex-worker/references/imagegen.md) |

---

## 可视化面板（Antigravity 内置视图 & `--serve`）

在 **Antigravity** 中，可直接从左侧栏 **Plugins > Codex Worker**、对话右上角 **`⋮` > Plugins > Codex Worker**，或直接让 Antigravity 打开内置面板（`open_audit_viewer`）。

在 **Claude Code / 其他客户端**（或想在浏览器中打开），可在终端运行以下任一命令，在 `http://127.0.0.1:47815/` 启动与 Antigravity 插件完全一致的单文件 UI（下方示例使用 Antigravity 默认插件路径；Claude Code 或纯 Skill 安装请替换为对应 Skill 目录下的 `audit_codex.sh` / `audit_codex.ps1`）：

```bash
# macOS / Linux（优先用 python3，未安装时自动回退到 node）
~/.gemini/config/plugins/codex-worker/skills/codex-worker/scripts/audit_codex.sh --serve
```

```powershell
# Windows（零外部依赖）
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\plugins\codex-worker\skills\codex-worker\scripts\audit_codex.ps1" --serve
```

### 侧边栏运行检查器

点选任意运行在右侧分栏展开（支持最大化或窄屏全宽切换），包含 5 个标签页——**过程**（从 `$CODEX_HOME/sessions` 增量回放轨迹，支持在「本次运行 / 整个线程」间切换，并将思考摘要与工具调用折叠为紧凑进度条）、**输出**（Markdown 渲染 / 原文切换）、**提示词**、**日志**和**详情**（完整元数据、Token 明细，以及一键复制 `run_codex --mode resume`、`conversation://` 或 `claude --resume` 命令）。在 Antigravity 侧栏中还支持一键**附加到对话**、**让 Agent 跟进**和**在编辑器打开输出**。

<p align="center">
  <img alt="Antigravity 对话与 Codex Worker 侧边栏运行检查器联动" src="./assets/dashboard-inspector.png" width="100%" />
</p>

### 会话与线程聚合

按宿主切换（**Antigravity**、**Claude Code**、**其他**，有运行中任务的宿主带脉冲指示点）并按项目、时间范围、状态、场景、模型及关键词（`/` 或 `Ctrl/⌘+K`）筛选。调用记录自动聚合为默认折叠的**宿主对话卡片**（按 Antigravity 对话或 Claude Code 会话分组，将首跑与 `resume` 串联为 Codex 线程，标识经由 Antigravity 启动的 Claude Code 会话，并仅在运行中或异常时高亮状态图标）。

<p align="center">
  <img alt="按宿主、项目与对话分组的会话列表视图" src="./assets/dashboard-sessions.png" width="100%" />
</p>

### 用量概览与趋势统计

6 张核心指标卡片（运行次数、成功率、按会话去重 Token、总耗时、Codex 会话与续接次数、Frontier L3 次数）、支持按运行数/Token 以及柱状图/数据表切换的按日/按周活动趋势，以及按场景、模型、项目可点击下钻的分布条。

<p align="center">
  <img alt="包含核心指标卡片、活动趋势与多维分布的概览仪表盘" src="./assets/dashboard-overview.png" width="100%" />
</p>

<details>
<summary>面板参数、自适应刷新、布局、快捷键与安全边界</summary>

- **自适应自动刷新**：无需手动刷新按钮或开关——有活跃任务时每 2 秒刷新概览、每 1.5 秒增量拉取选中活跃运行的详情与轨迹；空闲时自动退避（5 秒 → 15 秒），标签页隐藏自动暂停、回到前台立即刷新。
- **可调宽布局与主题同步**：宽屏下支持拖拽调整侧栏宽度（或折叠为图标栏）以及调整检查器宽度、切换最大化/并排列表，窄屏自动切为紧凑顶栏；布局偏好按界面（`aux_pane` / `global` / `standalone`）分别持久化（Antigravity 存于 `~/.codex-worker/ui-prefs.json`，`--serve` 存于 `localStorage`）。支持中英文切换，在 Antigravity 内自动同步宿主浅/深色主题（浏览器模式支持手动切换）。
- **启动参数与复用**：默认端口段遇到同一审计目录且 `--no-sessions` 设置一致的已有实例会自动复用；可用 `--port <N>` 指定端口、`--no-open` 跳过自动打开浏览器、`--no-sessions` 禁止读取 `$CODEX_HOME/sessions` 并关闭轨迹时间线。
- **快捷键与直达链接**：`/` 或 `Ctrl/⌘+K` 打开命令搜索面板；`j`/`k` 切换运行；`Esc` 关闭检查器；`--serve` 支持 `#run=<id>` 与 `#thread=<session_id>` 哈希直达。
- **统一单文件与本机安全隔离边界**：整个页面打包在无 CDN 的单文件内（[`audit_viewer.html`](./skills/codex-worker/scripts/audit_viewer.html) / [`audit-app.html`](./scripts/audit-app.html)）。`--serve` 仅监听 `127.0.0.1`，拒绝非本机 `Host` 头（防 DNS rebinding）、不返回任何 CORS 头；`POST /api/config` 受同源 `Origin`、进程随机 `X-CW-Write-Token`、`Content-Type`、16 KiB 体积上限及 ETag 并发冲突保护；快照只读取审计目录内文件，并在未传 `--no-sessions` 时仅按已登记/活跃任务的 `session_id` UUID 精确只读 `$CODEX_HOME/sessions` 中对应的 `rollout-*-<session_id>.jsonl`（拒绝符号链接与路径越界，自动剔除 `encrypted_content`/`world_state` 等大字段）。

</details>

---

## 场景配置与额度纪律（`~/.codex-worker/config.toml`）

可在可视化面板的**模型配置**页中按场景直接点选模型、推理强度与 `[audit]` 选项（自动汇总 `$CODEX_HOME/models_cache.json` 与账本模型列表，按所选模型限制可选推理强度，展示实际生效值来源与近 30 天用量；当 `CODEX_WORKER_CONFIG` 设为空时自动只读）：

<p align="center">
  <img alt="按场景可视化编辑模型、推理强度与审计选项的模型配置界面" src="./assets/dashboard-models.png" width="100%" />
</p>

也可以直接编辑跨平台共用的可选配置文件 **`~/.codex-worker/config.toml`**（Windows 对应 `%USERPROFILE%\.codex-worker\config.toml`，模板见 [`config.example.toml`](./skills/codex-worker/config.example.toml)）。**所有字段均可留空或不配置**，留空即自动回退：

```toml
# ~/.codex-worker/config.toml（所有字段均可选，留空或注释掉即回退）

[default]
model = ""
effort = ""

[plan]
model = ""
effort = ""       # 留空默认 xhigh

[backend]
model = ""
effort = ""       # 留空默认 high

[review.l1]
model = ""
effort = ""       # 留空默认 high

[review.l2]
model = ""
effort = ""       # 留空默认 xhigh

[review.l3]
model = ""
effort = ""       # 留空默认 max（旗舰终审，仍需你明确同意才触发）

[imagegen]
model = ""
effort = ""       # 留空默认 medium

[audit]
mode = "full"             # off | index | full（默认 full：账本 + prompt.txt / output.md 快照）
raw_log = "on-error"      # always | on-error | never（默认仅失败/中断时保留 raw.log）
retention_days = 0        # 0 = 默认不自动删；可用 audit_codex --prune --days 30 手动清理
dir = ""                  # 留空默认 ~/.codex-worker
```

解析优先级：
- **模型**：命令行 `--model` ＞ `[场景].model` ＞ 环境变量 `CODEX_WORKER_MODEL` ＞ `[default].model` ＞ `~/.codex/config.toml`
- **强度**：命令行 `--effort` ＞ `[场景].effort` ＞ 环境变量 `CODEX_WORKER_EFFORT` ＞ `[default].effort` ＞ 场景内置默认 ＞ `~/.codex/config.toml`

> **强制边界说明**：参数与 UUID 校验、`~/.codex-worker/config.toml` 场景解析、`review` 模式强制 `-s read-only`、模型生效时同步覆盖 `review_model`、输出路径碰撞保护、防嵌套重入和取消时进程树/进程组清理均由封装脚本 **机械强制执行**；L3 旗舰审批、2 轮审查熔断、文件所有权隔离和 Diff/图片验收由协调端 Agent 按 Skill 规范执行。

| `--scene` 场景 | 推荐模型档 | 内置默认强度 | 怎么用、什么时候要问你 |
| :--- | :--- | :--- | :--- |
| `imagegen` | 主力档 | `medium` | 批量 `imagegen` 出图 |
| `backend` | 主力档 | `high` | 标准后端接口（并发难题传 `--effort xhigh`，返修裁剪传 `--effort medium`） |
| `review.l1` | 主力档 | `high` | 单模块常规 L1 审查 |
| `plan` | 主力档 | `xhigh` | 双盲架构规划与 1 轮互批（不可逆核心迁移/鉴权/同步传 `--effort max`） |
| `review.l2` | 主力档 | `xhigh` | 跨模块/提交前深度 L2 审查（鉴权/资金/发版脚本等高风险传 `--effort max`） |
| `review.l3` | 旗舰档 | `max` | 关键发版终审或 L2 没挖出来的疑难 Bug——**必须先征得你同意，绝不自动调用** |

---

## 本地审计账本 CLI（`audit_codex.sh` / `audit_codex.ps1`）

每次通过封装脚本调用 Codex（包含正常完成、报错或被中断）都会静默写入用户目录 `~/.codex-worker/`（**绝不污染业务仓库的 `git status`**，Unix 权限 `0700`/`0600`，写入失败时 fail-open 绝不阻塞主任务）：

- **`~/.codex-worker/audit.jsonl`**：每行一条结构化索引记录，自动捕获调用方（`antigravity`、`claude-code` 或 `other`）及其 `ANTIGRAVITY_CONVERSATION_ID` / `antigravity_conversation_title` 或 `CLAUDE_CODE_SESSION_ID` / `claude_session_title`、项目与分支、`scene`、`label`、请求/实际生效 `model` 与 `effort`、耗时、Codex `session_id`、Token 消耗和 Prompt 摘要。
- **`~/.codex-worker/runs/YYYY-MM/<run_id>/`**：默认保存完整 `prompt.txt` 和 `output.md`（失败/中断时附带 `raw.log`），默认不自动删除（`retention_days = 0`）。

配套的零依赖查询脚本（Windows 替换为 `audit_codex.ps1`）：

```bash
# 查看最近 20 次调用（支持 --repo . / --scene / --status / --caller / --days / --conversation / --session / --grep 组合过滤）
skills/codex-worker/scripts/audit_codex.sh --recent 20
skills/codex-worker/scripts/audit_codex.sh --repo . --days 7

# 按场景 / 模型 / 项目汇总统计（自动按 session_id 去重，避免 resume 续跑重复计算 Token；支持 --json）
skills/codex-worker/scripts/audit_codex.sh --stats --days 7

# 查看单次调用的完整元数据、prompt.txt 与 output.md（支持 run_id 唯一前缀匹配）
skills/codex-worker/scripts/audit_codex.sh --show 20261202T143245Z

# 按需清理超期快照（永远保留 audit.jsonl；加 --dry-run 可先预览）
skills/codex-worker/scripts/audit_codex.sh --prune --days 30 --dry-run
```

---

## 封装脚本独立用法

`run_codex.sh`（macOS/Linux）和 `run_codex.ps1`（Windows PowerShell）参数完全一致，也可以直接在终端或自己的脚本里单跑：

```bash
# 只读双盲架构规划（读取 [plan]，内置默认 xhigh；高危可加 --effort max；
# 可选 --label 为审计账本与面板设置简短任务标题）
skills/codex-worker/scripts/run_codex.sh \
  --mode exec \
  --scene plan \
  --label "Offline sync architecture" \
  --sandbox read-only \
  --cwd /path/to/repo \
  --prompt "Perform a read-only architecture and failure-mode analysis..."

# 在独立 Git worktree 中并发开发后端模块（读取 [backend]，内置默认 high）
skills/codex-worker/scripts/run_codex.sh \
  --mode exec \
  --scene backend \
  --sandbox workspace-write \
  --worktree \
  --cwd /path/to/repo \
  --prompt "Implement backend/ under the agreed contract..."

# 内置范围只读 L2 审查（支持 --uncommitted / --base main / --commit <sha>，不传 --prompt）
skills/codex-worker/scripts/run_codex.sh \
  --mode review \
  --scene review.l2 \
  --cwd /path/to/repo \
  --review-flag --uncommitted

# 带自定义检查清单的只读 L2 审计（同时指定范围与自定义要求时用 exec read-only）
skills/codex-worker/scripts/run_codex.sh \
  --mode exec \
  --scene review.l2 \
  --sandbox read-only \
  --cwd /path/to/repo \
  --prompt "Audit uncommitted changes for real reproducible bugs, contract drift, and race conditions."

# 按 session_id 续跑（必须传 --session，并显式传入第一轮报告里输出的 `cwd:` 路径；
# 若第一轮开了 --worktree，这里必须填那个 worktree 路径，绝不要填主仓库路径）
skills/codex-worker/scripts/run_codex.sh \
  --mode resume \
  --scene backend \
  --session "<session_id>" \
  --cwd "<cwd_from_round_1>" \
  --effort medium \
  --prompt "Keep the core fix, remove redundant internal null-checks."
```

Windows PowerShell 用法完全相同（把脚本换成 `run_codex.ps1`）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File skills/codex-worker/scripts/run_codex.ps1 `
  --mode review `
  --scene review.l2 `
  --cwd D:\path\to\repo `
  --review-flag --uncommitted
```

也兼容通过环境变量临时覆盖全局默认（或用 `CODEX_WORKER_CONFIG` 指定自定义配置文件路径）：

```bash
export CODEX_WORKER_MODEL="gpt-6.2-sol"
export CODEX_WORKER_EFFORT="high"
```

---

## 仓库结构

```text
codex-worker/
├── .antigravity-plugin/
│   └── plugin.json
├── .claude-plugin/
│   ├── plugin.json
│   └── marketplace.json
├── assets/
│   ├── demo.webp
│   ├── dashboard-inspector.png
│   ├── dashboard-sessions.png
│   ├── dashboard-overview.png
│   ├── dashboard-models.png
│   ├── hero.png
│   ├── logo.svg
│   └── social-preview.png
├── audit-app/                # React + MCP App 源码（已预构建至 scripts/）
├── docs/
│   └── antigravity-ui-spec.md
├── scripts/
│   ├── mcp-server.mjs        # 预构建的 Antigravity stdio MCP Server
│   └── audit-app.html        # 预构建的单文件审计 UI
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

## 友情链接

- [LINUX DO](https://linux.do/)

## 致谢、开源协议与免责声明

本项目最初 fork 自 [jevonhou/antigravity-codex-workflow](https://github.com/jevonhou/antigravity-codex-workflow)，感谢上游项目奠定了双盲规划、防过度防御、L0–L3 分级审查与洁净输出封装的核心协作理念；在此基础上本项目独立演进并更名为 **codex-worker**，扩展了多宿主支持、Windows 原生封装、按场景配置与本地审计面板。

本项目基于 [MIT 协议](./LICENSE)开源。

*免责声明：本项目为独立社区开源工作流 Skill，与 Google（Antigravity / Gemini）、Anthropic（Claude Code）及 OpenAI（Codex）无隶属、合作或官方背书关系。文中涉及的产品名称与商标均归各自权利人所有。*
