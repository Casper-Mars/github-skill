# AGENTS.md

面向**在本仓库工作的 agent**。人读的安装与使用说明见 [README.md](./README.md)。

## 1. 这个仓库是什么

一个 GitHub 技能的**内容源**，产物是「一份 Markdown 技能 + 四只只读脚本 + 四份宿主清单」，不是应用，也不是 MCP server。

- **唯一内容源**：技能正文只在 `skills/github/`。四个宿主不复制正文，各自只放清单与安装位置。
- **脚本只读**：`skills/github/scripts/` 下不得出现任何写操作的 `gh` 子命令。这是安全边界，不是风格偏好。
- **写操作显式化**：建 PR、评论、关单、发版一律写成 `references/` 里的完整命令行，在宿主审批里由人确认。
- **包内生成物不入 git**：`packages/dsh-skill-github/skills/` 与 `lib/` 由 prepack 与 tsc 产出，被 `.gitignore` 排除，CI 用目录树哈希比对。

## 2. 命令表

在仓库根目录执行。改动后必须重跑，不能引用历史结果。

| 命令 | 做什么 | 成功判据 |
|------|--------|----------|
| `node tools/lint-skill.mts` | L1 内容规约（frontmatter、体积、宿主绑定、引用完整性、脚本无写操作） | 输出 `L1 OK`、退出码 0 |
| `node packages/dsh-skill-github/scripts/prepack.mjs` | 造出 L2-6 要比对的生成物（tsc 编译 + 拷贝包内 `skills/`） | 退出码 0 |
| `node tools/check-parity.mts --require-generated` | L2 清单 parity（版本三元组、名字映射、键白名单、生成物哈希） | 输出 `L2 OK`、退出码 0 |
| `node tests/scripts/run.mts` | L3 脚本场景矩阵 + shellcheck + 自检 | 输出 `L3 OK`、退出码 0 |

`prepack` 必须在 `check-parity` 之前跑：严格模式下生成物不存在即失败，不是跳过。

`tests/scripts/run.mts` 需要 shellcheck，版本取自 `tests/scripts/scenarios.mts` 的 pin（当前 0.12.0，带 sha256 校验）。缺工具即失败，不 skip。

## 3. 目录职责

| 路径 | 性质 |
|------|------|
| `skills/github/SKILL.md` | 预检、分派表、失败处置表、边界。**不含待办、不含设计说明** |
| `skills/github/references/` | 按任务拆的深度知识，一层深、单文件 ≤300 行 |
| `skills/github/scripts/` | 只读采集，输出单行 JSON + 闭合退出码 |
| `plugin.json` / `.claude-plugin/` / `.agents/plugins/` | 宿主清单，版本三元组之一 |
| `packages/dsh-skill-github/` | DSH 插件包：provider 代码、bundle patch、prepack |
| `tools/` | L1 / L2 校验工具 |
| `tests/` | L3 脚本矩阵、L4 装载冒烟 |
| `docs/` | 安装文档与兼容矩阵，只写事实与验证状态 |

## 4. 硬规则（违反即返工）

1. **技能正文只有一处**。不在 `packages/` 或 `docs/` 里复制技能内容。
2. **frontmatter 只有 `name` 与 `description`**，`name` 必须等于目录名，`description` ≤155 字符（OpenClaw 最严）。
3. **`scripts/` 只读**。出现 `gh pr create` 这类写子命令即 L1-9 失败。
4. **引用只用相对技能根的路径**，前缀限定 `references/`、`scripts/`、`assets/`，且目标必须存在。
5. **不写宿主变量与绝对路径**（macOS / Linux 家目录绝对路径、DSH 的 `$DSH_HOME`、OpenClaw 的 `{baseDir}`、Claude 的宿主根变量）。
6. **待办不进文件**。`待补`、`未覆盖`、`下一步`这类清单写进 issue，不写进技能与文档。
7. **未验证就写未验证**。不得把「未执行」写成「应该可以」，也不得为让结果变绿改验收口径。
8. **版本三元组同步**：`plugin.json`、`.claude-plugin/plugin.json`、`packages/dsh-skill-github/package.json` 三处 `version` 必须相等。

## 5. 改哪里怎么改

| 想做什么 | 改哪里 | 别忘了 |
|----------|--------|--------|
| 改某类任务的判断规则 | 对应 `references/<task>.md` | 文件 ≤300 行、kebab-case |
| 新增一类任务 | 新建 `references/<task>.md` + `SKILL.md` 分派表加一行 | 分派表不加，就没人读得到 |
| 改措辞规则 | `references/voice-shared.md`（两身份共用）；只改差异才动身份文件 | 共用规则不重复到身份文件里 |
| 改采集脚本 | `skills/github/scripts/` | 只读；改完跑 L3，退出码与封套不能变 |
| 改宿主清单 | 根 `plugin.json`、`.claude-plugin/`、`.agents/plugins/` | 跑 `check-parity`，版本三元组要一致 |
| 改 DSH 插件包 | `packages/dsh-skill-github/` | 先 `prepack`，再 `check-parity --require-generated` |

## 6. 交付前检查清单

- [ ] L1 / L2 / L3 三道闸本地全绿，不是引用历史结果
- [ ] 新增或改动的 `references/` 在 `SKILL.md` 分派表里可达
- [ ] 没有把待办、设计辩护、进度记账写进任何文件或文档
- [ ] 写进文档的每条验证结论都有对应证据；没跑过的写着「未执行」
- [ ] `scripts/` 仍是只读，没有新增写子命令
