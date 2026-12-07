# pr-context

单个 PR 的事实底座。出评审意见之前先跑，不要凭 diff 猜状态。

## 命令

```
scripts/pr-context.sh <number> [--repo owner/name] [--max-files N]
```

`--max-files` 默认 100，是 GitHub 单次请求的上限，再大也拿不到。

## 字段口径

| 字段 | 含义 |
|---|---|
| `state` / `draft` / `merged` | 三态分开：草稿不是未完成，merged 的 PR 不能再评审 |
| `mergeable` | 能否无冲突合并。**与 CI 是否通过无关** |
| `base` / `head` | 合并目标分支与来源分支 |
| `additions` / `deletions` / `changed_files` | 改动规模。规模异常大时先确认是不是夹带了格式化 |
| `files[]` | 逐文件 `path` / `status` / `additions` / `deletions` |
| `reviews[]` | 已有评审的 `author` / `state` / `submitted_at` |
| `checks` | `state` 总体状态、`total` 总数、`failing` 失败数 |
| `truncated` | `files[]` 是否被 `--max-files` 截断 |

## 两个最容易读错的地方

**`mergeable` 与 `checks.state` 是两件事。** 前者说"没有冲突然而，后者说"测试过没过"。四个组合都真实存在：能合但测试红、测试全绿但有冲突、两者都好、两者都坏。判断"能不能合"必须两个都看。

**`truncated` 为真时，任何关于改动面的结论都不完整。** 在结论里明写"改动文件被截断到 N 个，剩余未查看"，不要省略这句话，也不要基于截断的部分下"改动范围很小"这种判断。

## 怎么用

- 评审顺序的输入：先看 `changed_files` 与 `files[]` 判断范围有没有越界，再看 diff 内容。
- `draft` 为真的 PR 不要发起正式评审，先评论。
- `reviews[]` 里已有他人的 request changes，先读完再表态，不要重复提同样的意见。

## 失败

可能返回 `0 / 4 / 10 / 11 / 12 / 20 / 21 / 30`，处置见 `SKILL.md` 的失败处置表。

- `21` 表示仓库可达但编号不存在，先核对编号，再核对 `--repo` 是否指到了另一个仓库。
- `4` 常见于 PR 号写成 `#123` 或非正整数，去掉 `#`。
