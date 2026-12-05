#!/usr/bin/env bash
# review-threads.sh —— PR 评审会话现状（只读）：哪些线程还没解决、谁在什么时候说了什么。
#
# 用法：review-threads.sh <number> [--unresolved] [--repo owner/name]
# 退出码：0 / 4 / 10 / 11 / 12 / 20 / 21 / 30（契约 §5.1 + §6.3）；1 只留给未捕获的脚本缺陷
# 口径：线程按游标分页取全（每页 100，最多 10 页 = 1000 条），每条线程最多取 100 条评论，
#       单条评论正文摘要 ≤ 500 字符；任何一项没取全都会在 truncated 与 *_total / *_exact 里写明，
#       counts.unresolved 按取到的全部线程统计，未取全时 unresolved_exact=false（不静默低估）。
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
# 先卡位数再进算术：超过 9 位的编号按入参错误处理，不拿回绕后的数字去查、也不回显回绕值
if [ "${#number}" -gt 9 ]; then
  gs_usage "PR 编号超出可处理范围（最多 9 位）：$number" "$GS_USAGE"
fi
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
GS_CTX=$(jq -cn --arg repo "$GS_REPO" --argjson number "$number_int" '{repo: $repo, number: $number}' 2>/dev/null) || GS_CTX='{}'

GS_THREADS_QUERY='query($owner:String!,$name:String!,$number:Int!,$threads:Int!,$comments:Int!,$after:String){
  repository(owner:$owner,name:$name){
    nameWithOwner
    pullRequest(number:$number){
      number
      reviewThreads(first:$threads, after:$after){
        totalCount
        pageInfo{hasNextPage endCursor}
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
}'

# 分页取全：每页 100，最多 10 页；超过上限则 truncated=true 且 unresolved_exact=false
threads_nodes='[]'
threads_total=0
pages=0
cursor=""
while : ; do
  if [ -n "$cursor" ]; then
    gs_graphql "$GS_THREADS_QUERY" -f owner="$GS_OWNER" -f name="$GS_REPO_NAME" \
      -F number="$number_int" -F threads=100 -F comments=100 -f after="$cursor"
  else
    gs_graphql "$GS_THREADS_QUERY" -f owner="$GS_OWNER" -f name="$GS_REPO_NAME" \
      -F number="$number_int" -F threads=100 -F comments=100
  fi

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
    gs_fail_rate_limited
  fi
  if [ "$repo_gql" = "null" ]; then
    gs_fail 20 repo_unreachable "目标仓库不可达（不存在或无权限）" \
      "$(printf '%s' "$GS_CTX" | gs_merge_json "$(jq -cn --arg e "$gql_errors" '{graphql_errors: $e}' 2>/dev/null)")"
  fi
  if [ "$pr_gql" = "null" ]; then
    gs_fail 21 not_found "PR #$number_int 在 $GS_REPO 里不存在" \
      "$(printf '%s' "$GS_CTX" | gs_merge_json "$(jq -cn --arg e "$gql_errors" '{graphql_errors: $e}' 2>/dev/null)")"
  fi

  page_json=$(printf '%s' "$pr_gql" | jq -c '.reviewThreads // {}' 2>/dev/null) || page_json='{}'
  page_total=$(printf '%s' "$page_json" | jq -r '.totalCount // 0' 2>/dev/null) || page_total=0
  case "$page_total" in
    '' | *[!0-9]*) page_total=0 ;;
  esac
  threads_total=$page_total
  threads_nodes=$(printf '%s' "$threads_nodes" | jq -c --argjson page "$page_json" '. + ($page.nodes // [])' 2>/dev/null) || threads_nodes='[]'

  pages=$((pages + 1))
  has_next=$(printf '%s' "$page_json" | jq -r '.pageInfo.hasNextPage // false' 2>/dev/null) || has_next=false
  cursor=$(printf '%s' "$page_json" | jq -r '.pageInfo.endCursor // ""' 2>/dev/null) || cursor=""

  if [ "$has_next" != "true" ] || [ -z "$cursor" ] || [ "$pages" -ge 10 ]; then
    break
  fi
done

threads_fetched=$(printf '%s' "$threads_nodes" | jq 'length' 2>/dev/null) || threads_fetched=0
case "${threads_fetched}" in
  '' | *[!0-9]*) threads_fetched=0 ;;
esac

# 三种「没取全」分别记：线程数、单线程评论数、正文摘要长度
threads_json=$(printf '%s' "$threads_nodes" | jq -c '
  [.[]?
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
  ]' 2>/dev/null) || threads_json='[]'

comments_cut=$(printf '%s' "$threads_nodes" | jq '
  [.[]? | select((.comments.totalCount // 0) > ((.comments.nodes // []) | length))] | length' 2>/dev/null) || comments_cut=0
body_cut=$(printf '%s' "$threads_nodes" | jq '
  [.[]? | (.comments.nodes // [])[] | select(((.body // "") | length) > 500)] | length' 2>/dev/null) || body_cut=0
unresolved_count=$(printf '%s' "$threads_nodes" | jq '
  [.[]? | select((.isResolved // false) == false)] | length' 2>/dev/null) || unresolved_count=0
case "${comments_cut}" in '' | *[!0-9]*) comments_cut=0 ;; esac
case "${body_cut}" in '' | *[!0-9]*) body_cut=0 ;; esac
case "${unresolved_count}" in '' | *[!0-9]*) unresolved_count=0 ;; esac

if [ "$unresolved_only" = true ]; then
  threads_json=$(printf '%s' "$threads_json" | jq -c '[.[] | select(.resolved == false)]' 2>/dev/null) || threads_json='[]'
fi

payload=$(jq -cn \
  --argjson v "$GHSKILL_SCHEMA_VERSION" \
  --argjson number "$number_int" \
  --argjson threads "$threads_json" \
  --argjson total "$threads_total" \
  --argjson fetched "$threads_fetched" \
  --argjson unresolved "$unresolved_count" \
  --argjson only "$unresolved_only" \
  --argjson comments_cut "$comments_cut" \
  --argjson body_cut "$body_cut" '
  {schema_version: $v,
   ok: true,
   number: $number,
   threads: $threads,
   threads_returned: ($threads | length),
   threads_total: $total,
   counts: {total: $total,
            unresolved: $unresolved,
            unresolved_exact: ($fetched >= $total)},
   only_unresolved: $only,
   comments_truncated: ($comments_cut > 0),
   body_excerpt_truncated: ($body_cut > 0),
   truncated: (($fetched < $total) or ($comments_cut > 0) or ($body_cut > 0))}' 2>/dev/null) || payload=""

if [ -z "$payload" ]; then
  gs_fail 1 internal_error "构造 review-threads 封套失败（内部错误）：请修脚本" '{"internal":true}'
fi
gs_emit "$payload" 0
