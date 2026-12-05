#!/usr/bin/env bash
# review-threads.sh —— PR 评审会话现状（只读）：哪些线程还没解决、谁在什么时候说了什么。
#
# 用法：review-threads.sh <number> [--unresolved] [--repo owner/name]
# 退出码：0 / 4 / 10 / 11 / 12 / 20 / 21 / 30（契约 §5.1 + §6.3）
# 口径：线程最多取 100 条、每条线程最多取 100 条评论，单条评论正文摘要 ≤500 字符；
#       超出时写回 truncated:true 与总数。
# 只读、幂等；stderr 只写 k=v 诊断行。

set -uo pipefail
# 不靠 dirname/pwd 这类外部命令定位自身目录：PATH 被清空时（依赖缺失场景）也要能载入内部库
SCRIPT_DIR=${BASH_SOURCE[0]%/*}
if [ "$SCRIPT_DIR" = "${BASH_SOURCE[0]}" ]; then SCRIPT_DIR=.; fi
# shellcheck source=_lib.sh
. "$SCRIPT_DIR/_lib.sh"

gs_init review-threads

# 用法错误的 error.detail.usage 由内部库统一取这里
GS_USAGE="review-threads.sh <number> [--unresolved] [--repo owner/name]"

number=""
repo_flag=""
unresolved_only=false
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
    --unresolved)
      unresolved_only=true
      shift
      ;;
    -h | --help)
      gs_usage "review-threads 需要 PR 编号，可选 --unresolved 与 --repo" "$GS_USAGE"
      ;;
    -*)
      gs_usage "未知参数：$1" "$GS_USAGE"
      ;;
    *)
      if [ -n "$number" ]; then
        gs_usage "只接受一个 PR 编号，多余的参数：$1" "$GS_USAGE"
      fi
      number=$1
      shift
      ;;
  esac
done

case "$number" in
  '' | *[!0-9]*) gs_usage "PR 编号必须是正整数：${number:-<空>}" "$GS_USAGE" ;;
esac
number_int=$((10#$number))
if [ "$number_int" -lt 1 ]; then
  gs_usage "PR 编号必须是正整数：$number" "$GS_USAGE"
fi

if ! gs_have gh; then
  gs_dep_missing 10 gh "未找到 gh：review-threads 需要 GitHub CLI 读取评审线程"
fi
if ! gs_have jq; then
  gs_dep_missing 10 jq "未找到 jq：review-threads 的输出封套依赖 jq"
fi

gs_resolve_repo "$repo_flag"
GS_CTX=$(jq -cn --arg repo "$GS_REPO" --argjson number "$number_int" '{repo: $repo, number: $number}') || GS_CTX='{}'

gs_graphql 'query($owner:String!,$name:String!,$number:Int!,$threads:Int!,$comments:Int!){
  repository(owner:$owner,name:$name){
    nameWithOwner
    pullRequest(number:$number){
      number
      reviewThreads(first:$threads){
        totalCount
        nodes{
          id
          isResolved
          isOutdated
          path
          line
          comments(first:$comments){
            totalCount
            nodes{author{login} createdAt body}
          }
        }
      }
    }
  }
}' -f owner="$GS_OWNER" -f name="$GS_REPO_NAME" -F number="$number_int" -F threads=100 -F comments=100

if [ "${GS_STATUS:-}" != "200" ]; then
  if [ "$(gs_gql_rate_limited)" = "1" ]; then
    gs_fail_rate_limited
  fi
  gs_fail_status object
fi

gql_errors=$(gs_gql_errors)
repo_gql=$(printf '%s' "$GS_BODY" | jq -c '.data.repository // null' 2>/dev/null) || repo_gql=null
pr_gql=$(printf '%s' "$GS_BODY" | jq -c '.data.repository.pullRequest // null' 2>/dev/null) || pr_gql=null

if [ "$(gs_gql_rate_limited)" = "1" ]; then
  gs_fail 30 rate_limited "触发 GitHub 限流" \
    "$(printf '%s' "$GS_CTX" | gs_merge_json "{\"rate_limit\":{\"reset_at\":\"$(gs_rate_reset_at)\"}}")"
fi
if [ "$repo_gql" = "null" ]; then
  gs_fail 20 repo_unreachable "目标仓库不可达（不存在或无权限）" \
    "$(printf '%s' "$GS_CTX" | gs_merge_json "$(jq -cn --arg e "$gql_errors" '{graphql_errors: $e}')")"
fi
if [ "$pr_gql" = "null" ]; then
  gs_fail 21 not_found "PR #$number_int 在 $GS_REPO 里不存在" \
    "$(printf '%s' "$GS_CTX" | gs_merge_json "$(jq -cn --arg e "$gql_errors" '{graphql_errors: $e}')")"
fi

threads_json=$(jq -c '
  [.reviewThreads.nodes[]?
   | {id: .id,
      path: (.path // null),
      line: (.line // null),
      resolved: (.isResolved // false),
      is_outdated: (.isOutdated // false),
      comments: [(.comments.nodes // [])[]
                 | {author: (.author.login // null),
                    created_at: (.createdAt // null),
                    body_excerpt: ((.body // "")[0:500])}],
      comments_total: (.comments.totalCount // ((.comments.nodes // []) | length))}
  ]' <<<"$pr_gql" 2>/dev/null) || threads_json="[]"

counts=$(printf '%s' "$pr_gql" | jq -c '
  {total: (.reviewThreads.totalCount // 0),
   unresolved: ([(.reviewThreads.nodes // [])[] | select((.isResolved // false) == false)] | length)}' 2>/dev/null) || counts='{"total":0,"unresolved":0}'

fetched_threads=$(printf '%s' "$threads_json" | jq 'length' 2>/dev/null) || fetched_threads=0

if [ "$unresolved_only" = true ]; then
  threads_json=$(printf '%s' "$threads_json" | jq -c '[.[] | select(.resolved == false)]' 2>/dev/null) || threads_json="[]"
fi

payload=$(jq -cn \
  --argjson v "$GHSKILL_SCHEMA_VERSION" \
  --argjson number "$number_int" \
  --argjson threads "$threads_json" \
  --argjson counts "$counts" \
  --argjson only "$unresolved_only" \
  --argjson fetched "${fetched_threads:-0}" '
  {schema_version: $v,
   ok: true,
   number: $number,
   threads: $threads,
   threads_returned: ($threads | length),
   counts: $counts,
   only_unresolved: $only,
   truncated: (($counts.total // 0) > $fetched)}' 2>/dev/null) || payload=""

if [ -z "$payload" ]; then
  gs_fail 20 repo_unreachable "构造 review-threads 封套失败（内部错误）" '{"internal":true}'
fi
gs_emit "$payload" 0
