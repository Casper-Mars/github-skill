/**
 * `@casper-mars/dsh-skill-github` 的 cordis 插件入口。
 *
 * 本包只做一件事：把包内 `skills/`（prepack 从仓库根 `skills/` 拷来的生成物）映射成
 * DSH 的 skill provider，注册到 `ctx.skills` 上。不写 GitHub 知识、不联网、不做业务逻辑
 * （技术方案 §3「packages/dsh-skill-github/ 只读加载 skills/ 的 provider 代码 + 一行 bundle patch」）。
 *
 * 宿主共享实例（`@deepseek-ai/dsh-skill` 的 `SkillRegistry`、`@deepseek-ai/cordis` 的
 * `Context/Service`）由安装方的 profile 提供（package.json 的 peerDependencies），本包不依赖它们
 * 的实现：这里只声明本包用到的那一小片结构类型，因此 `dependencies` 为空、构建不需要宿主包。
 *
 * @module @casper-mars/dsh-skill-github
 */

import { readFileSync, readdirSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

/**
 * 本包 provider 在同名技能冲突里的 rank（技术方案 §5.3 定稿值）。
 *
 * DSH 侧 rank 小者胜：项目内 `.dsh/skills`(100) 与 `.agents/skills`(200) 仍压过本包，
 * 本包压过用户级 `$DSH_HOME/skills`(400)、`~/.agents/skills`(500) 与 bundled(600)。
 * 取 250 而不是 200 / 500 的理由：开发期在仓库里改内容必须立即可见，装包的用户也不该被
 * 一个陈旧的 `~/.agents/skills/github` 盖住。
 */
export const PROVIDER_RANK = 250

/** 注册到 `ctx.skills` 的 provider 名（同层内唯一）。 */
export const PROVIDER_NAME = 'github-skill-npm'

/** 技能摘要里对外的来源桶；rank 才是优先级，source 只是 prompt 可见的元数据。 */
export const PROVIDER_SOURCE = 'npm-package'

/** cordis 插件名（fiber 名与卸载日志的前缀来源）。 */
export const name = 'github-skill'

/** 依赖的宿主服务：技能注册表。 */
export const inject = ['skills']

/** 技能根：包根下的 `skills/`（`lib/index.js` 的上一级）。 */
const SKILLS_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', 'skills')

/** 每个技能目录的入口文件名。 */
const SKILL_FILE = 'SKILL.md'

/**
 * 宿主 `SkillRegistry` 对候选名的文法（`dsh-skill/src/index.ts` 的 `SKILL_NAME`）。
 * 这里必须同款校验：候选名不合法时宿主会在 `validateCandidate` 里抛出，把整个 profile 的
 * 技能表一起带挂（不是只丢这一个技能），所以非法名要在本 provider 里就被跳过。
 */
const SKILL_NAME = /^[a-z0-9]+(?:-[a-z0-9]+)*$/

// ---------------------------------------------------------------------------
// 宿主接缝的最小结构类型（只声明本包用到的那一片，不引入宿主实现）
// ---------------------------------------------------------------------------

/** 查找上下文：调用方取消信号（cwd 与本 provider 无关，技能是包内静态内容）。 */
interface LookupOptions {
  readonly cwd?: string | undefined
  readonly signal?: AbortSignal | undefined
}

/** 模型侧 / 用户侧的可见性开关。 */
interface InvocationPolicy {
  readonly modelInvocable: boolean
  readonly userInvocable: boolean
}

/** 相对路径资源的基准目录，宿主据此解析技能正文里提到的相对路径。 */
interface ResourceDirectory {
  readonly kind: 'directory'
  readonly path: string
}

/** provider 私有句柄：原样传回 `get()`。 */
interface SkillLocator {
  readonly file: string
  readonly directory: string
}

/** 解析出的 frontmatter 关键字段与去掉 frontmatter 的正文。 */
interface ParsedSkill {
  readonly name: string
  readonly description: string
  readonly body: string
}

/** `list()` 产出的候选。 */
interface SkillCandidate {
  readonly name: string
  readonly description: string
  readonly invocation: InvocationPolicy
  readonly source: string
  readonly provider: string
  readonly rank: number
  readonly locator: SkillLocator
  readonly path: string
  readonly resourceBase: ResourceDirectory
}

/** `get()` 产出的完整技能。 */
interface SkillDefinition {
  readonly name: string
  readonly description: string
  readonly invocation: InvocationPolicy
  readonly source: string
  readonly provider: string
  readonly path: string
  readonly resourceBase: ResourceDirectory
  readonly content: string
}

/** 注册期发放的生命周期控制。 */
interface ProviderControl {
  readonly signal: AbortSignal
  readonly invalidate: () => void
}

/** 一个技能的来源。 */
interface SkillProvider {
  readonly name: string
  readonly list: (options: LookupOptions) => Promise<readonly SkillCandidate[]>
  readonly get: (candidate: SkillCandidate, options: LookupOptions) => Promise<SkillDefinition | undefined>
}

/** 本插件用到的 ctx 切片：只有技能注册表。 */
export interface SkillsHostContext {
  readonly skills: {
    registerProvider: (create: (control: ProviderControl) => SkillProvider) => () => void
  }
}

/** 两个可见性都为 true：技能正文面向模型与人类命令两边。 */
const INVOCATION: InvocationPolicy = { modelInvocable: true, userInvocable: true }

// ---------------------------------------------------------------------------
// 插件入口
// ---------------------------------------------------------------------------

/**
 * 在 `ctx.skills` 上注册本包的 provider。
 * @param ctx - cordis 上下文（只用到 `ctx.skills.registerProvider`）。
 */
export function apply(ctx: SkillsHostContext): void {
  ctx.skills.registerProvider(control => createProvider(control.signal))
}

/**
 * 造一个只读 provider：`list()` 扫技能根，`get()` 读该技能的 SKILL.md。
 * @param signal - 注册期生命周期信号；注册被回收后查找即中止。
 * @param skillsRoot - 技能根，默认包内 `skills/`；传别的目录只为自测（verify-provider 用它造夹具）。
 * @returns 满足宿主 `SkillProvider` 契约的 provider。
 */
export function createProvider(signal: AbortSignal, skillsRoot: string = SKILLS_ROOT): SkillProvider {
  return {
    name: PROVIDER_NAME,
    list: options => listSkills(signal, options, skillsRoot),
    get: (candidate, options) => loadSkill(signal, candidate, options),
  }
}

// ---------------------------------------------------------------------------
// 发现与读取（只读；包内 skills/ 是 prepack 生成物）
// ---------------------------------------------------------------------------

async function listSkills(
  lifecycle: AbortSignal,
  options: LookupOptions,
  skillsRoot: string,
): Promise<readonly SkillCandidate[]> {
  throwIfAborted(lifecycle, options.signal)
  const candidates: SkillCandidate[] = []
  for (const directory of readSkillDirectories(skillsRoot)) {
    throwIfAborted(lifecycle, options.signal)
    const parsed = readParsedSkill(directory)
    if (parsed === undefined) continue
    const file = path.join(directory, SKILL_FILE)
    candidates.push({
      name: parsed.name,
      description: parsed.description,
      invocation: INVOCATION,
      source: PROVIDER_SOURCE,
      provider: PROVIDER_NAME,
      rank: PROVIDER_RANK,
      locator: { file, directory },
      path: file,
      resourceBase: { kind: 'directory', path: directory },
    })
  }
  return candidates.sort((left, right) => (left.name < right.name ? -1 : left.name > right.name ? 1 : 0))
}

async function loadSkill(
  lifecycle: AbortSignal,
  candidate: SkillCandidate,
  options: LookupOptions,
): Promise<SkillDefinition | undefined> {
  throwIfAborted(lifecycle, options.signal)
  let content: string
  try {
    content = readFileSync(candidate.locator.file, 'utf8')
  } catch (error) {
    // 装载时文件被删（包被升级/卸载）不算错误：宿主按「已不可装载」处理。
    if (isAbsent(error)) return undefined
    throw error
  }
  const parsed = parseSkill(content)
  if (parsed === undefined) return undefined
  return {
    name: parsed.name,
    description: parsed.description,
    invocation: INVOCATION,
    source: PROVIDER_SOURCE,
    provider: PROVIDER_NAME,
    path: candidate.locator.file,
    resourceBase: { kind: 'directory', path: candidate.locator.directory },
    content: parsed.body,
  }
}

/**
 * 列出技能根下的技能目录（绝对路径）。
 * @param skillsRoot - 技能根。
 * @returns 技能目录绝对路径；根不存在（包残缺 / 未 prepack）时返回空表而不是抛错。
 */
function readSkillDirectories(skillsRoot: string): string[] {
  let dirents
  try {
    dirents = readdirSync(skillsRoot, { withFileTypes: true, encoding: 'utf8' })
  } catch (error) {
    if (isAbsent(error)) return []
    throw error
  }
  const directories: string[] = []
  for (const dirent of dirents) {
    if (!dirent.isDirectory()) continue
    directories.push(path.join(skillsRoot, dirent.name))
  }
  return directories
}

function readParsedSkill(directory: string): ParsedSkill | undefined {
  let content: string
  try {
    content = readFileSync(path.join(directory, SKILL_FILE), 'utf8')
  } catch (error) {
    if (isAbsent(error)) return undefined
    throw error
  }
  return parseSkill(content)
}

/**
 * 解析 SKILL.md 的 frontmatter。
 *
 * 只认 `name` 与 `description` 两个键（技术方案 §4.1 的兼容子集，L1 已经把住这两项）；
 * 缺失任一键、或 `name` 不合宿主文法（见 {@link SKILL_NAME}）即视为「宿主会判为不可用」，
 * 本 provider 直接跳过而不是塞空串——跳过是单技能降级，让宿主抛错则是整张技能表一起挂。
 * @param content - SKILL.md 全文。
 * @returns 名字、描述与去掉 frontmatter 的正文；无合法 frontmatter 时返回 undefined。
 */
function parseSkill(content: string): ParsedSkill | undefined {
  const lines = content.replace(/^\uFEFF/, '').replaceAll('\r\n', '\n').split('\n')
  if (lines[0] !== '---') return undefined
  let close = -1
  for (let index = 1; index < lines.length; index += 1) {
    if (lines[index] === '---') {
      close = index
      break
    }
  }
  if (close === -1) return undefined
  const scalars = new Map<string, string>()
  for (const line of lines.slice(1, close)) {
    const matched = /^([A-Za-z0-9_-]+):[ \t]*(.*)$/.exec(line)
    if (matched === null) continue
    scalars.set(matched[1], unquote(matched[2].trim()))
  }
  const skillName = scalars.get('name')
  const description = scalars.get('description')
  if (skillName === undefined || !SKILL_NAME.test(skillName)) return undefined
  if (description === undefined || description === '') return undefined
  return { name: skillName, description, body: lines.slice(close + 1).join('\n') }
}

function unquote(value: string): string {
  if (value.length >= 2) {
    const first = value[0]
    const last = value[value.length - 1]
    if ((first === '"' && last === '"') || (first === "'" && last === "'")) return value.slice(1, -1)
  }
  return value
}

function throwIfAborted(lifecycle: AbortSignal, signal: AbortSignal | undefined): void {
  if (lifecycle.aborted) throw toError(lifecycle.reason)
  if (signal !== undefined && signal.aborted) throw toError(signal.reason)
}

function toError(reason: unknown): Error {
  return reason instanceof Error ? reason : new Error(String(reason))
}

function isAbsent(error: unknown): boolean {
  return typeof error === 'object' && error !== null && 'code' in error
    && (error.code === 'ENOENT' || error.code === 'ENOTDIR')
}
