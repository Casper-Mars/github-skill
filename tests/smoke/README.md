# tests/smoke —— L4 四宿主装载冒烟

回答一个可证伪的问题：**装完之后，技能是否真的出现在宿主的技能目录里，并且正文能读出来**。
判据是方案 §8 L4、§11 V1/V2/V3/V5、§5.2、§5.3、§10 R7。

测的是「装 + 装载」，不是「技能内容好不好」——后者归 L1/L2（`tools/lint-skill.mts`、`tools/check-parity.mts`）。

## 结论取值只有三种

`通过` / `未执行` / `失败`。没有 CLI、没有 pin 过的版本、没有条件做的事，一律记 `未执行` 并写清缺什么；
**`未执行` 永远不写成 `通过`**。

本机（2026-12-05）实测：

| 宿主 | 结论 | 说明 |
|---|---|---|
| DSH | `通过` | 隔离 profile 里 `dsh plugin add` 本地 tgz，技能目录出现 `github ← npm-package`，正文 1371 字符；remove 后消失 |
| Claude Code | `未执行` | 缺 `claude` CLI（pin v2.1.292） |
| Codex | `未执行` | 缺 `codex` CLI（pin v0.95.0）；软链是否被跟随只能用 CLI 自己回答 |
| OpenClaw | `未执行` | 缺 `openclaw` CLI（公开下限未核实，无可 pin 版本） |

四行里只有一行是 `通过`，其余三行没有在本机跑过，因此不存在"四宿主都验过"这种表述。

## 三条可复跑命令

```bash
bash tests/smoke/run.sh --host dsh     # DSH 真宿主冒烟（可重复跑，幂等）
bash tests/smoke/run.sh --host all     # 四宿主汇总：通过 / 未执行 逐行给
bash tests/smoke/run.sh --host dsh --expect-skill github   # 显式指定断言的技能名
```

退出码：

| 码 | 含义 |
|---|---|
| 0 | 本次请求的宿主全部 `通过` |
| 1 | `失败`：立刻停在首个失败点，打印 `FAIL[<检查点>] 原因` |
| 2 | 至少一个宿主 `未执行`（缺 CLI / 版本与 pin 不符），且没有失败 |
| 64 | 参数错误 |

`--host dsh` 单独跑时，DSH 全绿 → 0；把 DSH 之外的宿主也纳入（`--host all`）→ 2，因为那三家没有 CLI。
CI 只用 `--host dsh`，所以 CI 的 0 就是"DSH 这一段通过"，不含另外三家。

## DSH 冒烟逐检查点

```
PASS[dsh-toolchain]              dsh / pnpm / node 的实测版本，dsh 必须等于 pin
PASS[dsh-isolation]              DSH_HOME / XDG_DATA_HOME / DSH_AGENTS_HOME 三者都在 SMOKE_ROOT 内
PASS[dsh-pack]                   pnpm pack 出 tgz（prepack 顺带跑 tsc + 拷 skills/）
PASS[dsh-add]                    dsh plugin --profile smoke add → exit 0，profile 清单两处登记
PASS[dsh-dump]                   dsh --profile smoke --dump-config 出现 # == @casper-mars/dsh-skill-github
PASS[dsh-catalog]                探针读 dsh 的 ctx.skills：github ← npm-package，正文非空
PASS[dsh-rank-package-vs-user]   同名用户级拷贝（rank 500）存在时，仍是包的 npm-package 胜出
PASS[dsh-rank-project-vs-package] 项目级 .agents/skills（rank 200）压过包（rank 250）
PASS[dsh-remove]                 dsh plugin --profile smoke remove → profile 清单与 dump-config 都不再有该层
PASS[dsh-remove-source]          包的贡献消失后，同名 github 只剩 user-agents 那一份
PASS[dsh-skill-gone]             连用户级那份也删掉 → 技能目录里不再有 github
```

一次真实输出（2026-12-05，节选；完整 16 行见 `SMOKE_ROOT` 下的运行记录）：

```
smoke: root=<SMOKE_ROOT>
PASS[dsh-catalog] github ← npm-package（正文 1371 字符）path=<SMOKE_ROOT>/dsh/home/profiles/smoke/node_modules/@casper-mars/dsh-skill-github/skills/github/SKILL.md
PASS[dsh-rank-package-vs-user] 包(250) 胜用户级 DSH_AGENTS_HOME/skills(500)：github ← npm-package（正文 1371 字符）path=…
PASS[dsh-rank-project-vs-package] 项目级 .agents/skills(200) 压过包(250)：github ← project-agents（正文 24 字符）path=<SMOKE_ROOT>/fixture-project/.agents/skills/github/SKILL.md
PASS[dsh-remove-source] 包的贡献消失，github 只剩用户级那份：github ← user-agents（正文 24 字符）path=<SMOKE_ROOT>/dsh/agents/skills/github/SKILL.md
PASS[dsh-skill-gone] github 不在技能目录里（目录共 0 项：空）
结论[dsh] 通过 — tgz=casper-mars-dsh-skill-github-0.1.0.tgz；证据在 <SMOKE_ROOT>
SMOKE_RESULT dsh=通过
```

## 为什么需要一个探针插件（`dsh/`）

