#!/usr/bin/env bash
# tests/smoke/run.sh —— L4 四宿主装载冒烟（可复跑、幂等、失败带首个失败点）
#
# 判据：方案 §8 L4、§11 V1/V2/V3/V5、§5.2、§5.3、§10 R7。需要 bash >= 4（关联数组）。
#
# 结论取值只有三种：通过 / 未执行 / 失败。没有 CLI、没有 pin 过的版本、没有条件做的宿主
# 一律记「未执行」并写清缺什么；「未执行」不写成「通过」，也不当成「失败」。
#
# 退出码（脚本、CI workflow、README 三处口径一致）：
#   0   本次请求的宿主全部「通过」
#   1   「失败」：立刻停在该检查点，打印 FAIL[<检查点>] 原因（首个失败点）
#   2   「未执行」：至少一个宿主缺 CLI / 版本与 pin 不符，且没有失败——不是失败
#   64  参数错误，或拒绝使用不合规的 SMOKE_ROOT（护栏）
#
# 删除护栏（数据安全）：本脚本每次运行会 rm -rf SMOKE_ROOT，所以
#   1. 先把 SMOKE_ROOT 规范化（lib/resolve-path.mjs：按段解析符号链接，含悬空目标与
#      链接后的 ..），判定与删除都只用这个规范化字符串；
#   2. 三层判据（lib/guard.sh）：基本形状 → 与位置无关的内容判据（含 .git 的目录、非空
#      又无 .smoke-root 标记的目录一律不许）→ 位置白名单（<repo>/.. 之下，或用标记认领）；
#   3. 每一处 rm -rf（开跑清空、--clean、夹具目录、--expect-skill 拼出的技能目录）都过同一个
#      guard_deletable，删的就是被校验过的那个字符串；夹具写入也走同一闸口。
#   护栏自测：tests/smoke/selftest-guard.sh（绕过值逐条给 拒绝 + 原因，不删任何东西）。
#
# 幂等：每次运行先删掉 SMOKE_ROOT 再原地重建，同一台机器连跑两次输出逐字节一致。
#
# 环境隔离（硬要求）：dsh 的状态全部落在 SMOKE_ROOT 内（DSH_HOME / XDG_DATA_HOME /
# DSH_AGENTS_HOME 三个环境变量都指进去），绝不写真实 ~/.dsh、真实 ~/.agents/skills 或任何
# 系统路径。证据是跑前跑后对真实 HOME、调用方 dsh 根与 agents 根做**递归**快照对比
# （lib/home-snapshot.mjs：路径 + 纳秒 mtime + size + inode），不一致就 FAIL 并打印 diff。
#
#   用法：
#     tests/smoke/run.sh --host dsh           # 只跑 DSH（CI 用手动触发）
#     tests/smoke/run.sh --host claude        # 没有 CLI 的宿主：报未执行 + 缺什么
#     tests/smoke/run.sh --host all           # 四宿主汇总（默认）
#     tests/smoke/run.sh --check-root --root <dir>              # 只判定路径护栏，不建不删
#     tests/smoke/run.sh --root <dir> --init-root --host dsh    # 认领一个仓库外的空目录当 SMOKE_ROOT
#     tests/smoke/run.sh --host dsh --clean   # 跑完删掉 SMOKE_ROOT

set -uo pipefail

if [ "${BASH_VERSINFO[0]:-0}" -lt 4 ]; then
  printf 'run.sh: 需要 bash >= 4（用到关联数组），当前是 %s。macOS 自带 bash 3.2 请先装新版（brew install bash）再跑。\n' \
    "${BASH_VERSION:-unknown}" >&2
  exit 64
