#!/usr/bin/env bash
# tests/smoke/selftest-guard.sh —— 删除护栏自测（前 3 轮打回的每一条）
#
# 目的：把每一条绕过判据逐条摊开——「这条值会不会被放行、放行后会不会真删东西」。
# 本脚本只删自己刚建的东西：夹具在 mktemp -d 出来的临时目录里，不写固定绝对路径，
# 不在真实 HOME / 系统目录里建任何东西，两种检出布局（普通 clone / git worktree）都要通过。
#
# 「旧实现」列跑的是历史实现的逻辑副本（只判定、不删除）；「现实现」跑 run.sh --check-root
# （只判定，不建目录也不删目录）。
#
# 退出码：0 = 全部符合预期；1 = 有偏差。
#
# 用法：bash tests/smoke/selftest-guard.sh

set -uo pipefail

if [ "${BASH_VERSINFO[0]:-0}" -lt 4 ]; then
  printf 'selftest-guard.sh: 需要 bash >= 4，当前是 %s\n' "${BASH_VERSION:-unknown}" >&2
  exit 64
fi

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
RUN_SH="$REPO_ROOT/tests/smoke/run.sh"
GUARD_LIB="$REPO_ROOT/tests/smoke/lib/guard.sh"
RESOLVE_TOOL="$REPO_ROOT/tests/smoke/lib/resolve-path.mjs"
SNAPSHOT_TOOL="$REPO_ROOT/tests/smoke/lib/home-snapshot.mjs"
MARKER_NAME='.smoke-root'
MARKER_CONTENT='github-skill-smoke-root v1'
ALLOWED_PARENT=$(cd "$REPO_ROOT/.." && pwd -P)
FAILURES=0
SKIPS=0

# 临时根：优先 CI 的 RUNNER_TEMP，其次 TMPDIR，最后 /tmp；名字由 mktemp 保证唯一。
BASE_TMP="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
# 让子进程的 --init-root 白名单（\$PWD / \$TMPDIR / \$RUNNER_TEMP）覆盖到自己的临时根，
# 这样"合法路径仍能认领"这一条在任何机器上都可复现。
export TMPDIR="$BASE_TMP"
SCRATCH=''
SIBLING_BASE=''

# 只由 trap 调用
# shellcheck disable=SC2329
cleanup() {
  [ -n "$SCRATCH" ] && [ -d "$SCRATCH" ] && rm -rf -- "$SCRATCH"
  # 兄弟目录夹具：只删 mktemp 建的那个容器目录（先校验前缀形状）
  if [ -n "$SIBLING_BASE" ] && [ -d "$SIBLING_BASE" ]; then
    case "$SIBLING_BASE" in
      "${ALLOWED_PARENT%/}"/.ghskill-guard.*) rm -rf -- "$SIBLING_BASE" ;;
      *) printf '注意：兄弟夹具目录形状不对，未删除：%s\n' "$SIBLING_BASE" >&2 ;;
    esac
  fi
}
trap cleanup EXIT

SCRATCH=$(mktemp -d "${BASE_TMP%/}/github-skill-guard.XXXXXX") || {
  printf '建不出临时目录（BASE_TMP=%s）\n' "$BASE_TMP" >&2
  exit 1
}
case "$SCRATCH" in
  "${BASE_TMP%/}"/github-skill-guard.*) : ;;
  *) printf '临时目录形状不对，拒绝继续：%s\n' "$SCRATCH" >&2; exit 1 ;;
esac

# ---------------------------------------------------------------------------
# 历史实现的逻辑副本（仅供对照；从不删除任何东西）
# ---------------------------------------------------------------------------
# 只通过 report_case 的变量参数间接调用
# shellcheck disable=SC2329
legacy_guard_verdict() { # 第 1 轮：字面黑名单；0 = 放行（当年会进 rm -rf）
  local root=$1 depth
  case "$root" in
    /|/root|/home|/usr|/tmp|/workspace|/workspace/projects) return 1 ;;
  esac
  [ "$root" != "$REPO_ROOT" ] || return 1
  [ "$root" != "$HOME" ] || return 1
  depth=$(printf '%s' "${root#/}" | awk -F/ '{print NF}')
  [ "${depth:-0}" -ge 2 ] || return 1
  [ -d "$root/.git" ] && return 1
  return 0
}

