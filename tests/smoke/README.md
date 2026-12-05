# tests/smoke —— L4 四宿主装载冒烟

回答一个可证伪的问题：**装完之后，技能是否真的出现在宿主的技能目录里，并且正文能读出来**。
判据是方案 §8 L4、§11 V1/V2/V3/V5、§5.2、§5.3、§10 R7。

测的是「装 + 装载」，不是「技能内容好不好」——后者归 L1/L2（`tools/lint-skill.mts`、`tools/check-parity.mts`）。

**环境要求**：bash >= 4（用了关联数组；macOS 自带的 3.2 跑不了，先 `brew install bash`）、node、pnpm、git。
DSH 一段还需要 `dsh` CLI，版本必须等于 `hosts.json` 里的 pin。

## 结论取值只有三种

`通过` / `未执行` / `失败`。没有 CLI、没有 pin 过的版本、没有条件做的事，一律记 `未执行` 并写清缺什么；
**`未执行` 既不写成 `通过`，也不当成 `失败`**（脚本、CI workflow、本文档三处口径一致）。

本机（2026-12-05）实测：

| 宿主 | 结论 | 说明 |
|---|---|---|
| DSH | `通过` | 隔离 profile 里 `dsh plugin add` 本地 tgz，技能目录出现 `github ← npm-package`，正文 1371 字符；remove 后消失 |
| Claude Code | `未执行` | 缺 `claude` CLI（pin v2.1.292） |
| Codex | `未执行` | 缺 `codex` CLI（pin v0.95.0）；软链是否被跟随只能用 CLI 自己回答 |
| OpenClaw | `未执行` | 缺 `openclaw` CLI（公开下限未核实，无可 pin 版本） |

四行里只有一行是 `通过`，其余三行没有在本机跑过，因此不存在"全部宿主都验过"这种表述。

## 命令与退出码

```bash
bash tests/smoke/run.sh --host dsh                       # DSH 真宿主冒烟（可重复跑，幂等）
bash tests/smoke/run.sh --host all                       # 四宿主汇总：通过 / 未执行 逐行给
bash tests/smoke/selftest-guard.sh                       # 删除护栏自测：14 组判定，绕过值逐条给结论
bash tests/smoke/run.sh --check-root --root <dir>        # 只校验路径护栏，不跑不删
```

| 码 | 含义 | CI 里怎么算 |
|---|---|---|
| 0 | 本次请求的宿主全部 `通过` | job 成功 |
| 1 | `失败`：停在首个失败点，打印 `FAIL[<检查点>] 原因` | job 失败，摘要给首个失败点 |
| 2 | 至少一个宿主 `未执行`（缺 CLI / 版本与 pin 不符），且没有失败 | **job 成功**，摘要写明「未执行不是失败」 |
| 64 | 参数错误，或拒绝使用不合规的 SMOKE_ROOT（护栏） | job 失败 |

`--host dsh` 单独跑时全绿 → 0；把另外三家也纳入（`--host all`）→ 2，因为它们没有 CLI。
CI 默认只跑 `--host dsh`；即使手动选 `all` 也不会把 job 打成红（2 是"未执行"，不是"失败"）。

## DSH 冒烟逐检查点

```
PASS[dsh-toolchain]               dsh / pnpm / node 的实测版本，dsh 必须等于 pin
PASS[dsh-pack]                    pnpm pack 出 tgz（prepack 顺带跑 tsc + 拷 skills/）
PASS[dsh-profile-init]            profile smoke 先建出来（仅 base 组合包，尚未装包）
PASS[dsh-user-root-visible]       阳性对照：用户级技能根**确实被读到**（source=user-agents）
PASS[dsh-add]                     dsh plugin --profile smoke add → exit 0，profile 清单两处登记
PASS[dsh-dump]                    dsh --profile smoke --dump-config 出现 # == @casper-mars/dsh-skill-github
PASS[dsh-catalog]                 探针读 dsh 的 ctx.skills：github ← npm-package，正文非空
PASS[dsh-rank-package-vs-user]    同名用户级拷贝（rank 500，已被阳性对照证明可见）输给包（250）
PASS[dsh-rank-project-vs-package] 项目级 .agents/skills（rank 200）压过包（rank 250）
PASS[dsh-remove]                  remove → profile 清单与 dump-config 都不再有该层
PASS[dsh-remove-source]           包的贡献消失后，同名 github 只剩 user-agents 那一份
PASS[dsh-skill-gone]              连用户级那份也删掉 → 技能目录里不再有 github（要求 complete=true）
PASS[dsh-isolation]               真实 HOME / dsh 根 / agents 根的**递归快照**（路径+纳秒 mtime+size+inode）跑前跑后逐字节一致
```

