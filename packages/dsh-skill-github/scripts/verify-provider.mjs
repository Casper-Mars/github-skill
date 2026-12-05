#!/usr/bin/env node
/**
 * 断言包内 provider 的形态（技术方案 §5.3 / AC-f 的可复跑证据）：
 *
 *   - 插件模块只通过 `ctx.skills.registerProvider` 注册（假 ctx 上除了这个方法什么都没有，
 *     用别的方式注册会直接 TypeError）；
 *   - 候选里的 `rank` 恰为 250，且与模块导出的 PROVIDER_RANK 一致；
 *   - 能列出 github 技能并从 SKILL.md 读到非空正文（证明 provider 真的指着包内 skills/）。
 *
 * 用法：先跑一次 prepack（产出 lib/），再 `node packages/dsh-skill-github/scripts/verify-provider.mjs`。
 * 只读：不写文件、不联网、不跑 prepack。
 */
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const EXPECTED_RANK = 250
const EXPECTED_PROVIDER = 'github-skill-npm'
const EXPECTED_SKILL = 'github'

const PACKAGE_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const LIB_ENTRY = path.join(PACKAGE_DIR, 'lib', 'index.js')

/** 收集断言失败，最后一次性报，避免只看到第一条。 */
const failures = []

function check(label, condition, detail) {
  if (condition) {
    process.stdout.write('  ok   ' + label + (detail === undefined ? '' : ' = ' + detail) + '\n')
    return true
  }
  failures.push(label + (detail === undefined ? '' : ' = ' + detail))
  process.stdout.write('  FAIL ' + label + (detail === undefined ? '' : ' = ' + detail) + '\n')
  return false
}

if (!existsSync(LIB_ENTRY)) {
  process.stderr.write(
    'verify-provider FAILED: 没有 ' + LIB_ENTRY + '；先生成产物：node packages/dsh-skill-github/scripts/prepack.mjs\n',
  )
  process.exit(1)
}

const plugin = await import(pathToFileURL(LIB_ENTRY).href)

process.stdout.write('verify-provider: ' + LIB_ENTRY + '\n')
check('inject 含 skills', Array.isArray(plugin.inject) && plugin.inject.includes('skills'), JSON.stringify(plugin.inject))
check('导出 apply', typeof plugin.apply === 'function')
check('导出的 PROVIDER_RANK', plugin.PROVIDER_RANK === EXPECTED_RANK, String(plugin.PROVIDER_RANK))

// 假 ctx：只有一个 skills.registerProvider，注册路径被走通才拿得到 provider。
const lifecycle = new AbortController()
let provider
const ctx = {
  skills: {
    registerProvider(create) {
      provider = create({ signal: lifecycle.signal, invalidate: () => {} })
      return () => {}
    },
  },
}
plugin.apply(ctx)
check('走 ctx.skills.registerProvider 注册', provider !== undefined)
if (provider === undefined) {
  process.stderr.write('verify-provider FAILED: apply() 没有通过 ctx.skills.registerProvider 注册 provider\n')
  process.exit(1)
}
check('provider.name', provider.name === EXPECTED_PROVIDER, String(provider.name))

const candidates = await provider.list({})
check('候选数', candidates.length === 1, String(candidates.length))
const candidate = candidates.find(item => item.name === EXPECTED_SKILL)
if (candidate === undefined) {
  process.stderr.write('verify-provider FAILED: 没有列出技能 ' + EXPECTED_SKILL + '\n')
  process.exit(1)
}
check('rank', candidate.rank === EXPECTED_RANK, String(candidate.rank))
check('candidate.provider', candidate.provider === EXPECTED_PROVIDER, String(candidate.provider))
check('candidate.description 非空', typeof candidate.description === 'string' && candidate.description.length > 0)
check('candidate.path 指向包内 skills/', candidate.path.startsWith(path.join(PACKAGE_DIR, 'skills') + path.sep), candidate.path)

const definition = await provider.get(candidate, {})
check('get() 返回正文', definition !== undefined && definition.content.length > 0, definition === undefined ? 'undefined' : definition.content.length + ' 字符')

// 坏 name 用例：宿主 SkillRegistry 的候选校验遇到非法名字会抛错，把整张技能表一起带挂；
// 所以本 provider 必须自己按宿主同款文法过滤，跳过坏的那一个、留住合法的。
const fixtureRoot = mkdtempSync(path.join(tmpdir(), 'dsh-skill-fixture-'))
try {
  const fixtureSkills = [
    { dir: 'good-one', frontmatter: 'name: good-one' },
    { dir: 'bad-dash', frontmatter: 'name: Bad--Name' },
    { dir: 'bad-upper', frontmatter: 'name: GitHub' },
  ]
  for (const skill of fixtureSkills) {
    mkdirSync(path.join(fixtureRoot, skill.dir))
    writeFileSync(
      path.join(fixtureRoot, skill.dir, 'SKILL.md'),
      '---\n' + skill.frontmatter + '\ndescription: fixture skill\n---\n\nbody\n',
    )
  }
  const fixtureProvider = plugin.createProvider(new AbortController().signal, fixtureRoot)
  const fixtureNames = (await fixtureProvider.list({})).map(candidate => candidate.name)
  check(
    '坏 name 被跳过（Bad--Name / GitHub 不进候选，good-one 仍是候选）',
    fixtureNames.length === 1 && fixtureNames[0] === 'good-one',
    JSON.stringify(fixtureNames),
  )
} finally {
  rmSync(fixtureRoot, { recursive: true, force: true })
}

if (failures.length > 0) {
  process.stderr.write('verify-provider FAILED ' + failures.length + ' issue(s): ' + failures.join('; ') + '\n')
  process.exit(1)
}

process.stdout.write(
  'verify-provider OK: provider=' + provider.name + ' rank=' + candidate.rank + ' skill=' + candidate.name
  + ' source=' + candidate.source + ' skills_root=' + path.join(PACKAGE_DIR, 'skills') + '\n',
)
