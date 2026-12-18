---
name: codex-upstream-reapply
description: 'Reapply a fork or secondary-development branch onto the latest stable rust-vX.Y.Z tag by creating a fresh branch from that tag and re-implementing the old branch intent without merge or rebase.'
---

# Codex Upstream Reapply

## Overview

用于“二开/魔改”场景的 tag 同步：默认按 `rust-*` 过滤拉取/查看 upstream tags，自动选择最新的稳定正式版 Rust tag（只接受 `rust-vX.Y.Z`，忽略 `-alpha`/`-beta`/`-rc`），并使用当前分支作为 `OLD_BRANCH`；然后从该 tag 创建新分支作为开发起点，再读取旧二开分支的 git changes 与意图 Markdown，在新分支上“重实现”需求（不 merge/rebase 旧分支历史）。

核心原则：`OLD_BRANCH` 的代码与提交历史只是参考材料，不是要直接照搬到 `NEW_BRANCH`。每次新的 upstream tag 都可能已经重构了相关模块，所以应当以 `CHANGED.md`、意图文档和旧分支行为为需求来源，基于当前 `TAG` 对应的代码结构重新实现。

第一原则：**先确认 `upstream` 指向 OpenAI 官方仓库 `https://github.com/openai/codex.git`，再从 `upstream` 获取或查看 tags 来决定 `TAG`。**
禁止只根据本地已有 branch、tag、提交信息，或上一次 reapply 的上下文，直接判断“最新 upstream tag 是什么”。

## Default Mode（用户没指定参数时）

如果用户只是说类似 `$codex-upstream-reapply do it`，默认直接这样做，不再追问 tag / branch：

1. `REMOTE=upstream`
2. 先确认 `upstream` 就是 `https://github.com/openai/codex.git`
3. 先从 `upstream` 获取或查看 `rust-*` tags，禁止跳过这一步
4. `TAG_PATTERN=rust-*`
5. `TAG=最新稳定正式版 Rust tag`
说明：只接受精确匹配 `rust-vX.Y.Z` 的 tag，例如 `rust-v0.117.0`；忽略 `rust-v0.117.0-alpha.1`
6. `OLD_BRANCH=当前分支`
说明：用 `git branch --show-current` 或等价命令获取；默认值仍然是当前分支，但生成 bundle 前必须先通过 `origin/main` 同步校验
7. `MAIN_REF=origin/main`
说明：fork 主线引用；需要时可显式传 `--main-ref <ref>` 覆盖
8. `NEW_BRANCH=feat/<TAG>`
9. 先执行 main 同步校验：`git fetch origin main`，并确认 `origin/main` 是 `OLD_BRANCH` 的祖先，或者两者代码树完全一致（`git diff --quiet origin/main OLD_BRANCH`）；如果 `OLD_BRANCH` 落后于 `origin/main`，必须停止并提示先同步当前分支，或显式指定 `--old-branch origin/main`（确需跳过时使用 `--allow-unsynced-old-branch`）
10. 如果当前分支已经等于 `TAG` 或 `feat/<TAG>`，也必须先完成上面的同步校验；名称匹配但落后于 `origin/main` 时输出警告/错误，不能静默停止或继续
11. 如果同步校验通过且当前分支已经等于 `TAG` 或 `feat/<TAG>`，说明已经对齐到最新正式版，直接停止，不再继续重实现流程
12. 如果不一致，再执行后续 reapply 逻辑

## Inputs (每次明确这些东西)

- `REMOTE`：拉取 tags 的 remote（默认 `upstream`）
- `TAG_PATTERN`：tag 过滤规则（默认 `rust-*`）
- `TAG`：你选择的 tag 版本（作为新分支起点；默认取最新稳定正式版 `rust-vX.Y.Z`）
- `OLD_BRANCH`：原本二开的分支（包含改动 + 意图 Markdown；默认取“当前分支”）
- `MAIN_REF`：fork 主线引用，用于校验 `OLD_BRANCH` 没有漏掉已合并的主线内容（默认 `origin/main`，可用 `--main-ref` 覆盖）
- `NEW_BRANCH`：从 tag 新建的分支名（脚本默认 `feat/<tag-name>`）
- 可选：`OLD_BASE_TAG`（仅当基线推断不可靠时显式指定）
- 可选：`--allow-unsynced-old-branch`（显式跳过 `OLD_BRANCH` 与 `MAIN_REF` 的同步校验）

