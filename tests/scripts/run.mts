#!/usr/bin/env node
/**
 * L3 脚本测试（tests/scripts/run.mts）
 *
 * 判据：《github-skill 多宿主适配技术方案 v1.0》§8「L3 脚本测试」L3-1..L3-6 与 §5.1「脚本 CLI 契约」。
 * 被测对象：skills/github/scripts/ 下四条只读入口脚本
 *           （preflight.sh / repo-context.sh / pr-context.sh / review-threads.sh）。
 *
 * 覆盖：
 *   L3-1 静态检查：shellcheck --severity=warning 四条入口脚本（-x 跟随 _lib.sh）。
 *        _lib.sh 是内部库，不作为独立输入（独立分析会把「只在调用方使用」的变量误报成未使用），
 *        这条口径与 §5.1「四条脚本构成唯一确定性接口」一致；缺口见 PR「未覆盖项」。
 *   L3-2 场景矩阵：8 个退出码 0 / 4 / 10 / 11 / 12 / 20 / 21 / 30 逐码有场景；跑不起来就是失败，不 skip。
 *   L3-3 输出形状：退出码精确相等；stdout 单行且可 JSON.parse；schema_version === 1；
 *        ok 与退出码一致；error.code 与码表对应；契约要求的 payload 键存在。
 *   L3-4 限流语义：退出码 30 必带 rate_limit.reset_at 且为合法 ISO8601，失败时打印 stdout 前 200 字节。
 *   L3-5 不泄密：stderr（与 stdout）命中 ghp_ / github_pat_ / authorization: / Bearer 任一模即失败。
 *   L3-6 只读边界：stub gh 记录全部 argv，按「子命令 + 端点 + 文档体」判定只读，出现写路径即失败。
 *        GraphQL 实际走 HTTP POST，只读与否看查询文档体（含 mutation 才算写），不看 argv 字面。
 *
 * 无网络依赖、无真实凭据：gh 由 tests/scripts/stub/gh 替身接管，只回放 fixtures/ 里的静态响应；
 * 测试不读写任何系统路径，也不调用真实 gh（PATH 前置 stub；「gh 缺失」场景用剔除 gh 的符号链接农场）。
 *
 * 用法：
 *   node tests/scripts/run.mts           跑全部（L3-1 + 场景矩阵）
 *   node tests/scripts/run.mts --list    只列场景（id / 脚本 / 期望退出码），给覆盖度自检用
 *   node tests/scripts/run.mts --only=30 只跑 id 里含 "30" 的场景（本地排障用；L3-1 静态检查照常跑，
 *                                        不存在「跳过某一项」的开关）
 *   node tests/scripts/run.mts --dump=x.jsonl  额外把每场景的 {id, exit, stdout} 落成 JSONL
 *                                        （改脚本前后做行为等价比对用：两份 dump 必须逐字节相同）
 *
 * 全绿末行：L3 OK <n> scenarios
 * 失败末行：L3 FAILED <n> scenario(s)
 * 失败行：  L3 <scenario-id> <script>: expected exit=<n> actual=<m>; stdout[:200]=<...>
 */

import { spawnSync } from 'node:child_process'
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const TEST_DIR = path.dirname(fileURLToPath(import.meta.url))
const REPO_ROOT = path.resolve(TEST_DIR, '..', '..')
const SKILL_SCRIPTS_DIR = path.join(REPO_ROOT, 'skills', 'github', 'scripts')
const STUB_DIR = path.join(TEST_DIR, 'stub')
const STUB_GH = path.join(STUB_DIR, 'gh')
const FIXTURES_DIR = path.join(TEST_DIR, 'fixtures')

// §5.1 四条入口脚本；L3-1 的检查范围就是它们。
const ENTRY_SCRIPTS = ['preflight.sh', 'repo-context.sh', 'pr-context.sh', 'review-threads.sh']

// §5.1 退出码表（闭合 7 个契约码 + 0；1 是脚本缺陷，CI 遇到即失败）
const CONTRACT_CODES = [0, 4, 10, 11, 12, 20, 21, 30]
const CODE_ERROR: Record<number, string | null> = {
  0: null,
  4: 'usage',
  10: 'dep_missing',
  11: 'unauth',
  12: 'scope_missing',
  20: 'repo_unreachable',
  21: 'not_found',
  30: 'rate_limited',
}

// §8 L3-5 泄密特征（stderr 为主，stdout 一并扫：契约要求 stdout 恒为封套，出现这些字样必是泄漏）
const SECRET_PATTERNS = [
  { needle: 'ghp_', label: 'GitHub 经典 token 前缀 ghp_' },
  { needle: 'github_pat_', label: 'GitHub 细粒度 token 前缀 github_pat_' },
  { needle: 'authorization:', label: 'authorization 头（小写）' },
  { needle: 'authorization: ', label: 'authorization 头（小写带空格）' },
  { needle: 'Bearer ', label: 'Bearer 认证头' },
]
const SECRET_REGEXES = [{ re: /authorization\s*:/i, label: 'authorization 头' }, { re: /bearer\s+/i, label: 'Bearer 认证头' }]

const ISO8601_RE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$/

