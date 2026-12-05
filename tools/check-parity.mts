#!/usr/bin/env node
/**
 * L2 清单 parity 校验（tools/check-parity.mts）
 *
 * 判据：《github-skill 多宿主适配技术方案 v1.0》§8「L2 清单 parity」L2-1..L2-5，
 *       字段清单见 §4.4①②③④⑤，版本三元组见 §4.3。
 * 失败行：L2 <清单路径> <键路径> expected=<x> actual=<y> → <修法>
 * 末行：  L2 FAILED <n> issue(s)，退出码 1。
 * 全绿：  L2 OK，退出码 0。
 *
 * 用法：node tools/check-parity.mts [--tag vX.Y.Z]
 *       --tag 用于 release 场景（L2-2）；PR / push 场景不传，tag 断言自动跳过。
 *
 * 只读：只读文件、不写任何文件、不联网、不装依赖（纯 node 内置能力）。
 * L2-6（生成物哈希）不在本工具的范围内：它依赖 prepack，属于后续卡。
 */
import { existsSync, readFileSync, statSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')

const FILE_ROOT_PLUGIN = 'plugin.json'
const FILE_CLAUDE_PLUGIN = '.claude-plugin/plugin.json'
const FILE_CLAUDE_MARKET = '.claude-plugin/marketplace.json'
const FILE_CODEX_MARKET = '.agents/plugins/marketplace.json'
const FILE_NPM_PKG = 'packages/dsh-skill-github/package.json'

const PLUGIN_NAME = 'github-skill'
const NPM_NAME_SCOPE = '@casper-mars'
const NPM_NAME_SEGMENT = 'dsh-skill-github'
const SKILL_ENTRY = 'skills/github/' + 'SKILL.md'

// §4.4③④ 的两份 marketplace 都把 source 写成指向仓库根的相对路径（不是相对清单文件所在目录），
// 所以这里固定用仓库根解析，不用 dirname(manifest)。
const MARKETPLACE_ROOT = REPO_ROOT

type Issue = { file: string; keyPath: string; expected: string; actual: string; fix: string }

const issues: Issue[] = []

function pushIssue(file: string, keyPath: string, expected: string, actual: string, fix: string): void {
  issues.push({ file, keyPath, expected, actual, fix })
}

function readJson(relFile: string): { ok: boolean; data: unknown } {
  const abs = path.join(REPO_ROOT, relFile)
  if (!existsSync(abs)) {
    pushIssue(relFile, '<file>', 'exists', '<missing>', '恢复这份清单：三份清单 + 两份 marketplace 都是发布契约的一部分')
    return { ok: false, data: undefined }
  }
  try {
    return { ok: true, data: JSON.parse(readFileSync(abs, 'utf8')) }
  } catch (error) {
    const detail = error instanceof Error ? error.message : String(error)
    pushIssue(relFile, '<json>', 'valid JSON', '<parse error: ' + detail + '>', '修掉 JSON 语法错误，清单要能被宿主直接解析')
    return { ok: false, data: undefined }
  }
}

function asRecord(value: unknown): Record<string, unknown> | null {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return null
  return value as Record<string, unknown>
}

function asArray(value: unknown): unknown[] {
  return Array.isArray(value) ? value : []
}

function asString(value: unknown): string | null {
  return typeof value === 'string' ? value : null
}

// 版本 / 名字一类标量直接原样输出（不套 JSON 引号），失败行好 grep：expected=0.1.0 actual=0.2.0。
function raw(value: string | null): string {
  return value === null ? '<missing>' : value
}

function show(value: unknown): string {
  if (value === undefined) return '<missing>'
  if (typeof value === 'string') return JSON.stringify(value)
  if (typeof value === 'object' && value !== null) {
    try {
      return JSON.stringify(value)
    } catch {
      return '<' + typeof value + '>'
    }
  }
  return String(value)
}

// ---------------------------------------------------------------------------
// 键白名单（§4.4 各自允许集）
// ---------------------------------------------------------------------------

type KeySpec = {
  allowed: string[]
  children?: Record<string, KeySpec>
  items?: Record<string, KeySpec>
}

// §4.4① 根 plugin.json。author / repository 的嵌套形状方案未定，不做嵌套断言。
const SPEC_ROOT_PLUGIN: KeySpec = {
  allowed: ['$schema', 'name', 'version', 'description', 'author', 'homepage', 'repository', 'license'],
}

// §4.4② .claude-plugin/plugin.json（Claude 未知顶层键会被静默剥离，只能靠这里拦）。
const SPEC_CLAUDE_PLUGIN: KeySpec = {
  allowed: ['name', 'version', 'description', 'license', 'homepage', 'repository'],
}

const SPEC_MARKET_OWNER: KeySpec = { allowed: ['name', 'email', 'url'] }

// §4.4③ .claude-plugin/marketplace.json：条目禁止 version 与未文档化键。
const SPEC_CLAUDE_MARKET: KeySpec = {
  allowed: ['name', 'owner', 'plugins'],
  children: { owner: SPEC_MARKET_OWNER },
  items: {
    plugins: {
      allowed: ['name', 'source'],
      // source 在 Claude 清单里是字符串；若写成对象，只认 §4.4④ 的 path 形态。
      children: { source: { allowed: ['path'] } },
    },
  },
}

// §4.4④ .agents/plugins/marketplace.json：方案只定义条目键（顶层仅 plugins）。
const SPEC_CODEX_MARKET: KeySpec = {
  allowed: ['plugins'],
  items: {
    plugins: {
      allowed: ['name', 'source', 'interface'],
      children: {
        source: { allowed: ['path'] },
        interface: { allowed: ['displayName'] },
      },
    },
  },
}

// §4.4⑤ packages/dsh-skill-github/package.json。
const SPEC_NPM_PKG: KeySpec = {
  allowed: [
    'name',
    'version',
    'type',
    'main',
    'exports',
    'files',
    'dsh',
    'engines',
    'peerDependencies',
    'scripts',
    'license',
    'repository',
  ],
  children: {
    dsh: { allowed: ['bundle'], children: { bundle: { allowed: ['patch'] } } },
    engines: { allowed: ['dsh'] },
    scripts: { allowed: ['prepack'] },
  },
}

function checkKeys(relFile: string, keyPath: string, value: unknown, spec: KeySpec): void {
  const record = asRecord(value)
  if (record === null) {
    // 顶层必须是对象；嵌套层不是对象时交给对应断言（如 L2-5 判 source 形态），这里不重复报。
    if (keyPath === '') {
      pushIssue(relFile, '<root>', 'object', show(value), '清单顶层必须是 JSON 对象；结构按 §4.4 写')
    }
    return
  }
  for (const key of Object.keys(record)) {
    const childPath = keyPath === '' ? key : keyPath + '.' + key
    if (!spec.allowed.includes(key)) {
      const fix =
        relFile === FILE_ROOT_PLUGIN && key === 'skills'
          ? '删掉 skills 键：可移植包从根 skills/ 自动发现（§4.4① 明确禁止这个键）'
          : '键不在 §4.4 的允许集内：删掉它，或先改方案再放开断言'
      pushIssue(relFile, childPath, '<absent>', '<present>', fix)
      continue
    }
    const childSpec = spec.children === undefined ? undefined : spec.children[key]
    if (childSpec !== undefined) {
      checkKeys(relFile, childPath, record[key], childSpec)
      continue
    }
    const itemSpec = spec.items === undefined ? undefined : spec.items[key]
    if (itemSpec !== undefined) {
      const items = record[key]
      if (!Array.isArray(items)) {
        pushIssue(relFile, childPath, 'array', show(items), '这一项必须是数组；' + relFile + ' 的结构按 §4.4 写')
        continue
      }
      items.forEach((item, index) => checkKeys(relFile, childPath + '[' + index + ']', item, itemSpec))
    }
  }
}

// ---------------------------------------------------------------------------

const rootPlugin = readJson(FILE_ROOT_PLUGIN)
const claudePlugin = readJson(FILE_CLAUDE_PLUGIN)
const claudeMarket = readJson(FILE_CLAUDE_MARKET)
const codexMarket = readJson(FILE_CODEX_MARKET)
const npmPkg = readJson(FILE_NPM_PKG)

const rootVersion = asString(asRecord(rootPlugin.data)?.['version'])
const rootName = asString(asRecord(rootPlugin.data)?.['name'])

// L2-1 版本三元组：以根 plugin.json 为准。
function checkVersionTriple(): void {
  if (rootVersion === null) {
    pushIssue(FILE_ROOT_PLUGIN, 'version', '<semver>', '<missing>', '三处清单都要写 version，且三者相等（§4.3）')
  }
  const others: { file: string; data: unknown }[] = [
    { file: FILE_CLAUDE_PLUGIN, data: claudePlugin.data },
    { file: FILE_NPM_PKG, data: npmPkg.data },
  ]
  for (const other of others) {
    if (!other.data) continue
    const actual = asString(asRecord(other.data)?.['version'])
    if (actual === rootVersion) continue
    pushIssue(
      other.file,
      'version',
      rootVersion === null ? '<missing 于根 plugin.json>' : rootVersion,
      raw(actual),
      '三处版本必须相等：按根 ' + FILE_ROOT_PLUGIN + ' 的 version 同步改另两份',
    )
  }
}

// L2-2 tag 对齐（release 场景才传 tag）。
function checkTagAlignment(): void {
  const argv = process.argv.slice(2)
  let tag: string | null = null
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i]
    if (arg === '--tag') tag = argv[i + 1] === undefined ? null : argv[i + 1]
    else if (arg.startsWith('--tag=')) tag = arg.slice('--tag='.length)
  }
  if (tag === null && typeof process.env.GHSKILL_TAG === 'string' && process.env.GHSKILL_TAG !== '') {
    tag = process.env.GHSKILL_TAG
  }
  if (tag === null) {
    process.stderr.write('L2 tag check: skipped (no --tag / GHSKILL_TAG; PR 与 push 场景不需要)\n')
    return
  }
  const normalized = tag.replace(/^v/, '')
  if (normalized === rootVersion) return
  pushIssue(
    FILE_ROOT_PLUGIN,
    'version',
    raw(normalized),
    raw(rootVersion),
    'tag 与版本不一致：tag 必须等于三处清单的 version（去掉 v 前缀），先改版本再打 tag',
  )
}

