#!/usr/bin/env bash
# tests/smoke/lib/guard.sh —— 删除/写入护栏（run.sh 与 selftest-guard.sh 共用）
#
# 本文件只判定，不删除、不创建。判定通过后 guard_deletable 把**规范化后的**路径放进
# LAST_GUARDED_PATH，调用方只许对这个值执行 rm —— 校验与删除是同一个字符串。
#
# 写法约定：每个拒绝分支都是 `guard_reject "原因"; return 1`。
# 少了 return 就等于 fail-open —— 函数里 guard_reject 的返回值不会中断执行（第 2 轮踩过）。
#
# 调用方必须先设置这些变量（run.sh / selftest-guard.sh 各自负责）：
#   RESOLVE_TOOL       resolve-path.mjs 的绝对路径
#   REPO_ROOT          仓库根（worktree 也算）
#   ALLOWED_PARENT     位置白名单前缀（通常是 <repo>/..），空值必须 fail-closed
#   SMOKE_ROOT         候选根（guard_deletable 判断"在它之下"）
#   ROOT_VALIDATED     1 = SMOKE_ROOT 已过 guard_smoke_root_ok
#   MARKER_NAME        标记文件名（.smoke-root）
#   MARKER_CONTENT     标记文件的**唯一合法内容**（github-skill-smoke-root v1）
#   ROOT_EXPLICIT      1 = 用户显式给了 --root / SMOKE_ROOT
#   INIT_ROOT          1 = 用户要求认领（--init-root）
#   HOME / PARENT_DSH_HOME / PARENT_AGENTS_HOME   真实目录（认领时不许往里写）
#
# 判据分三层，缺一不可：
#   A 基本形状 + ALLOWED_PARENT 可用（否则 fail-closed）
#   B **与位置无关的内容判据**：含 .git 的目录、非空又没有**合法**标记文件的目录，一律不许当冒烟根
#     —— 这一条挡的是"兄弟目录里的别的卡 worktree"，位置白名单单独挡不住它
#   C 位置白名单：<repo>/.. 之下；或用合法标记认领；--init-root 只认领 $PWD/$TMPDIR/$RUNNER_TEMP
#     之下的空目录，且系统目录前缀直接拒

# GUARD_REASON / LAST_GUARDED_PATH 是"返回值通道"，由调用方（run.sh）消费，本文件只写不读
# shellcheck disable=SC2034
GUARD_REASON=''
LAST_GUARDED_PATH=''
MARKER_NAME=${MARKER_NAME:-.smoke-root}
MARKER_CONTENT=${MARKER_CONTENT:-github-skill-smoke-root v1}

guard_resolve() { node "$RESOLVE_TOOL" "$1"; }

guard_reject() { # 只设置原因并返回 1；调用方必须自己 return 1（见文件头）
  GUARD_REASON=$1
  return 1
}

