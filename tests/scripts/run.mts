#!/usr/bin/env node
/**
 * L3 脚本测试 runner（tests/scripts/run.mts）
 *
 * 判据：《github-skill 多宿主适配技术方案 v1.0》§8「L3 脚本测试」L3-1..L3-6 与 §5.1「脚本 CLI 契约」。
 * 场景数据在 tests/scripts/scenarios.mts；这里只放机制：环境隔离、stub 驱动、断言、自检、报告。
 *
 * L3-1 静态检查范围（不是「不分析」）：
 *   a) 四条入口脚本：shellcheck -x --severity=warning，必须零输出；
 *   b) _lib.sh 作为独立输入：shellcheck -f json --severity=warning，除
 *      skills/github/scripts/.shellcheck-allowlist 里逐条登记的（码 + 符号）之外一律判红；
 *      登记项一旦不再命中也会红（防豁免清单腐烂）；
 *   c) tests/scripts/stub/gh 同一口径。
 *
 * 自检（每条都是「测试自身的测试」，不是场景）：
 *   selfcheck-matrix        场景表 = 契约矩阵（脚本 × 码）+ 场景条数常量；删场景/码错标即红
 *   selfcheck-classifier    L3-6 只读分类器的正例与反例（改恒真即红）
 *   selfcheck-shellcheck-pin 本地 shellcheck 版本必须等于 pin（判据不随版本漂移）
 *   selfcheck-env-isolation  父进程注入 GIT_DIR / GIT_WORK_TREE / HOME 后场景结果不得改变
 *   stub-guard              PATH 上的 gh 必须解析到替身（否则拒绝跑，防止打真网络）
 *
 * 用法：
 *   node tests/scripts/run.mts                  全量（自检 + L3-1 + 场景矩阵）
 *   node tests/scripts/run.mts --list           只列场景（id / 脚本 / 期望退出码）
 *   node tests/scripts/run.mts --only=<子串>    只跑匹配的场景（自检与 L3-1 照常跑，没有跳过开关）
 *   node tests/scripts/run.mts --dump=<file>    额外落每场景 {id, exit, stdout}（改脚本前后等价比对）
 *   node tests/scripts/run.mts --print-shellcheck-pin  CI 读取 shellcheck pin（单一真源）
 *
 * 全绿末行：L3 OK <n> scenarios；失败末行：L3 FAILED <n> scenario(s)
 * 失败行：  L3 <scenario-id> <script>: expected exit=<n> actual=<m>; stdout[:200]=<...>
 */

import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {
  CODE_ERROR,
  CONTRACT_CODES,
  CONTRACT_MATRIX,
  ENTRY_SCRIPTS,
  EXPECTED_SCENARIO_COUNT,
  getPath,
  LIB_ALLOWLIST_PATH,
  LIB_PATH,
  REPO_ROOT,
  SCENARIOS,
  SECRET_PATTERNS,
  SECRET_REGEXES,
  SHELLCHECK_PIN,
  SKILL_SCRIPTS_DIR,
  STUB_DIR,
  STUB_GH,
} from './scenarios.mts'
import type { CwdMode, PathMode, Resp, Scenario } from './scenarios.mts'

// ---------------------------------------------------------------------------
// 小工具
// ---------------------------------------------------------------------------

// stdout 前 200 字节：按字节切（不是按字符），与失败提示口径一致
function excerpt(text: string): string {
  return Buffer.from(text, 'utf8').subarray(0, 200).toString('utf8')
}

const ISO8601_RE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$/

function iso8601Valid(value: unknown): boolean {
  if (typeof value !== 'string' || !ISO8601_RE.test(value)) return false
  return Number.isFinite(Date.parse(value))
}

// ---------------------------------------------------------------------------
// 环境：路径农场 + 变量隔离
// ---------------------------------------------------------------------------

type RunContext = {
  root: string
  origPath: string
  homeDir: string
  farmNoGh: string
  farmNoJq: string
}

// 建一个「剔除某个工具」的符号链接农场：不加任何 shellcheck 豁免，也不删系统文件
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

// 会改变被测脚本判定结果的宿主变量：一律清掉；HOME / XDG 指到每次运行自己的临时目录
const CLEAR_PREFIXES = ['GIT_', 'GHSKILL_', 'GH_']
const CLEAR_EXACT = ['GITHUB_TOKEN', 'XDG_CONFIG_HOME', 'XDG_CACHE_HOME', 'XDG_DATA_HOME', 'XDG_STATE_HOME']

