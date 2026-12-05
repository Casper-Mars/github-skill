# 四宿主兼容矩阵

四个宿主的最低版本、技能加载路径、安装形态与当前验证状态。每家的可复制命令、降级与回滚写在 `install/` 下对应文件里，本页只做横向对照。

| 宿主 | 最低版本 | 技能加载路径 | 安装形态 | 验证状态 |
|---|---|---|---|---|
| DSH | `>=0.2.0` | `.dsh/skills`(100)、`.agents/skills`(200)、`customSkillDirs`(300)、`$DSH_HOME/skills`(400)、`~/.agents/skills`(500)、`bundled`(600)；包内 `skills/` 经 provider 注入属设计要求，provider 尚未落地 | 设计要求为 npm 插件包（包内 `dsh.bundle.patch` 激活层）；包尚未发布，`dsh` 字段未落地 | 未执行 |
| Claude Code | `v2.1.292` | `.claude/skills/<name>`、`~/.claude/skills`、插件内 `skills/` | `.claude-plugin/` 插件（marketplace 安装） | 未执行 |
| Codex | `v0.95.0` | `.agents/skills`（当前目录逐级到仓库根）、`~/.agents/skills`、`$CODEX_HOME/skills` | 目录软链（同时被 DSH 与 OpenClaw 读取） | 未执行 |
| OpenClaw | 未核实 | `<ws>/skills`、`<ws>/.agents/skills`、`~/.agents/skills`、`skills.load.extraDirs`、插件 bundle 技能根 | bundle（根 `plugin.json` → Agent Plugins；实际先命中 `.claude-plugin/` → Claude bundle） | 未核实 |

## 验证状态怎么读

「验证状态」列只回答一件事：该宿主的安装与装载在本机是否真的跑过。取值只有三种——已核实 / 未执行 / 未核实，四行里没有一行取「已核实」，原因写在下面。

- 本机只有 `dsh`，没有 `claude` / `codex` / `openclaw` 三个 CLI；DSH 的 npm 包也还没发布。所以四条路径都没有在本机跑过。
- L4 四宿主装载冒烟未执行（§11-V1）："装完技能出现在该宿主的技能目录 / 列表里、`description` 能被命中"这件事，四家都还没有实测证据。在 L4 跑通之前，任何一行的安装结果都不得表述为已验证。
- 已经核实的只是"命令形态"与"版本下限"这两类事实，逐家如下：
  - DSH：命令形态已核实（本机 `dsh plugin --help` 显示会转发给 profile 里的 pnpm）；包未发布、装载未执行。
  - Claude Code：命令形态已核实（官方 install 文档标注 v2.1.292）；本机无 CLI，安装未执行。
  - Codex：版本下限已核实（rust-v0.95.0 release note 写明 `~/.agents/skills`）；软链是否被跟随未验证，本机无 CLI，安装未执行。
  - OpenClaw：版本下限未核实（插件 API 全 experimental，无公开下限）；本机无 CLI，安装未执行。

## 同名技能冲突怎么排查

同一台机器上同时出现多份同名技能（例如将来的包内技能与手工拷贝）时，四家的判据不一样：

- **DSH**：candidate `rank` 小者胜，同 rank 再看 provider 注册顺序。设计要求包内 provider 取 250（provider 代码尚未落地），届时项目级 `.dsh/skills`(100) 与 `.agents/skills`(200) 压过包，包压 `$DSH_HOME/skills`(400)、`~/.agents/skills`(500) 与 `bundled`(600)。代价是"故意在用户级放同名覆盖"对包用户不成立；rank 250 的实际落点依赖 L4 实测，本轮未执行。
- **OpenClaw**：同名按来源优先级取胜，插件根保持不变。排查顺序 `<ws>/skills` → `<ws>/.agents/skills` → `~/.agents/skills` → 插件 bundle。
- **Codex**：同名不合并，两个都可能出现在选择器里。装了包就别再软链。
- **Claude Code**：同名按来源决定 `/name` 跑哪一个，比较时忽略大小写与空白。装了插件就不要再拷一份到 `~/.claude/skills`。

## 能力降级

四条路径都依赖 `git` / `gh` / `jq`。`gh` 未安装或 `gh` 未认证时，四个宿主都只能读本地 git 信息，远端 PR / issue 读不到，结论要说明因此不完整；技能脚本目前尚未实现（`skills/github/scripts/` 只有占位文件），预检按手工执行 `git --version`、`gh --version`、`gh auth status` 走。Windows 原生 shell 下 bash 脚本与软链是否可用未核实（§11-V4）。

## 回滚入口

- **DSH**：`dsh plugin --profile web remove @casper-mars/dsh-skill-github`（命令形态已核实，本轮未执行）；单宿主回退到旧版本用 `add @casper-mars/dsh-skill-github@<旧版本>`（同样未执行）。
- **Claude Code**：`claude plugin uninstall github-skill@casper-mars-github-skill --scope user`（文档已核实，本轮未执行）。
- **Codex**：公开文档未见卸载子命令，未核实；走删掉 `~/.agents/skills/github` 软链，或在 `~/.codex/config.toml` 里 `enabled = false`。
- **OpenClaw**：`openclaw plugins uninstall <id>`，可带 `--dry-run` / `--keep-files`（文档有据，本轮未执行）。
- **全量中止**：删掉宿主里的 `github` 技能目录即可。技能只提供知识与只读脚本、不注册常驻服务，删除即完全回滚。