## Workflow (推荐：完全不 merge / 不 rebase 旧分支)

真正开始执行 reapply 时，第一个动作必须是：确认 `upstream` 指向 OpenAI 官方仓库，并查看 `upstream` 的真实 `rust-*` tags。

### 0) Acceptance criteria (必读)

- 禁止运行 `cargo test`（不需要写/跑测试）。
- 测试在本任务中被整体忽略：不写、不改任何测试代码或快照（`tests/`、`tests.rs`、`test_support.rs`、`*_tests.rs`、`*.snap` 等在 diff 中保持零改动），也**不要求测试保持可编译或通过**。
- 实现代码可以任意修改——包括会让测试目标编译失败或用例失效的改动（例如给测试中以字面量构造的 struct 新增字段）。不要因为"测试会坏"而收窄实现方案，也不要去修改测试文件来修复它们；测试的适配维护不属于本次 reapply。
- 禁止运行任何会检查/编译测试目标，或可能因此倒逼你修改测试代码的命令；包括但不限于 `cargo clippy --tests`、`cargo clippy --fix --tests`、`just fix`、`cargo insta ...`。
- 除非用户明确要求，不运行 `cargo fmt` / `just fmt` / `cargo clippy` / `cargo clippy --fix` / `just fix` 这类格式化、lint、自动修正命令；本 skill 默认只做必要的代码实现与 build 验证。
- 如果仓库通用 AGENTS/README/开发规范要求在大改后额外跑 `fmt` / `clippy` / `fix` / `test`，在本 skill 下默认跳过这些步骤，优先遵守“不改测试代码、只做 build 验证”的约束；如有例外必须先得到用户明确许可。
- 在 `NEW_BRANCH` 上保留并更新根目录 `AGENTS.md`：明确说明当前正在进行的是一次 upstream reapply 工作，禁止编写/修改测试代码，禁止执行任何 lint / format / auto-fix 命令，并注明本次验收标准以本 skill 的 Acceptance criteria 为准。使用 `start_from_tag.sh` 时，这段临时 guardrails 应由脚本自动刷新；若你没走脚本，则必须手动补上。
- 对于用户可见的 TUI 功能，如果 `codex-rs/tui` 与 `codex-rs/tui_app_server` 都存在对应的平行实现，则必须同步落地两边；不能只改其中一边就判定该需求已完成，除非 upstream 已明确删除其一，或你能在当前 tag 的代码里给出清晰的“不需要同步”的理由。
- 如果 `CHANGED.md` 记录的是这类共享 TUI 行为，文案应写成“用户可见行为要求”，并在需要时明确适用于 `tui` 与 `tui_app_server`，避免写成只对应某一个实现细节的说明。
- 在 `codex-rs` 目录下执行 `CARGO_INCREMENTAL=0 CARGO_PROFILE_DEV_DEBUG=0 cargo build -p codex-cli`，确认能正常构建。必须使用这种最小磁盘占用方式做构建验证；禁止为验证开启增量编译缓存或恢复完整 debuginfo。
- push 前必须完成步骤 9 的本地 npm smoke validation（打包形态启动 + tmux 进入 TUI + status header 渲染正确）；push 后必须按步骤 10 确认 CI 状态；CI 全绿后按步骤 11 从 registry.npmjs.org 安装正式发布包并重跑同样的 TUI 确认。
- 如果本次包含 npm / release / CI 相关改动，必须在 npm/release 工作完成、准备 commit/push 时读取并执行 `references/release-ci-sync.md`。该文档以 upstream old-tag/new-tag diff 为依据，只处理 build artifacts、GitHub Release、npm Release 三类变化；不要在主 skill 中硬编码某个 upstream binary。

### 0) Confirm upstream and inspect tags first（强制第一步）

- 先确认 `upstream` 存在且指向 `https://github.com/openai/codex.git`。
- **在读取本地 branch / tag 状态、推断是否“已经对齐最新版本”之前，必须先 fetch 或 `ls-remote` 查看 `upstream` 的 `rust-*` tags。**
- 禁止只根据本地已有 `rust-v*` tag、当前分支名、历史提交信息，直接判断最新 upstream tag。
- 如果本地没有 `upstream`，先按下面的 one-time setup 添加，再继续。

推荐命令：