fi

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
HOSTS_JSON="$REPO_ROOT/tests/smoke/hosts.json"
PROBE_PATCH="$REPO_ROOT/tests/smoke/dsh/probe.patch.yml"
CATALOG_TOOL="$REPO_ROOT/tests/smoke/dsh/catalog.mjs"
RESOLVE_TOOL="$REPO_ROOT/tests/smoke/lib/resolve-path.mjs"
SNAPSHOT_TOOL="$REPO_ROOT/tests/smoke/lib/home-snapshot.mjs"
MARKER_NAME='.smoke-root'
# 标记文件的唯一合法内容：光"存在"不算，否则 touch 一个空文件就能接管有内容的目录。
MARKER_CONTENT='github-skill-smoke-root v1'
DEFAULT_ROOT="$(dirname "$REPO_ROOT")/.smoke/github-skill"
HOST_ORDER=(dsh claude codex openclaw)
# SKILL_NAME 与 dsh 宿主侧同款文法（packages/dsh-skill-github/src/index.ts），
# --expect-skill 也按它校验：否则 '..' 这类值能拼出越界路径、还能让"技能不存在"以错误理由通过。
SKILL_NAME_RE='^[a-z0-9]+(-[a-z0-9]+)*$'

if [ -n "${SMOKE_ROOT:-}" ]; then ROOT_EXPLICIT=1; else SMOKE_ROOT=$DEFAULT_ROOT; ROOT_EXPLICIT=0; fi
# 调用方自己的 dsh/agents 根（本机 harness 的配置）：在导出隔离值之前记下来，
# 冒烟跑前跑后要证明它们没被碰过（"真实 HOME 没被写"不能只靠 $HOME 一个值）。
PARENT_DSH_HOME=${DSH_HOME:-}
PARENT_AGENTS_HOME=${DSH_AGENTS_HOME:-}
CLEAN=0
CHECK_ROOT=0
INIT_ROOT=0
REQUESTED=()
declare -A RESULT_STATUS=()
declare -A RESULT_DETAIL=()
CATALOG_LINE=""
GUARD_REASON=""
LAST_GUARDED_PATH=""
ROOT_VALIDATED=0

usage() {
  cat <<'EOF'
用法：tests/smoke/run.sh [选项]

  --host <dsh|claude|codex|openclaw|all>   要跑的宿主，可重复或逗号分隔；all = 四家（默认）
  --root <dir>      隔离目录（默认 <repo>/../.smoke/github-skill，也可用环境变量 SMOKE_ROOT）
  --init-root       认领仓库外的空目录当 SMOKE_ROOT（写 .smoke-root 标记；只认空目录/已有标记的目录）
  --check-root      只做路径护栏判定并打印结论，不建目录、不删目录
  --expect-skill <n>  断言技能名（kebab-case；默认取 tests/smoke/hosts.json 的 skill 字段）
  --clean           跑完删掉隔离目录（默认保留，留作证据）
  -h, --help        本帮助

退出码：0 全部通过｜1 失败（打印首个失败点）｜2 至少一个未执行（不是失败）｜64 参数错误或拒绝该 SMOKE_ROOT
EOF
}

die_usage() {
  printf 'run.sh: %s\n' "$*" >&2
  usage >&2
  exit 64
}

pass() { printf 'PASS[%s] %s\n' "$1" "$2"; }

# 首个失败点：立刻退出 1。证据留在 SMOKE_ROOT 里，日志路径写进原因里方便复跑者自己看。
fail() {
  local id=$1
  shift
  printf 'FAIL[%s] %s\n' "$id" "$*" >&2
  printf '结论：失败（首个失败点 %s）\n' "$id"
  exit 1
}

note_unexecuted() { # note_unexecuted <host> <reason>
  RESULT_STATUS[$1]=未执行
  RESULT_DETAIL[$1]=$2
  printf '未执行[%s] %s\n' "$1" "$2"
}

host_val() { # host_val <host> <key>... —— 从 hosts.json 读值（单一真源）
  node -e '
const [, file, host, ...keys] = process.argv
let value = require(file).hosts[host]
for (const key of keys) value = value == null ? undefined : value[key]
if (Array.isArray(value)) value = value.join("；")
process.stdout.write(value == null ? "" : String(value))
' "$HOSTS_JSON" "$@"
}

# ---------------------------------------------------------------------------
# 参数
# ---------------------------------------------------------------------------