# parent 是否严格包含 child（parent 必须是非空绝对路径，否则不构成包含关系 → fail-closed）
guard_path_contains() {
  local parent=$1
  local child=$2
  [ -n "$parent" ] || return 1
  [ "${parent:0:1}" = '/' ] || return 1
  [ -n "$child" ] || return 1
  [ "$parent" != "$child" ] || return 1
  case "$child/" in
    "$parent"/*) return 0 ;;
  esac
  return 1
}

# 标记文件是否合法：必须是普通文件（符号链接不算）、内容必须与 MARKER_CONTENT 完全一致。
# 光"存在"不够——任意 touch 一个空文件就能接管一个有内容的目录，那等于没护栏。
guard_marker_ok() { # <目录>
  local marker="$1/$MARKER_NAME" content
  [ -e "$marker" ] || return 1
  [ -L "$marker" ] && return 1
  [ -f "$marker" ] || return 1
  content=$(cat -- "$marker" 2>/dev/null) || return 1
  [ "$content" = "$MARKER_CONTENT" ]
}

guard_is_real_dir() { # candidate 是否落在真实目录树（HOME / dsh 根 / agents 根）里
  local real=$1
  local candidate=$2
  [ -n "$real" ] || return 1
  local resolved
  resolved=$(guard_resolve "$real" 2>/dev/null) || return 1
  [ -n "$resolved" ] || return 1
  if [ "$candidate" = "$resolved" ]; then return 0; fi
  guard_path_contains "$resolved" "$candidate"
}

# 系统目录前缀：认领一律拒（与 $PWD/$TMPDIR/$RUNNER_TEMP 是否覆盖无关）。
guard_system_prefix_ok() { # <normalized candidate>
  local candidate=$1
  local prefix
  for prefix in /etc /usr /bin /sbin /var /opt /root /home /proc /sys /dev /boot /lib /lib64; do
    if [ "$candidate" = "$prefix" ] || guard_path_contains "$prefix" "$candidate"; then
      guard_reject "--init-root 拒绝系统目录前缀 $prefix：$candidate"
      return 1
    fi
  done
  return 0
}

# 认领位置白名单：只允许 $PWD / $TMPDIR / $RUNNER_TEMP 之下。
guard_claim_location_ok() { # <normalized candidate>
  local candidate=$1
  local base resolved allowed=0
  for base in "$PWD" "${TMPDIR:-}" "${RUNNER_TEMP:-}"; do
    [ -n "$base" ] || continue
    resolved=$(guard_resolve "$base" 2>/dev/null) || continue
    [ -n "$resolved" ] || continue
    if [ "$candidate" = "$resolved" ] || guard_path_contains "$resolved" "$candidate"; then
      allowed=1
      break
    fi
  done
  if [ "$allowed" -ne 1 ]; then
    guard_reject "--init-root 只允许认领 \$PWD / \$TMPDIR / \$RUNNER_TEMP 之下的空目录；$candidate 不在其中（要认领仓库外目录，先 cd 到它的父目录再跑）"
    return 1
  fi
  return 0
}

guard_smoke_root_ok() { # <normalized>；0 = 允许当 SMOKE_ROOT（也就是允许被整体删除）
  local candidate=$1
  local stranger

  # --- A 基本形状 ---------------------------------------------------------
  if [ -z "$ALLOWED_PARENT" ] || [ "${ALLOWED_PARENT:0:1}" != '/' ]; then
    guard_reject "内部错误：ALLOWED_PARENT 不可用（'$ALLOWED_PARENT'），护栏 fail-closed"
    return 1
  fi
  if [ -z "$candidate" ]; then
    guard_reject 'SMOKE_ROOT 为空'
    return 1
  fi
  if [ "${candidate:0:1}" != '/' ]; then
    guard_reject "SMOKE_ROOT 必须是绝对路径：$candidate"
    return 1
  fi
  if [ "$candidate" = '/' ]; then
    guard_reject '不能是文件系统根 /'
    return 1
  fi
  if [ "$candidate" = "$ALLOWED_PARENT" ]; then
    guard_reject "不能是 $ALLOWED_PARENT 本身：本脚本会先删掉 SMOKE_ROOT"
    return 1
  fi
  if [ "$candidate" = "$REPO_ROOT" ]; then
    guard_reject "不能是仓库根本身 $REPO_ROOT"
    return 1
  fi
  if guard_path_contains "$candidate" "$REPO_ROOT"; then
    guard_reject "$candidate 是仓库根的祖先，删它会连 $REPO_ROOT 一起删掉"
    return 1
  fi
  if guard_path_contains "$REPO_ROOT" "$candidate"; then
    guard_reject "$candidate 落在仓库内（$REPO_ROOT 之下），删它会动到检出内容"
    return 1
  fi

  # --- B 与位置无关的内容判据 ---------------------------------------------
  # 位置白名单挡不住「兄弟目录」：本仓所有 worktree 都是兄弟。所以除「不存在」「空目录」
  # 「有合法标记」之外，任何有内容的目录都不许当冒烟根。
  if [ -e "$candidate" ]; then
    if [ ! -d "$candidate" ]; then
      guard_reject "存在但不是目录：$candidate"
      return 1
    fi
    if [ -e "$candidate/.git" ]; then
      guard_reject "含 .git：$candidate 看起来是一份 git 检出（别人的 worktree 或 clone），拒绝把它当冒烟根"
      return 1
    fi
    if ! guard_marker_ok "$candidate"; then
      if [ -e "$candidate/$MARKER_NAME" ]; then
        guard_reject "$candidate 里的 $MARKER_NAME 不是合法标记（内容必须是 '$MARKER_CONTENT' 且不能是符号链接）：拒绝把它当冒烟根"
        return 1
      fi
      stranger=$(find "$candidate" -mindepth 1 -maxdepth 1 ! -name "$MARKER_NAME" -print -quit 2>/dev/null)
      if [ -n "$stranger" ]; then
        guard_reject "存在且非空、又没有合法 $MARKER_NAME 标记（例如 $(basename "$stranger")）：拒绝把有内容的目录当冒烟根"
        return 1
      fi
    fi
  fi

  # --- C 位置白名单 / 认领 -----------------------------------------------
  # 认领（--init-root）的额外限制**先判**，且不受"是否落在白名单前缀下"影响：
  # 否则 HOME 恰好也在白名单前缀里时（例如 clone 在 /tmp、HOME 也在 /tmp），
  # 真实目录保护会被"位置放行"提前短路掉。
  if [ "$INIT_ROOT" -eq 1 ]; then
    local real
    for real in "$HOME" "$PARENT_DSH_HOME" "$PARENT_AGENTS_HOME"; do
      if guard_is_real_dir "$real" "$candidate"; then
        guard_reject "--init-root 拒绝在真实目录 $real 里认领（那是本机 harness 的配置树）"
        return 1
      fi
    done
    guard_system_prefix_ok "$candidate" || return 1
    if guard_path_contains "$ALLOWED_PARENT" "$candidate"; then
      return 0
    fi
    guard_claim_location_ok "$candidate" || return 1
    return 0
  fi
  if guard_path_contains "$ALLOWED_PARENT" "$candidate"; then
    return 0
  fi
  if [ "$ROOT_EXPLICIT" -ne 1 ]; then
    guard_reject "默认 SMOKE_ROOT 必须落在 $ALLOWED_PARENT/ 之下，实际是 $candidate"
    return 1
  fi
  if guard_marker_ok "$candidate"; then
    return 0
  fi
  guard_reject "显式 --root 只允许落在 $ALLOWED_PARENT/ 之下，或目录内含合法 $MARKER_NAME 标记；$candidate 都没有（想认领空目录就加 --init-root）"
  return 1
}

guard_deletable() { # <path>；0 = 可以删，规范化结果在 LAST_GUARDED_PATH
  local resolved
  resolved=$(guard_resolve "$1" 2>/dev/null) || {
    guard_reject "路径解析失败：$1"
    return 1
  }
  if [ "$resolved" = "$SMOKE_ROOT" ]; then
    if [ "$ROOT_VALIDATED" -ne 1 ]; then
      guard_reject "SMOKE_ROOT 还没过 root 校验"
      return 1
    fi
    LAST_GUARDED_PATH=$resolved
    return 0
  fi
  if guard_path_contains "$SMOKE_ROOT" "$resolved"; then
    LAST_GUARDED_PATH=$resolved
    return 0
  fi
  guard_reject "不在 SMOKE_ROOT（$SMOKE_ROOT）之下：$resolved（规范化后越界）"
  return 1
}
