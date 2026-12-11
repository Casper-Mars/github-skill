# release

发版：定版本、写 changelog、打 tag、发 release。

**顺序不可颠倒：先跑完校验，再打 tag。** tag 一旦推到远端，撤销的代价远大于多做一次检查。

## 前置条件（缺一条就停）

1. **上一版是什么**：`git tag --sort=-v:refname | head -1`，确认本轮范围从那里开始。
2. **本轮改动范围**：`git log <上一个tag>..HEAD --oneline`，和预期对得上再往下走。
3. **版本三元组一致**：`plugin.json`、`.claude-plugin/plugin.json`、`packages/dsh-skill-github/package.json` 三处 `version` 必须相等，以根 `plugin.json` 为准。
4. **三道校验全绿**：L1 内容规约、L2 清单 parity、L3 脚本测试，任一红就不能打 tag。

```
node tools/lint-skill.mts
node packages/dsh-skill-github/scripts/prepack.mjs
node tools/check-parity.mts --require-generated
node tests/scripts/run.mts
```

`prepack` 必须在 parity 之前跑：L2-6 要比对包内生成物与源目录的目录树哈希，生成物不存在时严格模式直接失败。

## 版本号选择

| 改了什么 | 版本 |
|---|---|
| 只改文档、修错字、改措辞 | 补丁 |
| 新增 reference 文件、新增任务类型、新增命令 | 次版本 |
| 改了 frontmatter 口径、删了 reference、改了技能名或安装形态 | 主版本 |

判据是**别人装上去会不会有行为变化**，不是改了多少行。

预发布（`v<版本>-rc.1` 这类带后缀的 tag）不走这张表：版本号仍按上表选，只是正式发布前先试发一次；打带 `-` 后缀的 tag 时 `.github/workflows/release.yml` 会自动给 release 加 `--prerelease`。

## changelog 分组

```
## 新增
## 修复
## 变更（含破坏性变更，单独一节并说明迁移方式）
## 文档与内部
```

写**用户会感知到什么**，不写 commit 列表。同一条改动既改了行为又改了文档，写在行为那一节，不要两处都写。

## 发布

```
git tag -a v<版本> -m "v<版本>"
git push origin v<版本>
gh release create v<版本> --verify-tag --title "v<版本>" --notes-file docs/release-notes/<tag>.md
```

notes 文件固定在 `docs/release-notes/<tag>.md`：`--notes-file` 读的就是它，缺这个文件时发布那一步直接失败。
发布步骤已由 `.github/workflows/release.yml` 执行（push `v*` tag 触发；三道闸 + 打包 + 来源校验都在里面）。
上面三条里只有第三条是补发写法（`--verify-tag` 校远端已有该 tag），tag 已推但 release 没发成时用它；前两条是打 tag 与推 tag，不适用于「tag 不动」的补发场景。

DSH 渠道还要发 npm 包（`packages/dsh-skill-github`）；在包发布之前，DSH 的安装命令跑不通，changelog 里要写明这一点，不要让人照着装。

## 发布后核对

四家宿主各跑一条，确认装得上：

- DSH：`dsh plugin --profile web add @casper-mars/dsh-skill-github`（npm 包发布后可用）
- Claude Code：`/plugin marketplace add Casper-Mars/github-skill`
- Codex：`codex plugin marketplace add Casper-Mars/github-skill`
- OpenClaw：`openclaw plugins install git:github.com/Casper-Mars/github-skill`

装不上的宿主如实记「未验证」，不要写成「应该可以」。

## 部分失败的收敛

| 情况 | 做法 | 不要做 |
|---|---|---|
| tag 推了但 release 没发成 | 补发 `gh release create`，tag 不动 | 重打 tag |
| release notes 写错 | `gh release edit` 改 notes | 删了重发（中间有空窗） |
| tag 版本号打错 | 打一个新的正确版本 | 删 tag 重打（已经有人装了） |
| npm 发布失败而 tag 已推 | 补发 npm，对齐 dist-tag | 回退 tag |
| 已发布版本有问题 | revert 后打新补丁版本 | 撤旧版本（用户已经装了） |

通用原则：**已推出去的 tag 和已发布的版本不撤，只往前补。**
