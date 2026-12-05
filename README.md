# github-skill

一份 GitHub 技能内容源，适配 DSH、Claude Code、Codex、OpenClaw 四个宿主。技能正文只有一份（`skills/github/`），四个宿主靠各自的清单与安装位置加载同一份内容。

## 安装

每个宿主一条可复制命令：

- [DSH](docs/install/dsh.md) —— npm 插件包（包尚未发布）
- [Claude Code](docs/install/claude-code.md) —— `.claude-plugin/` 插件
- [Codex](docs/install/codex.md) —— `~/.agents/skills` 目录软链
- [OpenClaw](docs/install/openclaw.md) —— bundle

四宿主的最低版本、技能加载路径、安装形态与当前验证状态汇总在 [兼容矩阵](docs/compat-matrix.md)。