function baseEnv(homeDir: string, poison?: Record<string, string>): Record<string, string> {
  const env: Record<string, string> = {}
  for (const [key, value] of Object.entries(process.env)) {
    if (value !== undefined) env[key] = value
  }
  if (poison !== undefined) {
    for (const [key, value] of Object.entries(poison)) env[key] = value
  }
  for (const key of Object.keys(env)) {
    if (CLEAR_EXACT.includes(key)) {
      delete env[key]
      continue
    }
    for (const prefix of CLEAR_PREFIXES) {
      if (key.startsWith(prefix)) {
        delete env[key]
        break
      }
    }
  }
  env.HOME = homeDir
  env.XDG_CONFIG_HOME = path.join(homeDir, '.config')
  env.XDG_CACHE_HOME = path.join(homeDir, '.cache')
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

// ---------------------------------------------------------------------------
// scenario 执行
// ---------------------------------------------------------------------------

function writeResponse(dir: string, base: string, resp: Resp | undefined): void {
  if (resp === undefined) return
  writeFileSync(path.join(dir, base), resp.body)
  if (resp.stderr !== undefined) writeFileSync(path.join(dir, base + '.err'), resp.stderr)
  if (resp.code !== undefined) writeFileSync(path.join(dir, base + '.code'), String(resp.code))
}

type ScriptRun = { status: number | null; stdout: string; stderr: string; timedOut: boolean }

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

type SetupResult = { run: ScriptRun; argv: string[][]; setup: string | null }

// runner 自己的外部命令（git init / git remote add）也必须用清理后的 env：
// 否则父进程的 GIT_DIR / GIT_WORK_TREE 会把 fixture 建到临时目录之外（会把仓库写进别人的 .git）
function runnerEnv(ctx: RunContext): Record<string, string> {
  return baseEnv(ctx.homeDir)
}

function runScript(scenario: Scenario, ctx: RunContext, poison?: Record<string, string>): SetupResult {
  const dir = path.join(ctx.root, 'scenarios', scenario.id)
  mkdirSync(dir, { recursive: true })
  const responsesDir = path.join(dir, 'responses')
  mkdirSync(responsesDir, { recursive: true })
  const argvLog = path.join(dir, 'argv.log')
  writeFileSync(argvLog, '')

  writeResponse(responsesDir, 'gh-version', { body: 'gh version 2.62.0 (2025-11-01)\n' });
  writeResponse(responsesDir, 'auth-status', scenario.auth);
  writeResponse(responsesDir, 'api-rest', scenario.rest);
  if (Array.isArray(scenario.graphql)) {
    scenario.graphql.forEach((resp, index) => {
      if (index === 0) writeResponse(responsesDir, 'api-graphql', resp);
      else writeResponse(responsesDir, 'api-graphql.' + (index + 1), resp);
    });
  } else {
    writeResponse(responsesDir, 'api-graphql', scenario.graphql);
  }

  // 每次重建：同一场景会被跑两次（矩阵 + 自检），残留的 .git 会让 remote add 失败
  const cwd = path.join(dir, 'cwd')
  rmSync(cwd, { recursive: true, force: true })
  mkdirSync(cwd, { recursive: true })
  let setup: string | null = null
  if (scenario.cwd === 'git-repo') {
    const gitEnv = runnerEnv(ctx)
    const init = spawnSync('git', ['init', '-q'], { cwd, env: gitEnv, encoding: 'utf8' })
    const remote = spawnSync('git', ['remote', 'add', 'origin', 'https://github.com/acme/demo.git'], {
      cwd,
      env: gitEnv,
      encoding: 'utf8',
    })
    if (init.status !== 0 || remote.status !== 0) {
      setup = 'fixture 构造失败：git init/remote add 退出码 ' + String(init.status) + '/' + String(remote.status) + '（' + excerpt((init.stderr ?? '') + (remote.stderr ?? '')) + '）';
    } else if (!existsSync(path.join(cwd, '.git'))) {
      setup = 'fixture 构造失败：git init 之后 ' + cwd + ' 下没有 .git（git 调用没写进自己的临时目录）'
    }
  }

  const env = baseEnv(ctx.homeDir, poison)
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
  });
  return {
    run: {
      status: res.status,
      stdout: res.stdout ?? '',
      stderr: res.stderr ?? '',
      timedOut: res.error !== undefined && (res.error as NodeJS.ErrnoException).code === 'ETIMEDOUT',
    },
    argv: readArgvLog(argvLog),
    setup,
  };
}
// ---------------------------------------------------------------------------
// L3-6 只读分类器（按「子命令 + 端点 + 文档体」判，不按 argv 字面判 POST）
// ---------------------------------------------------------------------------

