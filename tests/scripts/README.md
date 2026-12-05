# tests/scripts —— L3 脚本测试（自检 + shellcheck + stub gh 场景矩阵）

判据：《github-skill 多宿主适配技术方案 v1.0》§8「L3 脚本测试」L3-1..L3-6 与 §5.1「脚本 CLI 契约」。
被测对象：`skills/github/scripts/` 下四条只读入口脚本（preflight / repo-context / pr-context / review-threads）与其内部库 `_lib.sh`。
**这里只「测」脚本，不改脚本**：契约由 §5.1 定，测试按契约断言，不按当前实现倒推。

## 结构

| 路径 | 作用 |
|---|---|
| `run.mts` | **机制**：环境隔离（含 runner 自己的 git 调用）、stub 驱动、场景断言、6 项自检、shellcheck 驱动、报告 |
| `scenarios.mts` | **数据**：§5.1 契约常量（逐脚本退出码矩阵、码表）、39 个场景、`SHELLCHECK_PIN` 单一真源 |
| `stub/gh` | 假 `gh`：按 `GS_STUB_DIR` 回放响应、记录 argv；不联网、不碰系统路径 |
| `fixtures/` | 静态响应（`--include` 全文：状态行 + 响应头 + body） |
| `skills/github/scripts/.shellcheck-allowlist` | `_lib.sh` 的 shellcheck 豁免清单（在库旁边，逐条登记码 + 符号 + 原因） |

## 怎么跑

```bash
pnpm run test:scripts                      # 全量：6 项自检 + L3-1 + 39 个场景；全绿末行 L3 OK 39 scenarios
node tests/scripts/run.mts --list          # 列场景：<id> <script> exit=<n>，并按脚本列出「契约码 vs 场景码」
node tests/scripts/run.mts --only=rate     # 只跑 id 含 rate 的场景（自检与 L3-1 照常跑，没有跳过开关）
node tests/scripts/run.mts --dump=x.jsonl  # 落每场景 {id, exit, stdout}，用于改脚本前后行为等价比对
node tests/scripts/run.mts --print-shellcheck-pin  # 打印 shellcheck pin（CI 从这里读，避免三处各写一份）
```

没有「静默跳过」：缺 shellcheck、缺 jq、场景跑不起来、找不回响应文件，一律按失败报。

## 自检（测试自己的测试）

| 自检项 | 判据 | 评审反例（改前都会「全绿」） |
|---|---|---|
| `selfcheck-matrix` | 场景表 = §5.1 逐脚本退出码矩阵；场景条数 = `EXPECTED_SCENARIO_COUNT`；id 不重复；不出现契约表外的脚本/码 | 把 `review-threads.sh` 的 `gs_fail 20` 改成 21、或删掉一个场景，仍全绿 |
| `selfcheck-classifier` | L3-6 只读分类器的 17 条正例/反例（`-X POST`、`-f` 字段、graphql mutation/subscription、`auth token`、缺文档体…） | 把 `classifyInvocation` 改成恒真，仍全绿 |
| `selfcheck-shellcheck-pin` | 本地 shellcheck 版本 == `SHELLCHECK_PIN.version` | 换个 shellcheck 版本后判据漂移 |
| `selfcheck-env-isolation` | 父进程注入 `GIT_DIR` / `GIT_WORK_TREE` / `HOME` 后，「非 git 目录」**场景子进程**的结果不变 | `GIT_DIR=<别的仓库>` 时该场景从 4 变 20（假红） |
| `selfcheck-git-env-isolation` | 把 `process.env` 真的污染成 `GIT_DIR` / `GIT_WORK_TREE` 指向临时根之外，再走一遍「git 仓库 cwd」场景：要求场景仍成功、且临时根之外不出现任何新文件 —— 守的是 **runner 自己**的 `git init` / `git remote add`（它们也必须用清理后的 env，不能继承父进程） | runner 的 git 调用不传 env 时，会把 fixture 建到 `GIT_DIR` 指定的外部路径（等于往别人的 .git 里写仓库），同时该场景从 0 变 4 |
| `stub-guard` | PATH 上的 `gh` 必须解析到 `tests/scripts/stub/gh` | 编译出的替身没压住真实 gh → 打真网络 |

## L3-1 静态检查：三处范围，库不是「不分析」

1. **四条入口脚本**：`shellcheck -x --severity=warning`，必须零输出（`-x` 跟随 `# shellcheck source=_lib.sh`）。
2. **`_lib.sh` 作为独立输入**：`shellcheck -f json --severity=warning`，**除登记项外一律判红**——
   库里注入一个 SC1102 / 新死变量，套件立刻红（这条是 24KB 库真正被静态门槛覆盖的唯一方式：`-x` 只解析被 source 的文件，
   不会报告库体内的告警，单靠 `-x` 等于零覆盖）。
3. **`tests/scripts/stub/gh`**：同一口径，测试代码自己也过 lint。

### `.shellcheck-allowlist`（库旁边的显式豁免）

`_lib.sh` 里「在库里赋值、只在入口脚本读取」的变量（GS_REPO_SOURCE / GS_OWNER / GS_REPO_NAME）单独分析时会被 SC2034 误报；
要消掉只能加文件级 `# shellcheck disable`（等于关规则）。所以改成**逐条登记**：

```text
格式：<SC 码> <符号> <原因>
```

