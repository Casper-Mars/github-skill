#!/usr/bin/env bash
# _lib.sh —— 四条只读上下文脚本共用的内部库，不是入口（被 preflight / repo-context /
# pr-context / review-threads 用 source 载入，直接执行只会输出一行说明封套）。
#
# 契约来源：多宿主适配技术方案 §5.1（输出封套、7 个闭合退出码、仓库解析三级顺序）
#           与 §6.3（失败路径逐条对应退出码）。
# 退出码：契约内失败只用 0 / 4 / 10 / 11 / 12 / 20 / 21 / 30，且码与 error.code 一一对应
#         （4 usage / 10 dep_missing / 11 unauth / 12 scope_missing / 20 repo_unreachable /
#          21 not_found / 30 rate_limited）。1 按 §5.1 注「留给脚本内部意外错误（未捕获），
#          不在契约内」，只用于脚本缺陷兜底：此时仍输出单行 JSON 封套（error.code=internal_error、
#          detail.internal=true），stderr 保留 k=v 诊断，CI 遇到 1 即判失败并要求修脚本。
# 只读：不调用任何 gh 写子命令、不改任何远端状态、不在仓库内落文件；唯一写盘位置是
#       系统临时目录里的一个临时目录（存 gh 的 stderr），退出时删除。
# 凭据：不读取、不拼接、不回显令牌与认证头；stderr 只写 k=v 诊断行。
#
# 依赖：bash / git / gh / jq（后两者缺失按 10 报）。不引入 node 与任何第三方库。

GHSKILL_SCHEMA_VERSION=1
GHSKILL_DEFAULT_TIMEOUT=30
GHSKILL_DEFAULT_MAX_BYTES=32768

# ---------------------------------------------------------------------------
# 基础设施
# ---------------------------------------------------------------------------

gs_have() { command -v "$1" >/dev/null 2>&1; }

gs_now_ms() {
  local raw
  raw=$(date +%s%3N 2>/dev/null) || raw=""
  case "$raw" in
    '' | *[!0-9]*)
      raw=$(date +%s 2>/dev/null) || return 0
      printf '%s000' "$raw"
      ;;
    *) printf '%s' "$raw" ;;
  esac
}

gs_positive_int() { # $1 原始值 $2 缺省值
  case "${1:-}" in
    '' | *[!0-9]* | 0) printf '%s' "$2" ;;
    *) printf '%s' "$1" ;;
  esac
}

gs_init() { # $1 = 脚本短名（preflight / repo-context / pr-context / review-threads）
  GS_SCRIPT=${1:-unknown}
  GS_EMITTED=0
  GS_START_ISO=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null) || GS_START_ISO=""
  GS_START_MS=$(gs_now_ms)
  GS_HOST=${GH_HOST:-github.com}
  GS_TIMEOUT=$(gs_positive_int "${GHSKILL_TIMEOUT:-}" "$GHSKILL_DEFAULT_TIMEOUT")
  GS_MAX_BYTES=$(gs_positive_int "${GHSKILL_MAX_BYTES:-}" "$GHSKILL_DEFAULT_MAX_BYTES")
  GS_OUT=""
  GS_ERR=""
  GS_RC=0
  GS_TIMED_OUT=0
  GS_STATUS=""
  GS_BODY=""
  GS_CTX='{}'
  GS_TMP=""
  if gs_have mktemp; then GS_TMP=$(mktemp -d 2>/dev/null) || GS_TMP=""; fi
  if [ -n "${GS_TMP:-}" ]; then
    GS_ERR_FILE="$GS_TMP/gh.stderr"
  else
    GS_ERR_FILE=/dev/null
  fi
  trap gs_on_exit EXIT
  set -o pipefail
}

gs_cleanup() {
  case "${GS_TMP:-}" in
    '' | /) return 0 ;;
  esac
  if [ -d "${GS_TMP:-}" ]; then
    rm -rf -- "$GS_TMP" 2>/dev/null || true
  fi
  GS_TMP=""
  GS_ERR_FILE=/dev/null
  return 0
}