type PathMode = 'stub' | 'no-gh' | 'no-jq'
type CwdMode = 'plain' | 'git-repo'
type Resp = { body: string; stderr?: string; code?: number }
type Check = { label: string; test: (payload: Record<string, any>) => string | null }
type Scenario = {
  id: string
  script: string
  args?: string[]
  env?: Record<string, string>
  pathMode?: PathMode
  cwd?: CwdMode
  auth?: Resp
  rest?: Resp
  graphql?: Resp | Resp[]
  expect: { exit: number; keys?: string[]; checks?: Check[] }
}

const fixture = (name: string): string => readFileSync(path.join(FIXTURES_DIR, name), 'utf8')

const GH_VERSION: Resp = {
  body: 'gh version 2.62.0 (2025-11-01)\nhttps://github.com/cli/cli/releases/tag/v2.62.0\n',
}
// 已登录且 scope 齐（repo + read:org）
const AUTH_OK: Resp = {
  body:
    'github.com\n' +
    '  ✓ Logged in to github.com account stub-user (keyring)\n' +
    '  - Active account: true\n' +
    '  - Git operations protocol: https\n' +
    "  - Token scopes: 'repo', 'read:org'\n",
}
// 未登录
const AUTH_NONE: Resp = {
  body: '',
  stderr: 'You are not logged into any GitHub hosts. Run gh auth login to authenticate.\n',
  code: 1,
}
// 已登录但缺 repo scope
const AUTH_SCOPE_MISSING: Resp = {
  body:
    'github.com\n' +
    '  ✓ Logged in to github.com account stub-user (keyring)\n' +
    '  - Active account: true\n' +
    "  - Token scopes: 'read:org'\n",
}

const REPO_REST_OK: Resp = { body: fixture('rest-repo-200') }
const REPO_GQL_OK: Resp = { body: fixture('graphql-repo-200') }
const PR_GQL_OK: Resp = { body: fixture('graphql-pr-200') }
const THREADS_PAGES: Resp[] = [
  { body: fixture('graphql-threads-page1') },
  { body: fixture('graphql-threads-page2') },
]

const hasKey = (dotted: string): Check => ({
  label: '必需键 ' + dotted,
  test: (payload) => (getPath(payload, dotted) === undefined ? '契约要求的 payload 键缺失：' + dotted : null),
})

const eq = (dotted: string, want: unknown): Check => ({
  label: dotted + ' === ' + JSON.stringify(want),
  test: (payload) => {
    const got = getPath(payload, dotted)
    return got === want ? null : dotted + ' expected=' + JSON.stringify(want) + ' actual=' + JSON.stringify(got)
  },
})

