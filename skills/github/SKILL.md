---
name: github
description: PR review, issue triage, writing PRs and replies. Use when asked to review a PR, triage or label issues, write a PR or reply, or release with git and gh.
---

# github

面向 PR 评审、issue 分诊、写 PR 与回复、发版四类任务的 GitHub 技能。本文件只做能力预检、任务分派与边界约束；深度知识与采集命令放在 `references/` 下按需读取。

四类任务里，**读**与**写**走两条不同的路：读由只读脚本采集事实，写由 `references/` 里的显式命令在宿主审批下执行。写出去的东西会被人看到，所以写这类任务多一道文风自检。

## 第一步：能力预检（必须先做，不能跳）

跑 `scripts/preflight.sh`（无参数，只读），它把依赖、认证与 scope 变成一行事实 JSON：

```
scripts/preflight.sh
```

判据看退出码：`0` 能力齐备，可以继续；非 0 就按下面的失败处置表停下，不要开始读 PR / issue 详情，也不要在能力缺失时凭印象给结论。

预检产物里要看的几项：`deps.gh.present`、`deps.gh.authenticated`、`deps.gh.scopes[]`、`deps.jq.present`、`ready`。只读脚本依赖 `bash`、`git`、`gh`、`jq` 四件，缺 `jq` 同样跑不了。

## 失败处置表（与退出码一一对应）

| 码 | `error.code` | 缺什么 | 怎么补（由用户在自己的环境里做） | 还能做什么 |
|---|---|---|---|---|
| 0 | — | 不缺 | — | 全量 |
| 4 | `usage` | 入参不对 | 按脚本头部「用法」一行改正；PR 号要正整数，`--repo` 要 `owner/name` | 改正后重跑 |
| 10 | `dep_missing` | `gh` 或 `jq` 不在 PATH（`error.detail.dep` 指明是哪个） | 装那个依赖；装 `jq` 时注意它不是可选项 | 只能读本地 git 信息，读不到远端 |
| 11 | `unauth` | `gh` 未登录 | 用户自己执行 `gh auth login` | 只能读本地 git 信息 |
| 12 | `scope_missing` | 认证了但缺 `repo` 或 `read:org`（`error.detail.missing_scopes` 列出缺项） | `gh auth refresh -s repo,read:org`，由用户执行 | 公开仓库只读；私有仓库不可达 |
| 20 | `repo_unreachable` | 仓库 404、无权限或网络失败 | 核对仓库名与访问权；网络问题重试一次 | 无法判定目标仓库，停 |
| 21 | `not_found` | 仓库可达但 PR / issue 编号不存在 | 核对编号；`--repo` 是否指错了仓库 | 换编号重跑 |
| 30 | `rate_limited` | 触发限流（响应必带 `rate_limit.reset_at`） | 等到 `reset_at` 之后重跑 | 等，不要换号绕 |

退出码 `1` 表示脚本未捕获的内部错误，不属于契约，遇到就报告而不是当成常态结果继续。

## 分派表

### 读类任务：读**一个**文件

| 任务类型 | 读哪个文件 | 用哪条命令 |
|---|---|---|
| 先摸仓库底：默认分支、可见性、权限、labels、未决 PR / issue 数量 | `references/repo-context.md` | `scripts/repo-context.sh [--repo owner/name]` |
| 看单个 PR 的元信息：标题、状态、合并性、改动文件、评审与检查 | `references/pr-context.md` | `scripts/pr-context.sh <number> [--repo owner/name] [--max-files N]` |
| 跟进 PR 的评审会话：哪些线程未解决、谁在什么时候说了什么 | `references/review-threads.md` | `scripts/review-threads.sh <number> [--unresolved] [--repo owner/name]` |
| 给 PR 出评审意见：读 diff、找风险、写结论 | `references/code-review.md` | 先跑 `scripts/pr-context.sh` |
| 给 issue 做分诊：去重、分类、打 label、指派 | `references/issue-triage.md` | 先跑 `scripts/repo-context.sh` |
| 发版：定版本、写 changelog、打 tag、发 release | `references/release.md` | — |

