# Codex 安装

本页只覆盖 Codex 一侧：一条可复制命令、版本下限、装完的形态、同名冲突、降级与回滚。四宿主横向对照见 [compat-matrix.md](../compat-matrix.md)。

## 版本下限

**≥ v0.95.0**。个人技能目录 `~/.agents/skills` 从这一版起被支持（rust-v0.95.0 release note 原文 "Added personal skill loading from ~/.agents/skills"）；技能机制本身自 v0.69.0 起可用，但只覆盖仓库内目录。

## 一条命令

```bash
git clone --depth 1 https://github.com/Casper-Mars/github-skill.git ~/src/github-skill && mkdir -p ~/.agents/skills && ln -sfn ~/src/github-skill/skills/github ~/.agents/skills/github
```

各段做什么：

- `git clone --depth 1 … ~/src/github-skill`：浅克隆本仓库到 `~/src/github-skill`。
- `mkdir -p ~/.agents/skills`：备好个人技能目录。
- `ln -sfn …/skills/github ~/.agents/skills/github`：把仓库里的唯一内容源软链成个人技能 `github`。

这条命令同时服务三家：DSH（不装 npm 包时）与 OpenClaw（不装 bundle 时）也读 `~/.agents/skills`。

## marketplace 不等于安装

`codex plugin marketplace add Casper-Mars/github-skill` 只注册来源，不装插件——Codex 公开文档只有 `marketplace add/list/upgrade/remove`，没有 `plugin install` 子命令，装插件还要在 Plugins Directory 里再点一次。仓库内的 `.agents/plugins/marketplace.json` 只影响"在 Codex 插件目录里能不能看到它"，不构成安装，也不影响上面的主路径。

## 装完是什么形态

目录软链：`~/.agents/skills/github` → `~/src/github-skill/skills/github`。技能内容仍是仓库根 `skills/github/SKILL.md` 那一份，不产生第二份副本。

## 验证状态

- 版本下限已核实：rust-v0.95.0 release note 明确写了从 `~/.agents/skills` 加载个人技能。
- 软链是否被宿主跟随**未验证**；本机没有 `codex` CLI，安装**未执行**。

## 同名技能覆盖时的表现

Codex 同名不合并，两个都可能出现在选择器里。已经用别的方式装过同名 `github`（例如手工 `cp -R` 到 `~/.agents/skills`）就别再软链，否则选择器里会出现两份，哪份被选中不由本仓库决定。

## 能力不足时的降级

- **Windows 原生 shell 不适用**：软链与 bash 脚本在 Windows 原生 shell 下不适用，退路是 `cp -R ~/src/github-skill/skills/github ~/.agents/skills/github`，代价是失去自动更新（Windows 情形本身未核实，§11-V4）。
- **`gh` 未安装 / `gh` 未认证**：技能脚本目前尚未实现（`skills/github/scripts/` 只有占位文件），预检按手工执行 `git --version`、`gh --version`、`gh auth status` 走。缺 `gh` 时只能读本地 git 信息，远端 PR / issue 读不到，结论要说明因此不完整。

## 回滚

- 卸载：公开文档未见卸载子命令，**未核实**；可行做法是删掉 `~/.agents/skills/github` 软链，或在 `~/.codex/config.toml` 里把对应条目标成 `enabled = false`（这一条同样未核实）。

## 未覆盖

- L4 装载冒烟未执行（§11-V1）：软链是否被跟随、装完能否出现在技能列表里，都还没有实测证据。
