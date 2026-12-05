#!/usr/bin/env bash
# preflight.sh —— 能力预检（只读）：把 gh / git / jq 的可用性、认证状态与 scope 变成事实 JSON。
#
# 用法：preflight.sh
# 退出码：0 能力齐备 / 10 依赖缺失 / 11 gh 未认证 / 12 scope 不足；
#         1 只留给未捕获的脚本缺陷（方案 §5.1 注：不在契约内，CI 遇到即失败）。
#         另有一条不一致待方案修订：方案 §5.1 的 preflight 行没列「入参错误」，
#         本脚本对多余参数按全仓统一口径返回 4 usage，登记在此，不悄悄留着。
# 契约：多宿主适配技术方案 §5.1 preflight 行 + §6.3 前三条失败路径。
# 只读、幂等；stderr 只写 k=v 诊断行。

set -uo pipefail
# 不靠 dirname/pwd 这类外部命令定位自身目录：PATH 被清空时（依赖缺失场景）也要能载入内部库
SCRIPT_DIR=${BASH_SOURCE[0]%/*}
if [ "$SCRIPT_DIR" = "${BASH_SOURCE[0]}" ]; then SCRIPT_DIR=.; fi
# shellcheck source=_lib.sh
. "$SCRIPT_DIR/_lib.sh"

gs_init preflight

if [ "$#" -gt 0 ]; then
  gs_usage "preflight 不接受任何参数" "preflight.sh"
fi

# 依赖顺序固定：gh → jq → git（契约要求 dep_missing 的 detail.dep 精确指出缺哪个）
if ! gs_have gh; then
  gs_dep_missing 10 gh "未找到 gh：先安装 GitHub CLI（brew / winget / apt），或改用宿主提供的 GitHub MCP 通道"
fi
if ! gs_have jq; then
  gs_dep_missing 10 jq "未找到 jq：四条上下文脚本的输出封套与解析依赖 jq"
fi
if ! gs_have git; then
  gs_dep_missing 10 git "未找到 git：仓库解析的第三级（当前目录 remote origin）依赖 git"
fi

gh_version=""
gs_run gh --version
if [ "${GS_RC:-0}" -eq 0 ]; then
  gh_version=$(printf '%s' "$GS_OUT" | sed -n '1s/^gh version \([^ ]*\).*/\1/p')
fi

git_version=""
gs_run git --version
if [ "${GS_RC:-0}" -eq 0 ]; then
  git_version=$(printf '%s' "$GS_OUT" | sed -n '1s/^git version \([^ ]*\).*/\1/p')
fi

# gh auth status：gh 2.x 把登录信息写到 stderr，两路都收；只解析，不回显任何内容
gs_run gh auth status
auth_text="$GS_OUT"$'\n'"$GS_ERR"

authenticated=false
case "$auth_text" in
  *"Logged in to"*) authenticated=true ;;
esac

host_name=$(printf '%s' "$auth_text" | sed -n '/[^[:space:]]/{s/[[:space:]]*$//;p;q;}')
case "$host_name" in
  '' | *" "* | *"'"*) host_name="${GH_HOST:-github.com}" ;;
esac
host_source=gh-config
if [ -n "${GH_HOST:-}" ]; then
  host_source=env
  host_name=$GH_HOST
fi

scopes_line=$(printf '%s' "$auth_text" | grep -m1 'Token scopes:' 2>/dev/null) || scopes_line=""
scopes_known=false
scopes_csv=""
case "$scopes_line" in
  *"Token scopes:"*)
    scopes_csv=${scopes_line#*Token scopes:}
    scopes_csv=${scopes_csv//\'/}
    scopes_known=true
    ;;
esac

scopes_json=$(printf '%s' "$scopes_csv" |
  tr ',' '\n' |
  sed 's/^[[:space:]]*//; s/[[:space:]]*$//' |
  grep -v '^$' 2>/dev/null |
  jq -R . 2>/dev/null |
  jq -sc . 2>/dev/null) || scopes_json=""
if [ -z "$scopes_json" ]; then scopes_json="[]"; fi

missing_json=$(jq -cn --argjson have "$scopes_json" '["repo", "read:org"] - $have' 2>/dev/null) || missing_json="[]"

deps_json=$(jq -cn \
  --arg gh "$gh_version" \
  --argjson gh_auth "$authenticated" \
  --argjson gh_scopes "$scopes_json" \
  --argjson scopes_known "$scopes_known" \
  --arg git "$git_version" '
  {gh: {present: true, version: $gh, authenticated: $gh_auth, scopes: $gh_scopes, scopes_known: $scopes_known},
   git: {present: true, version: $git},
   jq: {present: true}}' 2>/dev/null) || deps_json='{}'

host_json=$(jq -cn --arg n "$host_name" --arg s "$host_source" '{name: $n, source: $s}' 2>/dev/null) || host_json='{}'

missing_count=$(printf '%s' "$missing_json" | jq 'length' 2>/dev/null) || missing_count=0

if [ "$authenticated" != true ]; then
  base=$(jq -cn --argjson deps "$deps_json" --argjson host "$host_json" '{deps: $deps, host: $host, ready: false}' 2>/dev/null) || base='{}'
  gs_fail 11 unauth "gh 未认证：先在该宿主执行 gh auth login（不要把令牌贴进对话）" \
    '{"hint":"gh auth login"}' "$base"
fi

if [ "$scopes_known" = true ] && [ "${missing_count:-0}" -gt 0 ]; then
  base=$(jq -cn --argjson deps "$deps_json" --argjson host "$host_json" \
    '{deps: $deps, host: $host, ready: false}' 2>/dev/null) || base='{}'
  gs_fail 12 scope_missing "凭据 scope 不足：缺 repo 或 read:org（用 gh auth refresh -s repo,read:org 补）" \
    "$(jq -cn --argjson missing "$missing_json" '{missing_scopes: $missing}' 2>/dev/null)" "$base"
fi

payload=$(jq -cn \
  --argjson v "$GHSKILL_SCHEMA_VERSION" \
  --argjson deps "$deps_json" \
  --argjson host "$host_json" '
  {schema_version: $v, ok: true, deps: $deps, host: $host, ready: true}' 2>/dev/null) || payload=""

if [ -z "$payload" ]; then
  gs_fail 1 internal_error "构造预检封套失败（内部错误）：请修脚本" '{"internal":true}'
fi
gs_emit "$payload" 0
