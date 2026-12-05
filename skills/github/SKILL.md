---
name: github
description: PR review, issue triage, release workflows. Use when asked to review a pull request, triage or label issues, or cut and publish a release with git and gh.
---

# github

面向 PR 评审、issue 分诊、发版三类任务的 GitHub 技能。本文件只做能力预检、任务分派与边界约束；深度知识与采集命令放在 `references/` 下按需读取。

## 第一步：能力预检（必须先做，不能跳）

- **预检脚本尚未实现**：`scripts/` 目录目前只有占位文件，等脚本卡落地后在这里回填真实调用命令。在此之前不要假设预检已经跑过。
- 现在改为手工确认三项能力，并在回答里把结论写出来：
  - `git` 是否可用：`git --version`
  - `gh` 是否安装：`gh --version`
  - `gh` 是否已登录：`gh auth status`
- 预检没跑完，不要开始读 PR / issue 详情，也不要在能力缺失时凭印象给结论。

## 分派表

按任务类型读**一个** reference 文件，不要一次全读。六类任务与文件的对应关系固定如下：

| 任务类型 | 读哪个文件 |
|---|---|
| 先摸仓库底：默认分支、可见性、权限、labels、未决 PR / issue 数量 | `references/repo-context.md` |
| 看单个 PR 的元信息：标题、状态、合并性、改动文件、评审与检查 | `references/pr-context.md` |
| 跟进 PR 的评审会话：哪些线程未解决、谁在什么时候说了什么 | `references/review-threads.md` |
| 给 PR 出评审意见：读 diff、找风险、写结论 | `references/code-review.md` |
| 给 issue 做分诊：去重、分类、打 label、指派 | `references/issue-triage.md` |
| 发版：定版本、写 changelog、打 tag、发 release | `references/release.md` |

需要静态模板或标签表时看 `assets/`（当前为占位，内容卡再补）。

## 能力不足时的降级

缺能力或调用失败时，按下面三段回答，不猜、不假装跑过：

1. **缺什么**：点名缺的是哪一项，例如 gh 未安装、gh 未登录、scope 不足、仓库不可达、PR 编号不存在、触发限流。
2. **怎么补**：只给对应的那一条修复动作，由用户在自己的环境里执行；禁止让用户把 token 贴进对话。
3. **还能做什么**：明确降级范围（例如只能读本地 git 信息，读不到远端 PR），并说明结论因此不完整。

逐码的失败处置表属于待补项：脚本卡落地后在这里补一张与预检输出一一对应的表。

## 边界

- 采集脚本只读。任何写操作（建 PR、改 label、合并、评论、发 release、改 issue 状态）都不由脚本承担，按 reference 里给出的显式命令、在宿主审批下由人确认后执行。
- 正文里的相对路径一律以技能根为基准（以 `references/` 开头），不写绝对路径、不写宿主变量。
- 待补：`references/` 六份文件目前只有骨架（标题 + 职责 + 待补占位），知识正文由后续内容卡补。