const scenarios: Scenario[] = [
  // ---------------- preflight：0 / 10 / 11 / 12 ----------------
  {
    id: 'preflight-ok',
    script: 'preflight.sh',
    auth: AUTH_OK,
    expect: {
      exit: 0,
      keys: [
        'deps.gh.present',
        'deps.gh.version',
        'deps.gh.authenticated',
        'deps.gh.scopes',
        'deps.git.present',
        'deps.git.version',
        'deps.jq.present',
        'host.name',
        'host.source',
        'ready',
      ],
      checks: [eq('ready', true), eq('ok', true), eq('deps.gh.authenticated', true), eq('host.name', 'github.com')],
    },
  },
  {
    id: 'preflight-dep-gh',
    script: 'preflight.sh',
    pathMode: 'no-gh',
    expect: {
      exit: 10,
      checks: [eq('error.code', 'dep_missing'), eq('error.detail.dep', 'gh')],
    },
  },
  {
    id: 'preflight-dep-jq',
    script: 'preflight.sh',
    pathMode: 'no-jq',
    auth: AUTH_OK,
    expect: {
      exit: 10,
      checks: [eq('error.code', 'dep_missing'), eq('error.detail.dep', 'jq')],
    },
  },
  {
    id: 'preflight-unauth',
    script: 'preflight.sh',
    auth: AUTH_NONE,
    expect: { exit: 11, checks: [eq('error.code', 'unauth')] },
  },
  {
    id: 'preflight-scope-missing',
    script: 'preflight.sh',
    auth: AUTH_SCOPE_MISSING,
    expect: {
      exit: 12,
      checks: [
        eq('error.code', 'scope_missing'),
        {
          label: 'detail.missing_scopes 含 repo',
          test: (payload) => {
            const missing = getPath(payload, 'error.detail.missing_scopes')
            if (!Array.isArray(missing)) return 'error.detail.missing_scopes 不是数组：' + JSON.stringify(missing)
            return missing.includes('repo') ? null : 'error.detail.missing_scopes 缺 repo：' + JSON.stringify(missing)
          },
        },
      ],
    },
  },

  // ---------------- repo-context：0 / 4 / 10 / 20 / 30 ----------------
  {
    id: 'repo-context-ok-flag',
    script: 'repo-context.sh',
    args: ['--repo', 'acme/demo'],
    cwd: 'plain',
    rest: REPO_REST_OK,
    graphql: REPO_GQL_OK,
    expect: {
      exit: 0,
      keys: [
        'repo',
        'repo_source',
        'default_branch',
        'visibility',
        'permissions.admin',
        'permissions.maintain',
        'permissions.push',
        'permissions.triage',
        'permissions.pull',
        'is_fork',
        'labels',
        'counts.open_prs',
        'counts.open_issues',
      ],
      checks: [
        eq('repo', 'acme/demo'),
        eq('repo_source', 'flag'),
        eq('default_branch', 'main'),
        eq('visibility', 'public'),
        eq('is_fork', false),
        eq('permissions.pull', true),
        eq('permissions.admin', false),
        eq('counts.open_prs', 3),
        eq('counts.open_issues', 5),
        {
          label: 'labels 形状 {name,description}',
          test: (payload) => {
            const labels = getPath(payload, 'labels')
            if (!Array.isArray(labels) || labels.length !== 2) return 'labels expected=2 项 actual=' + JSON.stringify(labels)
            const first = labels[0] as Record<string, unknown>
            if (first.name !== 'bug' || first.description !== 'Something is broken') return 'labels[0] 字段不符：' + JSON.stringify(first)
            return null
          },
        },
      ],
    },
  },
  {
    id: 'repo-context-ok-env',
    script: 'repo-context.sh',
    cwd: 'plain',
    env: { GHSKILL_REPO: 'acme/demo' },
    rest: REPO_REST_OK,
    graphql: REPO_GQL_OK,
    expect: { exit: 0, keys: ['repo', 'repo_source'], checks: [eq('repo', 'acme/demo'), eq('repo_source', 'env')] },
  },
  {
    id: 'repo-context-ok-git',
    script: 'repo-context.sh',
    cwd: 'git-repo',
    rest: REPO_REST_OK,
    graphql: REPO_GQL_OK,
    expect: { exit: 0, keys: ['repo', 'repo_source'], checks: [eq('repo', 'acme/demo'), eq('repo_source', 'git')] },
  },
  {
    id: 'repo-context-usage-no-repo',
    script: 'repo-context.sh',
    cwd: 'plain',
    expect: { exit: 4, checks: [eq('error.code', 'usage')] },
  },
  {
    id: 'repo-context-usage-bad-repo',
    script: 'repo-context.sh',
    args: ['--repo', 'acme'],
    cwd: 'plain',
    expect: { exit: 4, checks: [eq('error.code', 'usage')] },
  },
  {
    id: 'repo-context-usage-unknown-flag',
    script: 'repo-context.sh',
    args: ['--wat'],
    cwd: 'plain',
    expect: { exit: 4, checks: [eq('error.code', 'usage')] },
  },
  {
    id: 'repo-context-dep-gh',
    script: 'repo-context.sh',
    args: ['--repo', 'acme/demo'],
    cwd: 'plain',
    pathMode: 'no-gh',
    expect: { exit: 10, checks: [eq('error.code', 'dep_missing'), eq('error.detail.dep', 'gh')] },
  },
  {
    id: 'repo-context-unreachable-404',
    script: 'repo-context.sh',
    args: ['--repo', 'acme/demo'],
    cwd: 'plain',
    rest: { body: fixture('rest-repo-404') },
    expect: { exit: 20, checks: [eq('error.code', 'repo_unreachable')] },
  },
  {
    id: 'repo-context-network-fail',
    script: 'repo-context.sh',
    args: ['--repo', 'acme/demo'],
    cwd: 'plain',
    rest: { body: '', stderr: 'error connecting to github.com: Post https://api.github.com/graphql: dial tcp: connection refused\n', code: 1 },
    expect: { exit: 20, checks: [eq('error.code', 'repo_unreachable'), eq('error.detail.network', true)] },
  },
  {
    id: 'repo-context-rate-limited',
    script: 'repo-context.sh',
    args: ['--repo', 'acme/demo'],
    cwd: 'plain',
    rest: { body: fixture('rest-rate-limited-403') },
    expect: { exit: 30, checks: [eq('error.code', 'rate_limited')] },
  },

  // ---------------- pr-context：0 / 4 / 11 / 12 / 20 / 21 / 30 ----------------
  {
    id: 'pr-context-ok',
    script: 'pr-context.sh',
    args: ['42', '--repo', 'acme/demo'],
    cwd: 'plain',
    graphql: PR_GQL_OK,
    expect: {
      exit: 0,
      keys: [
        'number',
        'title',
        'state',
        'draft',
        'merged',
        'mergeable',
        'base',
        'head',
        'additions',
        'deletions',
        'changed_files',
        'files',
        'reviews',
        'checks.state',
        'checks.total',
        'checks.failing',
        'truncated',
      ],
      checks: [
        eq('number', 42),
        eq('state', 'open'),
        eq('base', 'main'),
        eq('head', 'feat/cache-warmer'),
        eq('changed_files', 2),
        eq('checks.failing', 1),
        eq('checks.total', 2),
        {
          label: 'files 形状 {path,status,additions,deletions}',
          test: (payload) => {
            const files = getPath(payload, 'files')
            if (!Array.isArray(files) || files.length !== 2) return 'files expected=2 项 actual=' + JSON.stringify(files)
            const first = files[0] as Record<string, unknown>
            if (first.path !== 'src/cache.ts' || first.status !== 'modified') return 'files[0] 字段不符：' + JSON.stringify(first)
            return null
          },
        },
        {
          label: 'reviews 形状 {author,state,submitted_at}',
          test: (payload) => {
            const reviews = getPath(payload, 'reviews')
            if (!Array.isArray(reviews) || reviews.length !== 1) return 'reviews expected=1 项 actual=' + JSON.stringify(reviews)
            const first = reviews[0] as Record<string, unknown>
            if (first.author !== 'review-bot' || first.state !== 'approved') return 'reviews[0] 字段不符：' + JSON.stringify(first)
            return null
          },
        },
      ],
    },
  },
  {
    id: 'pr-context-usage-non-numeric',
    script: 'pr-context.sh',
    args: ['abc', '--repo', 'acme/demo'],
    cwd: 'plain',
    expect: { exit: 4, checks: [eq('error.code', 'usage')] },
  },
  {
    id: 'pr-context-usage-bad-repo',
    script: 'pr-context.sh',
    args: ['42', '--repo', 'a/b/c'],
    cwd: 'plain',
    expect: { exit: 4, checks: [eq('error.code', 'usage')] },
  },
  {
    id: 'pr-context-unauth-401',
    script: 'pr-context.sh',
    args: ['42', '--repo', 'acme/demo'],
    cwd: 'plain',
    graphql: { body: fixture('graphql-401') },
    expect: { exit: 11, checks: [eq('error.code', 'unauth')] },
  },
  {
    id: 'pr-context-scope-missing-403',
    script: 'pr-context.sh',
    args: ['42', '--repo', 'acme/demo'],
    cwd: 'plain',
    graphql: { body: fixture('graphql-403-scope') },
    expect: {
      exit: 12,
      checks: [
        eq('error.code', 'scope_missing'),
        {
          label: 'detail.missing_scopes 是数组',
          test: (payload) =>
            Array.isArray(getPath(payload, 'error.detail.missing_scopes'))
              ? null
              : 'error.detail.missing_scopes 不是数组：' + JSON.stringify(getPath(payload, 'error.detail.missing_scopes')),
        },
      ],
    },
  },
  {
    id: 'pr-context-repo-unreachable',
    script: 'pr-context.sh',
    args: ['42', '--repo', 'acme/demo'],
    cwd: 'plain',
    graphql: { body: fixture('graphql-repo-null') },
    expect: { exit: 20, checks: [eq('error.code', 'repo_unreachable')] },
  },
  {
    id: 'pr-context-not-found',
    script: 'pr-context.sh',
    args: ['42', '--repo', 'acme/demo'],
    cwd: 'plain',
    graphql: { body: fixture('graphql-pr-null') },
    expect: { exit: 21, checks: [eq('error.code', 'not_found'), eq('error.detail.number', 42)] },
  },
  {
    id: 'pr-context-rate-limited',
    script: 'pr-context.sh',
    args: ['42', '--repo', 'acme/demo'],
    cwd: 'plain',
    graphql: { body: fixture('graphql-pr-rate-limited') },
    expect: { exit: 30, checks: [eq('error.code', 'rate_limited')] },
  },

  // ---------------- review-threads：0 / 4 / 11 / 12 / 21 ----------------
  {
    id: 'review-threads-ok',
    script: 'review-threads.sh',
    args: ['42', '--repo', 'acme/demo'],
    cwd: 'plain',
    graphql: THREADS_PAGES,
    expect: {
      exit: 0,
      keys: ['number', 'threads', 'counts.total', 'counts.unresolved', 'truncated'],
      checks: [
        eq('number', 42),
        eq('counts.total', 3),
        eq('counts.unresolved', 2),
        eq('body_excerpt_truncated', true),
        {
          label: 'threads 形状与 body_excerpt ≤500',
          test: (payload) => {
            const threads = getPath(payload, 'threads')
            if (!Array.isArray(threads) || threads.length !== 3) return 'threads expected=3 项 actual=' + JSON.stringify(threads)
            for (const thread of threads as Record<string, any>[]) {
              for (const key of ['id', 'path', 'line', 'resolved', 'is_outdated', 'comments']) {
                if (!(key in thread)) return 'thread 缺字段 ' + key + '：' + JSON.stringify(thread)
              }
              for (const comment of (thread.comments ?? []) as Record<string, any>[]) {
                for (const key of ['author', 'created_at', 'body_excerpt']) {
                  if (!(key in comment)) return 'comment 缺字段 ' + key + '：' + JSON.stringify(comment)
                }
                const body = String(comment.body_excerpt ?? '')
                if ([...body].length > 500) return 'body_excerpt 超过 500 字符：' + [...body].length
              }
            }
            return null
          },
        },
      ],
    },
  },
  {
    id: 'review-threads-unresolved-only',
    script: 'review-threads.sh',
    args: ['42', '--unresolved', '--repo', 'acme/demo'],
    cwd: 'plain',
    graphql: THREADS_PAGES,
    expect: {
      exit: 0,
      keys: ['threads', 'counts.total', 'counts.unresolved'],
      checks: [
        eq('only_unresolved', true),
        eq('counts.unresolved', 2),
        {
          label: '--unresolved 只留未解决线程',
          test: (payload) => {
            const threads = getPath(payload, 'threads')
            if (!Array.isArray(threads) || threads.length !== 2) return 'threads expected=2 项 actual=' + JSON.stringify(threads)
            return (threads as Record<string, any>[]).every((thread) => thread.resolved === false)
              ? null
              : 'threads 里仍出现 resolved=true 的线程'
          },
        },
      ],
    },
  },
  {
    id: 'review-threads-usage-no-number',
    script: 'review-threads.sh',
    args: ['--repo', 'acme/demo'],
    cwd: 'plain',
    expect: { exit: 4, checks: [eq('error.code', 'usage')] },
  },
  {
    id: 'review-threads-unauth-401',
    script: 'review-threads.sh',
    args: ['42', '--repo', 'acme/demo'],
    cwd: 'plain',
    graphql: { body: fixture('graphql-401') },
    expect: { exit: 11, checks: [eq('error.code', 'unauth')] },
  },
  {
    id: 'review-threads-scope-missing-403',
    script: 'review-threads.sh',
    args: ['42', '--repo', 'acme/demo'],
    cwd: 'plain',
    graphql: { body: fixture('graphql-403-scope') },
    expect: { exit: 12, checks: [eq('error.code', 'scope_missing')] },
  },
  {
    id: 'review-threads-not-found',
    script: 'review-threads.sh',
    args: ['42', '--repo', 'acme/demo'],
    cwd: 'plain',
    graphql: { body: fixture('graphql-pr-null') },
    expect: { exit: 21, checks: [eq('error.code', 'not_found')] },
  },
]

