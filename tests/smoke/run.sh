#!/usr/bin/env bash
# tests/smoke/run.sh —— L4 四宿主装载冒烟（可复跑、幂等、失败带首个失败点）
#
# 判据：方案 §8 L4、§11 V1/V2/V3/V5、§5.2、§5.3、§10 R7。
#
# 结论取值只有三种：通过 / 未执行 / 失败。没有 CLI、没有 pin 过的版本、没有条件做的宿主
# 一律记「未执行」并写清缺什么；「未执行」永远不写成「通过」。
#
# 退出码：
#   0   本次请求的宿主全部「通过」
#   1   「失败」：立刻停在该检查点，打印 FAIL[<检查点>] 原因（首个失败点）
#   2   至少一个宿主「未执行」（缺 CLI / 版本与 pin 不符），且没有失败
#   64  参数错误
#
# 幂等：每次运行先删掉 SMOKE_ROOT 再原地重建，同一台机器连跑两次输出逐字节一致。
#
# 环境隔离（硬要求）：所有 dsh 操作都落在 SMOKE_ROOT 内（DSH_HOME / XDG_DATA_HOME /
# DSH_AGENTS_HOME 三个环境变量都指进去），绝不写真实 ~/.dsh、真实 ~/.agents/skills 或任何
# 系统路径——那是本机 harness 自己的配置，改坏会影响所有会话。
#
#   用法：
#     tests/smoke/run.sh --host dsh           # 只跑 DSH（CI 用手动触发 / nightly）
#     tests/smoke/run.sh --host claude        # 没有 CLI 的宿主：报未执行 + 缺什么
#     tests/smoke/run.sh --host all           # 四宿主汇总（默认）
#     SMOKE_ROOT=/path tests/smoke/run.sh     # 换隔离目录（默认 <repo>/../.smoke/github-skill）
#     tests/smoke/run.sh --host dsh --clean   # 跑完删掉 SMOKE_ROOT

set -uo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
HOSTS_JSON="$REPO_ROOT/tests/smoke/hosts.json"
PROBE_PATCH="$REPO_ROOT/tests/smoke/dsh/probe.patch.yml"
CATALOG_TOOL="$REPO_ROOT/tests/smoke/dsh/catalog.mjs"
DEFAULT_ROOT="$(dirname "$REPO_ROOT")/.smoke/github-skill"
HOST_ORDER=(dsh claude codex openclaw)

SMOKE_ROOT=${SMOKE_ROOT:-$DEFAULT_ROOT}
CLEAN=0
REQUESTED=()
declare -A RESULT_STATUS=()
declare -A RESULT_DETAIL=()
CATALOG_LINE=""