一次真实输出（2026-12-05，节选；`run.sh --host dsh` 共 18 行）：

```
PASS[dsh-user-root-visible] 阳性对照：用户级 …/dsh/agents/skills 可见且能读出正文 —— github ← user-agents（正文 24 字符）
PASS[dsh-catalog] github ← npm-package（正文 1371 字符）path=…/profiles/smoke/node_modules/@casper-mars/dsh-skill-github/skills/github/SKILL.md
PASS[dsh-rank-package-vs-user] 包(250) 胜已证明可见的用户级(500)：github ← npm-package（正文 1371 字符）
PASS[dsh-rank-project-vs-package] 项目级 .agents/skills(200) 压过包(250)：github ← project-agents（正文 24 字符）
PASS[dsh-remove-source] 包的贡献消失，github 只剩用户级那份：github ← user-agents（正文 24 字符）
PASS[dsh-skill-gone] github 不在技能目录里（目录共 0 项：空，观测完整 complete=true）
PASS[dsh-isolation] 真实 HOME / dsh 根 / agents 根未被创建或改写（递归快照逐字节一致，共 5299 条，跳过 sessions/cache/logs/runtime/tmp）；DSH_HOME=… XDG_DATA_HOME=… DSH_AGENTS_HOME=…
结论[dsh] 通过 — tgz=casper-mars-dsh-skill-github-0.1.0.tgz；证据在 <SMOKE_ROOT>
SMOKE_RESULT dsh=通过
```

## 为什么需要一个探针插件（`dsh/`）

`dsh` 没有"列技能"的子命令（`dsh --help`、`dsh plugin --help` 都没有），`--dump-config` 只到组合层（plugin 行），
看不到技能目录。所以 `dsh/probe.mjs` 用 **dsh 自己的 `--patch` overlay** 插进 profile，读
**dsh 自己的 `ctx.skills`** 注册表，把结果打一行 `SMOKE_CATALOG {json}` 就退出。

- `dsh/probe.mjs`：只取值（name / source / description / path / bodyChars / complete），不判定；
- `dsh/catalog.mjs`：只判定（`--expect present|absent`、`--source`、`--path-prefix`、`--require-body`）；
  `absent` 分支额外要求 `complete === true`——provider 的 `list()` 抛错时 registry 会返回不完整观测，
  那时的空目录既可能是"技能没了"也可能是"根根本没读到"，这是全套唯一的负向断言，必须是强断言。
- `dsh/probe.patch.yml`：overlay 本体，排在各层最后，所以能看见 `add` 进去的包。

## 环境隔离（硬要求）与删除护栏

dsh 的状态全部落在 `SMOKE_ROOT` 内，三个环境变量的值由脚本自己写在它下面：

| 变量 | 值 | 作用 |
|---|---|---|
| `DSH_HOME` | `<SMOKE_ROOT>/dsh/home` | profile、插件、技能都装在这里 |
| `XDG_DATA_HOME` | `<SMOKE_ROOT>/dsh/xdg-data` | profile 内 pnpm 的 store 落这里（不写 `/root`、`/home`、`$HOME`） |
| `DSH_AGENTS_HOME` | `<SMOKE_ROOT>/dsh/agents` | DSH 的"用户级技能根"等价替换，替代真实 `~/.agents` |

**绝不触碰**：真实 `~/.dsh`、真实 `~/.agents/skills`、任何系统路径。这不是自说自话：脚本在 DSH 一段运行前后
各拍一张**递归**快照（每个后代条目的路径 + 纳秒 mtime + size + inode，见 `lib/home-snapshot.mjs`），
两张必须逐字节一致才输出 `PASS[dsh-isolation]`，否则 `FAIL` 并打印 diff。

覆盖边界（写清是因为它决定这条 PASS 能说明什么）：

- 快照对象：`$HOME/.dsh`、`$HOME/.agents`、调用方自己的 `$DSH_HOME`（含 `cordis.patch.yml`）、`$DSH_AGENTS_HOME`；
- 因为递归，**深层新增**（如 `~/.dsh/profiles/smoke/planted.json`）和**改写已存在文件**（如 `~/.dsh/cordis.patch.yml`）
  都会被抓到——这两条反例由 `selftest-guard.sh` 第 14 组现场验证；