```bash
git remote get-url upstream
git ls-remote --tags --refs upstream 'rust-*'
```

如果需要把 tags 拉到本地再排序：

```bash
git fetch upstream 'refs/tags/rust-*:refs/tags/rust-*' --prune
git for-each-ref --sort=-v:refname --format='%(refname:short)' 'refs/tags/rust-*'
```

### 1) One-time setup（如果还没有）

确认是否已有 `origin`（fork）和 `upstream`（openai/codex），如没有再添加；已有就跳过 `remote add`：

```bash
git remote -v
git remote add origin <ORIGIN_GIT_URL>
git remote add upstream https://github.com/openai/codex.git
```

### 2) Freeze OLD_BRANCH (把现有改动“固化”为可回看的参考)

- 把工作区改动都提交到 `OLD_BRANCH`（包括你写的意图 Markdown）。
- 建议把 `OLD_BRANCH` 推到你的 fork 远端（例如 `origin`），避免本地丢失。
- 在 freeze 之后、生成 bundle 之前，先确认旧分支包含最新的 `origin/main`：`git fetch origin main`，并确认 `origin/main` 是 `OLD_BRANCH` 的祖先，或 `git diff --quiet origin/main <OLD_BRANCH>` 为真。
- 如果 `OLD_BRANCH` 落后于 `origin/main`，先同步当前分支（例如 `git merge --ff-only origin/main`），或直接以 `--old-branch origin/main` 作为旧分支参考；`start_from_tag.sh` 会在生成 bundle 前自动执行这项校验并拒绝不同步的分支。
- 可选：打一个 snapshot tag/branch，方便以后回溯。

### 3) Resolve TAG from upstream tags

这一步的前提是：你已经完成上面的“Confirm upstream and inspect tags first”，已经从 `upstream` 看过真实的 tag 列表。

不要用“我本地已经有 `rust-v0.xxx.0` tag / `feat/rust-v0.xxx.0` 分支 / 之前做过一次 reapply”来代替这一步。

```bash
git fetch upstream 'refs/tags/rust-*:refs/tags/rust-*' --prune
git for-each-ref --sort=-v:refname --format='%(refname:short)' 'refs/tags/rust-*'
```

如只想先查看远端候选而不先写入本地 tags，也可以：

```bash
git ls-remote --tags --refs upstream 'rust-*'
```

默认取最新稳定正式版 `TAG`：

```bash
git for-each-ref --sort=-v:refname --format='%(refname:short)' 'refs/tags/rust-*' \
  | grep -E '^rust-v[0-9]+\.[0-9]+\.[0-9]+$' \
  | head -n 1
```

如果用户明确指定了 tag，再按用户指定值覆盖默认值。

### 4) Generate a re-implementation bundle & create NEW_BRANCH

用脚本生成“重实现材料包”（默认输出到 `/tmp/codex-upstream-reapply/...`），并从 `TAG` 创建 `NEW_BRANCH`：

```bash
# 默认模式：自动选择最新稳定 Rust tag + 当前分支作为 OLD_BRANCH
bash .agents/skills/codex-upstream-reapply/scripts/start_from_tag.sh \
  --remote upstream
```

如需覆盖默认值，再显式传参：

```bash
bash .agents/skills/codex-upstream-reapply/scripts/start_from_tag.sh \
  --remote upstream \
  --tag TAG \
  --old-branch OLD_BRANCH
```

脚本默认会 fetch `upstream` 的 `rust-*` tags 和 `origin/main`，并自动选择最新稳定正式版；如确需放宽范围，再显式传 `--tag-pattern <glob>`。

脚本在生成 bundle 前会校验 `OLD_BRANCH` 与 `MAIN_REF`（默认 `origin/main`）的同步关系：只有 `MAIN_REF` 是 `OLD_BRANCH` 的祖先，或两者代码树完全一致时才允许继续；如果 `OLD_BRANCH` 落后于主线，会直接停止并提示先同步当前分支或显式指定 `--old-branch origin/main`。可用 `--main-ref <ref>` 覆盖主线引用；只有在明确知道为什么不同步时才用 `--allow-unsynced-old-branch` 跳过校验。

它会记录：