// L2-3 名字映射。
function checkNames(): void {
  const places: { file: string; keyPath: string; actual: string | null }[] = [
    { file: FILE_ROOT_PLUGIN, keyPath: 'name', actual: rootName },
    { file: FILE_CLAUDE_PLUGIN, keyPath: 'name', actual: asString(asRecord(claudePlugin.data)?.['name']) },
  ]
  for (const market of [
    { file: FILE_CLAUDE_MARKET, data: claudeMarket.data },
    { file: FILE_CODEX_MARKET, data: codexMarket.data },
  ]) {
    const plugins = asArray(asRecord(market.data)?.['plugins'])
    if (plugins.length === 0) {
      pushIssue(market.file, 'plugins', 'array with 1 entry', show(asRecord(market.data)?.['plugins']), '两份 marketplace 至少有一个 github-skill 条目')
      continue
    }
    plugins.forEach((entry, index) => {
      places.push({
        file: market.file,
        keyPath: 'plugins[' + index + '].name',
        actual: asString(asRecord(entry)?.['name']),
      })
    })
  }
  for (const place of places) {
    if (place.actual === PLUGIN_NAME) continue
    pushIssue(
      place.file,
      place.keyPath,
      PLUGIN_NAME,
      raw(place.actual),
      '插件名统一为 ' + PLUGIN_NAME + '：根 / Claude 清单与两份 marketplace 条目必须一致（§4.4③）',
    )
  }

  const npmName = asString(asRecord(npmPkg.data)?.['name'])
  const segments = npmName === null ? [] : npmName.split('/')
  const expectedScope = NPM_NAME_SCOPE
  const expectedSegment = NPM_NAME_SEGMENT
  if (segments[0] !== expectedScope) {
    pushIssue(
      FILE_NPM_PKG,
      'name.split("/")[0]',
      expectedScope,
      raw(segments[0] === undefined ? null : segments[0]),
      'npm 包 scope 段固定为 ' + expectedScope + '（U1 定稿：个人 scope，不新开组织）',
    )
  }
  if (segments[1] !== expectedSegment) {
    pushIssue(
      FILE_NPM_PKG,
      'name.split("/")[1]',
      expectedSegment,
      raw(segments[1] === undefined ? null : segments[1]),
      'npm 包名段固定为 ' + expectedSegment + '；改名要同步安装命令与发布目标',
    )
  }
}