- 跳过 `sessions` / `cache` / `logs` / `runtime` / `tmp`：那是并发会话自己的运行目录，会自然变化，不算我们写的；
- 不覆盖的：符号链接指向的树外内容、以及 `$HOME` 之外的非 dsh 配置路径。

用 `DSH_AGENTS_HOME` 而不是"假 HOME"：假 HOME 会把 corepack 的 pnpm 缓存路径也挪走（`$HOME/.cache/node/corepack`），
换目录后 pnpm 得重新下载，冒烟就不再只测这件事。`DSH_AGENTS_HOME` 是 dsh 自己认的用户级根覆盖，隔离效果相同、副作用更小。

**唯一的仓库内写入**：`pnpm install` 与 `pnpm pack` 在仓库里跑，会写 `packages/dsh-skill-github/lib/` 与
`packages/*/skills/`（prepack 的生成物，都在 `.gitignore` 里，`git status` 看不见）。除此之外所有写入都在 `SMOKE_ROOT` 内。

### 删除护栏（脚本会 `rm -rf` SMOKE_ROOT，所以它必须可证）

1. **先规范化再判**：`SMOKE_ROOT` 先过 `lib/resolve-path.mjs`——按段解析，中间段的符号链接会被解析、
   悬空目标也解析、链接后的 `..` 按 POSIX 顺序处理；之后所有判定与删除都只用这个规范化字符串。
2. **三层判据**（`lib/guard.sh`，run.sh 与 selftest 共用同一份）：
   - A 基本形状：绝对路径、不是 `/`、不是 `<repo>/..` 本身、不是仓库根、不是仓库根的祖先、不落在仓库内；
     `ALLOWED_PARENT` 解析不出来时 **fail-closed**（不是"放行一切"）；
   - B **与位置无关的内容判据**：目录里含 `.git`（别人的 worktree / clone），或非空又没有**合法** `.smoke-root` 标记，
     一律拒绝。这一条挡的是「兄弟目录里的别的卡 worktree」——位置白名单单独挡不住它，因为本仓所有 worktree 都是兄弟；
     标记必须**内容完全等于** `github-skill-smoke-root v1`（普通文件；符号链接不算）——光存在不算，否则 `touch` 一个空文件就能接管有内容的目录；
   - C 位置白名单：落在 `<repo>/..` 之下；或用合法标记认领。`--init-root` 的认领范围是显式白名单：
     只允许 `$PWD` / `$TMPDIR` / `$RUNNER_TEMP` 之下的空目录（或已有合法标记的目录），
     `/etc` `/usr` `/bin` `/sbin` `/var` `/opt` `/root` `/home` `/proc` `/sys` `/dev` `/boot` `/lib*` 前缀一律拒，
     真实 `$HOME` / `$DSH_HOME` / `$DSH_AGENTS_HOME` 里也拒。要认领仓库外的目录，先 `cd` 到它的父目录再跑。
3. **每个删除目标过同一个函数**：`--clean` 的删除、每次运行开头的清空、两个夹具目录，
   以及 `--expect-skill` 拼出来的技能目录，都走 `safe_rm_rf` → `guard_deletable`；
   写入目标（夹具新建）走同一个闸口，越界在写入前就被拒。
4. `--check-root` 只做判定并打印结论，**不建目录、不删目录**（`--init-root` 的创建动作在 check 之后才执行）。
5. `--expect-skill` 按宿主同款 kebab-case 文法校验（`^[a-z0-9]+(-[a-z0-9]+)*$`），`..` 这类值在参数阶段就被拒。

```bash
bash tests/smoke/selftest-guard.sh    # 16 组判定：绕过值逐条「旧实现进删除 / 现实现拒绝+原因」，
                                      # 拒绝后夹具文件完好性、--check-root 不创建目录、
                                      # ALLOWED_PARENT 为空的 fail-closed、隔离快照能抓深层改动、
                                      # 标记内容/符号链接规则、--init-root 认领范围
```

自测不写固定绝对路径、也不删别人的东西，普通 clone 与 git worktree 两种布局都要通过：