- `OLD_BRANCH` 相对 `TAG` 的 `merge-base`（作为改动基线）
- 变更文件清单、diff patch、commit 列表
- `coverage-checklist.md`：把旧分支里每个变更路径都列成 checklist，并标注它是“脚本自动带过去”还是“必须手动重实现”
-（默认）复制所有“变更过的 Markdown 意图文档”的旧版内容到 bundle 里
-（可选）用 `--copy-all` 复制所有变更文件的旧版内容（用于离线阅读）
并且会固定复制 `OLD_BRANCH` 的 `AGENTS.md`、`README.md`、`CHANGED.md`、`.agents/skills/` 到 `NEW_BRANCH`；复制后脚本还会刷新 `AGENTS.md` 里的临时 reapply guardrails。对于 npm / release / CI 相关改动，则会按 `OLD_BRANCH` 相对基线 tag 的 git changes 自动搬运，包括删除。只要 `OLD_BRANCH` 带有 `references/npm-release.md` 对应的 skill 规则，就必须执行 npm release 文档和 `references/release-ci-sync.md` 定义的强制动作，而不是只把它当成“默认原则”。

如果分支上包含 codext npm / release 相关改动，必须先看 `references/npm-release.md` 和 `references/release-ci-sync.md`。旧分支的 `rust-release.yml` 作为可用的 `F_OLD` 发布基线保留；不要用 upstream 新 workflow 整体覆盖它。必须直接复制 `.github/scripts/install-musl-build-tools.sh`、`.github/scripts/rusty_v8_bazel.py`、`codex-cli/package.json`、`codex-cli/bin/codex.js`、`codex-cli/bin/rg`、`codex-cli/scripts/build_npm_package.py`、`codex-cli/scripts/install_native_deps.py`；这些是必做项。随后用 `U_OLD..U_NEW` 的 upstream workflow 最终 diff，模型只把影响三类目标的变化 patch 或重实现到 `F_OLD`。

完成 mandatory carry-over 后，不要立即执行 release CI 检查；等 npm/release 工作完成、准备 push 时，按照 `references/release-ci-sync.md` 做 upstream diff 分类、模型决策、产物流向检查和 generic preflight。所有未采用但无法证明无关的 upstream 变化，都要在最终回复中说明其内容、作用和未采用原因。

如果这套 codext npm / release 规则生效，所有用户可见文案、提示、tooltips、README/技能文档里凡是引用安装后命令名的地方，也必须同步使用 `codext`。例如恢复会话提示应写成 `codext resume <session>`，不要继续保留 `codex resume ...` 这类上游命令名。

如果你没有使用 `start_from_tag.sh`，而是手动创建了 `NEW_BRANCH`，则紧接着必须更新 `NEW_BRANCH` 根目录 `AGENTS.md`，补充一段当前任务说明，至少包含这些信息：

- 当前正在进行 `TAG` 对应的 upstream reapply / re-implementation 工作。
- 本次只允许修改实现代码与必要文档，不写、不改任何测试代码或 snapshot。
- 本次不执行任何 lint / format / auto-fix 命令（例如 `cargo fmt`、`just fmt`、`cargo clippy`、`just fix`）。
- 本次是否完成，以本 skill 的 “Acceptance criteria” 为唯一验收标准。

推荐把这段说明写成显式的临时工作约束，方便后续同线程/同分支继续协作时不偏离边界。

如果基线推断可疑（脚本会提示），请显式指定旧分支基线 tag：

```bash
bash .agents/skills/codex-upstream-reapply/scripts/start_from_tag.sh \
  --remote upstream --tag TAG \
  --old-base-tag rust-vX.Y.Z
```

### 5) Read OLD_BRANCH as reference (理解需求与意图，而不是直接套 patch)

从 bundle 里先读清楚“要实现什么”，再开始在 `NEW_BRANCH` 上写代码。

重点：

- `OLD_BRANCH` 的实现、diff、提交记录只用于帮助理解需求，不应直接 `cherry-pick`、照搬旧提交历史，或把旧分支当成目标代码树覆盖到新分支上。
- `CHANGED.md` 应视为需求清单的第一参考来源；旧分支代码只是帮助你理解这些需求当时是如何落地的。
- 对 TUI 相关需求，不要默认只看 `codex-rs/tui`。先确认当前 tag 下 `codex-rs/tui` 与 `codex-rs/tui_app_server` 是否都存在对应 surface，以及 `codex` 默认 interactive 入口实际会分发到哪一条链路，再决定需要同步重实现的范围。
- 若 upstream 在新 `TAG` 中已经重构相关模块，应优先适配当前 codebase 的结构，在当前实现方式下重新落地相同需求，而不是强行维持旧文件组织或旧接口。
- 最终目标是“在当前 codebase 上实现同样的需求”，不是“让新分支长得像旧分支的提交历史”。
- `coverage-checklist.md` 是“当前分支有哪些变更必须被处理”的总清单；不要只凭记忆挑几处改。对每个路径，都要在 `NEW_BRANCH` 上做到“已自动带过 / 已手动重实现 / 明确决定不需要并记录原因”三选一。

