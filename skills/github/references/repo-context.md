# repo-context

仓库级事实底座。分诊、评审、发版之前都先跑一次，后面的判断都基于它。

## 命令

```
scripts/repo-context.sh [--repo owner/name]
```

仓库解析三级：`--repo` → `GHSKILL_REPO` → 当前目录 git 远端。三级都拿不到返回 `4`，不要猜。

## 字段口径

| 字段 | 含义 | 拿来干什么 |
|---|---|---|
| `repo` | `owner/name` | 后续所有命令的 `--repo` 值 |
| `repo_source` | `flag` / `env` / `git` | 判断仓库是不是猜出来的。`git` 来源在多远端或 fork 场景要跟用户确认一次 |
| `default_branch` | 默认分支名 | 评审基线、`gh pr create --base` 的默认值 |
| `visibility` | 公开 / 私有 | 决定能不能贴日志、截图、内部信息 |
| `permissions` | 五个布尔位，见下 | 判断这次该用维护者口径还是贡献者口径 |
| `is_fork` | 是否 fork | fork 里提 PR 要指向上游，不是自己 |
| `labels` | 仓库已有 label 全集的名称与描述 | 分诊只能从这里面挑，不自造 |
| `counts.open_prs` / `counts.open_issues` | 未关闭计数 | 判断积压规模，决定要不要先做去重 |

`permissions` 五个布尔位的实际含义：

- `admin`：能改仓库设置、能删仓库
- `maintain`：能管仓库，但不含破坏性设置
- `push`：能推代码、能建和合 PR——**这一位是判断维护者身份的关键**
- `triage`：能管 issue 与 PR，但推不了代码
- `pull`：只能读

身份判定：`push` / `maintain` / `admin` 任一为真，且这次以项目名义说话 → 维护者口径；否则贡献者口径。只有 `triage` 没有 `push` 的，仍然按贡献者写——能管单不等于能拍板技术方向。

## 怎么用

- **分诊前**：`labels` 全集决定你能打哪些标签；`counts` 决定要不要先查重。
- **评审前**：`default_branch` 是 diff 基线；`permissions.push` 决定你的评审是"建议"还是"决定"。
- **写 PR 前**：`is_fork` 为真时确认 PR 目标是上游仓库；`visibility` 为私有就不要在正文里贴外部链接的敏感内容。

## 失败

本脚本可能返回 `0 / 4 / 10 / 20 / 30`。逐码的「缺什么 / 怎么补 / 还能做什么」见 `SKILL.md` 的失败处置表。

- `20` 最常见的原因是仓库名拼错或当前令牌对这个仓库无权限，两者从提示上分不开，先核对仓库名。
- `30` 必带 `rate_limit.reset_at`，等到那个时间再跑，不要换仓库或换参数绕。