while [ $# -gt 0 ]; do
  case "$1" in
    --host)
      [ $# -ge 2 ] || die_usage "--host 缺少值"
      IFS=',' read -r -a parts <<<"$2"
      for part in "${parts[@]}"; do
        [ -n "$part" ] || die_usage "--host 收到空值"
        case "$part" in
          all) REQUESTED+=(dsh claude codex openclaw) ;;
          dsh|claude|codex|openclaw) REQUESTED+=("$part") ;;
          *) die_usage "未知宿主 $part（只接受 dsh / claude / codex / openclaw / all）" ;;
        esac
      done
      shift 2
      ;;
    --root)
      [ $# -ge 2 ] || die_usage "--root 缺少值"
      SMOKE_ROOT=$2
      ROOT_EXPLICIT=1
      shift 2
      ;;
    --init-root) INIT_ROOT=1; shift ;;
    --check-root) CHECK_ROOT=1; shift ;;
    --expect-skill)
      [ $# -ge 2 ] || die_usage "--expect-skill 缺少值"
      EXPECT_SKILL=$2
      shift 2
      ;;
    --clean) CLEAN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die_usage "未知参数 $1" ;;
  esac
done

[ ${#REQUESTED[@]} -gt 0 ] || REQUESTED=(dsh claude codex openclaw)
EXPECT_SKILL=${EXPECT_SKILL:-$(node -e 'process.stdout.write(require(process.argv[1]).skill)' "$HOSTS_JSON")}
PACKAGE_NAME=$(node -e 'process.stdout.write(require(process.argv[1]).package)' "$HOSTS_JSON")

command -v node >/dev/null 2>&1 || fail env "缺 node：本脚本的 hosts.json 读取、路径规范化与断言都靠它"

case "$SMOKE_ROOT" in
  /*) ;;
  *) die_usage "--root / SMOKE_ROOT 必须是绝对路径（收到 $SMOKE_ROOT）" ;;
esac
if ! grep -Eq -- "$SKILL_NAME_RE" <<<"$EXPECT_SKILL"; then
  die_usage "--expect-skill 必须是 kebab-case（与宿主 SkillRegistry 的 SKILL_NAME 同文法 ^[a-z0-9]+(-[a-z0-9]+)*$）：收到 '$EXPECT_SKILL'"
fi

# ---------------------------------------------------------------------------
# 删除护栏（判定逻辑在 lib/guard.sh，本脚本只负责"判定通过后怎么用"）
# ---------------------------------------------------------------------------

. "$REPO_ROOT/tests/smoke/lib/guard.sh"

resolve_path() { node "$RESOLVE_TOOL" "$1"; }

ALLOWED_PARENT=$(resolve_path "$REPO_ROOT/..")
# ALLOWED_PARENT 为空/相对时，guard.sh 里的包含关系会退化成"匹配一切"——这里先挡死。
if [ -z "$ALLOWED_PARENT" ] || [ "${ALLOWED_PARENT:0:1}" != '/' ]; then
  die_usage "内部错误：$REPO_ROOT/.. 解析成 '$ALLOWED_PARENT'，护栏无法判定，拒绝运行"
fi

guard_smoke_root() {
  local normalized
  normalized=$(resolve_path "$SMOKE_ROOT") || die_usage "路径解析失败：$SMOKE_ROOT"
  SMOKE_ROOT=$normalized
  guard_smoke_root_ok "$SMOKE_ROOT" || die_usage "拒绝使用 SMOKE_ROOT=$SMOKE_ROOT：$GUARD_REASON"
  ROOT_VALIDATED=1
}

# 认领：判定在 guard_smoke_root 里已经过了（INIT_ROOT=1 只影响判定），这里才真的建目录 + 写标记。
# --check-root 走不到这里，所以"只判定不创建"成立。
bootstrap_root_marker() {
  if guard_marker_ok "$SMOKE_ROOT"; then
    return 0
  fi
  mkdir -p "$SMOKE_ROOT" || fail env "建不出 $SMOKE_ROOT"
  write_root_marker
}

write_root_marker() {
  # 只写这一行：护栏按"内容完全相等"判定，多余的行会让它变成非法标记。
  printf '%s\n' "$MARKER_CONTENT" >"$SMOKE_ROOT/$MARKER_NAME"
}

safe_rm_rf() { # safe_rm_rf <path> <用途>
  local purpose=$2
  guard_deletable "$1" || fail guard-delete "拒绝删除（$purpose）：$1 → $GUARD_REASON"
  rm -rf -- "$LAST_GUARDED_PATH"
}

require_writable() { # require_writable <path> <用途> —— 写入目标同样不许越界
  guard_deletable "$1" || fail guard-write "拒绝写入（$2）：$1 → $GUARD_REASON"
}

wipe_smoke_root() {
  guard_deletable "$SMOKE_ROOT" || fail guard-delete "拒绝删除 SMOKE_ROOT：$GUARD_REASON"
  rm -rf -- "$LAST_GUARDED_PATH"
}

# ---------------------------------------------------------------------------
# DSH：装 → 看见技能 → rank 实测 → 卸 → 技能消失
# ---------------------------------------------------------------------------

catalog_assert() { # catalog_assert <check-id> <probe-out> <catalog.mjs 参数...>
  local id=$1
  local file=$2
  shift 2
  local message
  if message=$(node "$CATALOG_TOOL" --file "$file" "$@" 2>&1); then
    CATALOG_LINE=$message
    return 0
  fi
  fail "$id" "$message"
}

probe() { # probe <cwd> <name> —— boot dsh profile 跑探针，输出落 artifacts/probe-<name>.txt
  local cwd=$1
  local label=$2
  local out="$ARTIFACTS/probe-$label.txt"
  local rc=0
  ( cd "$cwd" && timeout 120 dsh --profile smoke --patch "$PROBE_PATCH" ) >"$out" 2>"$out.err" || rc=$?
  [ "$rc" -eq 0 ] || fail "dsh-probe-$label" "探针退出码 $rc（cwd=$cwd，日志 $out.err）"
  grep -q '^SMOKE_CATALOG ' "$out" || fail "dsh-probe-$label" "探针没有输出 SMOKE_CATALOG 行（日志 $out）"
  PROBE_OUT=$out
}

write_fixture_skill() { # write_fixture_skill <dir> <name> <description>
  require_writable "$1" '夹具目录'
  mkdir -p "$1"
  {
    printf -- '---\n'
    printf 'name: %s\n' "$2"
    printf 'description: %s\n' "$3"
    printf -- '---\n\n'
    printf '冒烟夹具正文：%s\n' "$3"
  } >"$1/SKILL.md"
}

real_home_snapshot() { # 真实 HOME / 调用方 dsh 根 / agents 根的递归快照（不创建任何东西）
  local targets=(
    "$HOME/.dsh"
    "$HOME/.agents"
  )
  if [ -n "$PARENT_DSH_HOME" ]; then
    targets+=("$PARENT_DSH_HOME" "$PARENT_DSH_HOME/cordis.patch.yml")
  fi
  if [ -n "$PARENT_AGENTS_HOME" ]; then
    targets+=("$PARENT_AGENTS_HOME")
  fi
  local unique=() path seen
  for path in "${targets[@]}"; do
    seen=0
    for existing in "${unique[@]:-}"; do
      [ "$existing" = "$path" ] && seen=1
    done
    [ "$seen" -eq 0 ] && unique+=("$path")
  done
  # sessions / cache / logs / runtime / tmp 是并发会话自己的运行目录，会自然变化；
  # 跳过它们才能把"我们有没有写"这件事看清（覆盖边界写在 README）。
  node "$SNAPSHOT_TOOL" --skip sessions --skip cache --skip logs --skip runtime --skip tmp \
    "${unique[@]}"
}

run_dsh() {
  local pin min
  pin=$(host_val dsh pin)
  min=$(host_val dsh minVersion)

  if ! command -v dsh >/dev/null 2>&1; then
    note_unexecuted dsh "缺 dsh CLI（pin $pin）：构建 tgz / dsh plugin add / 探针读技能目录全都没有条件做"
    return
  fi
  local version
  version=$(dsh --version 2>/dev/null | head -1 | tr -d '[:space:]')
  if [ "$version" != "$pin" ]; then
    note_unexecuted dsh "本机 dsh $version ≠ pin $pin：只在 pin 过的版本上算通过，其他版本如实记未执行（下限 $min）"
    return
  fi

  command -v pnpm >/dev/null 2>&1 || fail dsh-toolchain "缺 pnpm（pin 11.7.0），构建 tgz 需要它"
  pass dsh-toolchain "dsh $version / pnpm $(pnpm --version) / node $(node --version)"

  local dsh_home="$SMOKE_ROOT/dsh/home"
  local xdg_data="$SMOKE_ROOT/dsh/xdg-data"
  local agents_home="$SMOKE_ROOT/dsh/agents"
  local isolated
  for isolated in "$dsh_home" "$xdg_data" "$agents_home"; do
    require_writable "$isolated" '隔离状态目录'
  done
  export DSH_HOME="$dsh_home"
  export XDG_DATA_HOME="$xdg_data"
  export DSH_AGENTS_HOME="$agents_home"
  ARTIFACTS="$SMOKE_ROOT/artifacts"
  mkdir -p "$ARTIFACTS" "$SMOKE_ROOT/cwd"
  # 探针 cwd 不能在 git 仓库里：否则项目级 .dsh/skills 与 .agents/skills 会串进技能目录，
  # 结论就不只反映「装包」这一件事了。
  if command -v git >/dev/null 2>&1; then
    local toplevel
    if toplevel=$(git -C "$SMOKE_ROOT/cwd" rev-parse --show-toplevel 2>/dev/null); then
      fail isolation "探针 cwd 落在 git 仓库 $toplevel 内：项目级技能根会串进来，换 SMOKE_ROOT"
    fi
  fi
  # 隔离证据的"跑前"快照：跑完再拍一张，逐字节一致才证明真实 HOME 没被创建/改写。
  local home_before
  home_before=$(real_home_snapshot)

  # --- 构建 tgz（prepack：tsc + 拷 skills/） ------
  # 注意：这两步在 $REPO_ROOT 里跑，会写包内 lib/ 与 skills/（都在 .gitignore 里），
  # 这是唯一落在 SMOKE_ROOT 之外的写入，README 的"隔离"一节写明。
  local rc=0
  ( cd "$REPO_ROOT" && pnpm install --frozen-lockfile --store-dir "$SMOKE_ROOT/pnpm-store" ) \
    >"$ARTIFACTS/pnpm-install.log" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail dsh-pack "pnpm install 退出码 $rc（日志 $ARTIFACTS/pnpm-install.log）"
  rc=0
  ( cd "$REPO_ROOT" && pnpm --filter "$PACKAGE_NAME" pack --pack-destination "$ARTIFACTS" ) \
    >"$ARTIFACTS/pnpm-pack.log" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail dsh-pack "pnpm pack 退出码 $rc（prepack 的 tsc / skills 拷贝，日志 $ARTIFACTS/pnpm-pack.log）"
  local tgz
  tgz=$(find "$ARTIFACTS" -maxdepth 1 -name '*.tgz' -type f | sort | head -1)
  [ -n "$tgz" ] || fail dsh-pack "pack 之后 $ARTIFACTS 下没有 tgz"
  pass dsh-pack "tgz=$(basename "$tgz")"

  # --- profile 初始化：只建 profile（仅 base 组合包），还不装包 --------
  # 阳性对照要在「没装包」的状态下 boot 一次，所以 profile 必须先存在。
  # version-exemptions 是 dsh 自己的 profile 初始化入口（不会装任何东西）。
  rc=0
  dsh plugin --profile smoke version-exemptions >"$ARTIFACTS/dsh-profile-init.log" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail dsh-profile-init "dsh plugin --profile smoke version-exemptions 退出码 $rc（初始化 profile 失败，日志 $ARTIFACTS/dsh-profile-init.log）"
  pass dsh-profile-init "profile smoke 已初始化（仅 base 组合包，尚未装 $PACKAGE_NAME）"

  # --- 阳性对照：先证明「用户级技能根确实被读到」 -----------------------
  # 不做这一步就区分不了后面「包赢了」与「用户级那份根本没被读到」。
  local user_skill="$DSH_AGENTS_HOME/skills/$EXPECT_SKILL"
  write_fixture_skill "$user_skill" "$EXPECT_SKILL" "用户级同名拷贝（rank 500）"
  probe "$SMOKE_ROOT/cwd" user-only
  catalog_assert dsh-user-root-visible "$PROBE_OUT" --skill "$EXPECT_SKILL" --expect present \
    --source user-agents --path-prefix "$DSH_AGENTS_HOME/skills" --require-body
  pass dsh-user-root-visible "阳性对照：用户级 $DSH_AGENTS_HOME/skills 可见且能读出正文 —— $CATALOG_LINE"
  safe_rm_rf "$user_skill" '阳性对照的用户级夹具'

  # --- add ---------------------------------------------------------------
  rc=0
  dsh plugin --profile smoke add "$tgz" >"$ARTIFACTS/dsh-add.log" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail dsh-add "dsh plugin --profile smoke add 退出码 $rc（日志 $ARTIFACTS/dsh-add.log）"
  local profile_json="$DSH_HOME/profiles/smoke/package.json"
  [ -f "$profile_json" ] || fail dsh-add "没有 profile 清单 $profile_json"
  node -e '
const [, file, name] = process.argv
const manifest = require(file)
const declared = manifest.dependencies !== undefined && manifest.dependencies[name] !== undefined
const bundled = (manifest.dsh?.profile?.bundles ?? []).includes(name)
if (!declared || !bundled) {
  process.stderr.write("dependencies=" + JSON.stringify(manifest.dependencies ?? {}) +
    " bundles=" + JSON.stringify(manifest.dsh?.profile?.bundles ?? []) + "\n")
  process.exit(1)
}
' "$profile_json" "$PACKAGE_NAME" \
    || fail dsh-add "profile 清单没有同时登记 $PACKAGE_NAME：dependencies 与 dsh.profile.bundles 两处都要有（日志 $profile_json）"
  pass dsh-add "profile 清单登记 $PACKAGE_NAME：dependencies + dsh.profile.bundles"

  # --- dump-config：dsh 自己的组合层 --------------------------------------
  rc=0
  dsh --profile smoke --dump-config >"$ARTIFACTS/dump-config.txt" 2>"$ARTIFACTS/dump-config.err" || rc=$?
  [ "$rc" -eq 0 ] || fail dsh-dump "dsh --profile smoke --dump-config 退出码 $rc（日志 $ARTIFACTS/dump-config.err）"
  grep -qxF "# == $PACKAGE_NAME" "$ARTIFACTS/dump-config.txt" \
    || fail dsh-dump "dump-config 里没有 $PACKAGE_NAME 这一层（见 $ARTIFACTS/dump-config.txt）"
  grep -qxF -- "- id: github-skill" "$ARTIFACTS/dump-config.txt" \
    || fail dsh-dump "dump-config 里没有 github-skill 条目（cordis.patch.yml 的 bundle 层没生效）"
  pass dsh-dump "dump-config 出现组合层 # == $PACKAGE_NAME（id: github-skill，inject: skills）"

  # --- 探针：装完之后技能目录里有没有 github（此时用户级夹具已删，只有包）---
  probe "$SMOKE_ROOT/cwd" installed
  catalog_assert dsh-catalog "$PROBE_OUT" --skill "$EXPECT_SKILL" --expect present \
    --source npm-package --path-prefix "$DSH_HOME/profiles/smoke/node_modules" --require-body
  pass dsh-catalog "$CATALOG_LINE"

  # --- rank 250 实测 A：包 vs 用户级同名拷贝（500，已被阳性对照证明可见）---
  write_fixture_skill "$user_skill" "$EXPECT_SKILL" "用户级同名拷贝（rank 500）"
  probe "$SMOKE_ROOT/cwd" rank-user-copy
  catalog_assert dsh-rank-package-vs-user "$PROBE_OUT" --skill "$EXPECT_SKILL" --expect present \
    --source npm-package --path-prefix "$DSH_HOME/profiles/smoke/node_modules" --require-body
  pass dsh-rank-package-vs-user "包(250) 胜已证明可见的用户级(500)：$CATALOG_LINE"

  # --- rank 250 实测 B：项目级同名拷贝（200）---------------------------
  local fixture="$SMOKE_ROOT/fixture-project"
  write_fixture_skill "$fixture/.agents/skills/$EXPECT_SKILL" "$EXPECT_SKILL" "项目级同名拷贝（rank 200）"
  rc=0
  ( cd "$fixture" && git init -q ) >"$ARTIFACTS/fixture-git-init.log" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail dsh-rank-project-vs-package "夹具 git init 退出码 $rc（日志 $ARTIFACTS/fixture-git-init.log）"
  probe "$fixture" rank-project-copy
  catalog_assert dsh-rank-project-vs-package "$PROBE_OUT" --skill "$EXPECT_SKILL" --expect present \
    --source project-agents --path-prefix "$fixture/.agents/skills" --require-body
  pass dsh-rank-project-vs-package "项目级 .agents/skills(200) 压过包(250)：$CATALOG_LINE"

  # --- remove：复原 ----------------------------------------------------
  rc=0
  dsh plugin --profile smoke remove "$PACKAGE_NAME" >"$ARTIFACTS/dsh-remove.log" 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail dsh-remove "dsh plugin --profile smoke remove 退出码 $rc（日志 $ARTIFACTS/dsh-remove.log）"
  node -e '
const [, file, name] = process.argv
const manifest = require(file)
const declared = manifest.dependencies !== undefined && manifest.dependencies[name] !== undefined
const bundled = (manifest.dsh?.profile?.bundles ?? []).includes(name)
if (declared || bundled) {
  process.stderr.write("remove 之后仍登记：" + file + " dependencies=" +
    JSON.stringify(manifest.dependencies ?? {}) + " bundles=" + JSON.stringify(manifest.dsh?.profile?.bundles ?? []) + "\n")
  process.exit(1)
}
' "$profile_json" "$PACKAGE_NAME" || fail dsh-remove "remove 之后 profile 清单仍登记 $PACKAGE_NAME（日志 $profile_json）"
  rc=0
  dsh --profile smoke --dump-config >"$ARTIFACTS/dump-config-after-remove.txt" 2>"$ARTIFACTS/dump-config-after-remove.err" || rc=$?
  [ "$rc" -eq 0 ] || fail dsh-remove "remove 后 dump-config 退出码 $rc"
  if grep -qF "$PACKAGE_NAME" "$ARTIFACTS/dump-config-after-remove.txt"; then
    fail dsh-remove "remove 后 dump-config 仍有 $PACKAGE_NAME 这一层（见 $ARTIFACTS/dump-config-after-remove.txt）"
  fi
  pass dsh-remove "profile 清单与 dump-config 都不再出现 $PACKAGE_NAME"

  # --- 探针：包的贡献消失，同名 github 只剩用户级那份 -----------------
  probe "$SMOKE_ROOT/cwd" after-remove
  catalog_assert dsh-remove-source "$PROBE_OUT" --skill "$EXPECT_SKILL" --expect present \
    --source user-agents --path-prefix "$DSH_AGENTS_HOME/skills" --require-body
  pass dsh-remove-source "包的贡献消失，github 只剩用户级那份：$CATALOG_LINE"

  # --- 探针：连用户级那份也删掉 → github 完全消失（强断言：观测还完整）----
  safe_rm_rf "$user_skill" '用户级夹具'
  safe_rm_rf "$fixture" '项目级夹具'
  probe "$SMOKE_ROOT/cwd" gone
  catalog_assert dsh-skill-gone "$PROBE_OUT" --skill "$EXPECT_SKILL" --expect absent
  pass dsh-skill-gone "$CATALOG_LINE"

  # --- 隔离证据：真实 HOME（递归）跑前跑后一致 --------------------------
  local home_after
  home_after=$(real_home_snapshot)
  if [ "$home_before" != "$home_after" ]; then
    printf '%s\n' "$home_before" >"$ARTIFACTS/home-before.txt"
    printf '%s\n' "$home_after" >"$ARTIFACTS/home-after.txt"
    fail dsh-isolation "真实 HOME 在冒烟期间发生了变化（对比 $ARTIFACTS/home-before.txt 与 home-after.txt）：\n$(diff <(printf '%s\n' "$home_before") <(printf '%s\n' "$home_after") | head -10)"
  fi
  pass dsh-isolation "真实 HOME / dsh 根 / agents 根未被创建或改写（递归快照逐字节一致，共 $(printf '%s\n' "$home_after" | wc -l | tr -d ' ') 条，跳过 sessions/cache/logs/runtime/tmp）；DSH_HOME=$DSH_HOME XDG_DATA_HOME=$XDG_DATA_HOME DSH_AGENTS_HOME=$DSH_AGENTS_HOME"

  RESULT_STATUS[dsh]=通过
  RESULT_DETAIL[dsh]="tgz=$(basename "$tgz")；证据在 $SMOKE_ROOT"
  printf 'EVIDENCE[dsh] root=%s tgz=%s catalog=%s dump=%s\n' \
    "$SMOKE_ROOT" "$tgz" "$ARTIFACTS/probe-installed.txt" "$ARTIFACTS/dump-config.txt"
}

# ---------------------------------------------------------------------------
# 另外三家：本机没有 CLI —— 如实记「未执行」，写清缺什么
# ---------------------------------------------------------------------------

run_without_cli() { # run_without_cli <host>
  local host=$1
  local cli pin missing not_done
  cli=$(host_val "$host" cli)
  pin=$(host_val "$host" pin)
  missing=$(host_val "$host" notExecuted missing)
  not_done=$(host_val "$host" notExecuted notDone)
  if command -v "$cli" >/dev/null 2>&1; then
    note_unexecuted "$host" "本机有 $cli（$("$cli" --version 2>&1 | head -1)），但本卡未实装该宿主的冒烟步骤（没有 CLI 的环境写不出可复跑的断言，不交付测不了的代码）；未做：$not_done"
    return
  fi
  note_unexecuted "$host" "缺 $missing；未做：$not_done"
}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------

guard_smoke_root
if [ "$CHECK_ROOT" -eq 1 ]; then
  printf 'ROOT OK: %s（显式=%s，认领=%s，位置白名单=%s）\n' \
    "$SMOKE_ROOT" "$ROOT_EXPLICIT" "$INIT_ROOT" "$ALLOWED_PARENT"
  exit 0
fi
if [ "$INIT_ROOT" -eq 1 ]; then bootstrap_root_marker; fi

printf 'smoke: root=%s\n' "$SMOKE_ROOT"

# 幂等的前提：每次都从空目录开始。
wipe_smoke_root
mkdir -p "$SMOKE_ROOT" || fail env "建不出隔离目录 $SMOKE_ROOT"
write_root_marker

for host in "${REQUESTED[@]}"; do
  case "$host" in
    dsh) run_dsh ;;
    claude|codex|openclaw) run_without_cli "$host" ;;
  esac
done

# 汇总：每宿主一行，取值只有 通过 / 未执行 / 失败
for host in "${HOST_ORDER[@]}"; do
  [ -n "${RESULT_STATUS[$host]:-}" ] || continue
  printf '结论[%s] %s — %s\n' "$host" "${RESULT_STATUS[$host]}" "${RESULT_DETAIL[$host]:-}"
done

summary=""
exit_code=0
for host in "${HOST_ORDER[@]}"; do
  status=${RESULT_STATUS[$host]:-}
  [ -n "$status" ] || continue
  summary="${summary} ${host}=${status}"
  case "$status" in
    未执行) [ "$exit_code" -eq 0 ] && exit_code=2 ;;
    失败) exit_code=1 ;;
  esac
done
printf 'SMOKE_RESULT%s\n' "$summary"

if [ "$CLEAN" -eq 1 ]; then
  wipe_smoke_root
  printf 'clean: 已删除 %s\n' "$SMOKE_ROOT"
else
  printf 'clean: 保留证据目录（删掉用 --clean 或 rm -rf %s）\n' "$SMOKE_ROOT"
fi

exit "$exit_code"