// ---------------------------------------------------------------------------
// 基础设施
// ---------------------------------------------------------------------------

type RunContext = {
  root: string
  origPath: string
  farmNoGh: string
  farmNoJq: string
}

function getPath(obj: unknown, dotted: string): unknown {
  let cur: unknown = obj
  for (const key of dotted.split('.')) {
    if (cur === null || typeof cur !== 'object') return undefined
    cur = (cur as Record<string, unknown>)[key]
  }
  return cur
}

// stdout 前 200 字节：按字节切（不是按字符），与失败提示口径一致
function excerpt(text: string): string {
  return Buffer.from(text, 'utf8').subarray(0, 200).toString('utf8')
}

function iso8601Valid(value: unknown): boolean {
  if (typeof value !== 'string' || !ISO8601_RE.test(value)) return false
  return Number.isFinite(Date.parse(value))
}

// 建一个「剔除某个工具」的符号链接农场：不加 --severity 之外的任何豁免，也不删系统文件
function buildFarm(root: string, exclude: string, origPath: string): string {
  const dir = path.join(root, 'farm-' + exclude)
  if (existsSync(dir)) return dir
  mkdirSync(dir, { recursive: true })
  const seen = new Set<string>()
  for (const entry of origPath.split(path.delimiter)) {
    if (entry === '') continue
    let names: string[]
    try {
      names = readdirSync(entry)
    } catch {
      continue
    }
    for (const name of names) {
      if (seen.has(name) || name === exclude) continue
      try {
        symlinkSync(path.join(entry, name), path.join(dir, name))
        seen.add(name)
      } catch {
        // 同名已被更靠前的 PATH 目录占住，或不可链接：跳过即可
      }
    }
  }
  return dir
}

