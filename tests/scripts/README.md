# tests/scripts —— L3 脚本测试（stub gh 场景矩阵 + shellcheck）

判据：《github-skill 多宿主适配技术方案 v1.0》§8「L3 脚本测试」L3-1..L3-6 与 §5.1「脚本 CLI 契约」。
被测对象：`skills/github/scripts/` 下四条只读入口脚本（preflight / repo-context / pr-context / review-threads）。
**这里只「测」脚本，不改脚本**：入口脚本的契约由 §5.1 定，测试按契约断言，不按当前行为倒推。

## 怎么跑

```bash
pnpm run test:scripts            # 全量：L3-1 静态检查 + 29 个场景；全绿末行 L3 OK 29 scenarios
node tests/scripts/run.mts --list        # 只列场景：<id> <script> exit=<n>，末行列出覆盖到的退出码
node tests/scripts/run.mts --only=rate   # 只跑 id 含 "rate" 的场景（排障用；L3-1 照常跑，没有跳过开关）
node tests/scripts/run.mts --dump=x.jsonl  # 额外落每场景 {id, exit, stdout}，用于改脚本前后的行为等价比对
```

没有「静默跳过」这条路径：缺 shellcheck、缺 jq、场景跑不起来，一律按失败报。

## shellcheck 版本必须 pin（L3-1 的规则集随版本变）

判据是 `shellcheck --severity=warning` 全绿，而规则集会随版本变化（例：SC2337 是 0.12 新增，
同一条脚本在 0.11 下只有 1 条告警、0.12 下 2 条）。所以**本地与 CI 用同一个版本**：

| 项 | 值 |
|---|---|
| 版本 | 0.12.0 |
| 来源 | `https://github.com/koalaman/shellcheck/releases/download/v0.12.0/shellcheck-v0.12.0.linux.<arch>.tar.gz` |
| sha256（x86_64） | `11b3672390576d2dc9d7172d52d51a90f917100b07e0f840a1a96bcc6bc9294e` |
| sha256（aarch64） | `67c620344c90f87fe229844d537bc45499c9e6bb93efeb136d0ccf05b6f51aed` |

- 校验值取自 GitHub release asset 的 digest 字段，与下载后 `sha256sum` 实测一致。
- CI（`.github/workflows/ci.yml` 的 `l3-script-tests` job）按上表下载 + `sha256sum -c` + 断言
  `--version` 等于 pin 的版本，**不用 runner 自带版本**（否则规则集随 runner 升级而变）。
- 本地装法（**不要写 /usr/bin 或任何系统路径**，本仓库出过 `/usr/bin/gh` 被测试脚本覆盖的事故）：
  解到 `<workspace>/.agent-env/github-skill/bin/shellcheck`，跑测试前
  `export PATH=<该目录>:$PATH`；记录见 `<workspace>/.agent-env/github-skill/env.md`。

## 结构

| 路径 | 作用 |
|---|---|
| `run.mts` | harness：L3-1..L3-6 断言与场景表 |
| `stub/gh` | 假 `gh`：按 `GS_STUB_DIR` 里的响应文件回放，记录 argv；不联网、不碰系统路径 |
| `fixtures/` | 静态响应（`--include` 全文：状态行 + 响应头 + body），REST 与 GraphQL 各若干 |

### stub 协议

- `GS_STUB_DIR`：响应文件目录。缺文件即 exit 90 并报错 —— 缺响应绝不当成「成功」。
- `GS_STUB_ARGV_LOG`：每次调用追加一条记录，参数用 \037 分隔、记录用 \036 结尾
  （GraphQL 文档体里带换行，不能按行分隔）。
- 响应文件名：`gh-version`、`auth-status`、`api-rest`、`api-graphql`（第 n 次调用可用
  `api-graphql.<n>` 覆盖，用于分页场景）；可选侧车 `<base>.err` / `<base>.code`。
- 「gh 缺失」场景不改系统文件：harness 按 `PATH` 逐目录建符号链接农场、剔除 `gh` 后当 PATH 用。
- harness 有安全闸：`command -v gh` 必须解析到 `tests/scripts/stub/gh`，否则整轮拒绝跑（防止打真网络）。

### L3-6 只读判定口径

按「子命令 + 端点 + 文档体」判，**不按 argv 字面判 POST**：

- `gh api graphql -f query=…` 是 HTTP POST 但语义只读；只有文档体里出现 mutation / subscription 才算写；
- REST 端点出现 `-X POST|PATCH|PUT|DELETE` 或 `-f/-F` 字段算写路径；
- 只放行 `--version`、`auth status`、`api`；**未知子命令按失败处理**（fail closed），
  所以脚本里多写一行 `gh pr merge` 会被立刻抓住。

## 取舍：_lib.sh 不作为 shellcheck 独立输入（已知缺口，写在这里而不是 PR 里）

四条入口脚本用 `-x` 跑（会跟随 `# shellcheck source=_lib.sh`），但 **_lib.sh 本身不当独立输入**。
原因：_lib.sh 是内部库，被单独分析时，GS_REPO_SOURCE / GS_OWNER / GS_REPO_NAME 这类
「在库里赋值、只在调用方读取」的变量会被误报成未使用（SC2034）——要消掉只能加文件级
`# shellcheck disable=SC2034`，那是把规则关掉，不是修好。

替代保障（不靠「以后再说」）：

1. `-x` 让 shellcheck 在**入口脚本的上下文里**解析库，参数与引用错误会在跟随阶段暴露；
2. 29 个场景把库的对外行为全覆盖了一遍（封套、截断、超时判定、失败转码、仓库解析三级、分页、摘要截断），
   库退化会先在场景矩阵里红，而不是只等静态检查；
3. 库当前的告警清单已登记在 PR #7 的「未覆盖项 B」（0.12.0 实测：第 81 行 SC2034 GS_ERR_FILE、
   第 157 行 SC2209、第 563 行 SC2034 from_git、第 569 行 SC2209、第 590/595/596 行 SC2034）。

要真正把库纳入静态门槛，需要脚本负责人决定二选一：删掉两个死变量 + 给三个跨脚本变量加
`# shellcheck disable=SC2034`（文件级豁免，需写理由），或把「入口侧断言」替代库内断言；
这属于 `skills/github/scripts/` 的所有权范围，测试侧不自行改。

## 已知限制

- **超时/断网路径没有场景**：要 stub 在 GHSKILL_TIMEOUT 内挂住，矩阵会变慢且易 flaky，本卡未纳入。
  §6.3「沙箱断网 → 超时降级」这条失败路径目前只有代码实现，没有 L3 断言。
- **CI 的网络依赖仅限装 shellcheck**（按 pin 的 URL 下载并校验 sha256）；被测脚本矩阵本身零网络。
- 场景矩阵的响应全部来自 `fixtures/`，**不含任何真实 token / 真实凭据**；stub 里的账号名、编号、sha 都是假的。
