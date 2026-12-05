#!/usr/bin/env node
/**
 * L3 场景表与契约常量（tests/scripts/scenarios.mts）
 *
 * 只放「数据」：§5.1 契约常量、场景表、断言小工具。runner 机制（环境隔离、stub 驱动、
 * shellcheck 驱动、自检、报告）在 tests/scripts/run.mts。
 *
 * 判据：《github-skill 多宿主适配技术方案 v1.0》§8 L3-1..L3-6 与 §5.1 脚本 CLI 契约。
 * 场景表里的每个断言都必须能指回 §5.1 的字段或每脚本退出码表，不按实现私有字段倒推。
 */
import { readFileSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

export const TEST_DIR = path.dirname(fileURLToPath(import.meta.url))
export const REPO_ROOT = path.resolve(TEST_DIR, '..', '..')
export const SKILL_SCRIPTS_DIR = path.join(REPO_ROOT, 'skills', 'github', 'scripts')
export const STUB_DIR = path.join(TEST_DIR, 'stub')
export const STUB_GH = path.join(STUB_DIR, 'gh')
export const FIXTURES_DIR = path.join(TEST_DIR, 'fixtures')
// 库的静态检查豁免清单：与 _lib.sh 同目录，改库的人能直接看到（不是靠「不分析」）
export const LIB_PATH = path.join(SKILL_SCRIPTS_DIR, '_lib.sh')
export const LIB_ALLOWLIST_PATH = path.join(SKILL_SCRIPTS_DIR, '.shellcheck-allowlist')

// §5.1「四条脚本」：L3-1 的检查范围与 L3-2 的矩阵行都来自这里
export const ENTRY_SCRIPTS = ['preflight.sh', 'repo-context.sh', 'pr-context.sh', 'review-threads.sh']

// §5.1 逐脚本「可能退出码」列的原文取值。L3-2 的判据是「脚本 × 码」，不是「码的并集」。
export const CONTRACT_MATRIX: Record<string, number[]> = {
  'preflight.sh': [0, 10, 11, 12],
  'repo-context.sh': [0, 4, 10, 20, 30],
  'pr-context.sh': [0, 4, 10, 11, 12, 20, 21, 30],
  'review-threads.sh': [0, 4, 10, 11, 12, 20, 21, 30],
}

// §5.1 退出码表（闭合 7 个契约码 + 0；1 是脚本缺陷，CI 遇到即失败）
export const CONTRACT_CODES = [0, 4, 10, 11, 12, 20, 21, 30]
export const CODE_ERROR: Record<number, string | null> = {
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
export const SECRET_PATTERNS = [
  { needle: 'ghp_', label: 'GitHub 经典 token 前缀 ghp_' },
  { needle: 'github_pat_', label: 'GitHub 细粒度 token 前缀 github_pat_' },
]
export const SECRET_REGEXES = [
  { re: /authorization\s*:/i, label: 'authorization 头' },
  { re: /bearer\s+/i, label: 'Bearer 认证头' },
]

// 场景条数是硬约束：删掉一个场景不改这个常量，自检立刻红（评审反例：删场景后 L3 OK 28）
export const EXPECTED_SCENARIO_COUNT = 39

// shellcheck 版本的单一真源：本地、CI、README 都从这里取（run.mts --print-shellcheck-pin 供 CI 读）
export const SHELLCHECK_PIN = {
  version: '0.12.0',
  sha256: {
    x86_64: '11b3672390576d2dc9d7172d52d51a90f917100b07e0f840a1a96bcc6bc9294e',
    aarch64: '67c620344c90f87fe229844d537bc45499c9e6bb93efeb136d0ccf05b6f51aed',
  },
}

export type PathMode = 'stub' | 'no-gh' | 'no-jq'
export type CwdMode = 'plain' | 'git-repo'
export type Resp = { body: string; stderr?: string; code?: number }
export type Check = { label: string; test: (payload: Record<string, any>) => string | null }
export type Scenario = {
  id: string
  script: string
  args?: string[]
  env?: Record<string, string>
  pathMode?: PathMode
  cwd?: CwdMode
  auth?: Resp
  rest?: Resp
  graphql?: Resp | Resp[]
  expect: {
    exit: number
    keys?: string[]
    checks?: Check[]
    // stub 侧 argv 证据：某些契约行为只能从「发出去的请求」看（如 --max-files 是否真的生效）
    argvIncludes?: string[]
    // 输出体积硬上限：契约 §5.1「体积」的判据是 stdout 字节数
    maxStdoutBytes?: number
  }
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

// 场景表里也要取值（不是只查键存在）：truncated=false 这类「恒 false 也绿」的空断言，用 eq 卡住
export const SCENARIOS: Scenario[] = [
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
    expect: { exit: 10, checks: [eq('error.code', 'dep_missing'), eq('error.detail.dep', 'gh')] },
  },
  {
    id: 'preflight-dep-jq',
    script: 'preflight.sh',
    pathMode: 'no-jq',
    auth: AUTH_OK,
    expect: { exit: 10, checks: [eq('error.code', 'dep_missing'), eq('error.detail.dep', 'jq')] },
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
        'truncated',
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
        eq('truncated', false),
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

  // ---------------- pr-context：0 / 4 / 10 / 11 / 12 / 20 / 21 / 30 ----------------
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
        eq('truncated', false),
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
    id: 'pr-context-ok-max-files',
    script: 'pr-context.sh',
    args: ['42', '--repo', 'acme/demo', '--max-files', '2'],
    cwd: 'plain',
    graphql: PR_GQL_OK,
    expect: {
      exit: 0,
      keys: ['number', 'files', 'truncated'],
      // --max-files 必须真的进请求：写死 100 也能全绿的场景不算覆盖
      argvIncludes: ['files=2'],
      checks: [eq('number', 42), eq('truncated', false)],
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
    id: 'pr-context-usage-zero-number',
    script: 'pr-context.sh',
    args: ['0', '--repo', 'acme/demo'],
    cwd: 'plain',
    expect: { exit: 4, checks: [eq('error.code', 'usage')] },
  },
  {
    id: 'pr-context-usage-negative-number',
    script: 'pr-context.sh',
    args: ['-1', '--repo', 'acme/demo'],
    cwd: 'plain',
    expect: { exit: 4, checks: [eq('error.code', 'usage')] },
  },
  {
    id: 'pr-context-usage-zero-max-files',
    script: 'pr-context.sh',
    args: ['42', '--repo', 'acme/demo', '--max-files', '0'],
    cwd: 'plain',
    expect: { exit: 4, checks: [eq('error.code', 'usage')] },
  },
  {
    id: 'pr-context-dep-jq',
    script: 'pr-context.sh',
    args: ['42', '--repo', 'acme/demo'],
    cwd: 'plain',
    pathMode: 'no-jq',
    expect: { exit: 10, checks: [eq('error.code', 'dep_missing'), eq('error.detail.dep', 'jq')] },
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
  {
    id: 'pr-context-max-bytes',
    script: 'pr-context.sh',
    args: ['42', '--repo', 'acme/demo'],
    cwd: 'plain',
    // §5.1「体积」：GHSKILL_MAX_BYTES 必须真的生效（默认值抬到 10MB 也能全绿 = 零覆盖）
    env: { GHSKILL_MAX_BYTES: '600' },
    graphql: PR_GQL_OK,
    expect: {
      exit: 0,
      maxStdoutBytes: 600,
      checks: [eq('truncated', true), eq('schema_version', 1)],
    },
  },

  // ---------------- review-threads：0 / 4 / 10 / 11 / 12 / 20 / 21 / 30 ----------------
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
        // fixture 的第二页里有一条 560 字符的评论正文 → 摘要按 §5.1 截到 500 → truncated 必须为 true
        eq('truncated', true),
        {
          label: 'threads 形状与 body_excerpt <= 500',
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
      keys: ['threads', 'counts.total', 'counts.unresolved', 'truncated'],
      checks: [
        eq('counts.total', 3),
        eq('counts.unresolved', 2),
        // 同上：第二页的超长正文被截断，truncated 必须为 true（不是恒 false 的空断言）
        eq('truncated', true),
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
    id: 'review-threads-usage-zero-number',
    script: 'review-threads.sh',
    args: ['0', '--repo', 'acme/demo'],
    cwd: 'plain',
    expect: { exit: 4, checks: [eq('error.code', 'usage')] },
  },
  {
    id: 'review-threads-dep-gh',
    script: 'review-threads.sh',
    args: ['42', '--repo', 'acme/demo'],
    cwd: 'plain',
    pathMode: 'no-gh',
    expect: { exit: 10, checks: [eq('error.code', 'dep_missing'), eq('error.detail.dep', 'gh')] },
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
    id: 'review-threads-repo-unreachable',
    script: 'review-threads.sh',
    args: ['42', '--repo', 'acme/demo'],
    cwd: 'plain',
    graphql: { body: fixture('graphql-repo-null') },
    expect: { exit: 20, checks: [eq('error.code', 'repo_unreachable')] },
  },
  {
    id: 'review-threads-not-found',
    script: 'review-threads.sh',
    args: ['42', '--repo', 'acme/demo'],
    cwd: 'plain',
    graphql: { body: fixture('graphql-pr-null') },
    expect: { exit: 21, checks: [eq('error.code', 'not_found')] },
  },
  {
    id: 'review-threads-rate-limited',
    script: 'review-threads.sh',
    args: ['42', '--repo', 'acme/demo'],
    cwd: 'plain',
    graphql: { body: fixture('graphql-pr-rate-limited') },
    expect: { exit: 30, checks: [eq('error.code', 'rate_limited')] },
  },
]

// 场景表里 eq/hasKey 都要用 getPath；放在文件末尾避免提升时的循环依赖观感问题
function getPath(obj: unknown, dotted: string): unknown {
  let cur: unknown = obj
  for (const key of dotted.split('.')) {
    if (cur === null || typeof cur !== 'object') return undefined
    cur = (cur as Record<string, unknown>)[key]
  }
  return cur
}

export { hasKey, getPath }