常用命令（在 `NEW_BRANCH` 上也能直接读取旧分支文件）：

```bash
git show OLD_BRANCH:path/to/file
git diff OLD_BRANCH -- path/to/file
```

如果你需要“旧分支相对当时基线的真实改动”，用 bundle 里的 `BASE_COMMIT`（在 `META.md` 里）：

```bash
git diff BASE_COMMIT..OLD_BRANCH -- path/to/file
```

### 6) Re-implement on NEW_BRANCH

- 按“需求点/模块”拆分小 commit 逐步实现。
- 以 `coverage-checklist.md` 为 per-file 兜底清单，避免遗漏当前分支的任何改动。
- 以 `CHANGED.md` 中记录的变动为主线逐项核对，确认每项需求都在当前 codebase 上重新实现。
- 让意图文档与实现保持一致（必要时更新 Markdown）。
- `collaboration_mode_presets` / `collaboration_modes` config override patch 已在 `rust-v0.128.0` 起退役：如果旧分支或 bundle 中仍包含该需求，不要继续移植；应以当前 `TAG` 的 upstream collaboration mode 行为为准，并删除 `README.md`、`CHANGED.md` 中对应说明。
- 不跑测试；不要生成或更新任何测试文件/快照文件。

### 6.1) Status header 规范（改动 TUI 状态栏时）

- 状态栏是共享 TUI surface：如果 `codex-rs/tui` 与 `codex-rs/tui_app_server` 都渲染了这一层，默认两边都要同步修改，不能只改经典 `tui`。
- 具体图标、颜色、segment 顺序、rate-limit summary 格式与刷新语义，统一遵循 `status-header` skill；这里不要再维护第二份会漂移的细节规范。
- 如果当前仓库的 TUI 样式规范、lint 或现有封装与状态栏 skill 的示例写法冲突，优先遵循仓库本身的规则，但要保持相同的用户可见效果；不要为了强行对齐示例而引入 `clippy` 警告/报错，或去修改测试代码。

### 6.2) Bug-fix 条目：先检查上游是否已修复

CHANGED.md 中属于 bug fix（针对某个上游 regression 的修复，而非长期二开行为）的条目，在重实现之前必须先确认上游状态，避免与上游自己的修复重复或冲突：

1. 打开条目中记录的上游 issue/PR 链接确认其状态，并在 NEW_BRANCH 对应的 TAG 源码里直接检查相关实现是否已经变化（例如上游已恢复、改写或以其他方式修复了同一逻辑）。
2. 若上游已在新 TAG 中修复同一问题：**不要重实现本条目**；同时删除 CHANGED.md 中对应条目和 README.md 里相关的 BUG FIX 小节，保持文档与实际 fork 行为一致。
3. 若上游未修复：按条目要求重新实现，并保留 CHANGED.md / README.md 记录。
4. 在最终回复中报告判定结果：哪些 bug-fix 条目被上游吸收（已删除记录），哪些被重新实现。

判断“是否同一个问题”以根因和用户可见症状为准，不以文件路径或函数名为准；上游可能在不同模块用不同方式修复同一问题。CHANGED.md 中带有 "Reapply policy" 引导块的条目都遵循本节流程；没有显式标注的 bug-fix 类条目同样适用。

### 6.3) 已被上游吸收的功能条目：删除记录而非重实现

与 6.2 的 bug-fix 条目同理，长期二开功能也可能被上游在新 TAG 中实现。重实现前对每条 CHANGED.md 需求检查：TAG 源码里上游是否已经提供了相同的用户可见行为（实现方式可以不同，例如上游用 `Periodic` 读取提供 15s 刷新节奏，而 fork 旧实现是独立 spawned poller）。

