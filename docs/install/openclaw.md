# OpenClaw 安装

本页只覆盖 OpenClaw 一侧：一条可复制命令、版本下限、装完的形态、同名冲突、降级与回滚。四宿主横向对照见 [compat-matrix.md](../compat-matrix.md)。

## 版本下限

**未核实**。插件 API 全部标注 experimental，没有公开的版本下限；需要在 L4 冒烟里 pin 一个实测版本（§11-V5）。L4 装载冒烟本轮未执行（§11-V1）。

## 一条命令

```bash
openclaw plugins install git:github.com/Casper-Mars/github-skill
```

各段做什么：

- `plugins install`：插件安装入口。
- `git:github.com/Casper-Mars/github-skill`：来源前缀 `git:` 表示从 git 仓库取，后面是不带 scheme 的仓库地址。

`openclaw skills install` **不适用于本仓库**：它要求源根就有 `SKILL.md`，而本仓库的 `SKILL.md` 在 `skills/github/` 下，所以只走 `plugins install`。

## 装完是什么形态

bundle。仓库根有 `plugin.json`（Agent Plugins 1.0.0）；同时 `.claude-plugin/` 是 client-specific marker、优先级高于根 `plugin.json`，所以实际会先命中 Claude bundle——两条路径的技能根都是 `skills/`，加载结果一样。

仓库**不写** `openclaw.plugin.json`：它在探测顺序里排第 1，一旦存在就会切到原生插件路径（要求 `configSchema`、且关闭 bundle 自动映射），而我们需要的是 bundle 路径。

## 验证状态

- 命令形态：取自 OpenClaw 插件文档。
- 版本下限**未核实**；本机没有 `openclaw` CLI，安装**未执行**。

## 同名技能覆盖时的表现

同名技能按来源优先级取一份，插件根保持不变。排查顺序：先看 `<ws>/skills` 与 `<ws>/.agents/skills` 有没有同名目录，再看 `~/.agents/skills`，最后才怀疑插件 bundle 里的那一份。

## 能力不足时的降级

- **Windows 原生 shell 不适用**：技能脚本依赖 bash，Windows 原生 shell 下的行为未核实（§11-V4）。
- **`gh` 未安装 / `gh` 未认证**：技能脚本目前尚未实现（`skills/github/scripts/` 只有占位文件），预检按手工执行 `git --version`、`gh --version`、`gh auth status` 走。缺 `gh` 时只能读本地 git 信息，远端 PR / issue 读不到，结论要说明因此不完整。

## 回滚

- 卸载：`openclaw plugins uninstall <id> [--dry-run] [--keep-files]` —— 文档有据，本轮未执行。

## 未覆盖

- L4 装载冒烟未执行（§11-V1）；版本下限未核实（§11-V5）。
- v1 不上架 ClawHub，所以没有注册表侧的版本追踪，也没有 `skills update` 这条更新路径（见多宿主适配方案 §9.3）。
