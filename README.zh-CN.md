<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/hero-zh-dark.svg" />
    <source media="(prefers-color-scheme: light)" srcset="./assets/hero-zh-light.svg" />
    <img alt="antigravity-codex-workflow：面向 Google Antigravity 与 OpenAI Codex CLI 的双工具协作 Skill" src="./assets/hero-zh-light.svg" width="100%" />
  </picture>
</p>

# codex-worker

[English](./README.md) | 简体中文

**专门给把编码 Agent（Google Antigravity 的 Gemini 或 Claude Code）和 OpenAI Codex CLI 搭配使用的人做的一套 Skill——装上之后，两边真能配合着干活，不再互相添乱。**

很多双工具用户都有过类似体验：协调端 Agent（Antigravity 里的 Gemini、Claude Code 里的 Claude）擅长产品理解、前端界面和审美，Codex 擅长写硬核后端和挑代码毛病，但直接把 `codex exec` 接进来，很快就会踩一连串坑：
1. **日志太吵**：一调 Codex，满屏 MCP 和 Hook 启动日志直接把 Agent 的上下文灌爆。
2. **一给草稿就顺着说**：把自己的设计发给 Codex 看，它经常客气附和，根本挑不出真正的结构硬伤。
3. **写代码爱加戏**：让它写后端，动不动塞一堆多余判空和凑数的 Mock 测试；改几十行小活也派出去，写需求加审 Diff 比自己改还累。
4. **审查容易跑偏**：要么为了风格细节来回拉扯死循环，要么一不留神直接烧掉最贵的旗舰档额度。

这个仓库**不做**大而全的多 Agent 框架，也不往全局 Rules 或后台塞任何常驻进程——就靠一套按需加载的 Skill（Claude Code 以只含 Skill 的插件形式安装，Antigravity 用脚本安装）和零依赖原生封装脚本（macOS/Linux 用 Bash `run_codex.sh`，Windows 用 PowerShell `run_codex.ps1`），把上面的坑一次性堵住。

---

## 快速开始（一行命令安装与更新）

