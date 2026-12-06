# 四宿主兼容矩阵

四个宿主的最低版本、技能加载路径、安装形态与当前验证状态。每家的可复制命令、降级与回滚写在 `install/` 下对应文件里，本页只做横向对照。

| 宿主 | 最低版本 | 技能加载路径 | 安装形态 | 验证状态 |
|---|---|---|---|---|
| DSH | `>=0.2.0` | `.dsh/skills`(100)、`.agents/skills`(200)、`customSkillDirs`(300)、`$DSH_HOME/skills`(400)、`~/.agents/skills`(500)、`bundled`(600)；包内 `skills/` 经 provider 注入，provider 取 `rank = 250` | npm 插件包：包内 `dsh.bundle.patch` 激活 provider 层（rank 250）。包可从本地 tgz 装入 profile；npm registry 上尚未发布 | 通过 |
| Claude Code | `v2.1.292` | `.claude/skills/<name>`、`~/.claude/skills`、插件内 `skills/` | `.claude-plugin/` 插件（marketplace 安装） | 未执行 |
| Codex | `v0.95.0` | `.agents/skills`（当前目录逐级到仓库根）、`~/.agents/skills`、`$CODEX_HOME/skills` | 目录软链（同时被 DSH 与 OpenClaw 读取） | 未执行 |
| OpenClaw | 未核实 | `<ws>/skills`、`<ws>/.agents/skills`、`~/.agents/skills`、`skills.load.extraDirs`、插件 bundle 技能根 | bundle（根 `plugin.json` → Agent Plugins；实际先命中 `.claude-plugin/` → Claude bundle） | 未执行 |

## 验证状态怎么读

「验证状态」列只回答一件事：该宿主的安装与装载在本机是否真的跑过，并且技能真的出现在技能目录里。
取值只有三种：

- **通过**：在本机 pin 过的宿主版本上真装过，且技能出现在该宿主的技能目录里、正文能读出来。
- **未执行**：缺 CLI、缺 pin 过的版本，或没有条件做——不是通过，也不是失败。
- **失败**：跑过了，但断言不成立。

四行里只有 DSH 取「通过」，另外三行都是「未执行」。Claude Code、Codex、OpenClaw 的装载在本机从未跑过，
所以本页能支撑的结论只有一条：DSH 一行的装载已实测通过，另外三行没有本机证据，不能合并成一个总结论。

可复跑的证据入口是 `tests/smoke/run.sh`（判据、命令、退出码与实测输出见 `tests/smoke/README.md`）。
逐家写清跑了什么 / 缺什么：

- **DSH — 通过**（2026-12-05，本机 dsh `0.2.2-rc.5` / pnpm 11.7.0 / node 24.22.3，包 `0.1.0`，隔离 `DSH_HOME`）：
  `dsh plugin --profile smoke add <tgz>` 退出码 0；`dsh --profile smoke --dump-config` 出现组合层 `# == @casper-mars/dsh-skill-github`（`id: github-skill`、`inject: skills`）；
  用 dsh 自己的 `ctx.skills` 读到的技能目录里是 `github ← npm-package`（正文 1371 字符）；
  `dsh plugin --profile smoke remove @casper-mars/dsh-skill-github` 退出码 0，之后该技能从技能来源里消失（同名只剩用户级那份，再删用户级那份就是空目录）。
  `tests/smoke/run.sh --host dsh` 连跑两次输出逐字节一致、退出码 0。
- **Claude Code — 未执行**：缺 `claude` CLI（pin `v2.1.292`）。没条件做的是
  `claude plugin install github-skill --marketplace Casper-Mars/github-skill`，以及"装完之后 `github` 是否出现在会话技能列表、`description` 能否被命中"。
  本卡不允许为冒烟把一个第三方 CLI 装到系统或全局，也不注册账号、不用真实凭据。
- **Codex — 未执行**：缺 `codex` CLI（pin `v0.95.0`）。没条件做的是
  `ln -sfn <repo>/skills/github ~/.agents/skills/github` 之后"宿主是否跟随这个软链、软链里的技能是否被加载"——这一条只能由 `codex` CLI 自己回答，不拿文档推断代替实测。
