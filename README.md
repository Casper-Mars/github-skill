<div align="center">

# github-skill

**让 agent 会用 GitHub 干活：读得准，写得像人。**

一份内容源，四个宿主共用：DSH · Claude Code · Codex · OpenClaw。

[![ci](https://github.com/Casper-Mars/github-skill/actions/workflows/ci.yml/badge.svg)](https://github.com/Casper-Mars/github-skill/actions/workflows/ci.yml)
[![dsh](https://img.shields.io/badge/dsh-%3E%3D0.2.0%20%3C0.3.0-4B6EF5)](./packages/dsh-skill-github/package.json)
[![hosts](https://img.shields.io/badge/hosts-4%20(1%20verified)-blue)](./docs/compat-matrix.md)
[![license](https://img.shields.io/badge/license-Apache--2.0-blue)](./LICENSE)

</div>

---

## 这是什么

不是 GitHub API 的封装，也不是又一个 MCP server。它是一份**写给 agent 的 GitHub 作业规程**：什么时候读、读哪个文件、写出去的话怎么才像人说的。

- **一份内容源**：技能正文只在 `skills/github/` 一处，四个宿主靠各自的清单加载同一份，不复制。
- **读靠事实**：四只只读脚本把仓库、PR、评审线程变成一行 JSON；agent 不靠印象下结论。
- **写靠显式命令**：任何写操作（建 PR、评论、关单、发版）都不进脚本，作为命令行露在对话里，由人在宿主审批里确认后才执行。
- **文案有自检**：涉及回复与评论的文字，发出去之前过九条自检，措辞规则按「维护者 / 贡献者」两种身份分开。

## 为什么用它

| 裸 agent + `gh` | 装 github-skill |
|------------------|-----------------|
| 每次都要临时教它 `gh` 怎么用 | 六类读任务各有命令与字段口径；退出码 `0/4/10/11/12/20/21/30` 逐码有处置 |
| 凭 diff 猜 PR 状态 | `pr-context.sh` 给出 `mergeable`、checks、改动面，并点明「可合并」与「CI 通过」是两件事 |
| 写出来的评论一眼是模型 | 九条自检 + 四类结构病征（讲明摆着的道理、整齐收尾、泛指、假对比）+ 身份参数表 |
| 分不清该用维护者还是贡献者口气 | 先定身份，再决定承诺强度、否定方式与能不能拍板 |
| 写操作拦不住、也回滚不了 | 写操作只在 reference 里以显式命令出现，逐类给回滚 |
| 送出去的话没有一致的调子 | 一份共用措辞规则，四类会被人看到的文案都走它 |

## 六个读任务

| 任务 | 脚本 | 参考 |
|------|------|------|
| 摸仓库底：默认分支、可见性、权限、labels、未决数量 | `scripts/repo-context.sh` | `references/repo-context.md` |
| 看单个 PR：状态、合并性、改动面、评审与检查 | `scripts/pr-context.sh` | `references/pr-context.md` |
| 跟进评审会话：哪些线程未解决、谁说了什么 | `scripts/review-threads.sh` | `references/review-threads.md` |
| 出评审意见：读 diff、找风险、写结论 | — | `references/code-review.md` |
| issue 分诊：去重、分类、打 label、指派 | — | `references/issue-triage.md` |
| 发版：定版本、写 changelog、打 tag、发 release | — | `references/release.md` |

四个脚本共用一套输出封套与 8 个闭合退出码，都只读、幂等。仓库解析三级：`--repo` → `GHSKILL_REPO` → 当前目录 git 远端。

## 三类写任务

写之前三步，顺序不能换：

1. **定身份** —— 对目标仓库有写权限且以项目名义说话 → 维护者；否则贡献者。分不清就按贡献者写。
2. **读共用规则** —— `references/voice-shared.md`。
3. **读一个写通道** —— 提案类看 `pr-authoring.md`，判定与回应类看 `comment-writing.md`。

写完之后：过九条自检，把全文连同自检结果一起交给宿主审批。

## 快速开始

前置：`bash`、`git`、`gh`（已登录，scope 含 `repo`、`read:org`）、`jq`。缺任何一件，`scripts/preflight.sh` 会给出对应退出码与处置。

```bash
# Claude Code
claude plugin install github-skill --marketplace Casper-Mars/github-skill

# Codex（软链到个人技能目录）
git clone --depth 1 https://github.com/Casper-Mars/github-skill.git ~/src/github-skill
mkdir -p ~/.agents/skills
ln -sfn ~/src/github-skill/skills/github ~/.agents/skills/github

# OpenClaw
openclaw plugins install git:github.com/Casper-Mars/github-skill

# DSH
dsh plugin --profile web add @casper-mars/dsh-skill-github
```

> DSH 的 npm 包尚未发布，上面那条命令目前拉不到真实包；当前可用本地 tgz 装进 profile，见 [DSH 安装](docs/install/dsh.md)。

各宿主的版本下限、装完形态、同名冲突与回滚见 `docs/install/`。

## 兼容性与验证状态

| 宿主 | 加载形态 | 装载验证 |
|------|----------|----------|
| DSH | npm 插件包（`dsh.bundle.patch` 激活 provider 层，rank 250） | 通过（隔离 `DSH_HOME` 实测） |
| Claude Code | `.claude-plugin/` 插件 | 未执行（缺 `claude` CLI） |
| Codex | `~/.agents/skills` 目录软链 | 未执行（缺 `codex` CLI） |
| OpenClaw | bundle（根 `plugin.json`） | 未执行（缺 `openclaw` CLI） |

「未执行」既不是通过也不是失败。逐项依据、命令形态与版本下限的核实情况见 [兼容矩阵](docs/compat-matrix.md)。

## 仓库结构

```
skills/github/             唯一内容源
├── SKILL.md               预检、分派表、失败处置表、边界
├── references/            11 份按任务的深度知识
├── scripts/               4 只只读采集脚本 + 共享封套库
└── assets/                静态资产
packages/dsh-skill-github/ DSH 插件包（provider + prepack）
plugin.json                Codex / OpenClaw 清单
.claude-plugin/            Claude Code 清单与 marketplace
tools/                     L1 内容规约、L2 清单 parity 校验
tests/                     L3 脚本场景矩阵、L4 装载冒烟
docs/                      install 四宿主安装 · compat-matrix 兼容矩阵
```

三道 CI 闸门都是阻断级：L1 内容规约、L2 清单 parity（含包内生成物的目录树哈希）、L3 脚本场景矩阵。

## 在本仓库工作

改内容、改脚本、跑校验之前，读 [AGENTS.md](./AGENTS.md)。

## License

[Apache-2.0](./LICENSE)