**前置条件**：已安装 [Google Antigravity](https://antigravity.google/) 或 [Claude Code](https://claude.com/claude-code)，且本地终端能直接跑通已登录的 [OpenAI Codex CLI](https://github.com/openai/codex)（`codex --version`；封装脚本已实测兼容 macOS 系统 `/bin/bash 3.2`、Linux Bash 5+、Windows PowerShell 5.1 / 7+ 及 Codex CLI `0.172.x` 的 `exec`/`resume`/`review` 参数契约）。

### Claude Code（插件）

在 Claude Code 里把本仓库添加为插件市场，再安装插件（只含 Skill，不带 Hook、MCP 或任何常驻规则）：

```text
/plugin marketplace add Castor6/codex-worker
/plugin install codex-worker@castor6
```

较新的 Claude Code 也可以一步完成：`/plugin install codex-worker --marketplace Castor6/codex-worker`。在终端里对应的命令是 `claude plugin marketplace add Castor6/codex-worker && claude plugin install codex-worker@castor6`。之后用 `claude plugin update codex-worker@castor6`（或 `/plugin` 菜单）更新，用 `claude plugin uninstall codex-worker@castor6` 卸载；无论哪种操作，`~/.codex-worker/config.toml` 和审计账本都会保留。

不想用插件系统、只装成普通 Skill？用下面的安装脚本并加上 `--target ~/.claude/skills/codex-worker` 即可。

### Antigravity（安装脚本）

无需克隆仓库，也不需要 Node.js / `git`——在终端执行对应系统的命令即可：脚本会自动下载归档包、先在临时目录跑完零 Token 离线自测，通过后再装到 Antigravity 专属全局目录 `~/.gemini/config/skills/codex-worker`（**绝不碰 `~/.agents`**）。**以后想更新时，重新执行同一条命令即可无痛原地升级**（未托管的同名目录默认拒绝覆盖，用户的 `~/.codex-worker/config.toml` 始终保留）：

**macOS / Linux：**

```bash
curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash
```

**Windows（PowerShell）：**

```powershell
irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1 | iex
```

### 装完怎么用？（全程不用提 “Codex” 两个字）

不用背什么“双盲”“L2”“防过度防御”，也不用每次开口都提醒“叫上 Codex”或手动分活——装好 Skill 后，你照常提需求，Agent（Antigravity 或 Claude Code）会自己判断什么时候该拉 Codex 出手、什么时候留在本地直接做（也不会抢重构、UI 打磨等其他 Skill 的活，和 [`coding-to-craft`](https://github.com/jevonhou/coding-to-craft) 可无缝叠加）：

- **新方案拿不准**：*“想给应用加离线同步，但拿不准怎么设计靠谱，先别写代码。”*
  *(Agent 自动拉 Codex 并行双盲出方案——不给草稿防附和，真有大方向分歧才互批 1 轮，最后对照源码合并给你拍板。)*
- **直接提产品需求**：*“帮我加上会员订阅和账单管理。”*
  *(不用你提“前后端”：Agent 自动定契约、包揽界面与视觉，把独立后端带着防过度防御护栏派给 Codex；要是发现只是几十行小改，直接本地顺手做完不折腾。)*
- **改完一大片怕有坑**：*“刚改完一大片代码，提交前帮我仔细查查有没有坑。”*
  *(按改动风险自动挑 L0–L3 强度、锁死只读审查，逐条对照源码验真，最多 2 轮熔断不套娃。)*
- **页面缺配图**：*“首页还差几张配图，帮我一起画出来放上去。”*
  *(Agent 定好风格、比例和留白，自动打包一次 Codex `imagegen` 落盘并实看验收；若你明确指定原生生图或账号未开通则平滑回退。)*
- **事后审计复盘**：*“帮我审计回顾一下最近一周调用 Codex 的记录。”*
  *(Agent 自动通过 `audit_codex` 在本地聚合统计，再定点抽查 `prompt.txt` / `output.md`——绝不把整本原始日志灌进上下文，并在复盘报告里附上跳回原对话的入口：Antigravity 是可点击的 `conversation://` 链接，Claude Code 是 `claude --resume <id>` 命令。)*

<details>
<summary>更多 Antigravity 安装方式（锁定版本、卸载、本地克隆 / --link、或交给 Antigravity 帮装）</summary>

**锁定标签/分支或干净卸载：**

```bash
# macOS / Linux：锁定版本或卸载
curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash -s -- --ref v1.0.0
curl -fsSL https://raw.githubusercontent.com/Castor6/codex-worker/main/install.sh | bash -s -- --uninstall
```

```powershell
# Windows（PowerShell）：锁定版本或卸载
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1))) --ref v1.0.0
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1))) --uninstall
```

**从本地克隆安装或链接（适合本地开发调试）：**

```bash
git clone https://github.com/Castor6/codex-worker.git && cd codex-worker

# 复制安装，或加 --link 将 ~/.gemini/config/skills/codex-worker 软链到当前仓库
./install.sh --link

# 单项目级安装（仅作用于单个仓库）
./install.sh --target /path/to/your-repo/.agents/skills/codex-worker
```

```powershell
git clone https://github.com/Castor6/codex-worker.git
Set-Location codex-worker

# 复制安装，或加 --link 创建 Windows 目录联接（无需管理员权限）
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 --link
```

**或者直接把这句话发给 Antigravity 帮你审查并安装：**

```text
帮我用 https://github.com/Castor6/codex-worker 里的安装脚本（macOS/Linux 用 install.sh，Windows 用 install.ps1）把 codex-worker Skill 装到 ~/.gemini/config/skills/codex-worker（不要碰 ~/.agents），并确认离线自测通过。
```

</details>

---

## Skill 在背后帮你守住的 6 件事

| # | 机制 | 实际帮你省什么心 | 对应文件 |
| :-: | :--- | :--- | :--- |
| **01** | **零噪音跨平台封装（`run_codex.sh` / `run_codex.ps1`）** | 按系统自动选择 Bash 或 Windows PowerShell 原生脚本：机械屏蔽 MCP/Hook 刷屏日志、只回传 `-o` 干净终稿、`resume` 严格校验 UUID、读取 `~/.codex-worker/config.toml`、通过 `CODEX_WORKER_ACTIVE=1` 阻止嵌套套娃、支持 `--worktree` 隔离、自动记账留痕到 `~/.codex-worker/audit.jsonl`，并在取消时清理整个子进程树/进程组后再输出工作树快照。 | [`run_codex.sh`](./skills/codex-worker/scripts/run_codex.sh) / [`run_codex.ps1`](./skills/codex-worker/scripts/run_codex.ps1) |
| **02** | **双盲独立规划 + 至多 1 轮互批** | 只把你的原始需求和代码路径给 Codex（绝不给它看 Agent 自己的草稿），避免客气附和；两边大方向真打架时才互挑 1 轮刺，绝不吵个没完。 | [`plan.md`](./skills/codex-worker/references/plan.md) |
| **03** | **前后端分工 + 小活不派** | Agent 管整体方案、接口契约、全部前端界面和 Diff 验收；Codex 专攻后端与无 UI 纯逻辑。几十行小改或紧耦合联调直接自己干，省得派活比干活还慢。 | [`backend.md`](./skills/codex-worker/references/backend.md) |
| **04** | **防过度防御 + 测试预算** | 约束 Codex 只在外层入口做参数校验，内部代码直来直去、不乱加无用抽象和水测试；交付必查 `git diff --stat`，臃肿就直接裁剪或续跑返修。 | [`backend.md`](./skills/codex-worker/references/backend.md) |
| **05** | **L0–L3 分级审查 + 2 轮熔断** | 小改动跳过审查，常规用 `high`，跨模块用 `xhigh`，高危用 `max`，旗舰档 L3 必须先问你同意；每条审查意见都先核对源码再动，最多审 2 轮就收口。 | [`review.md`](./skills/codex-worker/references/review.md) |
| **06** | **统一批量出图（`imagegen`）** | 需要走 Codex 画图时，由 Agent 把关审美、比例和排版留白，多张图打包一次生成直落目标目录，看图验过再上页面。 | [`imagegen.md`](./skills/codex-worker/references/imagegen.md) |

---

## 场景配置与额度纪律（`~/.codex-worker/config.toml`）

所有系统统一支持在 **`~/.codex-worker/config.toml`**（Windows 对应 `%USERPROFILE%\.codex-worker\config.toml`，模板见 [`config.example.toml`](./skills/codex-worker/config.example.toml)）里按场景配置模型与推理强度。**所有字段均可留空或不配置**，留空即自动回退：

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

> **强制边界说明**：参数与 UUID 校验、`~/.codex-worker/config.toml` 场景解析、`review` 模式强制 `-s read-only`、模型生效时同步覆盖 `review_model`、输出路径碰撞保护、防嵌套重入和取消时进程树/进程组清理均由封装脚本 **机械强制执行**；L3 旗舰审批、2 轮审查熔断、文件所有权隔离和 Diff/图片验收由协调端 Agent（Antigravity 或 Claude Code）按 Skill 规范执行。

| `--scene` 场景 | 推荐模型档 | 内置默认强度 | 怎么用、什么时候要问你 |
| :--- | :--- | :--- | :--- |
| `imagegen` | 主力档 | `medium` | 批量 `imagegen` 出图 |
| `backend` | 主力档 | `high` | 标准后端接口（并发难题传 `--effort xhigh`，返修裁剪传 `--effort medium`） |
| `review.l1` | 主力档 | `high` | 单模块常规 L1 审查 |
| `plan` | 主力档 | `xhigh` | 双盲架构规划与 1 轮互批（不可逆核心迁移/鉴权/同步传 `--effort max`） |
| `review.l2` | 主力档 | `xhigh` | 跨模块/提交前深度 L2 审查（鉴权/资金/发版脚本等高风险传 `--effort max`） |
| `review.l3` | 旗舰档 | `max` | 关键发版终审或 L2 没挖出来的疑难 Bug——**必须先征得你同意，绝不自动调用** |

---

## 封装脚本独立用法

`run_codex.sh`（macOS/Linux）和 `run_codex.ps1`（Windows PowerShell）参数完全一致，也可以直接在终端或自己的脚本里单跑：

```bash
# 只读双盲架构规划（读取 [plan]，内置默认 xhigh；高危可加 --effort max）
skills/codex-worker/scripts/run_codex.sh \
  --mode exec \
  --scene plan \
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

## 本地审计账本与回顾（`audit_codex.sh` / `audit_codex.ps1`）

每次通过封装脚本调用 Codex（包含正常完成、报错或被中断）都会静默写入用户目录 `~/.codex-worker/`（**绝不污染业务仓库的 `git status`**，Unix 权限 `0700`/`0600`，写入失败时 fail-open 绝不阻塞主任务）：

- **`~/.codex-worker/audit.jsonl`**：每行一条结构化索引记录，自动捕获调用方（`antigravity`、`claude-code` 或 `manual` 手动调用）及其 `ANTIGRAVITY_CONVERSATION_ID` / `CLAUDE_CODE_SESSION_ID`、项目与分支、`scene`、请求/实际生效 `model` 与 `effort`、耗时、Codex `session_id`、Token 消耗和 Prompt 摘要。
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

### 可视化面板（`--serve`）

想在浏览器里看？启动本地面板（下面的路径对应 Antigravity 安装脚本；用 Claude Code 插件时，可以问 Claude Code `codex-worker` Skill 的目录，或直接让它帮你启动面板；从本地克隆仓库运行时，把前缀换成 `skills/codex-worker/scripts/` 即可）：

```bash
# macOS / Linux（优先用 python3，未安装时自动回退到 node）
~/.gemini/config/skills/codex-worker/scripts/audit_codex.sh --serve
```

```powershell
# Windows（零外部依赖）
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\skills\codex-worker\scripts\audit_codex.ps1" --serve
```

启动后会自动打开 `http://127.0.0.1:47815/`（默认端口段遇到同一审计目录且 `--no-sessions` 设置一致的已有面板时自动复用；`--port <N>` 指定端口，`--no-open` 不自动开浏览器，`--no-sessions` 禁止读取 `$CODEX_HOME/sessions` 并关闭「过程」时间线），面板包含：

- **Codex 式会话侧栏**：通过 `run_codex.sh` / `run_codex.ps1` 的调用按 Codex `session_id` 合并，首跑和后续的 `resume` 续跑算同一个会话。会话列在「最近」和按仓库分组的「项目」下（可折叠、可「展开显示」）。按 `/` 或 Ctrl/⌘+K 打开搜索面板，可搜标题（Prompt 摘要）、仓库路径、分支、模型、场景、run_id、session_id、Antigravity 会话 ID、Claude Code 会话 ID，多个词用空格分开、需全部命中，每条结果会标出命中的字段。筛选按钮打开筛选弹窗，可按状态（含进行中）、调用方、最近活动（24 小时 / 7 天 / 30 天）、场景、模型过滤侧栏，点「应用」后生效并会被记住。标题取首次调用的 Prompt 摘要，去掉开头的通用标题和 Markdown 符号。正在运行的会话在原本放相对时间的位置显示旋转的刷新图标；进行中的任务登记在 `~/.codex-worker/active/`，按存活 PID 过滤。
- **对话流**：点开会话后，按 `session_id` 增量瘦身读取 `$CODEX_HOME/sessions` 下的 Codex 原生 rollout，逐轮回放。
  - Prompt 显示为气泡；思考摘要、阶段说明和工具调用折叠成一行「已处理 3m12s · 8 次工具调用」；最终回复用 Markdown 渲染。
  - 进行中的轮次自动展开；开启「自动刷新」时，前台每 2.5 秒增量跟随。只轮询当前打开的这一个会话，其余不读任何文件。
  - 读不到 rollout 时，改为按每次调用展示保存的 `prompt.txt` / `output.md`；还没拿到 `session_id` 时先显示实时 `raw.log`。
  - 底部只读信息条显示仓库、沙箱、模型、细分 Token，以及 `--mode resume --session` 所需的 id。
- **详情面板（ⓘ）**：列出本会话的每次调用，并展示选中调用的：
  - 完整元数据，以及可复制的 `conversation://` 链接（Antigravity）或 `claude --resume` 命令（Claude Code）
  - `--show` / `--session` CLI 命令
  - `output.md`、`prompt.txt`、`raw.log` 快照

  `j`/`k` 切换会话；`Esc` 先关闭面板，再按一次回到概览。旧的 `#run=<id>` 链接会打开对应会话。
- **概览**（未选会话时显示）：
  - 指标卡片：调用次数、成功率、按 session 去重的 Token、总/平均耗时、Codex 会话与续跑数、旗舰 L3 次数、Antigravity / Claude Code / 手动调用占比。
  - 趋势图：每日调用次数（按状态堆叠），可切换为每日去重 Token。
  - 按场景 / 模型 / 仓库分布：点击任意一行即可筛选。
  - 可筛选、可排序的调用表：支持全文搜索；点击一行会打开它所在的会话。
- 浅色/深色主题、中英文界面；顶栏只有一个「自动刷新」开关（默认开启）：每 15 秒重新读取账本，并实时跟随打开的进行中会话；关闭后页面不再自动变化，需手动刷新。概览页顶部会显示当前读取的账本文件。

面板**只读，且只监听 `127.0.0.1`**：会拒绝非本机的 `Host` 头（防 DNS rebinding）、不返回任何 CORS 头、只读取审计目录内的快照文件，并在未传 `--no-sessions` 时仅按已登记/活跃任务的 `session_id` UUID 精确只读 `$CODEX_HOME/sessions`（`~/.codex/sessions`）内对应的 `rollout-*-<session_id>.jsonl`（拒绝符号链接与路径越界，后端自动剔除 `encrypted_content`/`world_state` 等大字段）。页面本身是一个独立的单文件（`scripts/audit_viewer.html`），不依赖 CDN，也不需要构建；直接用浏览器打开并拖入 `audit.jsonl` 也能离线查看。

---

## 仓库结构

```text
codex-worker/
├── .claude-plugin/
│   ├── plugin.json
│   └── marketplace.json
├── assets/
│   ├── hero-en-light.svg / hero-en-dark.svg
│   ├── hero-zh-light.svg / hero-zh-dark.svg
│   └── social-preview.png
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
├── install.sh
├── install.ps1
├── README.md
├── README.zh-CN.md
└── LICENSE
```

## 开源协议与免责声明

本项目基于 [MIT 协议](./LICENSE)开源。

*免责声明：本项目为独立社区开源工作流 Skill，与 Google（Antigravity / Gemini）、Anthropic（Claude Code）及 OpenAI（Codex）无隶属、合作或官方背书关系。文中涉及的产品名称与商标均归各自权利人所有。*