- 主夹具在 `mktemp -d` 出来的临时目录里（优先 `$RUNNER_TEMP`，其次 `$TMPDIR`，最后 `/tmp`）；
- 「兄弟目录」对照组（`[8][9]`）必须落在 `<repo>/..` 之下才有意义——那里也只用 `mktemp -d` 建一个唯一容器目录
  （`.ghskill-guard.XXXXXX`），退出时只删这个容器；`<repo>/..` 不可写时这两组置为"跳过"并在汇总里报出来，不冒充通过；
- 真实 `$HOME` 里不建也不删任何东西：用例只在"应当被创建"时才会出现 `$HOME/...`，真出现回归则用 `rmdir`（仅空目录）收尾，
  绝不对真实 HOME 用 `rm -rf`。

`SMOKE_ROOT` 默认 `<repo>/../.smoke/github-skill`（仓库外，`git status` 看不见），可 `--root` 或 `SMOKE_ROOT=` 覆盖；
仓库外的目录首次使用需要 `--init-root` 认领一次（只允许 `$PWD` / `$TMPDIR` / `$RUNNER_TEMP` 之下，
所以要认领某处目录，先 `cd` 到它的父目录再跑）。跑完默认保留（留作证据），加 `--clean` 删除。

## 版本 pin 与所需环境

单一真源是 `tests/smoke/hosts.json`；`run.sh` 与 CI workflow 都从它读，不在别处复制版本号。

| 宿主 | CLI | pin | 最低版本 | 需要什么 | 状态 |
|---|---|---|---|---|---|
| DSH | `dsh` | `0.2.2-rc.5` | `>=0.2.0` | bash >= 4 / node 24.22.3 / pnpm 11.7.0 / 可写的工作区目录 | 通过 |
| Claude Code | `claude` | `2.1.292` | `>=2.1.292` | `claude` CLI + 已登录账号 | 未执行 |
| Codex | `codex` | `0.95.0` | `>=0.95.0` | `codex` CLI | 未执行 |
| OpenClaw | `openclaw` | 无（未核实） | 未核实 | `openclaw` CLI | 未执行 |

DSH 版本判定规则：`dsh --version` 必须**等于** pin 才算通过；其他版本（含更高版本）记 `未执行` 并写明
"未在该版本验证"。这样做是为了不把别人的机器上的通过借过来用。

## 不覆盖（如实记录）

- **Claude Code / Codex / OpenClaw 的冒烟步骤没有实装**：本机没有这三个 CLI，写了也没条件跑；交付测不了的断言比不交付更坏。
  它们的 `未执行` 由 `run.sh` 现场检测 CLI 后给出，缺什么写在 `hosts.json` 的 `notExecuted`。
- **Codex 是否跟随 `~/.agents/skills` 软链**：没有 `codex` CLI 就不猜，记 `未执行`。
- **DSH 的 `customSkillDirs`(300) 与 `bundled`(600)**：rank 250 的两侧（项目级 200、用户级 500）都实测了，这两档没有实测。
- **Windows 原生 shell**：脚本是 bash + 软链相关行为未覆盖（方案 §11-V4）；**macOS 自带的 bash 3.2 不支持**（需 bash >= 4）。
- **`engines.dsh` 的 prerelease 语义**：`0.2.2-rc.5` 对 `>=0.2.0 <0.3.0` 在 semver 默认规则下不满足，`dsh plugin add` 实测照装（报警告不报错）；其他版本行为未核实。
- `dsh plugin add` 会报 `Issues with peer dependencies found`（`@deepseek-ai/dsh-skill`/`cordis` 由 profile 提供），不影响装载；这不是失败。

## CI

`.github/workflows/smoke.yml`：

- **现在只有手动触发（workflow_dispatch）真的会跑**；
- 文件里也配了 nightly（`schedule`，UTC 19:00），但 **GitHub 只对默认分支的 schedule 触发**——
  这个 workflow 目前落在 feature/任务分支上，**合入 main 之前 nightly 一次都不会跑**，合入之后才生效；
- 不在 `pull_request` 上跑，也不设为必需检查——它依赖"机器上真的装了 pin 版本的 dsh"，不适合挂在每个 PR 的路径上；
- job 里装的是 `hosts.json` 里 pin 的那个 dsh 版本，装不上就是 job 红，不静默跳过；
- 退出码 2（未执行）在 CI 里算**成功**，摘要里写明"未执行不是失败"；1 与 64 才是红。