gs_on_exit() {
  local rc=$?
  if [ "${GS_EMITTED:-0}" != 1 ]; then
    GS_EMITTED=1
    # 契约内的可预期失败都在各自分支 emit 过了，走到这里只剩脚本缺陷：按方案 §5.1 注给 1。
    # 先清临时目录再输出，保证错误路径也不留 tmp.*
    gs_cleanup
    gs_fail 1 internal_error "脚本内部意外错误（未捕获，原退出码 ${rc}）：请修脚本" '{"internal":true}'
  fi
  gs_cleanup
  exit "$rc"
}

gs_diag() { # $1 = 退出码；stderr 只写这一行 k=v
  local code=$1 now dur=0
  now=$(gs_now_ms)
  if [ -n "${GS_START_MS:-}" ] && [ -n "${now:-}" ]; then
    dur=$((now - GS_START_MS))
  fi
  printf 'ts=%s script=%s exit=%s dur_ms=%s host=%s\n' \
    "${GS_START_ISO:-unknown}" "${GS_SCRIPT:-unknown}" "$code" "$dur" "${GS_HOST:-unknown}" >&2
}

gs_bytes() {
  local n
  n=$(printf '%s' "$1" | wc -c 2>/dev/null)
  n=${n//[!0-9]/}
  printf '%s' "${n:-0}"
}

# ---------------------------------------------------------------------------
# 封套：截断 + 单行 stdout + 诊断行 + 退出
# ---------------------------------------------------------------------------

gs_merge_json() { # stdin = 左值 json，$1 = 要并入的对象；任一侧不是对象时返回左值
  jq -c --argjson extra "${1:-null}" '
    if type == "object" and ($extra | type) == "object" then . + $extra else . end
  ' 2>/dev/null
}

gs_shrink_json() { # $1 = json $2 = 上限字节；逐级收缩直到落进硬上限，全程写回 truncated 与总数
  local json=$1 max=$2 key stage=arrays i=0
  while [ "$(gs_bytes "$json")" -gt "$max" ] && [ "$i" -lt 24 ]; do
    i=$((i + 1))
    # 第 1 级：多元素数组减半（保留 *_total 与 *_returned）
    key=$(printf '%s' "$json" | jq -r '[to_entries[] | select((.value | type) == "array") | select((.value | length) > 1) | .key] | first // ""' 2>/dev/null) || key=""
    if [ -n "$key" ]; then
      json=$(printf '%s' "$json" | jq -c --arg k "$key" '
        . as $o
        | ($o[$k] | length) as $n
        | (($n / 2) | floor) as $keep
        | .[$k] = $o[$k][0:$keep]
        | .truncated = true
        | .[$k + "_total"] = ($o[$k + "_total"] // $n)
        | .[$k + "_returned"] = $keep
      ' 2>/dev/null) || { printf "%s" "$json"; return 0; }
      continue
    fi
    # 第 2 级：只剩一个元素的数组清空
    key=$(printf '%s' "$json" | jq -r '[to_entries[] | select((.value | type) == "array") | select((.value | length) == 1) | .key] | first // ""' 2>/dev/null) || key=""
    if [ -n "$key" ]; then
      json=$(printf '%s' "$json" | jq -c --arg k "$key" '
        . as $o
        | .[$k] = []
        | .truncated = true
        | .[$k + "_total"] = ($o[$k + "_total"] // ($o[$k] | length))
        | .[$k + "_returned"] = 0
      ' 2>/dev/null) || { printf "%s" "$json"; return 0; }
      continue
    fi
    # 第 3 级：截断超长字符串（保留前 128 字符）
    if [ "$stage" = arrays ]; then
      stage=strings
      json=$(printf '%s' "$json" | jq -c '
        with_entries(
          if (.value | type) == "string" and (.value | length) > 128
          then .value = (.value[0:128])
          else . end
        )
        | .truncated = true
      ' 2>/dev/null) || { printf "%s" "$json"; return 0; }
      continue
    fi
    # 第 4 级：数组清空、长字符串截 128，字段与总数全保留
    if [ "$stage" = strings ]; then
      stage=minimal
      json=$(printf '%s' "$json" | jq -c '
        with_entries(
          if (.value | type) == "array" then .value = []
          elif (.value | type) == "string" and (.value | length) > 128 then .value = .value[0:128]
          else . end
        )
        | .truncated = true
      ' 2>/dev/null) || { printf "%s" "$json"; return 0; }
      continue
    fi
    # 第 5 级：只保留识别字段（编号 / 仓库 / 计数）与 *_total、*_returned
    if [ "$stage" = minimal ]; then
      stage=skeleton
      json=$(printf '%s' "$json" | jq -c '
        with_entries(
          select(
            (.key as $k | ["schema_version", "ok", "error", "number", "repo", "repo_source", "counts", "truncated", "payload_omitted"] | index($k) != null)
            or (.key | endswith("_total"))
            or (.key | endswith("_returned"))
          )
          | if (.value | type) == "string" and (.value | length) > 64 then .value = .value[0:64] else . end
        )
        | .truncated = true
        | .payload_omitted = true
      ' 2>/dev/null) || { printf "%s" "$json"; return 0; }
      continue
    fi
    # 第 6 级：只剩骨架识别字段（编号 / 仓库 / 总数），保证落进硬上限
    json=$(printf '%s' "$json" | jq -c '
      {schema_version: (.schema_version // 1), ok: (.ok // false), truncated: true, payload_omitted: true}
      + (if (.number | type) == "number" then {number: .number} else {} end)
      + (if (.repo | type) == "string" then {repo: (.repo[0:64])} else {} end)
      + (with_entries(select(.key | endswith("_total"))))
    ' 2>/dev/null) || { printf "%s" "$json"; return 0; }
    break
  done
  printf '%s' "$json"
}

# 输出体积的下限说明：GHSKILL_MAX_BYTES 再小，封套本身（schema_version / ok / truncated
# 及必要识别字段）也无法压到上限以下——最小封套长度就是输出下限，payload 部分会被削到只剩
# 骨架（见 gs_shrink_json 第 5/6 级），但契约字段不会为了凑字节数被删掉。
gs_emit() { # $1 = json $2 = 退出码
  local json=$1 code=$2
  GS_EMITTED=1
  json=${json//$'\n'/}
  json=${json//$'\r'/}
  if [ "$(gs_bytes "$json")" -gt "${GS_MAX_BYTES:-32768}" ] && gs_have jq; then
    json=$(gs_shrink_json "$json" "$GS_MAX_BYTES")
  fi
  gs_diag "$code"
  printf '%s\n' "$json"
  exit "$code"
}

gs_static_envelope() { # $1 退出码 $2 error.code $3 message；jq 不可用时的静态封套，码与 code 一一对应
  local num=$1 ec=$2 msg=$3 reset_at
  case "${num}:${ec}" in
    4:usage) printf '%s' '{"schema_version":1,"ok":false,"error":{"code":"usage","message":"入参错误"}}' ;;
    10:dep_missing) printf '%s' '{"schema_version":1,"ok":false,"error":{"code":"dep_missing","message":"必需依赖缺失","detail":{"dep":"gh"}}}' ;;
    11:unauth) printf '%s' '{"schema_version":1,"ok":false,"error":{"code":"unauth","message":"gh 未认证或凭据已失效"}}' ;;
    12:scope_missing) printf '%s' '{"schema_version":1,"ok":false,"error":{"code":"scope_missing","message":"凭据权限不足"}}' ;;
    20:repo_unreachable) printf '%s' '{"schema_version":1,"ok":false,"error":{"code":"repo_unreachable","message":"目标仓库不可达（不存在、无权限或网络失败）"}}' ;;
    21:not_found) printf '%s' '{"schema_version":1,"ok":false,"error":{"code":"not_found","message":"目标对象不存在"}}' ;;
    30:rate_limited)
      reset_at=""
      if date -u -d "@0" +%Y >/dev/null 2>&1; then
        reset_at=$(date -u -d "@$(( $(date +%s 2>/dev/null || echo 0) + 60 ))" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null) || reset_at=""
      fi
      if [ -n "$reset_at" ]; then
        printf '{"schema_version":1,"ok":false,"error":{"code":"rate_limited","message":"触发 GitHub 限流"},"rate_limit":{"reset_at":"%s"}}\n' "$reset_at"
      else
        printf '%s' '{"schema_version":1,"ok":false,"error":{"code":"rate_limited","message":"触发 GitHub 限流","detail":{"rate_limit_unavailable":true}}}'
      fi
      ;;
    1:internal_error) printf '%s' '{"schema_version":1,"ok":false,"error":{"code":"internal_error","message":"脚本内部意外错误（未捕获）：请修脚本","detail":{"internal":true}}}' ;;
    *) printf '{"schema_version":1,"ok":false,"error":{"code":"internal_error","message":"脚本内部意外错误（未捕获）","detail":{"internal":true}}}' ;;
  esac
}

gs_fail() { # $1 退出码 $2 error.code $3 message $4 detail(json) $5 extra(json)
  local num=$1 ec=$2 msg=$3 detail=${4:-null} extra=${5:-null} json=""
  if gs_have jq; then
    json=$(jq -cn --arg ec "$ec" --arg msg "$msg" \
      --argjson v "$GHSKILL_SCHEMA_VERSION" \
      --argjson d "$detail" --argjson e "$extra" '
        {schema_version: $v, ok: false,
         error: ({code: $ec, message: $msg}
                 + (if $d == null then {} else {detail: $d} end))}
        + (if $e == null then {} else $e end)
      ' 2>/dev/null) || json=""
  fi
  if [ -z "$json" ]; then
    # jq 不可用时用静态封套：退出码与 error.code 仍严格对应，绝不把 4 报成 dep_missing
    json=$(gs_static_envelope "$num" "$ec" "$msg")
  fi
  gs_emit "$json" "$num"
}

gs_fail_rate_limited() { # 30 的统一出口：detail 与顶层都带 rate_limit.reset_at
  local reset_at
  reset_at=$(gs_rate_reset_at)
  gs_fail 30 rate_limited "触发 GitHub 限流（稍后重试，或改走本地 git 信息）" \
    "$(printf '%s' "${GS_CTX:-{\}}" | gs_merge_json "{\"rate_limit\":{\"reset_at\":\"${reset_at}\"}}")" \
    "$(jq -cn --arg r "$reset_at" '{rate_limit: {reset_at: $r}}' 2>/dev/null)"
}

gs_usage() { # $1 = 一句话说明 $2 = 可选 usage 字符串（缺省用调用方设的 GS_USAGE）
  local msg=$1 usage=${2:-${GS_USAGE:-null}} detail='null'
  if [ "$usage" != null ] && gs_have jq; then
    detail=$(jq -cn --arg u "$usage" '{"usage":$u}' 2>/dev/null) || detail='null'
  fi
  gs_fail 4 usage "$msg" "$detail"
}

gs_dep_missing() { # $1 退出码 $2 依赖名 $3 说明；不依赖 jq 也能输出合法封套
  local num=$1 dep=$2 msg=$3 json=""
  GS_EMITTED=1
  if gs_have jq; then
    json=$(jq -cn --arg d "$dep" --arg m "$msg" \
      '{schema_version: 1, ok: false,
        error: {code: "dep_missing", message: $m, detail: {dep: $d}}}' 2>/dev/null) || json=""
  fi
  if [ -z "$json" ]; then
    printf '{"schema_version":1,"ok":false,"error":{"code":"dep_missing","message":"必需依赖缺失","detail":{"dep":"%s"}}}\n' "$dep"
  else
    printf '%s\n' "$json"
  fi
  gs_diag "$num"
  exit "$num"
}

# ---------------------------------------------------------------------------
# 外部命令：超时保护（GHSKILL_TIMEOUT，绝不 hang）
# ---------------------------------------------------------------------------

# 超时判定只认 GS_TIMED_OUT 标记，不用退出码区间猜：
# git 在非 git 目录里返回 128、gh 也可能返回各种非零码，用「-ge 124」会把普通失败误判成超时。
gs_run() { # $@ = 命令；结果写 GS_OUT / GS_ERR / GS_RC / GS_TIMED_OUT
  local rc=0 start end pid waited limit grace outf errf
  GS_OUT=""
  GS_ERR=""
  GS_RC=0
  GS_TIMED_OUT=0
  start=$(gs_now_ms)

  if [ -n "${GS_TMP:-}" ]; then
    # 输出统一落临时文件，不用命令替换接管道：看门狗到点 kill 直接子进程后，
    # 即使孙进程还攥着 fd 也不会让本函数等待（这是没有 timeout(1) 的 macOS 上的主路径）。
    outf="$GS_TMP/stdout"
    errf="$GS_TMP/stderr"
    if : > "$outf" 2>/dev/null; then :; else outf=/dev/null; fi
    if : > "$errf" 2>/dev/null; then :; else errf=/dev/null; fi

    if gs_have timeout; then
      timeout -k 2 "$GS_TIMEOUT" "$@" > "$outf" 2> "$errf"
      rc=$?
    else
      "$@" > "$outf" 2> "$errf" &
      pid=$!
      waited=0
      limit=$((GS_TIMEOUT * 10))
      while kill -0 "$pid" 2>/dev/null; do
        if [ "$waited" -ge "$limit" ]; then
          GS_TIMED_OUT=1
          kill -TERM "$pid" 2>/dev/null || true
          grace=0
          while kill -0 "$pid" 2>/dev/null && [ "$grace" -lt 3 ]; do
            sleep 0.1 2>/dev/null || true
            grace=$((grace + 1))
          done
          kill -KILL "$pid" 2>/dev/null || true
          break
        fi
        sleep 0.1 2>/dev/null || true
        waited=$((waited + 1))
      done
      if [ "$GS_TIMED_OUT" = 1 ]; then
        rc=124
        wait "$pid" 2>/dev/null || true
      else
        wait "$pid"
        rc=$?
      fi
    fi

    GS_OUT=$(cat "$outf" 2>/dev/null) || GS_OUT=""
    GS_ERR=$(cat "$errf" 2>/dev/null) || GS_ERR=""
  else
    # 极端场景（PATH 受限导致建不了临时目录）：退回命令替换，此时只有 timeout(1) 能给保护
    if gs_have timeout; then
      GS_OUT=$(timeout -k 2 "$GS_TIMEOUT" "$@" 2>/dev/null) || rc=$?
    else
      GS_OUT=$("$@" 2>/dev/null) || rc=$?
    fi
  fi

  GS_RC=$rc
  end=$(gs_now_ms)
  # timeout(1) 触发的 124/137 再用墙钟复核：命令自己返回 124 之类不算超时
  case "${rc}" in
    124 | 137)
      if [ "${GS_TIMED_OUT}" = 0 ] && [ -n "${start:-}" ] && [ -n "${end:-}" ]; then
        if [ $((end - start)) -ge $((GS_TIMEOUT * 1000 - 200)) ]; then
          GS_TIMED_OUT=1
        fi
      fi
      ;;
  esac
  return 0
}

gs_http_status() { # $1 = gh api --include 的原始输出 → HTTP 状态码（空表示连接层面失败）
  local first=${1%%$'\n'*}
  case "$first" in
    HTTP/*)
      first=${first#* }
      first=${first%% *}
      ;;
    *) first="" ;;
  esac
  case "$first" in
    '' | *[!0-9]*) printf '' ;;
    *) printf '%s' "$first" ;;
  esac
}

gs_body_of() { # $1 = gh api --include 的原始输出 → 去掉状态行与响应头后的 body
  case "${1:-}" in
    HTTP/*) printf '%s' "$1" | sed '1,/^[[:space:]]*$/d' ;;
    *) printf '%s' "${1:-}" ;;
  esac
}

gs_header() { # $1 = 原始输出 $2 = 小写头名
  local head
  head=$(printf '%s' "${1:-}" | sed -n '2,/^[[:space:]]*$/p')
  printf '%s' "$head" | awk -v want="$2" '
    {
      i = index($0, ":")
      if (i == 0) next
      name = tolower(substr($0, 1, i - 1))
      if (name != want || shown) next
      value = substr($0, i + 1)
      gsub(/^[ \t\r]+/, "", value)
      gsub(/[ \t\r]+$/, "", value)
      print value
      shown = 1
    }'
}

gs_iso_from_epoch() { # $1 = epoch 秒 → ISO8601（用 jq 的 todate，避开 date -d 的 GNU 专有语法）
  local epoch=${1:-}
  case "$epoch" in
    '' | *[!0-9]*) return 0 ;;
  esac
  if gs_have jq; then
    jq -rn --argjson t "$epoch" '$t | todate' 2>/dev/null
  fi
}

gs_rate_reset_at() {
  local raw now reset
  raw=$(gs_header "${GS_OUT:-}" x-ratelimit-reset)
  case "$raw" in
    '' | *[!0-9]*) raw="" ;;
  esac
  reset=$raw
  if [ -z "$reset" ]; then
    now=$(date +%s 2>/dev/null) || now=""
    case "$now" in
      '' | *[!0-9]*) reset="" ;;
      *) reset=$((now + 60)) ;;
    esac
  fi
  gs_iso_from_epoch "$reset"
}

# ---------------------------------------------------------------------------
# gh api 封装 + HTTP 失败统一转码
# ---------------------------------------------------------------------------

gs_gh_api() { # $@ = gh api 参数（内部自动加 --include 以拿到状态码与限流头）
  GS_OUT=""
  GS_ERR=""
  GS_RC=0
  GS_STATUS=""
  GS_BODY=""
  gs_run gh api --include "$@"
  # 超时必须在读状态码之前判：命令挂起时 GS_OUT 可能已经带上了 200 头，按状态码走会误判成仓库问题；
  # 只认 gs_run 置的 GS_TIMED_OUT，不看退出码（git 的 128 之类普通失败不是超时）
  if [ "${GS_TIMED_OUT:-0}" = 1 ]; then
    gs_fail 20 repo_unreachable "外部命令在 ${GS_TIMEOUT}s 内未返回（已按超时终止）" \
      "$(printf '%s' "${GS_CTX:-{\}}" | gs_merge_json "{\"timeout_seconds\":${GS_TIMEOUT},\"timeout\":true}")"
  fi
  GS_STATUS=$(gs_http_status "$GS_OUT")
  GS_BODY=$(gs_body_of "$GS_OUT")
}

gs_fail_status() { # $1 = 404 归属：repo（仓库级）| object（对象级）
  local kind=${1:-repo} status=${GS_STATUS:-} remaining
  if [ "${GS_TIMED_OUT:-0}" = 1 ]; then
    gs_fail 20 repo_unreachable "外部命令在 ${GS_TIMEOUT}s 内未返回（已按超时终止）" \
      "$(printf '%s' "${GS_CTX:-{\}}" | gs_merge_json "{\"timeout_seconds\":${GS_TIMEOUT}}")"
  fi
  case "$status" in
    '')
      gs_fail 20 repo_unreachable "无法连接 GitHub（DNS / 连接失败或超时）" \
        "$(printf '%s' "${GS_CTX:-{\}}" | gs_merge_json '{"network":true}')"
      ;;
    401)
      gs_fail 11 unauth "gh 未认证或凭据已失效" \
        "$(printf '%s' "${GS_CTX:-{\}}" | gs_merge_json '{"hint":"先跑 gh auth login"}')"
      ;;
    403)
      remaining=$(gs_header "${GS_OUT:-}" x-ratelimit-remaining)
      case "${GS_ERR:-}" in
        *[Rr]ate*limit* | *secondary*) remaining=0 ;;
      esac
      if [ "$remaining" = "0" ]; then
        gs_fail_rate_limited
      else
        gs_fail 12 scope_missing "凭据权限不足（缺 repo 或 read:org；也可能是组织 SSO 未授权）" \
          "$(printf '%s' "${GS_CTX:-{\}}" | gs_merge_json '{"missing_scopes":["repo"],"hint":"gh auth refresh -s repo,read:org；组织仓库还需完成 SSO 授权"}')"
      fi
      ;;
    404 | 410)
      if [ "$kind" = object ]; then
        gs_fail 21 not_found "目标对象不存在" "${GS_CTX:-{\}}"
      else
        gs_fail 20 repo_unreachable "目标仓库不可达（不存在或无权限）" "${GS_CTX:-{\}}"
      fi
      ;;
    *)
      gs_fail 20 repo_unreachable "GitHub 返回 HTTP ${status}" \
        "$(printf '%s' "${GS_CTX:-{\}}" | gs_merge_json "{\"status\":${status}}")"
      ;;
  esac
}

# ---------------------------------------------------------------------------
# GraphQL 解包
# ---------------------------------------------------------------------------

gs_gql_errors() { # 从最近一次 body 里取 errors（没有则空串）
  printf '%s' "${GS_BODY:-}" | jq -r '(.errors // []) | map((.type // "ERROR") + ":" + (.message // "")) | join(" | ")' 2>/dev/null
}

gs_gql_rate_limited() { # 输出 1 表示 errors 里带 RATE_LIMITED
  printf '%s' "${GS_BODY:-}" | jq -r '[.errors[]? | select((.type // "") == "RATE_LIMITED")] | length' 2>/dev/null
}

# 注意：gh api graphql 实际发的是 HTTP POST。这里表达的是 GraphQL 只读查询的语义
# （读什么由查询文档体决定），不是写操作；L3 的 stub 断言按「端点 + 文档体」判定，
# 不要按 argv 里的 POST 字面判定成写路径。本文件与四条脚本都不发任何 REST 写方法。
gs_graphql() { # $1 = 查询文本，其余为 gh 的 -f/-F 参数
  local query=$1
  shift
  gs_gh_api graphql -f "query=$query" "$@"
}

# ---------------------------------------------------------------------------
# 仓库解析：--repo flag → GHSKILL_REPO → 当前目录 git remote origin；三级都空 → 4
# ---------------------------------------------------------------------------

gs_parse_remote_url() { # $1 = 远端 URL → owner/name（拿不到时输出空）
  local raw=${1:-} path=""
  raw=${raw%%$'\n'*}
  raw=${raw%/}
  raw=${raw%.git}
  case "$raw" in
    *://*)
      path=${raw#*://}
      path=${path#*/}
      ;;
    *@*:*)
      path=${raw#*:}
      ;;
    *) return 0 ;;
  esac
  printf '%s' "$path"
}

gs_valid_repo_ref() { # 只接受恰好一段斜杠的 owner/name；a/b/c 与空串都非法
  local ref=${1:-}
  case "$ref" in
    '' | */*/*) return 1 ;;
  esac
  [[ $ref =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]
}

gs_resolve_repo() { # $1 = --repo 的取值（可为空）；结果写 GS_REPO / GS_REPO_SOURCE / GS_OWNER / GS_REPO_NAME
  local flag=${1:-} from_env=${GHSKILL_REPO:-} from_git=""
  if [ -n "$flag" ]; then
    GS_REPO=$flag
    GS_REPO_SOURCE=flag
  elif [ -n "$from_env" ]; then
    GS_REPO=$from_env
    GS_REPO_SOURCE=env
  else
    # 第三级：当前目录 git remote origin。直接在这里调 gs_run（不套 $()），
    # 这样超时与失败都能在主 shell 里正常转码，而不是在子 shell 里丢掉退出码
    if ! gs_have git; then
      gs_usage "无法确定目标仓库：未给 --repo、未设 GHSKILL_REPO，且当前环境没有 git 可读远端 origin"
    fi
    gs_run git remote get-url origin
    # 只有真的超时才给 20；git 的非零退出（不在 git 仓库里返回 128、没有 origin 等）
    # 一律按「三级都没解析出仓库」处理 → 4，不能拿退出码大小猜超时
    if [ "${GS_TIMED_OUT:-0}" = 1 ]; then
      gs_fail 20 repo_unreachable "读取本地 git 远端在 ${GS_TIMEOUT}s 内未返回（已按超时终止）" \
        "$(printf '%s' "${GS_CTX:-{\}}" | gs_merge_json "{\"timeout_seconds\":${GS_TIMEOUT},\"timeout\":true}")"
    fi
    if [ "${GS_RC:-0}" -ne 0 ]; then
      gs_usage "无法确定目标仓库：未给 --repo、未设 GHSKILL_REPO、当前目录也读不到 git 远端 origin"
    fi
    GS_REPO=$(gs_parse_remote_url "${GS_OUT%%$'\n'*}")
    if [ -z "$GS_REPO" ]; then
      gs_usage "无法确定目标仓库：当前目录 git 远端 origin 解析不出 owner/name"
    fi
    GS_REPO_SOURCE=git
  fi
  if ! gs_valid_repo_ref "$GS_REPO"; then
    gs_usage "仓库标识必须是 owner/name：${GS_REPO}"
  fi
  GS_OWNER=${GS_REPO%%/*}
  GS_REPO_NAME=${GS_REPO#*/}
}

# ---------------------------------------------------------------------------
# 入口守卫：直接执行本文件（而不是 source）时给一行说明封套，不当成半个 CLI
# ---------------------------------------------------------------------------

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  printf '%s\n' '{"schema_version":1,"ok":true,"entry":false,"note":"内部库：由 preflight / repo-context / pr-context / review-threads 载入，不单独使用"}'
  exit 0
fi