// L2-4 键白名单。
function checkKeyWhitelists(): void {
  if (rootPlugin.data !== undefined) checkKeys(FILE_ROOT_PLUGIN, '', rootPlugin.data, SPEC_ROOT_PLUGIN)
  if (claudePlugin.data !== undefined) checkKeys(FILE_CLAUDE_PLUGIN, '', claudePlugin.data, SPEC_CLAUDE_PLUGIN)
  if (claudeMarket.data !== undefined) checkKeys(FILE_CLAUDE_MARKET, '', claudeMarket.data, SPEC_CLAUDE_MARKET)
  if (codexMarket.data !== undefined) checkKeys(FILE_CODEX_MARKET, '', codexMarket.data, SPEC_CODEX_MARKET)
  if (npmPkg.data !== undefined) checkKeys(FILE_NPM_PKG, '', npmPkg.data, SPEC_NPM_PKG)
}

// L2-5 路径存在性：两条代码路径（Claude 字符串 source / Codex 对象 source.path）。
function checkResolvedSource(relFile: string, keyPath: string, source: string): void {
  if (!source.startsWith('./')) {
    pushIssue(
      relFile,
      keyPath,
      './ 开头的相对路径',
      JSON.stringify(source),
      'source 必须写成相对仓库根的 ./ 路径（marketplace 根 = 仓库根）',
    )
    return
  }
  const resolved = path.resolve(MARKETPLACE_ROOT, source)
  let isDirectory = false
  try {
    isDirectory = statSync(resolved).isDirectory()
  } catch {
    isDirectory = false
  }
  if (!isDirectory) {
    pushIssue(
      relFile,
      keyPath,
      '解析后是存在目录',
      JSON.stringify(source) + ' -> 不存在',
      'source 指向的目录必须在仓库里真实存在',
    )
    return
  }
  if (existsSync(path.join(resolved, SKILL_ENTRY))) return
  pushIssue(
    relFile,
    keyPath,
    JSON.stringify(source) + ' 下有 ' + SKILL_ENTRY,
    '<missing>',
    'source 必须指向含 ' + SKILL_ENTRY + ' 的技能根目录（仓库根）',
  )
}

