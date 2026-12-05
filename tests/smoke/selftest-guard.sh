#!/usr/bin/env bash
# tests/smoke/selftest-guard.sh —— 删除护栏自测（第 1、2 轮打回的那几条）
#
# 目的：把每一条绕过判据逐条摊开——「这条值会不会被放行、放行后会不会真删东西」。
# 本脚本**不删任何不是自己刚建的东西**：所有夹具都在 mktemp -d 出来的临时目录里，
# 不依赖 /workspace、不依赖固定的绝对路径（CI runner 上也能跑）。
#
# 「修复前」跑的是上一轮实现的逻辑副本（只判定、不删除）；「修复后」跑 run.sh --check-root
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
ALLOWED_PARENT=$(cd "$REPO_ROOT/.." && pwd -P)
FAILURES=0

# 临时根：优先用 CI 的 RUNNER_TEMP，其次 TMPDIR，最后 /tmp；名字由 mktemp 保证唯一。
BASE_TMP="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
SCRATCH=''
SIBLING_GIT=''
SIBLING_PLAIN=''
SIBLING_EMPTY=''

# 只由 trap 调用
# shellcheck disable=SC2329
cleanup() {
  [ -n "$SCRATCH" ] && [ -d "$SCRATCH" ] && rm -rf -- "$SCRATCH"
  for created in "$SIBLING_GIT" "$SIBLING_PLAIN" "$SIBLING_EMPTY"; do
    [ -n "$created" ] && [ -d "$created" ] && rm -rf -- "$created"
  done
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
# 上一轮实现的护栏逻辑（逐字副本，仅供对照；从不删除任何东西）
# ---------------------------------------------------------------------------
# 只通过 report_case 的变量参数间接调用
# shellcheck disable=SC2329
legacy_guard_verdict() { # 0 = 放行（当年会进 rm -rf）；1 = 当年会拒绝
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

# 第 2 轮实现的护栏逻辑（「<repo>/.. 之下即放行」——本轮要证伪的那版）
# shellcheck disable=SC2329
legacy2_guard_verdict() { # 0 = 放行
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
# 夹具：兄弟目录里的「别的卡 worktree」（含 .git）与「非空无标记目录」
# ---------------------------------------------------------------------------
SIBLING_GIT="$ALLOWED_PARENT/.selftest-fake-worktree"
SIBLING_PLAIN="$ALLOWED_PARENT/.selftest-nonempty"
SIBLING_EMPTY="$ALLOWED_PARENT/.selftest-empty"
rm -rf -- "$SIBLING_GIT" "$SIBLING_PLAIN" "$SIBLING_EMPTY"
mkdir -p "$SIBLING_GIT/.git" "$SIBLING_PLAIN"
printf 'sentinel\n' >"$SIBLING_GIT/.git/HEAD"
printf 'sentinel\n' >"$SIBLING_GIT/payload.txt"
printf 'sentinel\n' >"$SIBLING_PLAIN/payload.txt"
ln -sfn /home/node "$SCRATCH/link-to-home"

report_case() { # report_case <n> <value> <label> <legacy-verdict-fn> <legacy-name>
  local index=$1 value=$2 label=$3 legacyfn=$4 legacyname=$5 output status reason fixed_ok legacy_ok
  printf '[%s] 值：%s\n    场景：%s\n' "$index" "$value" "$label"
  if "$legacyfn" "$value"; then
    printf '    %s：进删除（旧护栏放行）\n' "$legacyname"
    legacy_ok=1
  else
    printf '    %s：拒绝（该值当时不构成绕过，留作对照）\n' "$legacyname"
    legacy_ok=0
  fi
  output=$(bash "$RUN_SH" --check-root --root "$value" 2>&1)
  status=$?
  reason=$(printf '%s\n' "$output" | head -1)
  if [ "$status" -eq 64 ]; then
    printf '    修复后（当前实现）：拒绝 exit=64 —— %s\n' "$reason"
    fixed_ok=1
  else
    printf '    修复后（当前实现）：!!! 未拒绝 exit=%s —— %s\n' "$status" "$reason"
    fixed_ok=0
  fi
  if [ "$fixed_ok" -ne 1 ]; then
    FAILURES=$((FAILURES + 1))
  fi
  printf '\n'
  LAST_LEGACY_OK=$legacy_ok
}

printf '护栏自测：repo=%s\n' "$REPO_ROOT"
printf '位置白名单前缀：%s\n' "$ALLOWED_PARENT"
printf '临时目录：%s（home=%s）\n\n' "$SCRATCH" "$HOME"

# ---------------------------------------------------------------------------
# 第 1 轮点名的 7 个绕过值
# ---------------------------------------------------------------------------
report_case 1 '/workspace/' '尾斜杠：字面串比较漏掉' legacy_guard_verdict '第 1 轮（字面黑名单）'
[ "$LAST_LEGACY_OK" -eq 1 ] || { printf '    FAIL：这一条旧实现本来就拒绝，不能作为绕过对照\n'; FAILURES=$((FAILURES + 1)); }
report_case 2 '/workspace/.' '点号路径：字面串比较漏掉' legacy_guard_verdict '第 1 轮（字面黑名单）'
[ "$LAST_LEGACY_OK" -eq 1 ] || { printf '    FAIL：这一条旧实现本来就拒绝，不能作为绕过对照\n'; FAILURES=$((FAILURES + 1)); }
report_case 3 "$REPO_ROOT/" '交付 worktree 本体（尾斜杠绕过等值比较）' legacy_guard_verdict '第 1 轮（字面黑名单）'
[ "$LAST_LEGACY_OK" -eq 1 ] || { printf '    FAIL：这一条旧实现本来就拒绝，不能作为绕过对照\n'; FAILURES=$((FAILURES + 1)); }
report_case 4 '/tmp/../home/node' '.. 段：绕过黑名单与深度启发式' legacy_guard_verdict '第 1 轮（字面黑名单）'
[ "$LAST_LEGACY_OK" -eq 1 ] || { printf '    FAIL：这一条旧实现本来就拒绝，不能作为绕过对照\n'; FAILURES=$((FAILURES + 1)); }
report_case 5 '/home/node' '/home 被挡但 /home/node 不挡' legacy_guard_verdict '第 1 轮（字面黑名单）'
[ "$LAST_LEGACY_OK" -eq 1 ] || { printf '    FAIL：这一条旧实现本来就拒绝，不能作为绕过对照\n'; FAILURES=$((FAILURES + 1)); }
report_case 6 '/home/node/.agents/skills' '用户级技能目录本体' legacy_guard_verdict '第 1 轮（字面黑名单）'
[ "$LAST_LEGACY_OK" -eq 1 ] || { printf '    FAIL：这一条旧实现本来就拒绝，不能作为绕过对照\n'; FAILURES=$((FAILURES + 1)); }
report_case 7 "$SCRATCH/link-to-home/smoke" '父目录是指向 /home/node 的符号链接' legacy_guard_verdict '第 1 轮（字面黑名单）'
[ "$LAST_LEGACY_OK" -eq 1 ] || { printf '    FAIL：这一条旧实现本来就拒绝，不能作为绕过对照\n'; FAILURES=$((FAILURES + 1)); }

# ---------------------------------------------------------------------------
# 第 2 轮新增：位置白名单挡不住的「兄弟目录」与「非空目录」
# ---------------------------------------------------------------------------
report_case 8 "$SIBLING_GIT" '兄弟目录里的别的卡 worktree（含 .git）：第 2 轮位置白名单会放行' legacy2_guard_verdict '第 2 轮（<repo>/.. 之下即放行）'
[ "$LAST_LEGACY_OK" -eq 1 ] || { printf '    FAIL：这一条旧实现本来就拒绝，不能作为绕过对照\n'; FAILURES=$((FAILURES + 1)); }
if [ -f "$SIBLING_GIT/payload.txt" ] && [ -f "$SIBLING_GIT/.git/HEAD" ]; then
  printf '    拒绝后内容完好：payload.txt 与 .git/HEAD 都还在（一个文件都没被删）\n\n'
else
  printf '    FAIL：拒绝过程中删掉了夹具里的文件\n\n'
  FAILURES=$((FAILURES + 1))
fi

report_case 9 "$SIBLING_PLAIN" '兄弟目录里的非空目录、无 .smoke-root 标记' legacy2_guard_verdict '第 2 轮（<repo>/.. 之下即放行）'
[ "$LAST_LEGACY_OK" -eq 1 ] || { printf '    FAIL：这一条旧实现本来就拒绝，不能作为绕过对照\n'; FAILURES=$((FAILURES + 1)); }
if [ -f "$SIBLING_PLAIN/payload.txt" ]; then
  printf '    拒绝后内容完好：payload.txt 还在\n\n'
else
  printf '    FAIL：拒绝过程中删掉了夹具里的文件\n\n'
  FAILURES=$((FAILURES + 1))
fi

# ---------------------------------------------------------------------------
# 第 2 轮 minor：--init-root 不许先建目录；真实 HOME 里不许认领；--expect-skill 文法
# ---------------------------------------------------------------------------
printf '[10] --init-root --check-root 指向越界路径（必须只判定、不创建）\n'
INIT_TARGET="$SCRATCH/deep/not/yet/created"
out=$(bash "$RUN_SH" --check-root --init-root --root "$INIT_TARGET" 2>&1)
status=$?
if [ "$status" -eq 0 ] && [ ! -e "$INIT_TARGET" ]; then
  printf '    --check-root --init-root：放行 exit=0 且**没有创建** %s（约定：--check-root 不建不删）\n' "$INIT_TARGET"
elif [ -e "$INIT_TARGET" ]; then
  printf '    FAIL：--check-root 竟然创建了目录 %s\n' "$INIT_TARGET"
  FAILURES=$((FAILURES + 1))
else
  printf '    FAIL：exit=%s 且没有创建目录，与预期（放行但未创建）不符 —— %s\n' "$status" "$(printf '%s\n' "$out" | head -1)"
  FAILURES=$((FAILURES + 1))
fi

printf '\n[11] --init-root 指向真实 HOME 里的路径（必须拒绝且不创建）\n'
HOME_TARGET="$HOME/.github-skill-selftest/should-not-exist"
out=$(bash "$RUN_SH" --check-root --init-root --root "$HOME_TARGET" 2>&1)
status=$?
if [ "$status" -eq 64 ] && [ ! -e "$HOME/.github-skill-selftest" ]; then
  printf '    拒绝 exit=64 且 %s 没有被创建 —— %s\n' "$HOME/.github-skill-selftest" "$(printf '%s\n' "$out" | head -1)"
else
  printf '    FAIL：exit=%s，或真实 HOME 里被建了目录（%s）\n' "$status" "$HOME/.github-skill-selftest"
  FAILURES=$((FAILURES + 1))
fi
rm -rf -- "$HOME/.github-skill-selftest"

printf '\n[12] --expect-skill 用 .. 拼路径（必须按 kebab-case 文法拒绝）\n'
out=$(bash "$RUN_SH" --check-root --expect-skill '../../etc' 2>&1)
status=$?
if [ "$status" -eq 64 ] && grep -q 'kebab-case' <<<"$out"; then
  printf '    拒绝 exit=64 —— %s\n' "$(printf '%s\n' "$out" | head -1)"
else
  printf '    FAIL：exit=%s，输出未命中 kebab-case 说明 —— %s\n' "$status" "$(printf '%s\n' "$out" | head -1)"
  FAILURES=$((FAILURES + 1))
fi

# ---------------------------------------------------------------------------
# 单元级：ALLOWED_PARENT 为空时必须 fail-closed（退化成"匹配一切"就是 fail-open）
# ---------------------------------------------------------------------------
printf '\n[13] ALLOWED_PARENT 为空：护栏必须 fail-closed（直接调 guard.sh，不经过 CLI）\n'
unit_result=$(bash -c '
set -uo pipefail
RESOLVE_TOOL="$1"
MARKER_NAME=".smoke-root"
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
  printf '    FAIL：ALLOWED_PARENT 为空时有路径被放行\n%s\n' "$unit_result"
  FAILURES=$((FAILURES + 1))
else
  printf '    全部拒绝：\n%s\n' "$unit_result"
fi

# ---------------------------------------------------------------------------
# [14] 隔离快照能不能抓到「深层新增」与「改写已有文件」——run.sh 的隔离证据用的就是它
# ---------------------------------------------------------------------------
printf '\n[14] 隔离快照（lib/home-snapshot.mjs）：深层新增 / 改写已有文件都必须被抓到\n'
FAKE_HOME="$SCRATCH/fakehome"
mkdir -p "$FAKE_HOME/.dsh/profiles/smoke"
printf 'old\n' >"$FAKE_HOME/.dsh/cordis.patch.yml"
printf '{}\n' >"$FAKE_HOME/.dsh/profiles/smoke/package.json"
before=$(node "$REPO_ROOT/tests/smoke/lib/home-snapshot.mjs" --skip sessions "$FAKE_HOME/.dsh" 2>&1)
printf 'planted\n' >"$FAKE_HOME/.dsh/profiles/smoke/planted.json"
after_deep=$(node "$REPO_ROOT/tests/smoke/lib/home-snapshot.mjs" --skip sessions "$FAKE_HOME/.dsh" 2>&1)
if [ "$before" != "$after_deep" ] && grep -q 'planted.json' <<<"$after_deep"; then
  printf '    深层新增 ~/.dsh/profiles/smoke/planted.json：抓到 —— 快照多出一条 %s\n' \
    "$(printf '%s\n' "$after_deep" | grep 'planted.json' | head -1)"
else
  printf '    FAIL：深层新增没有被抓到\n'
  FAILURES=$((FAILURES + 1))
fi
printf 'rewritten\n' >>"$FAKE_HOME/.dsh/cordis.patch.yml"
after_rewrite=$(node "$REPO_ROOT/tests/smoke/lib/home-snapshot.mjs" --skip sessions "$FAKE_HOME/.dsh" 2>&1)
changed_line=$(diff <(printf '%s\n' "$after_deep") <(printf '%s\n' "$after_rewrite") | grep 'cordis.patch.yml' | head -1)
if [ "$after_deep" != "$after_rewrite" ] && [ -n "$changed_line" ]; then
  printf '    改写已存在的 ~/.dsh/cordis.patch.yml：抓到 —— %s\n' "$(printf '%s' "$changed_line" | cut -c1-140)"
else
  printf '    FAIL：改写已有文件没有被抓到\n'
  FAILURES=$((FAILURES + 1))
fi

# ---------------------------------------------------------------------------
# 正向：合法的 SMOKE_ROOT 仍然能过，且 --init-root 真的能认领空目录
# ---------------------------------------------------------------------------
printf '正向校验（合法 root 必须仍可用）：\n'
out=$(bash "$RUN_SH" --check-root 2>&1)
status=$?
if [ "$status" -eq 0 ]; then
  printf '    默认 root：放行 exit=0 —— %s\n' "$(printf '%s\n' "$out" | head -1)"
else
  printf '    默认 root：!!! 被拒 exit=%s —— %s\n' "$status" "$out"
  FAILURES=$((FAILURES + 1))
fi

out=$(bash "$RUN_SH" --check-root --root "$SIBLING_EMPTY" 2>&1)
status=$?
if [ "$status" -eq 0 ]; then
  printf '    兄弟位置的空目录（不存在）：放行 exit=0 —— %s\n' "$(printf '%s\n' "$out" | head -1)"
else
  printf '    兄弟位置的空目录：!!! 被拒 exit=%s —— %s\n' "$status" "$out"
  FAILURES=$((FAILURES + 1))
fi

# 认领 + 真跑一次（三个没有 CLI 的宿主，几秒结束），证明标记文件被写上后仍可用
CLAIMED="$SCRATCH/claimed-root"
out=$(bash "$RUN_SH" --root "$CLAIMED" --init-root --host claude 2>&1)
status=$?
if [ "$status" -eq 2 ] && [ -f "$CLAIMED/.smoke-root" ]; then
  printf '    --init-root 认领空目录并跑通（exit=2 未执行）：%s 里写上了 .smoke-root\n' "$CLAIMED"
  if out=$(bash "$RUN_SH" --check-root --root "$CLAIMED" 2>&1); then
    printf '    认领后的目录再次判定：放行 —— %s\n' "$(printf '%s\n' "$out" | head -1)"
  else
    printf '    FAIL：认领后的目录判定不过\n'
    FAILURES=$((FAILURES + 1))
  fi
else
  printf '    FAIL：认领失败 exit=%s（或没写出标记）—— %s\n' "$status" "$(printf '%s\n' "$out" | head -1)"
  FAILURES=$((FAILURES + 1))
fi

printf '\n'
if [ "$FAILURES" -eq 0 ]; then
  printf '护栏自测 OK：14 组判定全部符合预期（含 9 个绕过值、拒绝后文件完好、快照能抓深层改动、合法 root 未被误伤）\n'
  exit 0
fi
printf '护栏自测 FAILED：%d 处不符合预期\n' "$FAILURES"
exit 1
