# review-threads

PR 的评审会话状态：哪些话还没说完。收尾判断和跟进都用它。

## 命令

```
scripts/review-threads.sh <number> [--unresolved] [--repo owner/name]
```

## 字段口径

| 字段 | 含义 |
|---|---|
| `threads[].id` | 线程 id。回复这个线程时要用（`/pulls/<编号>/comments/<评论ID>/replies`） |
| `threads[].path` / `.line` | 线程锚在哪个文件的哪一行 |
| `threads[].resolved` | 是否已标记解决 |
| `threads[].is_outdated` | 代码改动后线程锚点失效，GitHub 标为过期 |
| `threads[].comments[]` | `author` / `created_at` / `body_excerpt`，单条摘要上限 500 字符 |
| `counts.total` / `counts.unresolved` | 线程总数与未解决数 |
| `truncated` | 是否被截断 |

## 三个判断口径

**`resolved` 是唯一可用的收尾判据。** `counts.unresolved === 0` 才能说这轮评审谈完了。它反映的是"有没有人点了解决"，不是"问题真解决了"——所以还要看一眼 unresolved 里的内容是不是只是被对方标掉了。

**`is_outdated` 既不等于未解决，也不等于已验证。** 它只说明锚点代码变了。处理方式只有两条：要么重新在当前位置提一次，要么明确说"这条随改动失效、不再追"。**留在那里当没看见是最差的选择**，下一轮它还会出现在列表里。

**`body_excerpt` 有 500 字符上限。** 摘要被截断时不要推断对方的后半句在说什么，需要原文就单独取那一条。

## 怎么用

- 跟进评审：用 `--unresolved` 只看未解决的，避免被已解决的淹没。
- 回复：走线程内回复（用 `threads[].id` 对应的评论 id），不要另起一条评论——另起会丢上下文。
- 收尾：`counts.unresolved` 归零，且每条 outdated 都有交代，才算这轮结束。

## 失败

可能返回 `0 / 4 / 10 / 11 / 12 / 20 / 21 / 30`，处置见 `SKILL.md` 的失败处置表。