`dsh` 没有"列技能"的子命令（`dsh --help`、`dsh plugin --help` 都没有），`--dump-config` 只到组合层（plugin 行），
看不到技能目录。所以 `dsh/probe.mjs` 用 **dsh 自己的 `--patch` overlay** 插进 profile，读
**dsh 自己的 `ctx.skills`** 注册表，把结果打一行 `SMOKE_CATALOG {json}` 就退出。

- `dsh/probe.mjs`：只取值（name / source / description / path / bodyChars），不判定；
- `dsh/catalog.mjs`：只判定（`--expect present|absent`、`--source`、`--path-prefix`、`--require-body`），给出人能读的差异；
- `dsh/probe.patch.yml`：overlay 本体，排在各层最后，所以能看见 `add` 进去的包。

判定放在 bash 侧的好处：结论由 `run.sh` 的检查点决定，探针挂了就是 `FAIL`，不会被当成"空目录 = 没装好 = 通过"。

## 环境隔离（硬要求）

所有 dsh 操作都落在 `SMOKE_ROOT` 内，三个环境变量的值由脚本自己写在 `SMOKE_ROOT` 下面：

| 变量 | 值 | 作用 |
|---|---|---|
| `DSH_HOME` | `<SMOKE_ROOT>/dsh/home` | profile、插件、技能都装在这里 |
| `XDG_DATA_HOME` | `<SMOKE_ROOT>/dsh/xdg-data` | profile 内 pnpm 的 store 落这里（不写 `/root`、`/home`、`$HOME`） |
| `DSH_AGENTS_HOME` | `<SMOKE_ROOT>/dsh/agents` | DSH 的"用户级技能根"等价替换，替代真实 `~/.agents` |

**绝不触碰**：真实 `~/.dsh`、真实 `~/.agents/skills`、任何系统路径。那是本机 harness 自己的配置，改坏会影响所有会话。

用 `DSH_AGENTS_HOME` 而不是"假 HOME"：假 HOME 会把 corepack 的 pnpm 缓存路径也挪走（`$HOME/.cache/node/corepack`），
换目录后 pnpm 得重新下载，冒烟就不再只测这件事。`DSH_AGENTS_HOME` 是 dsh 自己认的用户级根覆盖，隔离效果相同、副作用更小。

`SMOKE_ROOT` 默认 `<repo>/../.smoke/github-skill`（仓库外，不会被 `git status` 看见），可用 `--root` 或 `SMOKE_ROOT=` 覆盖。
**脚本每次运行会先 `rm -rf` 这个目录**（幂等的前提），所以它带护栏：拒绝 `/`、`/root`、`/home`、`/usr`、`/tmp`、`$HOME` 这类浅路径，
以及 `SMOKE_ROOT` 本身是 git 仓库根的情形。跑完默认保留（留作证据），加 `--clean` 删除。

## 版本 pin 与所需环境

单一真源是 `tests/smoke/hosts.json`；`run.sh` 与 CI workflow 都从它读，不在别处复制版本号。

| 宿主 | CLI | pin | 最低版本 | 需要什么 | 状态 |
|---|---|---|---|---|---|
| DSH | `dsh` | `0.2.2-rc.5` | `>=0.2.0` | node 24.22.3 / pnpm 11.7.0 / 可写的工作区目录 | 通过 |
| Claude Code | `claude` | `2.1.292` | `>=2.1.292` | `claude` CLI + 已登录账号 | 未执行 |
| Codex | `codex` | `0.95.0` | `>=0.95.0` | `codex` CLI | 未执行 |
| OpenClaw | `openclaw` | 无（未核实） | 未核实 | `openclaw` CLI | 未执行 |

DSH 版本判定规则：`dsh --version` 必须**等于** pin 才算通过；其他版本（含更高版本）记 `未执行` 并写明
"未在该版本验证"。这样做是为了不把别人的机器上的通过借过来用。

## 不覆盖（如实记录）

- **Claude Code / Codex / OpenClaw 的冒烟步骤没有实装**：本机没有这三个 CLI，写了也没条件跑；交付测不了的代码比不交付更坏。它们的 `未执行` 由 `run.sh` 现场检测 CLI 后给出，缺什么写在 `hosts.json` 的 `notExecuted`。
- **Codex 是否跟随 `~/.agents/skills` 软链**：没有 `codex` CLI 就不猜，记 `未执行`。
- **DSH 的 `customSkillDirs`(300) 与 `bundled`(600)**：rank 250 的两侧（项目级 200、用户级 500）都实测了，这两档没有实测。
- **Windows 原生 shell**：脚本是 bash + 软链相关行为未覆盖（方案 §11-V4）。
- **`engines.dsh` 的 prerelease 语义**：`0.2.2-rc.5` 对 `>=0.2.0 <0.3.0` 在 semver 默认规则下不满足，`dsh plugin add` 实测照装（报警告不报错）；其他版本行为未核实。
- `dsh plugin add` 会报 `Issues with peer dependencies found`（`@deepseek-ai/dsh-skill`/`cordis` 由 profile 提供），不影响装载；这不是失败。

## CI

`.github/workflows/smoke.yml`：**手动触发（workflow_dispatch）+ 每日 nightly（schedule）**，
不在 `pull_request` 上跑，也不设为必需检查——它依赖"机器上真的装了某个版本的 dsh"，不适合挂在每个 PR 的路径上。
job 内装的是 `hosts.json` 里 pin 的那个 dsh 版本，装不上就是 job 红，不静默跳过。
