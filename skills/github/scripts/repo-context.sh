#!/usr/bin/env bash
# repo-context.sh —— 仓库级底数（只读）：默认分支、可见性、令牌权限、labels、未决 PR/issue 数。
#
# 用法：repo-context.sh [--repo owner/name]
# 仓库解析三级顺序：--repo flag → GHSKILL_REPO → 当前目录 git remote origin；三级都拿不到 → 4
# 退出码：0 / 4 / 10 / 11 / 12 / 20 / 30（契约 §5.1 + §6.3；本脚本不产生 21）
# 只读、幂等；stderr 只写 k=v 诊断行。

set -uo pipefail
# 不靠 dirname/pwd 这类外部命令定位自身目录：PATH 被清空时（依赖缺失场景）也要能载入内部库
SCRIPT_DIR=${BASH_SOURCE[0]%/*}
if [ "$SCRIPT_DIR" = "${BASH_SOURCE[0]}" ]; then SCRIPT_DIR=.; fi
# shellcheck source=_lib.sh
. "$SCRIPT_DIR/_lib.sh"

gs_init repo-context

# 用法错误的 error.detail.usage 由内部库统一取这里
GS_USAGE="repo-context.sh [--repo owner/name]"

repo_flag=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo)
      if [ "$#" -lt 2 ]; then gs_usage "--repo 后需要一个 owner/name 参数" "$GS_USAGE"; fi
      if [ -z "$2" ]; then gs_usage "--repo 的值不能为空，需要 owner/name" "$GS_USAGE"; fi
      repo_flag=$2
      shift 2
      ;;
    --repo=*)
      repo_flag=${1#*=}
      if [ -z "$repo_flag" ]; then gs_usage "--repo 的值不能为空，需要 owner/name" "$GS_USAGE"; fi
      shift
      ;;
    -h | --help)
      gs_usage "repo-context 只接受可选参数 --repo owner/name" "$GS_USAGE"
      ;;
    -*)
      gs_usage "未知参数：$1" "$GS_USAGE"
      ;;
    *)
      gs_usage "多余的位置参数：$1" "$GS_USAGE"
      ;;
  esac
done

if ! gs_have gh; then
  gs_dep_missing 10 gh "未找到 gh：repo-context 需要 GitHub CLI 读取仓库事实"
fi
if ! gs_have jq; then
  gs_dep_missing 10 jq "未找到 jq：repo-context 的输出封套依赖 jq"
fi

gs_resolve_repo "$repo_flag"
GS_CTX=$(jq -cn --arg repo "$GS_REPO" --arg src "$GS_REPO_SOURCE" '{repo: $repo, repo_source: $src}' 2>/dev/null) || GS_CTX='{}'

# 1) REST：仓库元信息（permissions 的五个布尔位只有 REST 给得准）
gs_gh_api "repos/$GS_OWNER/$GS_REPO_NAME"
if [ "${GS_STATUS:-}" != "200" ]; then
  gs_fail_status repo
fi
repo_rest=$GS_BODY

# 2) GraphQL：labels 全集与未决 PR / issue 计数（一次请求，省一趟 search 配额）
gs_graphql 'query($owner:String!,$name:String!){
  repository(owner:$owner,name:$name){
    nameWithOwner
    defaultBranchRef{name}
    visibility
    isFork
    labels(first:100){totalCount nodes{name description}}
    pullRequests(states:OPEN){totalCount}
    issues(states:OPEN){totalCount}
  }
}' -f owner="$GS_OWNER" -f name="$GS_REPO_NAME"

if [ "${GS_STATUS:-}" != "200" ]; then
  if [ "$(gs_gql_rate_limited)" = "1" ]; then
    gs_fail_rate_limited
  fi
  gs_fail_status repo
fi

gql_errors=$(gs_gql_errors)
repo_gql=$(printf '%s' "$GS_BODY" | jq -c '.data.repository // null' 2>/dev/null) || repo_gql=null
if [ "$repo_gql" = "null" ]; then
  if [ "$(gs_gql_rate_limited)" = "1" ]; then
    gs_fail_rate_limited
  fi
  gs_fail 20 repo_unreachable "目标仓库不可达（不存在或无权限）" \
    "$(printf '%s' "$GS_CTX" | gs_merge_json "$(jq -cn --arg e "$gql_errors" '{graphql_errors: $e}' 2>/dev/null)")"
fi

payload=$(jq -cn \
  --argjson v "$GHSKILL_SCHEMA_VERSION" \
  --arg repo "$GS_REPO" \
  --arg src "$GS_REPO_SOURCE" \
  --argjson rest "$repo_rest" \
  --argjson gql "$repo_gql" '
  ($rest.permissions // {}) as $perm
  | ($rest.visibility // ($gql.visibility | if type == "string" then ascii_downcase else null end)) as $vis
  | {
      schema_version: $v,
      ok: true,
      repo: (($rest.full_name // $gql.nameWithOwner) // $repo),
      repo_source: $src,
      default_branch: ($rest.default_branch // ($gql.defaultBranchRef.name // null)),
      visibility: $vis,
      permissions: {
        admin: ($perm.admin // false),
        maintain: ($perm.maintain // false),
        push: ($perm.push // false),
        triage: ($perm.triage // false),
        pull: ($perm.pull // false)
      },
      is_fork: ($rest.fork // ($gql.isFork // false)),
      labels: [($gql.labels.nodes // [])[] | {name: .name, description: (.description // null)}],
      labels_total: ($gql.labels.totalCount // (($gql.labels.nodes // []) | length)),
      truncated: (($gql.labels.totalCount // 0) > (($gql.labels.nodes // []) | length)),
      counts: {
        open_prs: ($gql.pullRequests.totalCount // 0),
        open_issues: ($gql.issues.totalCount // 0)
      }
    }' 2>/dev/null) || payload=""

if [ -z "$payload" ]; then
  gs_fail 1 internal_error "构造 repo-context 封套失败（内部错误）：请修脚本" '{"internal":true}'
fi
gs_emit "$payload" 0