- **OpenClaw — 未执行**：缺 `openclaw` CLI，且公开下限未核实（没有可 pin 的版本，§11-V5）。没条件做的是
  `openclaw plugins install git:github.com/Casper-Mars/github-skill`，以及"bundle 里的 `skills/github` 是否进技能列表"。

已经核实的另一类事实是"命令形态"与"版本下限"，逐家如下（与上面的装载结论分开看，不能相互代替）：

- DSH：命令形态与装载形态都已实测（`dsh plugin` 转发 pnpm；包内 `dsh.bundle.patch` 真的激活了 provider 层）。npm registry 上仍未发布，对外只能给本地 tgz / git 来源的装法。
- Claude Code：命令形态已核实（官方 install 文档标注 v2.1.292）；装载未执行。
- Codex：版本下限已核实（rust-v0.95.0 release note 写明 `~/.agents/skills`）；软链是否被跟随未验证，装载未执行。
- OpenClaw：版本下限未核实（插件 API 全 experimental，无公开下限）；装载未执行。

## 同名技能冲突怎么排查

同一台机器上同时出现多份同名技能（例如包内技能与手工拷贝）时，四家的判据不一样：

- **DSH**：candidate `rank` 小者胜，同 rank 再看 provider 注册顺序。包内 provider 取 250，已实测落点如下（2026-12-05，DSH `0.2.2-rc.5`，包 `0.1.0`）：
  - 项目级 `.agents/skills/github`(200) 压在包之上 —— 技能目录里的 winner 是 `source=project-agents`；
  - 用户级 `~/.agents/skills/github`(500) 压不过包 —— winner 仍是 `source=npm-package`；
  - 因此"故意在用户级放同名覆盖"对包用户**不成立**（这条代价已实测确认），而开发期在项目里改内容仍然立即可见。
  - 未实测的两档：`customSkillDirs`(300) 与 `bundled`(600)。
- **OpenClaw**：同名按来源优先级取胜，插件根保持不变。排查顺序 `<ws>/skills` → `<ws>/.agents/skills` → `~/.agents/skills` → 插件 bundle。
- **Codex**：同名不合并，两个都可能出现在选择器里。装了就不要再软链。（"软链是否被跟随"本身仍未执行验证。）
- **Claude Code**：同名按来源决定 `/name` 跑哪一个，比较时忽略大小写与空白。装了插件就不要再拷一份到 `~/.claude/skills`。

## 能力降级

四条路径都依赖 `git` / `gh` / `jq`。`gh` 未安装或 `gh` 未认证时，四个宿主都只能读本地 git 信息，远端 PR / issue 读不到，结论要说明因此不完整；技能脚本目前尚未实现（`skills/github/scripts/` 只有占位文件），预检按手工执行 `git --version`、`gh --version`、`gh auth status` 走。Windows 原生 shell 下 bash 脚本与软链是否可用未核实（§11-V4）。

## 回滚入口

- **DSH**：`dsh plugin --profile <name> remove @casper-mars/dsh-skill-github`（已实测：profile 清单与 `--dump-config` 都不再出现该层，技能目录里 `github` 的来源从 `npm-package` 退回 `user-agents`，用户级也没有时目录为空）；单宿主回退到旧版本用 `add @casper-mars/dsh-skill-github@<旧版本>`（命令形态已核实，本轮未执行）。
- **Claude Code**：`claude plugin uninstall github-skill@casper-mars-github-skill --scope user`（文档已核实，本轮未执行）。
- **Codex**：公开文档未见卸载子命令，未核实；走删掉 `~/.agents/skills/github` 软链，或在 `~/.codex/config.toml` 里 `enabled = false`。
- **OpenClaw**：`openclaw plugins uninstall <id>`，可带 `--dry-run` / `--keep-files`（文档有据，本轮未执行）。
- **全量中止**：删掉宿主里的 `github` 技能目录即可。技能只提供知识与只读脚本、不注册常驻服务，删除即完全回滚。