usage() {
  cat <<'EOF'
用法：tests/smoke/run.sh [--host <dsh|claude|codex|openclaw|all>]... [--root <dir>] [--expect-skill <name>] [--clean]

  --host <name>        要跑的宿主，可重复或逗号分隔；all = 四家（默认）
  --root <dir>         隔离目录（默认 <repo>/../.smoke/github-skill，也可用环境变量 SMOKE_ROOT）
  --expect-skill <n>   断言技能名（默认取 tests/smoke/hosts.json 的 skill 字段）
  --clean              跑完删掉隔离目录（默认保留，留作证据）
  -h, --help           本帮助

退出码：0 全部通过｜1 失败（打印首个失败点）｜2 至少一个未执行｜64 参数错误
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
      shift 2
      ;;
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

case "$SMOKE_ROOT" in
  /*) ;;
  *) die_usage "--root / SMOKE_ROOT 必须是绝对路径（收到 $SMOKE_ROOT）" ;;
esac

command -v node >/dev/null 2>&1 || fail env "缺 node：本脚本的 hosts.json 读取与断言都靠它"

# SMOKE_ROOT 每次运行都会被整个删掉，所以先确认它看起来像专用目录而不是别人的家。
guard_smoke_root() {
  case "$SMOKE_ROOT" in
    /|/root|/home|/usr|/tmp|/workspace|/workspace/projects) die_usage "拒绝把 SMOKE_ROOT 设成 $SMOKE_ROOT：本脚本会先删掉它" ;;
  esac
  [ "$SMOKE_ROOT" != "$REPO_ROOT" ] || die_usage "SMOKE_ROOT 不能是仓库根 $REPO_ROOT：本脚本会先删掉它"
  [ "$SMOKE_ROOT" != "$HOME" ] || die_usage "SMOKE_ROOT 不能是 $HOME：本脚本会先删掉它"
  # 至少两级目录（/a/b 起），避免 --root /a 这类误填把一大片删掉。
  local depth
  depth=$(printf '%s' "${SMOKE_ROOT#/}" | awk -F/ '{print NF}')
  [ "${depth:-0}" -ge 2 ] || die_usage "SMOKE_ROOT 至少要有两级目录（收到 $SMOKE_ROOT）"
  if [ -d "$SMOKE_ROOT/.git" ]; then
    die_usage "SMOKE_ROOT $SMOKE_ROOT 是个 git 仓库：本脚本会先删掉它，拒绝执行"
  fi
}

guard_smoke_root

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
  mkdir -p "$1"
  {
    printf -- '---\n'
    printf 'name: %s\n' "$2"
    printf 'description: %s\n' "$3"
    printf -- '---\n\n'
    printf '冒烟夹具正文：%s\n' "$3"
  } >"$1/SKILL.md"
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

  # --- 隔离目录：三个环境变量都必须在 SMOKE_ROOT 内 ---------------------------
  local dsh_home="$SMOKE_ROOT/dsh/home"
  local xdg_data="$SMOKE_ROOT/dsh/xdg-data"
  local agents_home="$SMOKE_ROOT/dsh/agents"
  local isolated
  for isolated in "$dsh_home" "$xdg_data" "$agents_home"; do
    case "$isolated" in
      "$SMOKE_ROOT"/*) ;;
      *) fail dsh-isolation "隔离目录越界：$isolated 不在 $SMOKE_ROOT 内" ;;
    esac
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
      fail dsh-isolation "探针 cwd 落在 git 仓库 $toplevel 内：项目级技能根会串进来，换 SMOKE_ROOT"
    fi
  fi
  pass dsh-isolation "DSH_HOME=$DSH_HOME XDG_DATA_HOME=$XDG_DATA_HOME DSH_AGENTS_HOME=$DSH_AGENTS_HOME"

  # --- 构建 tgz（prepack：tsc + 拷 skills/） ---------------------------------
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

  # --- 探针 1：装完之后技能目录里有没有 github ---------------------------
  probe "$SMOKE_ROOT/cwd" installed
  catalog_assert dsh-catalog "$PROBE_OUT" --skill "$EXPECT_SKILL" --expect present \
    --source npm-package --path-prefix "$DSH_HOME/profiles/smoke/node_modules" --require-body
  pass dsh-catalog "$CATALOG_LINE"

  # --- rank 250 实测 A：包 vs 用户级同名拷贝（500） ----------------------
  write_fixture_skill "$DSH_AGENTS_HOME/skills/$EXPECT_SKILL" "$EXPECT_SKILL" "用户级同名拷贝（rank 500）"
  probe "$SMOKE_ROOT/cwd" rank-user-copy
  catalog_assert dsh-rank-package-vs-user "$PROBE_OUT" --skill "$EXPECT_SKILL" --expect present \
    --source npm-package --path-prefix "$DSH_HOME/profiles/smoke/node_modules" --require-body
  pass dsh-rank-package-vs-user "包(250) 胜用户级 DSH_AGENTS_HOME/skills(500)：$CATALOG_LINE"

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

  # --- 探针 2：包的贡献消失，同名 github 只剩用户级那份 -----------------
  probe "$SMOKE_ROOT/cwd" after-remove
  catalog_assert dsh-remove-source "$PROBE_OUT" --skill "$EXPECT_SKILL" --expect present \
    --source user-agents --path-prefix "$DSH_AGENTS_HOME/skills" --require-body
  pass dsh-remove-source "包的贡献消失，github 只剩用户级那份：$CATALOG_LINE"

  # --- 探针 3：连用户级那份也删掉 → github 完全消失 ---------------------
  rm -rf "$DSH_AGENTS_HOME/skills/$EXPECT_SKILL" "$fixture"
  probe "$SMOKE_ROOT/cwd" gone
  catalog_assert dsh-skill-gone "$PROBE_OUT" --skill "$EXPECT_SKILL" --expect absent
  pass dsh-skill-gone "$CATALOG_LINE"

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
    note_unexecuted "$host" "本机有 $cli（$("$cli" --version 2>&1 | head -1)），但本卡未实装该宿主的冒烟步骤（无 CLI 的环境写不出可复跑的断言，不交付测不了的代码）；未做：$not_done"
    return
  fi
  note_unexecuted "$host" "缺 $missing；未做：$not_done"
}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------

printf 'smoke: root=%s\n' "$SMOKE_ROOT"

# 幂等的前提：每次都从空目录开始。
rm -rf "$SMOKE_ROOT"
mkdir -p "$SMOKE_ROOT" || fail env "建不出隔离目录 $SMOKE_ROOT"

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
  rm -rf "$SMOKE_ROOT"
  printf 'clean: 已删除 %s\n' "$SMOKE_ROOT"
else
  printf 'clean: 保留证据目录（删掉用 --clean 或 rm -rf %s）\n' "$SMOKE_ROOT"
fi

exit "$exit_code"