- 若上游已覆盖该行为：**不要重实现代码**，并删除所有记录该 fork 需求的位置：
  - `CHANGED.md`：删除对应条目整条。
  - `README.md`：删除对应 feature 小节或条目；但如果该小节描述的行为中仍有 fork 仍在实现的部分（例如状态栏某个 segment 仍由 fork 渲染，只是刷新由上游驱动），保留该部分、只删被吸收的描述。
  - `.agents/skills/*/SKILL.md`：fork 能力文档（如 `status-header`）中规定该已删除实现方式的条目必须同步删掉，否则下次 reapply 会照着旧规范重新加回已被吸收的代码。
  - `AGENTS.md` 或其他意图文档中提到该行为的记录，同样删除。
  - 若上游只覆盖了条目的一部分：只修剪被吸收的部分，保留仍由 fork 实现的其余条目。
- 在最终回复中报告：哪些条目被判定为已吸收并删除、依据是什么。

### 7) Sanity checks

比较“你最终在新分支做了哪些改动”（相对 `TAG`）：

```bash
git diff --stat TAG..NEW_BRANCH
git diff TAG..NEW_BRANCH
```

对照旧分支材料包，确认需求点都覆盖到即可（不要求 diff 完全一致）。

更多对照方式（worktree、merge-base 对照等）见 `references/advanced.md`。

### 8) Build (codex-rs)

在 `codex-rs` 目录下执行（最小磁盘占用方式，必须严格遵守）：

```bash
CARGO_INCREMENTAL=0 CARGO_PROFILE_DEV_DEBUG=0 cargo build -p codex-cli
```

- 不要用 `cargo check` 代替：check 不执行 codegen 与链接，无法覆盖链接期错误。
- 与 npm 发布产物的一致性：本命令验证"同一份源码在 host target 上可编译可链接"，CI release 构建与 npm 打包消费的是同一代码；多平台编译、release profile、vendor 打包契约由 CI 与 `references/release-ci-sync.md` 负责，不属于本地验证范围。

### 9) Local npm smoke validation（push 前的本地验证）

push 之前做一次本地 npm 包 smoke test，确认 reapply 出的 CLI 能以打包形态启动。验收范围刻意保持轻量：**能正常进入 TUI + status header 按 `status-header` skill 渲染**，不需要真的提交消息或触发模型请求。

1. 组装 vendor 目录（canonical layout，目录名按 `codex-cli/bin/codex.js` 的 target 映射，如 linux x64 → `x86_64-unknown-linux-musl`）：
   - `bin/codex`：步骤 8 的 debug 构建产物即可；
   - `codex-resources/bwrap`（Linux）：`cargo build` 出 `bwrap` 产物；
   - `codex-path/rg`：直接用系统 `rg`；
   - `bin/codex-code-mode-host`：本地通常无法构建（`rusty_v8` 需下载预编译产物），放一个可执行 stub 即可，但必须在最终回复中声明它是 stub；
   - `bin/codext`：复制/链接 `bin/codex`；
   - `codex-package.json`：`layoutVersion`/`version`/`target`/`entrypoint`/`resourcesDir`/`pathDir`，字段对齐 `install_native_deps.py` 写出的格式。
2. 把 `codex-cli/` 拷贝到临时目录、放入 vendor，直接跑 `node <dir>/bin/codex.js --version`（`codex.js` 优先解析 `__dirname/../vendor`），确认版本与 `TAG` 一致。
   - 不要用 `npm install -g` + `which codext` 来判断装没装好：PATH 上的命令名可能被无关 shim（如版本管理器垫片）抢占，输出不代表刚装的包；直接 `node <pkg>/bin/codex.js` 才是可靠的验证路径。
3. tmux 里起 TUI（stdout 必须是 TTY，命令里不要接 `| tee` 之类管道）：
   ```bash
   tmux new-session -d -s codext-smoke -x 200 -y 50 'cd <repo> && node <dir>/bin/codex.js'
   sleep 8
   tmux capture-pane -t codext-smoke -p | tail -40
   ```
4. 验收点（看 `capture-pane` 输出）：
   - 正常进入 composer 界面（placeholder/footer 渲染、无 crash、未直接退出）；
   - status header 出现在 composer 上方，segment 与 `status-header` skill 一致：model/reasoning、cwd、git branch、rate limits、account identity（最后一位、无图标、`email(Plan)` 或 `API key` 格式）；未登录/无限额数据时允许对应 segment 缺失，但不得错位。