function writeResponse(dir: string, base: string, resp: Resp | undefined): void {
  if (resp === undefined) return
  const target = path.join(dir, base)
  writeFileSync(target, resp.body)
  if (resp.stderr !== undefined) writeFileSync(target + '.err', resp.stderr)
  if (resp.code !== undefined) writeFileSync(target + '.code', String(resp.code))
}

function baseEnv(): Record<string, string> {
  const env: Record<string, string> = {}
  for (const [key, value] of Object.entries(process.env)) {
    if (value !== undefined) env[key] = value
  }
  // 清掉会改变脚本行为的宿主环境，保证每次跑的输入一致
  for (const key of ['GHSKILL_REPO', 'GHSKILL_TIMEOUT', 'GHSKILL_MAX_BYTES', 'GH_HOST', 'GH_TOKEN', 'GITHUB_TOKEN']) {
    delete env[key]
  }
  return env
}

function pathFor(mode: PathMode, ctx: RunContext): string {
  switch (mode) {
    case 'stub':
      return STUB_DIR + path.delimiter + ctx.origPath
    case 'no-gh':
      return ctx.farmNoGh
    case 'no-jq':
      return STUB_DIR + path.delimiter + ctx.farmNoJq
  }
}

type ScriptRun = { status: number | null; stdout: string; stderr: string; timedOut: boolean }

function runScript(scenario: Scenario, ctx: RunContext): { run: ScriptRun; argv: string[][] } {
  const dir = path.join(ctx.root, 'scenarios', scenario.id)
  mkdirSync(dir, { recursive: true })
  const responsesDir = path.join(dir, 'responses')
  mkdirSync(responsesDir, { recursive: true })
  const argvLog = path.join(dir, 'argv.log')
  writeFileSync(argvLog, '')

  writeResponse(responsesDir, 'gh-version', GH_VERSION)
  writeResponse(responsesDir, 'auth-status', scenario.auth ?? AUTH_OK)
  writeResponse(responsesDir, 'api-rest', scenario.rest)
  if (Array.isArray(scenario.graphql)) {
    scenario.graphql.forEach((resp, index) => {
      writeResponse(responsesDir, 'api-graphql', index === 0 ? resp : undefined)
      if (index > 0) writeResponse(responsesDir, 'api-graphql.' + (index + 1), resp)
    })
  } else {
    writeResponse(responsesDir, 'api-graphql', scenario.graphql)
  }

  const cwd = path.join(dir, 'cwd')
  mkdirSync(cwd, { recursive: true })
  if (scenario.cwd === 'git-repo') {
    spawnSync('git', ['init', '-q'], { cwd, encoding: 'utf8' })
    spawnSync('git', ['remote', 'add', 'origin', 'https://github.com/acme/demo.git'], { cwd, encoding: 'utf8' })
  }

  const env = baseEnv()
  env.PATH = pathFor(scenario.pathMode ?? 'stub', ctx)
  env.GS_STUB_DIR = responsesDir
  env.GS_STUB_ARGV_LOG = argvLog
  for (const [key, value] of Object.entries(scenario.env ?? {})) env[key] = value

  const scriptPath = path.join(SKILL_SCRIPTS_DIR, scenario.script)
  const res = spawnSync('bash', [scriptPath, ...(scenario.args ?? [])], {
    cwd,
    env,
    encoding: 'utf8',
    timeout: 60000,
  })
  return {
    run: {
      status: res.status,
      stdout: res.stdout ?? '',
      stderr: res.stderr ?? '',
      timedOut: res.error !== undefined && (res.error as NodeJS.ErrnoException).code === 'ETIMEDOUT',
    },
    argv: readArgvLog(argvLog),
  }
}

