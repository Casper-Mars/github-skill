# DSH 安装

本页只覆盖 DSH 一侧：一条可复制命令、版本下限、装完的形态、同名冲突、降级与回滚。四宿主横向对照见 [compat-matrix.md](../compat-matrix.md)。

## 版本下限

**`>=0.2.0`**。这个下限是插件包的设计要求：包内 `engines.dsh` 应声明 `">=0.2.0 <0.3.0"`（多宿主适配方案 §4.4⑤）。**该字段当前尚未落地**——`packages/dsh-skill-github/package.json` 现在只有 `name` 与 `version`，`engines` / `dsh` 两项由后续包清单卡补齐。本机 `0.2.2-rc.5` 实测 `dsh plugin` 存在，并把剩余参数转发给 profile 目录里的 pnpm；**0.2.0 以下未验证**。

## 一条命令

```bash
dsh plugin --profile web add @casper-mars/dsh-skill-github
```

各段做什么：

- `dsh plugin`：插件子命令，`dsh plugin --help` 的原文是"把剩余参数原样转发给 profile 目录里的 pnpm"。
- `--profile web`：装进名为 `web` 的 profile。
- `add @casper-mars/dsh-skill-github`：转发给 pnpm 的安装目标，即本仓库的 DSH 插件包。

## 装完是什么形态

设计要求是 npm 插件包，包内声明 `dsh.bundle.patch` 指向 `./cordis.patch.yml` 来激活层——缺这条声明，包装得上但不激活任何层。

**这几点当前都尚未落地**：`packages/dsh-skill-github/` 下现在只有 `package.json`，还没有 `dsh` 字段、`cordis.patch.yml`、provider 代码与 prepack 脚本，也没有包内 `skills/` 目录；这些由后续包实现卡补齐。

技能内容的唯一来源是仓库根的 `skills/github/SKILL.md`；包内 `skills/` 设计上由 prepack 从仓库根拷贝生成、不进 git（同样尚未落地）。

## 验证状态

- 命令形态已核实：本机 `dsh plugin --help` 显示会转发到 pnpm。
- 装载**未执行**：npm 上还没有发布该包；L4 四宿主装载冒烟未执行（多宿主适配方案 §11-V1）。
- `@casper-mars` 这个 scope 在该 npm 账号下是否可用**未核实**（§11-V9），发布前必须先验。

## 同名技能覆盖时的表现

DSH 的判据是 candidate `rank` 小者胜，同 rank 再看 provider 注册顺序。设计要求包内 provider 取 `rank = 250`（provider 代码尚未落地），届时：

- 项目级 `.dsh/skills`(100) 与 `.agents/skills`(200) 压过包；
- 包（250）压 `$DSH_HOME/skills`(400)、`~/.agents/skills`(500) 与 `bundled`(600)。

按这个设计，开发期在仓库里改内容应当立即可见；装包的用户不会被一份陈旧的 `~/.agents/skills/github` 盖住。反过来的代价是"故意在用户级放同名覆盖"对包用户不成立。rank 250 的实际落点依赖 L4 实测，本轮未执行。

## 能力不足时的降级

- **`gh` 未安装 / `gh` 未认证**：技能脚本目前尚未实现（`skills/github/scripts/` 只有占位文件），预检按手工执行 `git --version`、`gh --version`、`gh auth status` 走。缺 `gh` 时本宿主只能读本地 git 信息，远端 PR / issue 读不到，结论要说明因此不完整；不要引导用户把 token 贴进对话。
- **Windows 原生 shell 不适用**：技能脚本依赖 bash，Windows 原生 shell 下的行为未核实（§11-V4）。

## 回滚

- 回退到旧版本：`dsh plugin --profile web add @casper-mars/dsh-skill-github@<旧版本>` —— 命令形态已核实（转发 pnpm，支持 `pkg@version`），本轮未执行。
- 卸载：`dsh plugin --profile web remove @casper-mars/dsh-skill-github` —— 命令形态已核实（转发 `remove`），本轮未执行。

## 未覆盖

- L4 装载冒烟未执行（§11-V1）：装完之后技能是否出现在 DSH 技能列表里、`description` 能否被命中，都还没有实测证据。
- 0.2.0 以下的行为未验证。
- 包尚未发布，上面这条命令在当前 npm 上还拉不到真实包。