5. 结束后 `tmux kill-session` 清理。
6. 环境限制要如实写进最终回复，不要假装验证过：
   - tmux `send-keys` 在键盘增强协议（kitty flags）不可用时无法区分 `Ctrl+Shift+C` 与 `Ctrl+C`，不要用 send-keys 验证组合快捷键；
   - debug 二进制是 host target（如 `-gnu`），与 vendor 目录名（`-musl`）不同；只有 `app-server daemon update --from-cli` 这类校验 `codex-package.json` `target` 的命令才需要临时改 manifest，改完要说明；
   - 本地 smoke test 不替代 CI 的多平台 release 构建；用了 stub `codex-code-mode-host` 时，结论只能是"CLI 主路径可启动"。

### 10) Release CI sync, push, and CI confirmation

完成 reapply 和 npm/release 工作后、准备提交和 push 时：

- 先读取并执行 `references/release-ci-sync.md`。
- 让模型基于 `U_OLD`、`F_OLD`、`U_NEW` 的 workflow diff，决定只应用 build artifacts、GitHub Release、npm Release 相关变化。
- 如需更新 `references/release-overrides.json`，与本次 workflow/实现变化合并到同一个 commit，并在最终回复中解释。
- 推送当前 reapply 分支到 `origin`。
- 同一提交强制推送到 `origin/main`。
- 后续每次更新后，也都要把同一提交同步推送到这两个分支。
- 任何外部 PR 合并进 `origin/main` 后（包括通过 GitHub rebase/squash 合并导致 commit hash 变化的情况），必须把当前 `feat/rust-vX.Y.Z` 分支同步/快进到新的 `origin/main`，或者确认 `--old-branch origin/main` 已包含全部合并内容；不要只更新 main 而让当前分支停在旧提交上。
- 推送后必须确认 CI 状态：`gh run list --repo <fork> --branch <branch>` 确认 release workflow 已触发，并跟进到能下结论的状态。区分真实构建失败与基础设施问题（job 长时间未分配 runner、`The job was not acquired by Runner` 这类容量/排队失败属于基础设施问题，可在报告中说明并视情况 `gh run rerun --failed`）。不确认 CI 结果之前，不要把整个 reapply 汇报为"完成"。
- CI 的失败修复不属于 reapply 本体；发现真实失败时向用户报告失败 job/日志摘要与初步判断，由用户决定是否让你继续修。

### 11) Post-CI registry install validation（CI 通过后安装正式发布包再确认）

CI（含 `publish-npm` job）全绿之后，从官方 registry 安装本次发布的版本，并按步骤 9 的标准再走一遍确认：

1. 确认版本已发布：`npm view @loongphy/codext versions --registry=https://registry.npmjs.org` 中应出现 `TAG` 对应版本（例如 `0.169.0`）。`publish-npm` 绿但 registry 里看不到版本时，先查 publish job 日志而不是直接安装。
2. 安装：`npm install -g @loongphy/codext@<version> --registry=https://registry.npmjs.org`。
3. 验证入口直接指向 npm 全局 prefix 里的包：`$(npm prefix -g)/bin/codext --version` 或 `node $(npm root -g)/@loongphy/codext/bin/codex.js --version`。PATH 上的 `codext` 若被其他 shim 抢占，按步骤 9 的说明处理，不要拿 shim 的输出当验证结果。
4. 按步骤 9 第 3–5 条在 tmux 里重跑 TUI 确认（进 composer + status header segments），这次用的是正式发布产物，不允许再有"stub/占位"成分；若 code-mode-host 等二进制在正式包里缺损失效，属于 CI/打包问题，如实报告。
5. 只有这一步通过后，才在最终回复中把 reapply 汇报为"完成并验证"；如用户未要求等待 CI，可将其作为待办项报告而不是阻塞当前回复。

## How changes are computed from OLD_BRANCH

默认用以下方式推断旧分支的“改动基线”：

```bash
BASE_COMMIT="$(git merge-base TAG OLD_BRANCH)"
git diff "${BASE_COMMIT}..OLD_BRANCH"
```

如果推断结果可疑（例如 `OLD_BRANCH` 的历史标记与 `TAG` 不一致），脚本会停止并要求你明确指定：

```bash
--old-base-tag rust-vX.Y.Z
```

这样可以准确得到 “从指定 Rust tag 到 OLD_BRANCH 的全部二开变更”。