const RECORD_SEP = '\u001e'
const FIELD_SEP = '\u001f'

function readArgvLog(logPath: string): string[][] {
  if (!existsSync(logPath)) return []
  const raw = readFileSync(logPath, 'utf8')
  return raw
    .split(RECORD_SEP)
    .filter((record) => record !== '')
    .map((record) => record.split(FIELD_SEP))
}

type Verdict = { ok: boolean; reason: string }

// §5.1：只读断言按「端点 + 文档体」判，不按 argv 里的 POST 字面判成写路径
function classifyInvocation(argv: string[]): Verdict {
  if (argv.length === 0) return { ok: false, reason: '空 argv' }
  const head = argv[0]
  if (head === '--version' || head === '-v') return { ok: true, reason: '版本查询' }
  if (head === 'auth') {
    return argv[1] === 'status'
      ? { ok: true, reason: '认证状态查询' }
      : { ok: false, reason: 'gh auth 只允许 status（其它子命令会碰凭据）' }
  }
  if (head !== 'api') return { ok: false, reason: '非只读子命令 gh ' + head }

  const params: string[] = []
  const methods: string[] = []
  let endpoint = ''
  for (let index = 1; index < argv.length; index += 1) {
    const token = argv[index]
    if (token === '-f' || token === '-F' || token === '--raw-field' || token === '--field') {
      params.push(argv[index + 1] ?? '')
      index += 1
      continue
    }
    if (token === '-X' || token === '--method') {
      methods.push((argv[index + 1] ?? '').toUpperCase())
      index += 1
      continue
    }
    if (token === '-H' || token === '--header' || token === '--hostname') {
      index += 1
      continue
    }
    if (token.startsWith('-')) continue
    if (endpoint === '') endpoint = token
  }
  if (endpoint === '') return { ok: false, reason: 'gh api 调用找不到端点，无法判定只读' }

  if (endpoint === 'graphql') {
    const queryParam = params.find((param) => param.startsWith('query=')) ?? ''
    const body = queryParam.slice('query='.length)
    if (body === '') return { ok: false, reason: 'graphql 调用缺 query 文档体（无法判定只读）' }
    if (/\bmutation\b/.test(body)) return { ok: false, reason: 'graphql 文档体里出现 mutation（写操作）' }
    if (/\bsubscription\b/.test(body)) return { ok: false, reason: 'graphql 文档体里出现 subscription（非只读查询）' }
    return { ok: true, reason: 'graphql 只读查询（HTTP POST 但语义只读）' }
  }

  if (methods.some((method) => ['POST', 'PATCH', 'PUT', 'DELETE'].includes(method))) {
    return { ok: false, reason: 'REST 端点 ' + endpoint + ' 用了写方法 ' + methods.join('/') }
  }
  if (params.length > 0) return { ok: false, reason: 'REST 端点 ' + endpoint + ' 带 -f/-F 字段（隐含 POST/PATCH）' }
  return { ok: true, reason: 'REST 只读 GET ' + endpoint }
}

// ---------------------------------------------------------------------------
// L3-1 静态检查
// ---------------------------------------------------------------------------

type StepResult = { info: string; failures: string[] }

function findShellcheck(): string | null {
  const res = spawnSync('bash', ['-c', 'command -v shellcheck'], { encoding: 'utf8', env: process.env })
  const found = (res.stdout ?? '').trim()
  return found === '' ? null : found
}

function shellcheckFailureLines(output: string): string[] {
  const lines: string[] = []
  const blocks = output.split(/\n\n+/)
  for (const block of blocks) {
    const where = /^In (\S+) line (\d+):/m.exec(block)
    const rule = /\b(SC\d+)\b/.exec(block)
    if (where === null || rule === null) continue
    const relative = path.relative(REPO_ROOT, path.resolve(where[1])).split(path.sep).join('/')
    const file = relative.startsWith('..') ? where[1] : relative
    lines.push('L3 shellcheck-scripts ' + file + ':' + where[2] + ': ' + rule[1] + ' 静态检查未通过（shellcheck --severity=warning）')
  }
  return lines
}