仓库解析顺序三个脚本一致：`--repo` flag → `GHSKILL_REPO` → 当前目录 git 远端。三级都拿不到返回 `4`，不要猜一个仓库。

### 写类任务：三步，顺序不能换

写出去的东西会被人读到，所以先定身份、再定分寸、最后才动笔。

**第一步，定身份。** 对目标仓库有写权限**且**这次以项目名义说话 → 维护者，读 `references/voice-maintainer.md`；否则 → 贡献者，读 `references/voice-contributor.md`。分不清就按贡献者写：用维护者的口吻许诺、事后发现拍不了板，比客气一点难收场得多。

**第二步，读共用规则。** `references/voice-shared.md`——不变量、九条自检、结构病征、最小禁用词集。

**第三步，读一个写通道文件。**

| 写什么 | 读哪个文件 |
|---|---|
| issue 描述、PR 标题与描述、commit message | `references/pr-authoring.md` |
| 行级 review comment、review 汇总结论、打回 PR、关闭 issue 的理由、回复评论、回答提问、认错、请求补充信息 | `references/comment-writing.md` |

**为什么写类要读三份**：身份决定承诺强度和能不能拍板，共用规则决定措辞，写通道决定在哪写、怎么发。三件事分开是因为它们的变动频率完全不同——这是有意的设计，不是漏改读类那条"读一个"。

## 写出去之前的最后一步

任何会被别人看到的文案，发之前都要过一遍 `references/voice-shared.md` 的九条自检，然后把**全文连同自检结果**一起交给宿主的写操作审批。

自检的顺序不要打乱：前三条是删（客套、重复、整齐收尾），后六条是查（理由、不确定性、身份、句长、语言、是否混了两件事）。先删后查，否则读到最后时人已经被自己的长文说服了。

## 能力不足时的降级

缺能力或调用失败时，按下面三段回答，不猜、不假装跑过：

1. **缺什么**：点名缺的是哪一项，例如 gh 未安装、gh 未登录、scope 不足、仓库不可达、PR 编号不存在、触发限流。直接引用失败处置表里那一行的 `error.code`。
2. **怎么补**：只给对应的那一条修复动作，由用户在自己的环境里执行；禁止让用户把 token 贴进对话。
3. **还能做什么**：明确降级范围（例如只能读本地 git 信息，读不到远端 PR），并说明结论因此不完整。

## 边界

- **采集脚本只读。** 任何写操作（建 PR、改 label、合并、评论、发 release、改 issue 状态）都不由脚本承担，`scripts/` 下不出现写子命令。
- **写操作写成显式命令。** 在 `references/` 里给出完整命令行，在宿主的审批里由人确认后执行；命令要在对话里露出来，让人看见到底要执行什么。
- **文案必须过自检。** 会被别人读到的文字，发之前跑九条自检；语气不可以改变事实的确定程度。
- **不代替人拍板。** 技能可以建议「可以合」，不能替维护者合并；合并与关单是人的决定。
- 正文里的相对路径一律以技能根为基准（以 `references/` 开头），不写绝对路径、不写宿主变量。

## 待补

- `references/` 里 `repo-context.md`、`pr-context.md`、`review-threads.md`、`code-review.md`、`issue-triage.md`、`release.md` 六份仍是骨架（标题 + 职责 + 待补占位），正文待补。
- `assets/` 仍为占位（标签表、issue / PR 模板这类静态资产未写）。
- 通告类文案（release notes、仓库公共文案如 issue 模板与 label 描述）目前只由 `references/voice-shared.md` 约束措辞，没有专门的写通道文件。
- description 本次已改写到 153 字符（上限 155），但**未做真实路由实测**：v1.0 方案里「单技能 vs 拆两技能」那一节写的推翻条件是「10 条典型请求里 ≥3 条漏命中或被别的技能抢走」，这项未执行。