- 只有登记的「码 + 符号 + **行号**」精确命中才不判红；库里出现任何**新增**静态问题（别的码、同码的新符号，或**同一符号在别的位置**）一律红 —— 免的是「这个位置的这个符号」，不是把这些符号名变成永久免检词；
- 登记项一旦不再精确命中（库被修好了、或行号变了），`selfcheck-allowlist` 会红，逼着更新/删干净，防止豁免腐烂；
- 现有 7 条里有 2 条是**真债**（`GS_ERR_FILE`、`from_git` 是死变量）与 2 条引用写法（SC2209）：修它们属
  `skills/github/scripts/` 的所有权范围，测试侧只登记、不改脚本。

## shellcheck 版本必须 pin（L3-1 的规则集随版本变）

判据是 `shellcheck --severity=warning` 全绿，而规则集会随版本变化（例：SC2337 是 0.12 新增；同一条脚本在 0.11 下 1 条告警、0.12 下 2 条）。
**单一真源**是 `scenarios.mts` 的 `SHELLCHECK_PIN`（版本 + x86_64 / aarch64 的 sha256，取自 GitHub release asset 的 digest 字段，实测一致）：

- CI：`node tests/scripts/run.mts --print-shellcheck-pin` 读出来写进 `$GITHUB_ENV`，再按版本 + 架构下载、`sha256sum -c`、断言 `--version`；不用 runner 自带版本。
- 本地：`node tests/scripts/run.mts --print-shellcheck-pin` 取版本，把官方静态二进制解到
  `<workspace>/.agent-env/github-skill/bin/shellcheck`（**不要写 /usr/bin 或任何系统路径**，本仓库出过 `/usr/bin/gh` 被测试脚本覆盖的事故），
  跑测试前 `export PATH=<该目录>:$PATH`；记录见 `<workspace>/.agent-env/github-skill/env.md`。
- `selfcheck-shellcheck-pin` 会把「本地版本 ≠ pin」判红，避免本地绿、CI 红（或反过来）。

## stub 协议

- `GS_STUB_DIR`：响应文件目录。缺文件即 exit 90 并报错 —— 缺响应绝不当成「成功」。
- `GS_STUB_ARGV_LOG`：每次调用追加一条记录，参数用 \037 分隔、记录用 \036 结尾（GraphQL 文档体带换行，不能按行分）。
- 响应文件名：`gh-version`、`auth-status`、`api-rest`、`api-graphql`（第 n 次调用可用 `api-graphql.<n>` 覆盖，用于分页场景）；
  可选侧车 `<base>.err` / `<base>.code`。
- 「gh 缺失」场景不改系统文件：runner 按 `PATH` 逐目录建符号链接农场、剔除 `gh` 后当 PATH 用。
- 环境隔离（两处都要）：① **场景子进程**——runner 会清掉 `GIT_*` / `GHSKILL_*` / `GH_*` / `XDG_*` 等宿主变量，并把 `HOME` 指到本次运行的临时目录；② **runner 自己的外部命令**——构造 fixture 的 `git init` / `git remote add` 也显式传同一份清理后的 env（保留 PATH），不继承父进程，否则父进程的 `GIT_DIR` 会把仓库建到临时目录之外。两条分别由 `selfcheck-env-isolation` 与 `selfcheck-git-env-isolation` 守着。

## L3-6 只读判定口径

按「子命令 + 端点 + 文档体」判，**不按 argv 字面判 POST**：

- `gh api graphql -f query=…` 是 HTTP POST 但语义只读；只有文档体里出现 mutation / subscription 才算写；
- REST 端点出现 `-X POST|PATCH|PUT|DELETE`（含 `--method=`）或 `-f/-F` 字段算写路径；
- 只放行 `--version`、`auth status`、`api`；**未知子命令按失败处理**（fail closed），脚本里多写一行 `gh pr merge` 会被立刻抓住；
- 分类器自身的正例/反例由 `selfcheck-classifier` 守住（改恒真会红）。

## 已知限制

- **超时 / 断网路径没有场景**：要在 `GHSKILL_TIMEOUT` 内把 stub 挂住，矩阵会变慢且易 flaky，当前未纳入；
  §6.3「沙箱断网 → 超时降级」只有实现，没有 L3 断言（`_lib.sh` 的超时分支靠 L3-1 静态检查 + 代码评审兜底，不靠场景）。
- **CI 的网络依赖仅限装 shellcheck**（按 pin 的 URL 下载并校验 sha256）；被测脚本矩阵本身零网络。
- 场景矩阵的响应全部来自 `fixtures/`，不含任何真实 token / 真实凭据；stub 里的账号名、编号、head sha 都是假的。
- `_lib.sh` 的 7 条豁免是既有债（见 `.shellcheck-allowlist`），不是「已认可的正确写法」。
- **只读分类器不拦 `gh api graphql -F query=@file` / `query=-`**：文档体经 `@文件` 或 stdin 传入时分类器看不到内容，按「非 mutation 字面量」判 ALLOW。触发条件：脚本改用 `-F query=@some.graphql`（`-F` 会读文件/stdin）而不是内联 `-f query='...'`。不拦的理由：四条脚本现在都用内联 `-f query=`，而收紧成「没有内联文档体就判写」会把合法的只读查询判成写操作（过度拦截），代价大于当前收益；真要用 `@file` 时先扩分类器并补正例/反例。

## 危险面

- `tests/scripts/stub/gh` 是测试替身：**禁止**安装 / 复制 / 软链到 `/usr/bin`、`/usr/local/bin` 等系统路径，
  也禁止把它放进会被别人继承的 PATH 前段（本仓库曾发生 `/usr/bin/gh` 被测试脚本覆盖的事故）。
- 测试不读任何真实凭据；`GH_TOKEN` / `GITHUB_TOKEN` 在 runner 里被显式清空。