function runShellcheckStep(): StepResult {
  const bin = findShellcheck()
  if (bin === null) {
    return {
      info: 'L3 shellcheck 缺失：PATH 上找不到 shellcheck',
      failures: [
        'L3 shellcheck-scripts setup: PATH 上找不到 shellcheck（L3-1 是阻断项，缺工具即失败，不 skip）；本地安装见 PR 描述，CI 由 ci.yml 的 l3 脚本 job 安装',
      ],
    }
  }
  const versionLine = (spawnSync(bin, ['--version'], { encoding: 'utf8' }).stdout ?? '')
    .split('\n')
    .find((line) => line.startsWith('version:')) ?? 'version: unknown'
  const targets = ENTRY_SCRIPTS.map((name) => path.join(SKILL_SCRIPTS_DIR, name))
  const entryRun = spawnSync(bin, ['-x', '--severity=warning', ...targets], { encoding: 'utf8' })
  const failures: string[] = []
  if (entryRun.status !== 0) failures.push(...shellcheckFailureLines((entryRun.stdout ?? '') + (entryRun.stderr ?? '')))

  // 测试自己的替身脚本也要过同一口径，避免「测试代码没被检查」
  const stubRun = spawnSync(bin, ['--severity=warning', STUB_GH], { encoding: 'utf8' })
  if (stubRun.status !== 0) failures.push(...shellcheckFailureLines((stubRun.stdout ?? '') + (stubRun.stderr ?? '')))

  return {
    info: 'L3 shellcheck ' + versionLine.replace('version:', '').trim() + ' scope=' + ENTRY_SCRIPTS.length + ' entries(-x) + stub',
    failures,
  }
}

// ---------------------------------------------------------------------------
// L3-2..L3-6 场景断言
// ---------------------------------------------------------------------------

function assertScenario(scenario: Scenario, run: ScriptRun, argv: string[][]): string[] {
  const failures: string[] = []
  const fail = (fact: string, detail = ''): void => {
    const tail = detail === '' ? '' : '; ' + detail
    failures.push('L3 ' + scenario.id + ' ' + scenario.script + ': ' + fact + tail)
  }
  const stdoutExcerpt = 'stdout[:200]=' + JSON.stringify(excerpt(run.stdout))

  // 超时：契约要求绝不 hang
  if (run.timedOut) {
    fail('脚本超过 60s 未返回（契约 §5.1：超时按退路码返回，绝不 hang）', stdoutExcerpt)
    return failures
  }

  // L3-3 退出码精确相等（失败行必须是这个形状）
  const expectedExit = scenario.expect.exit
  if (run.status !== expectedExit) {
    fail('expected exit=' + expectedExit + ' actual=' + String(run.status), stdoutExcerpt)
    return failures
  }

  // L3-3 stdout 单行
  const singleLine = run.stdout.endsWith('\n') && !run.stdout.slice(0, -1).includes('\n')
  if (!singleLine) {
    fail('stdout 非单行（契约 §5.1：stdout 恒为单行 JSON）', 'lines=' + String(run.stdout.split('\n').length) + ' ' + stdoutExcerpt)
    return failures
  }

  // L3-3 可 JSON.parse
  let payload: Record<string, any>
  try {
    payload = JSON.parse(run.stdout) as Record<string, any>
  } catch (error) {
    fail('stdout 不是合法 JSON：' + String((error as Error).message), stdoutExcerpt)
    return failures
  }
  if (payload === null || typeof payload !== 'object' || Array.isArray(payload)) {
    fail('stdout 顶层不是 JSON 对象', stdoutExcerpt)
    return failures
  }

  // L3-3 schema_version / ok / error.code
  if (payload.schema_version !== 1) {
    fail('schema_version 不符：expected=1 actual=' + JSON.stringify(payload.schema_version), stdoutExcerpt)
  }
  const expectedOk = expectedExit === 0
  if (payload.ok !== expectedOk) {
    fail('ok 与退出码不一致：expected=' + String(expectedOk) + ' actual=' + JSON.stringify(payload.ok), stdoutExcerpt)
  }
  const expectedCode = CODE_ERROR[expectedExit] ?? null
  if (expectedCode !== null) {
    const actualCode = getPath(payload, 'error.code')
    if (actualCode !== expectedCode) {
      fail('error.code 与码表不符：expected=' + expectedCode + ' actual=' + JSON.stringify(actualCode), stdoutExcerpt)
    }
  }

  // L3-3 payload 必需键（成功场景）
  if (expectedExit === 0) {
    for (const key of scenario.expect.keys ?? []) {
      if (getPath(payload, key) === undefined) fail('契约要求的 payload 键缺失：' + key, stdoutExcerpt)
    }
  }

  // L3-4 限流语义
  if (expectedExit === 30) {
    const resetAt = getPath(payload, 'rate_limit.reset_at')
    if (resetAt === undefined) {
      fail('限流场景缺 rate_limit.reset_at（契约 §5.1：30 必带 ISO8601 的 reset_at）', stdoutExcerpt)
    } else if (!iso8601Valid(resetAt)) {
      fail('rate_limit.reset_at 不是合法 ISO8601：' + JSON.stringify(resetAt), stdoutExcerpt)
    }
  }

  // L3-5 不泄密（stderr 为主，stdout 一并扫）
  for (const [stream, text] of [
    ['stderr', run.stderr],
    ['stdout', run.stdout],
  ] as Array<[string, string]>) {
    for (const pattern of SECRET_PATTERNS) {
      if (text.includes(pattern.needle)) fail(stream + ' 命中泄密特征 ' + pattern.label, 'snippet=' + JSON.stringify(excerpt(text)))
    }
    for (const pattern of SECRET_REGEXES) {
      if (pattern.re.test(text)) fail(stream + ' 命中泄密特征 ' + pattern.label, 'snippet=' + JSON.stringify(excerpt(text)))
    }
  }

  // §7 观测：stderr 必须有一行 k=v 诊断（ts= script= exit= dur_ms= host=）
  if (!run.stderr.includes('script=' + scenario.script.replace('.sh', '')) || !run.stderr.includes('exit=' + String(expectedExit))) {
    fail('stderr 缺 k=v 诊断行（脚本=script= 退出码=exit=）', 'stderr[:200]=' + JSON.stringify(excerpt(run.stderr)))
  }

  // L3-6 只读边界
  for (const invocation of argv) {
    const verdict = classifyInvocation(invocation)
    if (!verdict.ok) {
      fail('只读断言失败：' + verdict.reason, 'argv=' + JSON.stringify(invocation.join(' ').slice(0, 200)))
    }
  }

  // 场景自带断言
  for (const check of scenario.expect.checks ?? []) {
    const fact = check.test(payload)
    if (fact !== null) fail(fact, stdoutExcerpt)
  }

  return failures
}