type Verdict = { ok: boolean; reason: string }

function classifyInvocation(argv: string[]): Verdict {
  if (argv.length === 0) return { ok: false, reason: '空 argv' }
  const head = argv[0]
  if (head === '--version' || head === '-v') return { ok: true, reason: '版本查询' }
  if (head === 'auth') {
    return argv[1] === 'status'
      ? { ok: true, reason: '认证状态查询' }
      : { ok: false, reason: 'gh auth 只允许 status（其它子命令会碰凭据或改配置）' }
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
    if (token.startsWith('--method=') || token.startsWith('-X')) {
      methods.push(token.slice(token.indexOf('=') === -1 ? 2 : token.indexOf('=') + 1).toUpperCase())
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

// 分类器自测表：正例（只读）与反例（写路径）都必须判对，改恒真/改恒假都会红
const CLASSIFIER_CASES: Array<{ argv: string[]; ok: boolean; why: string }> = [
  { argv: ['--version'], ok: true, why: '版本查询' },
  { argv: ['auth', 'status'], ok: true, why: '认证状态' },
  { argv: ['api', '--include', 'repos/acme/demo'], ok: true, why: 'REST GET' },
  { argv: ['api', '--include', 'graphql', '-f', 'query=query($o:String!){viewer{login}}'], ok: true, why: 'graphql 查询' },
  { argv: ['api', '--include', 'graphql', '-f', 'query=query{repository(owner:\"a\",name:\"b\"){nameWithOwner}}', '-f', 'owner=acme'], ok: true, why: 'graphql 查询带变量' },
  { argv: ['pr', 'merge', '42', '--squash'], ok: false, why: 'pr merge' },
  { argv: ['pr', 'create', '--title', 'x'], ok: false, why: 'pr create' },
  { argv: ['issue', 'close', '1'], ok: false, why: 'issue close' },
  { argv: ['release', 'create', 'v1.0.0'], ok: false, why: 'release create' },
  { argv: ['api', '--include', 'repos/acme/demo', '-X', 'POST'], ok: false, why: 'REST -X POST' },
  { argv: ['api', '--include', 'repos/acme/demo', '--method=PATCH'], ok: false, why: 'REST --method=PATCH' },
  { argv: ['api', '--include', 'repos/acme/demo', '-f', 'name=x'], ok: false, why: 'REST 带 -f 字段' },
  { argv: ['api', '--include', 'graphql', '-f', 'query=mutation{deleteThing}'], ok: false, why: 'graphql mutation' },
  { argv: ['api', '--include', 'graphql', '-f', 'query=subscription{events}'], ok: false, why: 'graphql subscription' },
  { argv: ['api', '--include', 'graphql'], ok: false, why: 'graphql 缺文档体' },
  { argv: ['auth', 'token'], ok: false, why: 'auth token（会打印凭据）' },
  { argv: ['api', '--include'], ok: false, why: '缺端点' },
];

// ---------------------------------------------------------------------------
// L3-1 静态检查
// ---------------------------------------------------------------------------

type Finding = { file: string; line: number; code: string; message: string; symbol: string }
// 豁免按「码 + 符号 + 行号」登记：只认这个位置的这个符号，
// 同名符号在别处重现（比如库里又写一个 stage=...）不会被这份清单静默放过
type AllowEntry = { code: string; symbol: string; line: number; reason: string }

function findShellcheck(): string | null {
  const res = spawnSync('bash', ['-c', 'command -v shellcheck'], { encoding: 'utf8', env: process.env })
  const found = (res.stdout ?? '').trim()
  return found === '' ? null : found
}

function shellcheckVersion(bin: string): string {
  const out = spawnSync(bin, ['--version'], { encoding: 'utf8' }).stdout ?? ''
  const line = out.split('\n').find((item) => item.startsWith('version:')) ?? 'version: unknown'
  return line.replace('version:', '').trim()
}

// 把 shellcheck 文本输出（fail-fast 用的 -x 模式）折成失败行
function shellcheckTextFailures(output: string, unit: string): string[] {
  const lines: string[] = []
  for (const block of output.split(/\n\n+/)) {
    const where = /^In (\S+) line (\d+):/m.exec(block)
    const rule = /\b(SC\d+)\b/.exec(block)
    if (where === null || rule === null) continue
    const relative = path.relative(REPO_ROOT, path.resolve(where[1])).split(path.sep).join('/')
    const file = relative.startsWith('..') ? where[1] : relative
    lines.push('L3 ' + unit + ' ' + file + ':' + where[2] + ': ' + rule[1] + ' 静态检查未通过（shellcheck --severity=warning）')
  }
  return lines
}

function shellcheckFindings(bin: string, target: string): Finding[] {
  const res = spawnSync(bin, ['-f', 'json', '--severity=warning', target], { encoding: 'utf8' })
  const raw = (res.stdout ?? '').trim()
  if (raw === '') return []
  let parsed: unknown
  try {
    parsed = JSON.parse(raw)
  } catch {
    return [{ file: target, line: 0, code: 'SC0000', message: 'shellcheck 输出不是合法 JSON：' + excerpt(raw), symbol: '' }]
  }
  if (!Array.isArray(parsed)) return []
  const source = existsSync(target) ? readFileSync(target, 'utf8').split('\n') : []
  return parsed.map((item) => {
    const record = item as Record<string, unknown>
    const code = 'SC' + String(record.code ?? '')
    const line = Number(record.line ?? 0)
    const message = String(record.message ?? '')
    return { file: String(record.file ?? target), line, code, message, symbol: symbolOf(code, message, source, line) };
  });
}

// 豁免按「码 + 符号」登记：SC2034 的符号在 message 里，其它码从出问题的那一行源码里取左侧变量名
function symbolOf(code: string, message: string, source: string[], line: number): string {
  if (code === 'SC2034') {
    const matched = /^(\S+) appears unused/.exec(message)
    if (matched !== null) return matched[1]
    return ''
  }
  const text = source[line - 1] ?? ''
  const assigned = /^\s*([A-Za-z_][A-Za-z0-9_]*)=/.exec(text)
  return assigned === null ? '' : assigned[1]
}

function loadAllowlist(): AllowEntry[] {
  if (!existsSync(LIB_ALLOWLIST_PATH)) return []
  const entries: AllowEntry[] = []
  const source = readFileSync(LIB_ALLOWLIST_PATH, 'utf8').split('\n')
  source.forEach((raw, index) => {
    const text = raw.trim()
    if (text === '' || text.startsWith('#')) return
    const parts = text.split(/\s+/)
    if (parts.length < 3) {
      entries.push({ code: parts[0] ?? '', symbol: parts[1] ?? '', line: -1, reason: '清单第 ' + String(index + 1) + ' 行格式不对（应为 码 符号 行号 原因）' })
      return
    }
    entries.push({ code: parts[0], symbol: parts[1], line: Number(parts[2]), reason: parts.slice(3).join(' ') })
  })
  return entries
}

type StepResult = { infos: string[]; failures: Array<{ unit: string; line: string }> };

function runShellcheckStep(bin: string | null): StepResult {
  const failures: Array<{ unit: string; line: string }> = [];
  const infos: string[] = [];
  if (bin === null) {
    failures.push({
      unit: 'shellcheck-scripts',
      line: 'L3 shellcheck-scripts setup: PATH 上找不到 shellcheck（L3-1 是阻断项，缺工具即失败，不 skip）；安装口径见 tests/scripts/README.md',
    });
    return { infos, failures };
  }
  const version = shellcheckVersion(bin);
  infos.push('L3 shellcheck ' + version + '（pin ' + SHELLCHECK_PIN.version + '）范围：四入口 -x + _lib.sh + stub');

  // a) 四条入口脚本：-x 跟随 source，必须零输出
  const entryTargets = ENTRY_SCRIPTS.map((name) => path.join(SKILL_SCRIPTS_DIR, name));
  const entryRun = spawnSync(bin, ['-x', '--severity=warning', ...entryTargets], { encoding: 'utf8' });
  if (entryRun.status !== 0) {
    for (const line of shellcheckTextFailures((entryRun.stdout ?? '') + (entryRun.stderr ?? ''), 'shellcheck-scripts')) {
      failures.push({ unit: 'shellcheck-scripts', line });
    }
  }

  // b) _lib.sh 独立输入：只有登记项不判红（这样库里的静态缺陷真的能让套件红）
  const allowlist = loadAllowlist();
  const libFindings = shellcheckFindings(bin, LIB_PATH);
  const used = new Set<number>();
  for (const finding of libFindings) {
    const matched = allowlist.findIndex(
      (entry) => entry.code === finding.code && entry.symbol === finding.symbol && entry.line === finding.line,
    )
    if (matched !== -1) {
      used.add(matched)
      continue
    }
    failures.push({
      unit: 'shellcheck-lib',
      line:
        'L3 shellcheck-lib skills/github/scripts/_lib.sh:' +
        String(finding.line) +
        ': ' +
        finding.code +
        ' 静态检查未通过（' +
        finding.message +
        '）；确认不是误报就修，属误报则登记进 skills/github/scripts/.shellcheck-allowlist',
    });
  }
  // 豁免清单不许腐烂：每条登记必须仍然精确命中（码 + 符号 + 行号）
  allowlist.forEach((entry, index) => {
    if (used.has(index)) return
    failures.push({
      unit: 'selfcheck-allowlist',
      line:
        'L3 selfcheck-allowlist skills/github/scripts/.shellcheck-allowlist: 登记的豁免 ' +
        entry.code + ' ' + entry.symbol + ' :' + String(entry.line) +
        ' 已经不再精确命中（库改了或清单格式不对？）→ 按新位置更新或删掉这条登记',
    })
  })
  infos.push('L3 shellcheck-lib 未登记问题 ' + String(libFindings.length - used.size) + ' 条；豁免命中 ' + String(used.size) + '/' + String(allowlist.length) + ' 条（键 = 码 + 符号 + 行号）')

  // c) 测试替身自身也要过同一口径
  const stubRun = spawnSync(bin, ['--severity=warning', STUB_GH], { encoding: 'utf8' });
  if (stubRun.status !== 0) {
    for (const line of shellcheckTextFailures((stubRun.stdout ?? '') + (stubRun.stderr ?? ''), 'shellcheck-stub')) {
      failures.push({ unit: 'shellcheck-stub', line });
    }
  }
  return { infos, failures };
}
// ---------------------------------------------------------------------------
// L3-2..L3-6 场景断言
// ---------------------------------------------------------------------------

function assertScenario(scenario: Scenario, run: ScriptRun, argv: string[][], setup: string | null): string[] {
  const failures: string[] = []
  // fixture 没造出来是测试基础设施的问题，不能伪装成脚本行为差异
  if (setup !== null) failures.push('L3 ' + scenario.id + ' ' + scenario.script + ': ' + setup)
  const fail = (fact: string, detail = ''): void => {
    const tail = detail === '' ? '' : '; ' + detail
    failures.push('L3 ' + scenario.id + ' ' + scenario.script + ': ' + fact + tail)
  }
  const stdoutExcerpt = 'stdout[:200]=' + JSON.stringify(excerpt(run.stdout))

  if (run.timedOut) {
    fail('脚本超过 60s 未返回（契约 §5.1：超时按退路码返回，绝不 hang）', stdoutExcerpt)
    return failures
  }

  const expectedExit = scenario.expect.exit
  if (run.status !== expectedExit) {
    fail('expected exit=' + String(expectedExit) + ' actual=' + String(run.status), stdoutExcerpt)
    return failures
  }

  const singleLine = run.stdout.endsWith('\n') && !run.stdout.slice(0, -1).includes('\n')
  if (!singleLine) {
    fail('stdout 非单行（契约 §5.1：stdout 恒为单行 JSON）', 'lines=' + String(run.stdout.split('\n').length) + ' ' + stdoutExcerpt)
    return failures
  }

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

  if (expectedExit === 0) {
    for (const key of scenario.expect.keys ?? []) {
      if (getPath(payload, key) === undefined) fail('契约要求的 payload 键缺失：' + key, stdoutExcerpt)
    }
  }

  if (expectedExit === 30) {
    const resetAt = getPath(payload, 'rate_limit.reset_at')
    if (resetAt === undefined) {
      fail('限流场景缺 rate_limit.reset_at（契约 §5.1：30 必带 ISO8601 的 reset_at）', stdoutExcerpt)
    } else if (!iso8601Valid(resetAt)) {
      fail('rate_limit.reset_at 不是合法 ISO8601：' + JSON.stringify(resetAt), stdoutExcerpt)
    }
  }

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

  if (!run.stderr.includes('script=' + scenario.script.replace('.sh', '')) || !run.stderr.includes('exit=' + String(expectedExit))) {
    fail('stderr 缺 k=v 诊断行（script= / exit=）', 'stderr[:200]=' + JSON.stringify(excerpt(run.stderr)))
  }

  for (const invocation of argv) {
    const verdict = classifyInvocation(invocation)
    if (!verdict.ok) {
      fail('只读断言失败：' + verdict.reason, 'argv=' + JSON.stringify(invocation.join(' ').slice(0, 200)))
    }
  }

  if (scenario.expect.maxStdoutBytes !== undefined) {
    const bytes = Buffer.byteLength(run.stdout, 'utf8')
    if (bytes > scenario.expect.maxStdoutBytes) {
      fail('stdout 体积超上限：expected<=' + String(scenario.expect.maxStdoutBytes) + ' actual=' + String(bytes) + ' 字节', stdoutExcerpt)
    }
  }

  for (const needle of scenario.expect.argvIncludes ?? []) {
    const joined = argv.map((invocation) => invocation.join(' '))
    if (!joined.some((text) => text.includes(needle))) {
      fail('stub argv 里没出现 ' + JSON.stringify(needle) + '（参数没有真的进请求）', 'argv=' + JSON.stringify(joined).slice(0, 200))
    }
  }

  for (const check of scenario.expect.checks ?? []) {
    const fact = check.test(payload)
    if (fact !== null) fail(fact, stdoutExcerpt)
  }

  return failures
}

// ---------------------------------------------------------------------------
// 自检：测试自己的测试
// ---------------------------------------------------------------------------

type FailureSink = (unit: string, line: string) => void

function selfCheckMatrix(report: FailureSink): void {
  if (SCENARIOS.length !== EXPECTED_SCENARIO_COUNT) {
    report(
      'selfcheck-matrix',
      'L3 selfcheck-matrix scenarios.mts: 场景数 expected=' + String(EXPECTED_SCENARIO_COUNT) + ' actual=' + String(SCENARIOS.length) + '（删/加场景必须同时改常量；评审反例：删场景后仍 L3 OK）',
    );
  }
  const ids = new Set<string>()
  for (const scenario of SCENARIOS) {
    if (ids.has(scenario.id)) report('selfcheck-matrix', 'L3 selfcheck-matrix scenarios.mts: 场景 id 重复：' + scenario.id)
    ids.add(scenario.id)
  }
  for (const script of new Set(SCENARIOS.map((scenario) => scenario.script))) {
    if (CONTRACT_MATRIX[script] === undefined) {
      report('selfcheck-matrix', 'L3 selfcheck-matrix scenarios.mts: 场景表出现 §5.1 契约表外的脚本 ' + script)
    }
  }
  for (const [script, codes] of Object.entries(CONTRACT_MATRIX)) {
    const have = new Set(SCENARIOS.filter((scenario) => scenario.script === script).map((scenario) => scenario.expect.exit))
    for (const code of codes) {
      if (!have.has(code)) {
        report(
          'selfcheck-matrix',
          'L3 selfcheck-matrix scenarios.mts: ' + script + ' 缺退出码 ' + String(code) + ' 的场景（§5.1 逐脚本表要求；评审反例：把 20 改成 21 仍全绿）',
        );
      }
    }
    for (const code of have) {
      if (!codes.includes(code)) {
        report('selfcheck-matrix', 'L3 selfcheck-matrix scenarios.mts: ' + script + ' 出现 §5.1 未列的退出码 ' + String(code) + '（断言越出契约）')
      }
    }
  }
  const allCodes = new Set(SCENARIOS.map((scenario) => scenario.expect.exit))
  for (const code of CONTRACT_CODES) {
    if (!allCodes.has(code)) report('selfcheck-matrix', 'L3 selfcheck-matrix scenarios.mts: 全表缺退出码 ' + String(code))
  }
}

function selfCheckClassifier(report: FailureSink): void {
  for (const item of CLASSIFIER_CASES) {
    const verdict = classifyInvocation(item.argv)
    if (verdict.ok === item.ok) continue
    report(
      'selfcheck-classifier',
      'L3 selfcheck-classifier run.mts: 分类器判错（' + item.why + '）：argv=' + JSON.stringify(item.argv.join(' ')) +
        ' expected ok=' + String(item.ok) + ' actual ok=' + String(verdict.ok) + '（' + verdict.reason + '）',
    );
  }
}

function selfCheckShellcheckPin(bin: string | null, report: FailureSink): void {
  if (bin === null) return
  const version = shellcheckVersion(bin)
  if (version === SHELLCHECK_PIN.version) return
  report(
    'selfcheck-shellcheck-pin',
    'L3 selfcheck-shellcheck-pin run.mts: 本地 shellcheck 版本 ' + version + ' 与 pin ' + SHELLCHECK_PIN.version + ' 不一致（判据会随版本漂移；真源：tests/scripts/scenarios.mts 的 SHELLCHECK_PIN）',
  );
}

function stubGuard(report: FailureSink): void {
  const res = spawnSync('bash', ['-c', 'command -v gh'], {
    encoding: 'utf8',
    env: { ...process.env, PATH: STUB_DIR + path.delimiter + (process.env.PATH ?? '') },
  });
  const resolved = (res.stdout ?? '').trim()
  if (resolved === STUB_GH) return
  report('stub-guard', 'L3 stub-guard run.mts: stub 没有压住真实 gh（command -v gh → ' + JSON.stringify(resolved) + '），拒绝跑矩阵');
}

function selfCheckEnvIsolation(ctx: RunContext, report: FailureSink): void {
  const scenario = SCENARIOS.find((item) => item.id === 'repo-context-usage-no-repo')
  if (scenario === undefined) {
    report('selfcheck-env-isolation', 'L3 selfcheck-env-isolation run.mts: 找不到用于隔离自检的场景 repo-context-usage-no-repo');
    return
  }
  const clean = runScript(scenario, ctx)
  const poisoned = runScript(scenario, ctx, {
    GIT_DIR: path.join(REPO_ROOT, '.git'),
    GIT_WORK_TREE: REPO_ROOT,
    HOME: '/nonexistent-ghskill-home',
  });
  if (poisoned.run.status === clean.run.status && poisoned.run.stdout === clean.run.stdout) return;
  report(
    'selfcheck-env-isolation',
    'L3 selfcheck-env-isolation run.mts: 父进程注入 GIT_DIR/GIT_WORK_TREE/HOME 后场景结果改变（clean exit=' +
      String(clean.run.status) +
      ' poisoned exit=' +
      String(poisoned.run.status) +
      '）→ 环境隔离没生效，会出假红',
  );
}

// runner 自己的 git 调用是否也隔离了父进程的 GIT_*：把 process.env 真的污染一次，
// 然后跑「git 仓库 cwd」场景，要求 (a) 场景仍然成功 (b) 临时目录之外不出现任何新文件。
function selfCheckGitEnvIsolation(ctx: RunContext, report: FailureSink): void {
  const scenario = SCENARIOS.find((item) => item.id === 'repo-context-ok-git')
  if (scenario === undefined) {
    report('selfcheck-git-env-isolation', 'L3 selfcheck-git-env-isolation run.mts: 找不到用于隔离自检的场景 repo-context-ok-git')
    return
  }
  const external = path.join(ctx.root, 'external-git')
  rmSync(external, { recursive: true, force: true })
  mkdirSync(external, { recursive: true })
  const savedDir = process.env.GIT_DIR
  const savedTree = process.env.GIT_WORK_TREE
  process.env.GIT_DIR = path.join(external, 'poisoned.git')
  process.env.GIT_WORK_TREE = external
  let status = -1
  try {
    const result = runScript(scenario, ctx)
    status = result.run.status ?? -1
    if (result.setup !== null) {
      report('selfcheck-git-env-isolation', 'L3 selfcheck-git-env-isolation run.mts: 父进程带 GIT_DIR/GIT_WORK_TREE 时 fixture 构造失败（' + result.setup + '）')
    } else if (status !== 0) {
      report(
        'selfcheck-git-env-isolation',
        'L3 selfcheck-git-env-isolation run.mts: 父进程带 GIT_DIR/GIT_WORK_TREE 时 repo-context-ok-git 退出码 ' + String(status) + '（runner 自己的 git 调用没隔离 env）',
      )
    }
  } finally {
    if (savedDir === undefined) delete process.env.GIT_DIR
    else process.env.GIT_DIR = savedDir
    if (savedTree === undefined) delete process.env.GIT_WORK_TREE
    else process.env.GIT_WORK_TREE = savedTree
  }
  const leaked = readdirSync(external)
  if (leaked.length > 0) {
    report(
      'selfcheck-git-env-isolation',
      'L3 selfcheck-git-env-isolation run.mts: 父进程带 GIT_DIR/GIT_WORK_TREE 时临时目录之外出现了新文件（' + leaked.join(', ') + '）→ runner 的 git 调用没走清理后的 env',
    )
  }
  rmSync(external, { recursive: true, force: true })
}

// ---------------------------------------------------------------------------
// 入口
// ---------------------------------------------------------------------------

function listScenarios(): void {
  const sorted = [...SCENARIOS].sort((left, right) => (left.id < right.id ? -1 : left.id > right.id ? 1 : 0))
  for (const scenario of sorted) {
    process.stdout.write(scenario.id + ' ' + scenario.script + ' exit=' + String(scenario.expect.exit) + '\n')
  }
  const codes = [...new Set(SCENARIOS.map((scenario) => scenario.expect.exit))].sort((left, right) => left - right)
  process.stdout.write('L3 list ' + String(SCENARIOS.length) + ' scenario(s) codes=' + codes.join(',') + '\n')
  for (const [script, want] of Object.entries(CONTRACT_MATRIX)) {
    const have = [...new Set(SCENARIOS.filter((scenario) => scenario.script === script).map((scenario) => scenario.expect.exit))].sort((left, right) => left - right)
    process.stdout.write('L3 list ' + script + ' 契约=' + want.join(',') + ' 场景=' + have.join(',') + '\n')
  }
}

function printShellcheckPin(): void {
  process.stdout.write('SHELLCHECK_VERSION=' + SHELLCHECK_PIN.version + '\n')
  process.stdout.write('SHELLCHECK_SHA256_x86_64=' + SHELLCHECK_PIN.sha256.x86_64 + '\n')
  process.stdout.write('SHELLCHECK_SHA256_aarch64=' + SHELLCHECK_PIN.sha256.aarch64 + '\n')
}

function main(): void {
  const args = process.argv.slice(2)
  if (args.includes('--list')) {
    listScenarios()
    return
  }
  if (args.includes('--print-shellcheck-pin')) {
    printShellcheckPin()
    return
  }
  const onlyArg = args.find((arg) => arg.startsWith('--only='))
  const only = onlyArg === undefined ? null : onlyArg.slice('--only='.length)
  const dumpArg = args.find((arg) => arg.startsWith('--dump='))
  const dumpPath = dumpArg === undefined ? null : dumpArg.slice('--dump='.length)
  const selected = only === null ? SCENARIOS : SCENARIOS.filter((scenario) => scenario.id.includes(only))
  if (selected.length === 0) {
    process.stdout.write('L3 selection run.mts: --only=' + String(only) + ' 没有匹配到任何场景\n')
    process.stdout.write('L3 FAILED 1 scenario(s)\n')
    process.exitCode = 1
    return
  }

  const root = mkdtempSync(path.join(os.tmpdir(), 'ghskill-l3-'))
  const homeDir = path.join(root, 'home')
  mkdirSync(path.join(homeDir, '.config'), { recursive: true })
  mkdirSync(path.join(homeDir, '.cache'), { recursive: true })
  const origPath = process.env.PATH ?? ''
  const ctx: RunContext = {
    root,
    origPath,
    homeDir,
    farmNoGh: buildFarm(root, 'gh', origPath),
    farmNoJq: buildFarm(root, 'jq', origPath),
  }

  const failures: string[] = []
  const failedUnits = new Set<string>()
  const report: FailureSink = (unit, line) => {
    failures.push(line)
    failedUnits.add(unit)
  }

  // 1) 自检（不受 --only 影响，任何一条红都算失败）
  selfCheckMatrix(report)
  stubGuard(report)
  const bin = findShellcheck()
  selfCheckShellcheckPin(bin, report)
  selfCheckClassifier(report)
  selfCheckEnvIsolation(ctx, report)
  selfCheckGitEnvIsolation(ctx, report)

  // 2) L3-1 静态检查（永远跑，不存在跳过开关）
  const step = runShellcheckStep(bin)
  for (const info of step.infos) process.stdout.write(info + '\n')
  for (const failure of step.failures) report(failure.unit, failure.line)

  // 3) 场景矩阵
  const dumpLines: string[] = []
  for (const scenario of selected) {
    const { run, argv, setup } = runScript(scenario, ctx)
    const scenarioFailures = assertScenario(scenario, run, argv, setup)
    for (const line of scenarioFailures) report(scenario.id, line)
    dumpLines.push(JSON.stringify({ id: scenario.id, exit: run.status, stdout: run.stdout }))
  }
  if (dumpPath !== null) writeFileSync(dumpPath, dumpLines.join('\n') + '\n')
  rmSync(root, { recursive: true, force: true })

  // 4) 报告
  const codes = [...new Set(selected.map((scenario) => scenario.expect.exit))].sort((left, right) => left - right)
  process.stdout.write(
    'L3 场景矩阵：' + String(selected.length) + ' scenario(s)；覆盖退出码 ' + codes.join(',') + '；自检 6 项\n',
  )
  if (failures.length === 0) {
    process.stdout.write('L3 OK ' + String(selected.length) + ' scenarios\n')
    return
  }
  for (const line of failures) process.stdout.write(line + '\n')
  process.stdout.write('L3 FAILED ' + String(failedUnits.size) + ' scenario(s)\n')
  process.exitCode = 1
}

main()
