#!/usr/bin/env bash
# pr-context.sh —— 单个 PR 的元信息（只读）：状态、合并性、改动面、评审与 CI 检查汇总。
#
# 用法：pr-context.sh <number> [--repo owner/name] [--max-files N]（默认 100，单次请求上限 100）
# 退出码：0 / 4 / 10 / 11 / 12 / 20 / 21 / 30（契约 §5.1 + §6.3）
# 只读、幂等；stderr 只写 k=v 诊断行。

set -uo pipefail
# 不靠 dirname/pwd 这类外部命令定位自身目录：PATH 被清空时（依赖缺失场景）也要能载入内部库
SCRIPT_DIR=${BASH_SOURCE[0]%/*}
if [ "$SCRIPT_DIR" = "${BASH_SOURCE[0]}" ]; then SCRIPT_DIR=.; fi
# shellcheck source=_lib.sh
. "$SCRIPT_DIR/_lib.sh"

gs_init pr-context

# 用法错误的 error.detail.usage 由内部库统一取这里
GS_USAGE="pr-context.sh <number> [--repo owner/name] [--max-files N]"

number=""
repo_flag=""
max_files=100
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
    --max-files)
      if [ "$#" -lt 2 ]; then gs_usage "--max-files 后需要一个正整数" "$GS_USAGE"; fi
      max_files=$2
      shift 2
      ;;
    --max-files=*)
      max_files=${1#*=}
      if [ -z "$max_files" ]; then gs_usage "--max-files 的值不能为空，需要正整数" "$GS_USAGE"; fi
      shift
      ;;
    -h | --help)
      gs_usage "pr-context 需要 PR 编号，可选 --repo 与 --max-files" "$GS_USAGE"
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

case "$max_files" in
  '' | *[!0-9]*) gs_usage "--max-files 必须是正整数：$max_files" "$GS_USAGE" ;;
esac
if [ "${#max_files}" -gt 3 ]; then
  gs_usage "--max-files 超出可处理范围：$max_files" "$GS_USAGE"
fi
max_files_int=$((10#$max_files))
if [ "$max_files_int" -lt 1 ]; then
  gs_usage "--max-files 必须是正整数：$max_files" "$GS_USAGE"
fi
if [ "$max_files_int" -gt 100 ]; then
  gs_usage "--max-files 单次请求上限为 100：$max_files" "$GS_USAGE"
fi

if ! gs_have gh; then
  gs_dep_missing 10 gh "未找到 gh：pr-context 需要 GitHub CLI 读取 PR 事实"
fi
if ! gs_have jq; then
  gs_dep_missing 10 jq "未找到 jq：pr-context 的输出封套依赖 jq"
fi

gs_resolve_repo "$repo_flag"
GS_CTX=$(jq -cn --arg repo "$GS_REPO" --argjson number "$number_int" '{repo: $repo, number: $number}' 2>/dev/null) || GS_CTX='{}'

# 一次 GraphQL 同时解决两件事：仓库在不在（→20）与 PR 在不在（→21）
gs_graphql 'query($owner:String!,$name:String!,$number:Int!,$files:Int!){
  repository(owner:$owner,name:$name){
    nameWithOwner
    pullRequest(number:$number){
      number
      title
      state
      isDraft
      merged
      mergeable
      mergeStateStatus
      baseRefName
      headRefName
      headRefOid
      additions
      deletions
      changedFiles
      files(first:$files){totalCount nodes{path additions deletions changeType}}
      reviews(first:100){totalCount nodes{author{login} state submittedAt}}
      commits(last:1){nodes{commit{statusCheckRollup{state contexts(first:100){totalCount nodes{__typename ... on CheckRun{conclusion status} ... on StatusContext{state}}}}}}}
    }
  }
}' -f owner="$GS_OWNER" -f name="$GS_REPO_NAME" -F number="$number_int" -F files="$max_files_int"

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

payload=$(jq -cn \
  --argjson v "$GHSKILL_SCHEMA_VERSION" \
  --argjson pr "$pr_gql" '
  ($pr.commits.nodes[0].commit.statusCheckRollup) as $roll
  | {
      schema_version: $v,
      ok: true,
      number: $pr.number,
      title: $pr.title,
      state: (($pr.state // "UNKNOWN") | ascii_downcase),
      draft: ($pr.isDraft // false),
      merged: ($pr.merged // false),
      mergeable: (($pr.mergeable // "UNKNOWN") == "MERGEABLE"),
      mergeable_state: ($pr.mergeable // "UNKNOWN"),
      base: ($pr.baseRefName // null),
      head: ($pr.headRefName // null),
      head_sha: ($pr.headRefOid // null),
      additions: ($pr.additions // 0),
      deletions: ($pr.deletions // 0),
      changed_files: ($pr.changedFiles // 0),
      files: [($pr.files.nodes // [])[]
              | {path: .path,
                 status: ((.changeType // "UNKNOWN") | ascii_downcase),
                 additions: (.additions // 0),
                 deletions: (.deletions // 0)}],
      files_total: ($pr.files.totalCount // (($pr.files.nodes // []) | length)),
      reviews: [($pr.reviews.nodes // [])[]
                | {author: (.author.login // null),
                   state: ((.state // "UNKNOWN") | ascii_downcase),
                   submitted_at: (.submittedAt // null)}],
      reviews_total: ($pr.reviews.totalCount // (($pr.reviews.nodes // []) | length)),
      checks: (if $roll == null then
                 {state: "none", total: 0, failing: 0}
               else
                 {state: (($roll.state // "UNKNOWN") | ascii_downcase),
                  total: ($roll.contexts.totalCount // (($roll.contexts.nodes // []) | length)),
                  failing: ([($roll.contexts.nodes // [])[]
                             | select(
                                 (.__typename == "CheckRun"
                                  and (.conclusion as $c
                                       | ["FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE"]
                                       | index($c) != null))
                                 or (.__typename == "StatusContext"
                                     and (.state as $s | ["FAILURE", "ERROR"] | index($s) != null))
                               )] | length)}
               end),
      truncated: ((($pr.files.totalCount // 0) > (($pr.files.nodes // []) | length))
                  or (($pr.reviews.totalCount // 0) > (($pr.reviews.nodes // []) | length)))
    }' 2>/dev/null) || payload=""

if [ -z "$payload" ]; then
  gs_fail 1 internal_error "构造 pr-context 封套失败（内部错误）：请修脚本" '{"internal":true}'
fi
gs_emit "$payload" 0