// ---------------------------------------------------------------------------
// 入口
// ---------------------------------------------------------------------------

function listScenarios(): void {
  const sorted = [...scenarios].sort((left, right) => (left.id < right.id ? -1 : left.id > right.id ? 1 : 0))
  for (const scenario of sorted) {
    process.stdout.write(scenario.id + ' ' + scenario.script + ' exit=' + String(scenario.expect.exit) + '\n')
  }
  const codes = [...new Set(scenarios.map((scenario) => scenario.expect.exit))].sort((left, right) => left - right)
  process.stdout.write('L3 list ' + String(scenarios.length) + ' scenario(s) codes=' + codes.join(',') + '\n')
}

function main(): void {
  const args = process.argv.slice(2)
  if (args.includes('--list')) {
    listScenarios()
    return
  }
  const onlyArg = args.find((arg) => arg.startsWith('--only='))
  const only = onlyArg === undefined ? null : onlyArg.slice('--only='.length)
  const dumpArg = args.find((arg) => arg.startsWith('--dump='))
  const dumpPath = dumpArg === undefined ? null : dumpArg.slice('--dump='.length)

  const selected = only === null ? scenarios : scenarios.filter((scenario) => scenario.id.includes(only))
  if (selected.length === 0) {
    process.stdout.write('L3 selection selection: --only=' + String(only) + ' 没有匹配到任何场景\n')
    process.stdout.write('L3 FAILED 1 scenario(s)\n')
    process.exitCode = 1
    return
  }

  const root = mkdtempSync(path.join(os.tmpdir(), 'ghskill-l3-'))
  const origPath = process.env.PATH ?? ''
  const ctx: RunContext = {
    root,
    origPath,
    farmNoGh: buildFarm(root, 'gh', origPath),
    farmNoJq: buildFarm(root, 'jq', origPath),
  }

  const failures: string[] = []
  const infos: string[] = []

  // 安全闸：stub 必须压住真实 gh，否则测试会打真网络
  const shadow = spawnSync('bash', ['-c', 'command -v gh'], {
    encoding: 'utf8',
    env: { ...process.env, PATH: STUB_DIR + path.delimiter + origPath },
  })
  const resolvedGh = (shadow.stdout ?? '').trim()
  if (resolvedGh !== STUB_GH) {
    failures.push('L3 stub-guard matrix: stub 没有压住真实 gh（command -v gh → ' + JSON.stringify(resolvedGh) + '），拒绝跑矩阵')
    process.stdout.write(failures.join('\n') + '\n')
    process.stdout.write('L3 FAILED 1 scenario(s)\n')
    rmSync(root, { recursive: true, force: true })
    process.exitCode = 1
    return
  }

  // L3-1 永远跑：--only 只过滤场景，不给静态检查留绕过口
  const shellcheckStep = runShellcheckStep()
  infos.push(shellcheckStep.info)
  failures.push(...shellcheckStep.failures)

  // L3-2 覆盖度自检：8 个码必须都有场景
  const codes = new Set(selected.map((scenario) => scenario.expect.exit))
  const missingCodes = CONTRACT_CODES.filter((code) => !codes.has(code))
  if (only === null && missingCodes.length > 0) {
    failures.push('L3 matrix-codes matrix: 场景矩阵缺少退出码覆盖 ' + missingCodes.join(','))
  }

  const failedScenarios = new Set<string>()
  const dumpLines: string[] = []
  for (const scenario of selected) {
    const { run, argv } = runScript(scenario, ctx)
    const scenarioFailures = assertScenario(scenario, run, argv)
    for (const line of scenarioFailures) {
      failures.push(line)
      failedScenarios.add(scenario.id)
    }
    dumpLines.push(JSON.stringify({ id: scenario.id, exit: run.status, stdout: run.stdout }))
  }
  if (dumpPath !== null) writeFileSync(dumpPath, dumpLines.join('\n') + '\n')

  rmSync(root, { recursive: true, force: true })

  for (const info of infos) process.stdout.write(info + '\n')
  process.stdout.write(
    'L3 场景矩阵：' + String(selected.length) + ' scenario(s)；覆盖退出码 ' + [...new Set(selected.map((s) => s.expect.exit))].sort((a, b) => a - b).join(',') + '\n',
  )
  if (failures.length === 0) {
    process.stdout.write('L3 OK ' + String(selected.length) + ' scenarios\n')
    return
  }
  for (const line of failures) process.stdout.write(line + '\n')
  // shellcheck 作为一项伪场景计入失败数，避免「静态检查红了但计数是 0」
  const failedCount = failedScenarios.size + (shellcheckStep.failures.length > 0 ? 1 : 0)
  process.stdout.write('L3 FAILED ' + String(failedCount) + ' scenario(s)\n')
  process.exitCode = 1
}

main()