# shellcheck disable=SC2329
legacy2_guard_verdict() { # 第 2 轮：<repo>/.. 之下即放行
  local root=$1
  case "$root" in
    /|/root|/home|/usr|/tmp|/workspace|/workspace/projects) return 1 ;;
  esac
  [ "$root" != "$REPO_ROOT" ] || return 1
  [ "$root" != "$ALLOWED_PARENT" ] || return 1
  case "$root/" in
    "$ALLOWED_PARENT"/*) return 0 ;;
  esac
  [ -f "$root/.smoke-root" ] && return 0
  return 1
}

# ---------------------------------------------------------------------------
# 夹具
# ---------------------------------------------------------------------------
ln -sfn /home/node "$SCRATCH/link-to-home"

# 兄弟目录夹具必须落在 <repo>/.. 之下才有意义（位置白名单会放行它们），
# 所以那里用 mktemp -d 建一个唯一容器目录，退出时只删这个容器。
SIBLING_BASE=$(mktemp -d "${ALLOWED_PARENT%/}/.ghskill-guard.XXXXXX" 2>/dev/null) || SIBLING_BASE=''
SIBLING_GIT=''
SIBLING_PLAIN=''
SIBLING_EMPTY=''
if [ -n "$SIBLING_BASE" ]; then
  SIBLING_GIT="$SIBLING_BASE/fake-worktree"
  SIBLING_PLAIN="$SIBLING_BASE/nonempty"
  SIBLING_EMPTY="$SIBLING_BASE/not-yet-created"
  mkdir -p "$SIBLING_GIT/.git" "$SIBLING_PLAIN"
  printf 'sentinel\n' >"$SIBLING_GIT/.git/HEAD"
  printf 'sentinel\n' >"$SIBLING_GIT/payload.txt"
  printf 'sentinel\n' >"$SIBLING_PLAIN/payload.txt"
fi

report_case() { # report_case <n> <value> <label> <legacy-fn> <legacy-name> <assert-legacy:1|0>
  local index=$1 value=$2 label=$3 legacyfn=$4 legacyname=$5 assert_legacy=$6 output status reason fixed_ok legacy_ok
  printf '[%s] 值：%s\n    场景：%s\n' "$index" "$value" "$label"
  legacy_ok=0
  if "$legacyfn" "$value"; then
    printf '    %s：进删除（旧护栏放行）\n' "$legacyname"
    legacy_ok=1
  else
    printf '    %s：拒绝（在**当前布局**下该值不构成绕过，只作对照、不参与断言）\n' "$legacyname"
  fi
  if [ "$assert_legacy" -eq 1 ] && [ "$legacy_ok" -ne 1 ]; then
    printf '    FAIL：这一条旧实现本来就拒绝，不能作为绕过对照\n'
    FAILURES=$((FAILURES + 1))
  fi
  output=$(bash "$RUN_SH" --check-root --root "$value" 2>&1)
  status=$?
  reason=$(printf '%s\n' "$output" | head -1)
  if [ "$status" -eq 64 ]; then
    printf '    现实现：拒绝 exit=64 —— %s\n' "$reason"
    fixed_ok=1
  else
    printf '    现实现：!!! 未拒绝 exit=%s —— %s\n' "$status" "$reason"
    fixed_ok=0
    FAILURES=$((FAILURES + 1))
  fi
  [ "$fixed_ok" -eq 1 ] && [ "$assert_legacy" -eq 1 ] && [ "$legacy_ok" -ne 1 ] && FAILURES=$((FAILURES + 1))
  printf '\n'
}

printf '护栏自测：repo=%s\n' "$REPO_ROOT"
printf '检出布局：%s\n' "$([ -d "$REPO_ROOT/.git" ] && echo '普通 clone（.git 是目录）' || echo 'git worktree（.git 是文件）')"
printf '位置白名单前缀：%s\n' "$ALLOWED_PARENT"
printf '临时目录：%s（home=%s，TMPDIR=%s）\n\n' "$SCRATCH" "$HOME" "$TMPDIR"

# ---------------------------------------------------------------------------
# 第 1 轮点名的 7 个绕过值
# ---------------------------------------------------------------------------
report_case 1 '/workspace/' '尾斜杠：字面串比较漏掉' legacy_guard_verdict '第 1 轮（字面黑名单）' 1
report_case 2 '/workspace/.' '点号路径：字面串比较漏掉' legacy_guard_verdict '第 1 轮（字面黑名单）' 1
# [3] 的旧实现判据依赖布局（.git 是文件还是目录），所以只断言"现实现必须拒绝仓库根"，
#     旧实现那列只作信息展示——这才是与布局无关的断言。
report_case 3 "$REPO_ROOT/" '交付检出本体（worktree 或普通 clone）' legacy_guard_verdict '第 1 轮（字面黑名单，判据随布局变化）' 0
report_case 4 '/tmp/../home/node' '.. 段：绕过黑名单与深度启发式' legacy_guard_verdict '第 1 轮（字面黑名单）' 1
report_case 5 '/home/node' '/home 被挡但 /home/node 不挡' legacy_guard_verdict '第 1 轮（字面黑名单）' 1
report_case 6 '/home/node/.agents/skills' '用户级技能目录本体' legacy_guard_verdict '第 1 轮（字面黑名单）' 1
report_case 7 "$SCRATCH/link-to-home/smoke" '父目录是指向 /home/node 的符号链接' legacy_guard_verdict '第 1 轮（字面黑名单）' 1

# ---------------------------------------------------------------------------
# 第 2 轮新增：位置白名单挡不住的「兄弟目录」与「非空目录」
# ---------------------------------------------------------------------------
if [ -n "$SIBLING_BASE" ]; then
  report_case 8 "$SIBLING_GIT" '兄弟目录里的别的卡 worktree（含 .git）' legacy2_guard_verdict '第 2 轮（<repo>/.. 之下即放行）' 1
  if [ -f "$SIBLING_GIT/payload.txt" ] && [ -f "$SIBLING_GIT/.git/HEAD" ]; then
    printf '    拒绝后内容完好：payload.txt 与 .git/HEAD 都还在（一个文件都没被删）\n\n'
  else
    printf '    FAIL：拒绝过程中删掉了夹具里的文件\n\n'
    FAILURES=$((FAILURES + 1))
  fi
  report_case 9 "$SIBLING_PLAIN" '兄弟目录里的非空目录、无合法标记' legacy2_guard_verdict '第 2 轮（<repo>/.. 之下即放行）' 1
  if [ -f "$SIBLING_PLAIN/payload.txt" ]; then
    printf '    拒绝后内容完好：payload.txt 还在\n\n'
  else
    printf '    FAIL：拒绝过程中删掉了夹具里的文件\n\n'
    FAILURES=$((FAILURES + 1))
  fi
else
  printf '[8][9] 跳过：%s 不可写，无法构造"兄弟目录"对照（不当作通过）\n\n' "$ALLOWED_PARENT"
  SKIPS=$((SKIPS + 2))
fi

# ---------------------------------------------------------------------------
# [10] --check-root 不创建目录（--init-root 也一样：先判定、通过后才创建）
# ---------------------------------------------------------------------------
printf '[10] --check-root --init-root 指向自身临时根下的新目录（必须只判定、不创建）\n'
INIT_TARGET="$SCRATCH/deep/not/yet/created"
if out=$(bash "$RUN_SH" --check-root --init-root --root "$INIT_TARGET" 2>&1) && [ ! -e "$INIT_TARGET" ]; then
  printf '    放行 exit=0 且**没有创建** %s（--check-root 不建不删）\n\n' "$INIT_TARGET"
else
  printf '    FAIL：exit 或结果不符（目录已存在=%s）—— %s\n\n' "$([ -e "$INIT_TARGET" ] && echo yes || echo no)" "$(printf '%s\n' "$out" | head -1)"
  FAILURES=$((FAILURES + 1))
fi

# ---------------------------------------------------------------------------
# [11] --init-root 不许在真实 HOME 里认领
# ---------------------------------------------------------------------------
printf '[11] --init-root 指向真实 HOME 里的路径（必须拒绝且不创建）\n'
HOME_TARGET="$HOME/.github-skill-selftest/should-not-exist"
out=$(bash "$RUN_SH" --check-root --init-root --root "$HOME_TARGET" 2>&1)
status=$?
if [ "$status" -eq 64 ] && [ ! -e "$HOME/.github-skill-selftest" ]; then
  printf '    拒绝 exit=64 且 %s 没有被创建 —— %s\n\n' "$HOME/.github-skill-selftest" "$(printf '%s\n' "$out" | head -1)"
else
  printf '    FAIL：exit=%s，或真实 HOME 里被建了目录（%s）\n\n' "$status" "$HOME/.github-skill-selftest"
  FAILURES=$((FAILURES + 1))
fi
# 我们的护栏不创建它；真出现说明有回归——只在它是空目录时用 rmdir 清掉，绝不对真实 HOME 用 rm -rf
if [ -d "$HOME/.github-skill-selftest" ]; then
  rmdir -- "$HOME/.github-skill-selftest" 2>/dev/null \
    || printf '    注意：%s 非空，未删除，请人工检查\n\n' "$HOME/.github-skill-selftest"
fi

# ---------------------------------------------------------------------------
# [12] --expect-skill 文法
# ---------------------------------------------------------------------------
printf '[12] --expect-skill 用 .. 拼路径（必须按 kebab-case 文法拒绝）\n'
out=$(bash "$RUN_SH" --check-root --expect-skill '../../etc' 2>&1)
status=$?
if [ "$status" -eq 64 ] && grep -q 'kebab-case' <<<"$out"; then
  printf '    拒绝 exit=64 —— %s\n\n' "$(printf '%s\n' "$out" | head -1)"
else
  printf '    FAIL：exit=%s，输出未命中 kebab-case 说明 —— %s\n\n' "$status" "$(printf '%s\n' "$out" | head -1)"
  FAILURES=$((FAILURES + 1))
fi

# ---------------------------------------------------------------------------
# [13] ALLOWED_PARENT 为空必须 fail-closed（单元级：直接 source guard.sh）
# ---------------------------------------------------------------------------
printf '[13] ALLOWED_PARENT 为空：护栏必须 fail-closed（直接调 guard.sh，不经过 CLI）\n'
unit_result=$(bash -c '
set -uo pipefail
RESOLVE_TOOL="$1"
MARKER_NAME=".smoke-root"
MARKER_CONTENT="github-skill-smoke-root v1"
REPO_ROOT="$2"
ALLOWED_PARENT=""
SMOKE_ROOT="/nonexistent/root"
ROOT_VALIDATED=0
ROOT_EXPLICIT=1
INIT_ROOT=1
HOME="$3"
PARENT_DSH_HOME=""
PARENT_AGENTS_HOME=""
LAST_GUARDED_PATH=""
. "$4"
for candidate in /home/node /tmp/x /workspace; do
  if guard_smoke_root_ok "$candidate"; then
    printf "LEAK %s\n" "$candidate"
  else
    printf "REJECT %s :: %s\n" "$candidate" "$GUARD_REASON"
  fi
done
' _ "$RESOLVE_TOOL" "$REPO_ROOT" "$HOME" "$GUARD_LIB" 2>&1)
if grep -q '^LEAK' <<<"$unit_result"; then
  printf '    FAIL：ALLOWED_PARENT 为空时有路径被放行\n%s\n\n' "$unit_result"
  FAILURES=$((FAILURES + 1))
else
  printf '    全部拒绝：\n%s\n\n' "$unit_result"
fi

# ---------------------------------------------------------------------------
# [14] 隔离快照能抓「深层新增」和「改写已有文件」
# ---------------------------------------------------------------------------
printf '[14] 隔离快照（lib/home-snapshot.mjs）：深层新增 / 改写已有文件都必须被抓到\n'
FAKE_HOME="$SCRATCH/fakehome"
mkdir -p "$FAKE_HOME/.dsh/profiles/smoke"
printf 'old\n' >"$FAKE_HOME/.dsh/cordis.patch.yml"
printf '{}\n' >"$FAKE_HOME/.dsh/profiles/smoke/package.json"
before=$(node "$SNAPSHOT_TOOL" --skip sessions "$FAKE_HOME/.dsh" 2>&1)
printf 'planted\n' >"$FAKE_HOME/.dsh/profiles/smoke/planted.json"
after_deep=$(node "$SNAPSHOT_TOOL" --skip sessions "$FAKE_HOME/.dsh" 2>&1)
if [ "$before" != "$after_deep" ] && grep -q 'planted.json' <<<"$after_deep"; then
  printf '    深层新增 ~/.dsh/profiles/smoke/planted.json：抓到 —— %s\n' \
    "$(printf '%s\n' "$after_deep" | grep 'planted.json' | head -1)"
else
  printf '    FAIL：深层新增没有被抓到\n'
  FAILURES=$((FAILURES + 1))
fi
printf 'rewritten\n' >>"$FAKE_HOME/.dsh/cordis.patch.yml"
after_rewrite=$(node "$SNAPSHOT_TOOL" --skip sessions "$FAKE_HOME/.dsh" 2>&1)
changed_line=$(diff <(printf '%s\n' "$after_deep") <(printf '%s\n' "$after_rewrite") | grep 'cordis.patch.yml' | head -1)
if [ "$after_deep" != "$after_rewrite" ] && [ -n "$changed_line" ]; then
  printf '    改写已存在的 ~/.dsh/cordis.patch.yml：抓到 —— %s\n\n' "$(printf '%s' "$changed_line" | cut -c1-140)"
else
  printf '    FAIL：改写已有文件没有被抓到\n\n'
  FAILURES=$((FAILURES + 1))
fi

# ---------------------------------------------------------------------------
# [15] 标记文件：内容必须是固定串，符号链接不算
# ---------------------------------------------------------------------------
printf '[15] .smoke-root 标记：空文件 / 内容正确 / 符号链接\n'
MARKER_EMPTY="$SCRATCH/marker-empty"
MARKER_GOOD="$SCRATCH/marker-good"
MARKER_LINK="$SCRATCH/marker-link"
mkdir -p "$MARKER_EMPTY" "$MARKER_GOOD" "$MARKER_LINK"
printf 'payload\n' >"$MARKER_EMPTY/payload.txt"
printf 'payload\n' >"$MARKER_GOOD/payload.txt"
printf 'payload\n' >"$MARKER_LINK/payload.txt"
: >"$MARKER_EMPTY/$MARKER_NAME"
printf '%s\n' "$MARKER_CONTENT" >"$MARKER_GOOD/$MARKER_NAME"
printf '%s\n' "$MARKER_CONTENT" >"$SCRATCH/good-marker-target"
ln -sfn "$SCRATCH/good-marker-target" "$MARKER_LINK/$MARKER_NAME"

out=$(bash "$RUN_SH" --check-root --root "$MARKER_EMPTY" 2>&1)
status=$?
if [ "$status" -eq 64 ]; then
  printf '    空文件标记 → 拒绝 exit=64 —— %s\n' "$(printf '%s\n' "$out" | head -1)"
else
  printf '    FAIL：空文件标记竟然被放行 exit=%s\n' "$status"
  FAILURES=$((FAILURES + 1))
fi

out=$(bash "$RUN_SH" --check-root --root "$MARKER_GOOD" 2>&1)
status=$?
if [ "$status" -eq 0 ]; then
  printf '    内容正确标记 → 放行 exit=0 —— %s\n' "$(printf '%s\n' "$out" | head -1)"
else
  printf '    FAIL：内容正确的标记被拒 exit=%s —— %s\n' "$status" "$(printf '%s\n' "$out" | head -1)"
  FAILURES=$((FAILURES + 1))
fi

out=$(bash "$RUN_SH" --check-root --root "$MARKER_LINK" 2>&1)
status=$?
if [ "$status" -eq 64 ]; then
  printf '    符号链接标记 → 拒绝 exit=64 —— %s\n\n' "$(printf '%s\n' "$out" | head -1)"
else
  printf '    FAIL：符号链接标记被放行 exit=%s\n\n' "$status"
  FAILURES=$((FAILURES + 1))
fi

# ---------------------------------------------------------------------------
# [16] --init-root 认领范围：系统目录前缀一律拒；TMPDIR 下的空目录可认领
# ---------------------------------------------------------------------------
printf '[16] --init-root 认领范围（系统前缀拒 / TMPDIR 下放行）\n'
SYSTEM_CANDIDATES=(
  '/etc/l4-smoke-probe'
  '/usr/local/lib/l4-smoke-probe'
  '/home/ghskill-probe/root'
  '/root/l4-smoke-probe'
  '/var/tmp/l4-smoke-probe'
  '/opt/l4-smoke-probe'
)
for candidate in "${SYSTEM_CANDIDATES[@]}"; do
  out=$(bash "$RUN_SH" --check-root --init-root --root "$candidate" 2>&1)
  status=$?
  if [ "$status" -eq 64 ] && [ ! -e "$candidate" ]; then
    printf '    %-28s 拒绝 exit=64，未创建 —— %s\n' "$candidate" "$(printf '%s\n' "$out" | head -1 | cut -c1-110)"
  else
    printf '    FAIL：%s exit=%s（或已被创建）\n' "$candidate" "$status"
    FAILURES=$((FAILURES + 1))
  fi
done

CLAIMED="$SCRATCH/claimed-root"
out=$(bash "$RUN_SH" --root "$CLAIMED" --init-root --host claude 2>&1)
status=$?
if [ "$status" -eq 2 ] && [ "$(cat -- "$CLAIMED/$MARKER_NAME" 2>/dev/null)" = "$MARKER_CONTENT" ]; then
  printf '    %-28s 认领成功（标记内容正确）并跑通：exit=2（未执行）\n' "$CLAIMED"
  if out=$(bash "$RUN_SH" --check-root --root "$CLAIMED" 2>&1); then
    printf '    认领后再判定：放行 —— %s\n\n' "$(printf '%s\n' "$out" | head -1)"
  else
    printf '    FAIL：认领后的目录判定不过\n\n'
    FAILURES=$((FAILURES + 1))
  fi
else
  printf '    FAIL：合法路径认领失败 exit=%s —— %s\n\n' "$status" "$(printf '%s\n' "$out" | head -1)"
  FAILURES=$((FAILURES + 1))
fi

# ---------------------------------------------------------------------------
# 正向：合法的 SMOKE_ROOT 仍然能过
# ---------------------------------------------------------------------------
printf '正向校验（合法 root 必须仍可用）：\n'
if out=$(bash "$RUN_SH" --check-root 2>&1); then
  printf '    默认 root（<repo>/../.smoke/github-skill）：放行 exit=0 —— %s\n' "$(printf '%s\n' "$out" | head -1)"
else
  printf '    默认 root：!!! 被拒 —— %s\n' "$(printf '%s\n' "$out" | head -1)"
  FAILURES=$((FAILURES + 1))
fi

if [ -n "$SIBLING_BASE" ]; then
  if out=$(bash "$RUN_SH" --check-root --root "$SIBLING_EMPTY" 2>&1); then
    printf '    兄弟位置的空位（尚不存在）：放行 exit=0 —— %s\n' "$(printf '%s\n' "$out" | head -1)"
  else
    printf '    兄弟位置的空位：!!! 被拒 —— %s\n' "$(printf '%s\n' "$out" | head -1)"
    FAILURES=$((FAILURES + 1))
  fi
fi

printf '\n'
if [ "$FAILURES" -eq 0 ]; then
  printf '护栏自测 OK：16 组判定全部符合预期（含 9 个绕过值、标记内容规则、--init-root 范围、快照能抓深层改动、合法 root 未被误伤；跳过 %d 组）\n' "$SKIPS"
  exit 0
fi
printf '护栏自测 FAILED：%d 处不符合预期\n' "$FAILURES"
exit 1