function checkSourcePaths(): void {
  const claudePlugins = asArray(asRecord(claudeMarket.data)?.['plugins'])
  claudePlugins.forEach((entry, index) => {
    const keyPath = 'plugins[' + index + '].source'
    const source = asRecord(entry)?.['source']
    if (typeof source === 'string') {
      checkResolvedSource(FILE_CLAUDE_MARKET, keyPath, source)
      return
    }
    pushIssue(
      FILE_CLAUDE_MARKET,
      keyPath,
      '字符串 "./"',
      show(source),
      'Claude marketplace 的 source 是字符串 "./"（对象形态只用于 Codex 清单）',
    )
  })

  const codexPlugins = asArray(asRecord(codexMarket.data)?.['plugins'])
  codexPlugins.forEach((entry, index) => {
    const keyPath = 'plugins[' + index + '].source'
    const source = asRecord(asRecord(entry)?.['source'])?.['path']
    if (typeof source === 'string') {
      checkResolvedSource(FILE_CODEX_MARKET, keyPath + '.path', source)
      return
    }
    pushIssue(
      FILE_CODEX_MARKET,
      keyPath + '.path',
      '字符串 "./"',
      show(source),
      'Codex marketplace 的 source 是对象 { "path": "./" }，path 写相对仓库根的 ./ 路径',
    )
  })
}

function report(): void {
  if (issues.length === 0) {
    process.stdout.write('L2 OK\n')
    return
  }
  const out: string[] = []
  for (const issue of issues) {
    out.push(
      'L2 ' +
        issue.file +
        ' ' +
        issue.keyPath +
        ' expected=' +
        issue.expected +
        ' actual=' +
        issue.actual +
        ' → ' +
        issue.fix,
    )
  }
  out.push('L2 FAILED ' + issues.length + ' issue(s)')
  process.stdout.write(out.join('\n') + '\n')
  process.exitCode = 1
}

function main(): void {
  checkVersionTriple()
  checkTagAlignment()
  checkNames()
  checkKeyWhitelists()
  checkSourcePaths()
  report()
}

main()
