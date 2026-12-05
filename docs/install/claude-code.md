# Claude Code 安装

本页只覆盖 Claude Code 一侧：一条可复制命令、版本下限、装完的形态、同名冲突、降级与回滚。四宿主横向对照见 [compat-matrix.md](../compat-matrix.md)。

## 版本下限

**≥ v2.1.292**。带 `--marketplace` 的 shell 单步形式自该版本起可用；会话内的 `/plugin install <name>@<marketplace>` 形式自 v2.1.275 起。

## 一条命令

```bash
claude plugin install github-skill --marketplace Casper-Mars/github-skill
```

各段做什么：

- `plugin install github-skill`：插件名单独给，**不带** `@marketplace` 后缀。
- `--marketplace Casper-Mars/github-skill`：来源在 install 命令上一起给出，所以不必先单独跑一次 `plugin marketplace add`。

## 装完是什么形态

`.claude-plugin/` 插件：清单 `.claude-plugin/plugin.json`（`name` = `github-skill`），marketplace `.claude-plugin/marketplace.json`（`name` = `casper-mars-github-skill`，条目 `source` = `"./"`，即仓库根）。技能内容来自仓库根的 `skills/github/SKILL.md`。

## 验证状态

- 命令形态已核实：官方 install 文档标注这条 shell 单步形式需要 v2.1.292 或更高。
- 安装**未执行**：本机没有 `claude` CLI。

## 同名技能覆盖时的表现

Claude 按来源决定 `/name` 实际跑哪一份，比较时忽略大小写与空白。装了插件就不要再手工拷一份到 `~/.claude/skills`；同名两份同时存在时，实际跑的是哪份不在本仓库控制范围内，按宿主侧行为处置。

## 能力不足时的降级

- **`gh` 未安装 / `gh` 未认证**：技能脚本目前尚未实现（`skills/github/scripts/` 只有占位文件），预检按手工执行 `git --version`、`gh --version`、`gh auth status` 走。缺 `gh` 时只能读本地 git 信息，远端 PR / issue 读不到，结论要说明因此不完整；不要引导用户把 token 贴进对话。
- **Windows 原生 shell 不适用**：技能脚本依赖 bash，Windows 原生 shell 下的行为未核实（§11-V4）。

## 回滚

- 卸载：`claude plugin uninstall github-skill@casper-mars-github-skill --scope user`（`--scope` 可选 `user` / `project` / `local`）—— 文档已核实，本轮未执行。

## 未覆盖

- L4 装载冒烟未执行（§11-V1）；卸载路径同样只在文档层面核实过，本轮未执行。
- 清单里的未知顶层键会被静默剥离——配错了插件"看着能装"。所以键白名单必须由 CI 拦，不能指望宿主报错；`claude plugin validate` 能否在 CI 无头运行未核实（§11-V7）。
