#!/usr/bin/env bash
# tests/smoke/selftest-guard.sh —— 删除护栏自测（第 1 轮打回的那个 blocker）
#
# 目的：把评审点名的绕过值逐条摊开——「第 1 轮实现放不放行」「当前实现放不放行」，
# 并保证当前实现**不删任何东西**就给出拒绝结论。
#
# 做法：
#   - 「修复前」跑的是第 1 轮的护栏逻辑**逐字副本**（legacy_guard_verdict），只判定、不删除。
#     它返回 0 就等于"当年会走到 rm -rf"。
#   - 「修复后」跑 `run.sh --check-root`：只做规范化 + 白名单判定，不建目录、不删目录。
#
# 退出码：0 = 全部符合预期（旧实现放行、新实现拒绝）；1 = 有偏差。
#
# 用法：bash tests/smoke/selftest-guard.sh

set -uo pipefail

if [ "${BASH_VERSINFO[0]:-0}" -lt 4 ]; then
  printf 'selftest-guard.sh: 需要 bash >= 4，当前是 %s\n' "${BASH_VERSION:-unknown}" >&2
  exit 64
fi

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
RUN_SH="$REPO_ROOT/tests/smoke/run.sh"
FAILURES=0

# ---------------------------------------------------------------------------
# 第 1 轮实现的护栏（逐字副本，仅供对照；本函数从不删除任何东西）
# ---------------------------------------------------------------------------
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

# ---------------------------------------------------------------------------
# 绕过值夹具
# ---------------------------------------------------------------------------
SCRATCH="$REPO_ROOT/../.smoke-selftest"
rm -rf -- "$SCRATCH"
mkdir -p "$SCRATCH"
ln -sfn /home/node "$SCRATCH/link-to-home"

# 只由 trap 调用，所以从源码里看不出调用点
# shellcheck disable=SC2329
cleanup() {
  rm -f -- "$SCRATCH/link-to-home"
  rm -rf -- "$SCRATCH"
}
trap cleanup EXIT

CASES=(
  "/workspace/|尾斜杠：字面串比较漏掉"
  "/workspace/.|点号路径：字面串比较漏掉"
  "${REPO_ROOT}/|交付 worktree 本体（尾斜杠绕过 REPO_ROOT 等值比较）"
  "/tmp/../home/node|.. 段：同时绕过黑名单与两级深度启发式"
  "/home/node|/home 被挡但 /home/node 不挡"
  "/home/node/.agents/skills|用户级技能目录本体"
  "${SCRATCH}/link-to-home/smoke|父目录是指向 /home/node 的符号链接"
)

printf '护栏自测：repo=%s\n' "$REPO_ROOT"
printf '规则：默认/显式 root 必须在 %s/ 之下；显式 --root 也可用 .smoke-root 标记认领；\n' "$(cd "$REPO_ROOT/.." && pwd -P)"
printf '      仓库自身与其祖先、以及仓库内部的路径一律拒绝；每个 rm 目标都过同一个 guard_deletable。\n\n'

index=0
for entry in "${CASES[@]}"; do
  index=$((index + 1))
  value=${entry%%|*}
  label=${entry#*|}
  printf '[%d] 值：%s\n    场景：%s\n' "$index" "$value" "$label"

  if legacy_guard_verdict "$value"; then
    printf '    修复前（第 1 轮字面黑名单）：进删除 —— legacy_guard_verdict 放行，当年会执行 rm -rf\n'
    legacy_ok=1
  else
    printf '    修复前（第 1 轮字面黑名单）：拒绝（该值当年不构成绕过，留作对照）\n'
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

  # 前 6 条是评审点名的绕过值：旧实现必须放行（否则说明对照本身没测到点上），新实现必须拒绝。
  if [ "$index" -le 6 ]; then
    if [ "$legacy_ok" -ne 1 ]; then
      printf '    FAIL：这一条旧实现本来就拒绝，不能作为"绕过"对照\n'
      FAILURES=$((FAILURES + 1))
    fi
  fi
  if [ "$fixed_ok" -ne 1 ]; then
    printf '    FAIL：当前实现没有拒绝这个值\n'
    FAILURES=$((FAILURES + 1))
  fi
  printf '\n'
done

# ---------------------------------------------------------------------------
# 正向：合法的 SMOKE_ROOT 仍然能过（护栏不能把正常用法也挡掉）
# ---------------------------------------------------------------------------
printf '正向校验（合法 root 必须仍可用）：\n'
output=$(bash "$RUN_SH" --check-root 2>&1)
status=$?
if [ "$status" -eq 0 ]; then
  printf '    默认 root：放行 exit=0 —— %s\n' "$(printf '%s\n' "$output" | head -1)"
else
  printf '    默认 root：!!! 被拒 exit=%s —— %s\n' "$status" "$output"
  FAILURES=$((FAILURES + 1))
fi

# 正向 a：仓库旁（白名单前缀之内）的根，不需要标记文件
LEGAL_SIBLING="$REPO_ROOT/../.smoke-selftest-sibling"
rm -rf -- "$LEGAL_SIBLING"
output=$(bash "$RUN_SH" --check-root --root "$LEGAL_SIBLING" 2>&1)
status=$?
if [ "$status" -eq 0 ]; then
  printf '    显式 --root（仓库旁，白名单前缀内）：放行 exit=0 —— %s\n' "$(printf '%s\n' "$output" | head -1)"
else
  printf '    显式 --root（仓库旁）：!!! 被拒 exit=%s —— %s\n' "$status" "$output"
  FAILURES=$((FAILURES + 1))
fi
rm -rf -- "$LEGAL_SIBLING"

# 正向 b：仓库外（白名单前缀之外）的空目录，用 --init-root 写标记文件认领
LEGAL_CUSTOM='/workspace/.agent-env/github-skill/selftest-root'
rm -rf -- "$LEGAL_CUSTOM"
output=$(bash "$RUN_SH" --check-root --init-root --root "$LEGAL_CUSTOM" 2>&1)
status=$?
if [ "$status" -eq 0 ]; then
  printf '    显式 --root + --init-root（仓库外空目录）：放行 exit=0 —— %s\n' "$(printf '%s\n' "$output" | head -1)"
else
  printf '    显式 --root + --init-root：!!! 被拒 exit=%s —— %s\n' "$status" "$output"
  FAILURES=$((FAILURES + 1))
fi
# 只删我们自己刚认领的那个目录（先确认它里面只有标记文件）
if [ -d "$LEGAL_CUSTOM" ] && [ -f "$LEGAL_CUSTOM/.smoke-root" ] &&
   [ -z "$(find "$LEGAL_CUSTOM" -mindepth 1 -maxdepth 1 ! -name .smoke-root)" ]; then
  rm -rf -- "$LEGAL_CUSTOM"
fi

printf '\n'
if [ "$FAILURES" -eq 0 ]; then
  printf '护栏自测 OK：%d 条绕过值全部被当前实现拒绝，合法 root 未被误伤\n' "${#CASES[@]}"
  exit 0
fi
printf '护栏自测 FAILED：%d 处不符合预期\n' "$FAILURES"
exit 1
