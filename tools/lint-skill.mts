#!/usr/bin/env node
/**
 * L1 内容规约校验（tools/lint-skill.mts）
 *
 * 判据：《github-skill 多宿主适配技术方案 v1.0》§8「L1 内容规约」L1-1..L1-9；
 *       frontmatter 子集见 §4.1，资源目录规约见 §4.2。
 * 失败行：L1 <相对路径>:<行号> <rule-id> <一句话事实> → <一句话修法>
 * 末行：  L1 FAILED <n> issue(s)，退出码 1。
 * 全绿：  L1 OK，退出码 0。
 *
 * 只读：只读文件、不写任何文件、不联网、不装依赖（纯 node 内置能力）。
 * L1-6 的「正文」按技能正文口径扫描（SKILL.md 与 references/*.md 全行），
 * scripts/ 下只扫注释行（# 开头），与方案原文「正文与脚本注释」一致。
 */
import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')

const SKILL_NAME = 'github'
const SKILL_DIR = path.join(REPO_ROOT, 'skills', SKILL_NAME)
const SKILL_MD = path.join(SKILL_DIR, 'SKILL.md')
const REFS_DIR = path.join(SKILL_DIR, 'references')
const ASSETS_DIR = path.join(SKILL_DIR, 'assets')
const SCRIPTS_DIR = path.join(SKILL_DIR, 'scripts')
const SKILLS_ROOT = path.join(REPO_ROOT, 'skills')

// §8 L1-3 / L1-5 的硬上限；§3 的「SKILL.md 目标 ≤200 行」是建议值，不在这里拦。
const DESCRIPTION_MAX_CODE_POINTS = 155
const SKILL_MD_MAX_LINES = 500
const REFERENCE_MAX_LINES = 300
const ASSET_MAX_BYTES = 1024 * 1024

// §4.1 禁止键清单（metadata.openclaw.* 由父键 metadata 覆盖）。
const FORBIDDEN_KEYS = [
  'allowed-tools',
  'disallowed-tools',
  'license',
  'compatibility',
  'metadata',
  'when_to_use',
  'argument-hint',
  'arguments',
  'user-invocable',
  'disable-model-invocation',
  'command-dispatch',
  'command-tool',
  'command-arg-mode',
  'paths',
  'homepage',
]

// §8 L1-6 宿主绑定特征。
const HOST_BINDING_PATTERNS = [
  { needle: '/Users/', label: 'macOS 绝对路径 /Users/' },
  { needle: '/home/', label: 'Linux 绝对路径 /home/' },
  { needle: '${CLAUDE_PLUGIN_ROOT}', label: 'Claude 宿主变量' },
  { needle: '$DSH_HOME', label: 'DSH 宿主变量 $DSH_HOME' },
  { needle: '{baseDir}', label: 'OpenClaw 宿主变量 {baseDir}' },
]
const WINDOWS_ABS_RE = /(?:^|[^A-Za-z0-9_-])[A-Za-z]:[\\/]/

// §8 L1-9 写操作 gh 子命令字面量（含 §5.1 第 4 条点名的 api -X 与 release create）。
const WRITE_GH_PATTERNS = [
  { re: /\bgh\s+pr\s+(?:create|merge|close|reopen|edit|review|comment|ready)\b/, label: 'gh pr 写子命令' },
  { re: /\bgh\s+issue\s+(?:create|close|reopen|edit|comment|delete|transfer|pin|unpin)\b/, label: 'gh issue 写子命令' },
  { re: /\bgh\s+release\s+(?:create|edit|delete|upload)\b/, label: 'gh release 写子命令' },
  { re: /\bgh\s+api\b[^\n]*?(?:-X|--method)[= ]+(?:POST|PATCH|PUT|DELETE)\b/i, label: 'gh api 写方法' },
  { re: /\bgh\s+repo\s+(?:edit|delete|archive|rename|create)\b/, label: 'gh repo 写子命令' },
  { re: /\bgh\s+label\s+(?:create|edit|delete|clone)\b/, label: 'gh label 写子命令' },
  { re: /\bgh\s+workflow\s+run\b/, label: 'gh workflow run' },
]

// §4.2：正文引用一律写相对技能根，前缀只允许这三个资源目录。
const REFERENCE_PATH_RE = /(?:^|[\s'"(\[])((?:references|scripts|assets)\/[A-Za-z0-9._\-\/]*)/g
const MARKDOWN_LINK_RE = /\]\(([^)\s]+)\)/g

type Issue = { file: string; line: number; rule: string; fact: string; fix: string }

const issues: Issue[] = []

function pushIssue(file: string, line: number, rule: string, fact: string, fix: string): void {
  issues.push({ file, line: Math.max(1, line), rule, fact, fix })
}

function relOf(absPath: string): string {
  return path.relative(REPO_ROOT, absPath).split(path.sep).join('/')
}

function pushFsIssue(absPath: string, line: number, rule: string, fact: string, fix: string): void {
  pushIssue(relOf(absPath), line, rule, fact, fix)
}

function readText(absPath: string): string {
  return readFileSync(absPath, 'utf8').replace(/^\uFEFF/u, '')
}

function countLines(text: string): number {
  if (text === '') return 0
  const parts = text.split('\n')
  if (parts[parts.length - 1] === '') parts.pop()
  return parts.length
}

function toLines(text: string): string[] {
  return text.split('\n').map((line) => (line.endsWith('\r') ? line.slice(0, -1) : line))
}

function isDir(absPath: string): boolean {
  try {
    return statSync(absPath).isDirectory()
  } catch {
    return false
  }
}

function listDir(absDir: string): string[] {
  try {
    return readdirSync(absDir).sort()
  } catch {
    return []
  }
}

function walkFiles(absDir: string): string[] {
  const out: string[] = []
  for (const name of listDir(absDir)) {
    const abs = path.join(absDir, name)
    if (isDir(abs)) out.push(...walkFiles(abs))
    else out.push(abs)
  }
  return out
}

// ---------------------------------------------------------------------------
// frontmatter 解析（§4.1 的兼容子集：只认顶格 key: value，缩进行视为该键的嵌套块）
// ---------------------------------------------------------------------------

type FmEntry = { key: string; value: string; line: number; nestedLines: number[] }

type FmParse = {
  entries: FmEntry[]
  byKey: Map<string, FmEntry>
  parseErrors: { line: number; detail: string }[]
}

function unquote(rawValue: string): string {
  const value = rawValue.trim()
  if (value.length >= 2) {
    const first = value[0]
    const last = value[value.length - 1]
    if ((first === '"' && last === '"') || (first === "'" && last === "'")) return value.slice(1, -1)
  }
  return value
}

function parseFrontmatter(lines: string[]): FmParse | null {
  if (lines.length === 0 || lines[0].trim() !== '---') return null
  let endIndex = -1
  for (let i = 1; i < lines.length; i += 1) {
    if (lines[i].trim() === '---') {
      endIndex = i
      break
    }
  }
  if (endIndex === -1) return null

  const entries: FmEntry[] = []
  const parseErrors: { line: number; detail: string }[] = []
  for (let i = 1; i < endIndex; i += 1) {
    const raw = lines[i]
    if (raw.trim() === '') continue
    const matched = /^([A-Za-z0-9_$][A-Za-z0-9_.$-]*)\s*:\s*(.*)$/.exec(raw)
    if (matched) {
      entries.push({ key: matched[1], value: unquote(matched[2]), line: i + 1, nestedLines: [] })
      continue
    }
    if (/^\s+\S/.test(raw) && entries.length > 0) {
      entries[entries.length - 1].nestedLines.push(i + 1)
      continue
    }
    parseErrors.push({ line: i + 1, detail: raw.trim() })
  }

  const byKey = new Map<string, FmEntry>()
  for (const entry of entries) if (!byKey.has(entry.key)) byKey.set(entry.key, entry)
  return { entries, byKey, parseErrors }
}

// ---------------------------------------------------------------------------
// L1-1 / L1-2 / L1-3 / L1-4
// ---------------------------------------------------------------------------

function checkFrontmatter(): void {
  if (!existsSync(SKILL_MD)) {
    pushFsIssue(
      SKILL_MD,
      1,
      'L1-1',
      'SKILL.md 不存在',
      '在 skills/' + SKILL_NAME + '/ 下建 SKILL.md，frontmatter 只写 name 与 description 两个键',
    )
    return
  }

  const lines = toLines(readText(SKILL_MD))
  const fm = parseFrontmatter(lines)
  if (fm === null) {
    pushFsIssue(
      SKILL_MD,
      1,
      'L1-1',
      'SKILL.md 开头没有可解析的 frontmatter 块（第 1 行 --- 到下一个 ---）',
      '补一段 frontmatter：三横线包住 name: github 与单行 description',
    )
    return
  }

  for (const err of fm.parseErrors) {
    pushFsIssue(
      SKILL_MD,
      err.line,
      'L1-1',
      'frontmatter 第 ' + err.line + ' 行不是可解析的 key: value（内容：' + err.detail + '）',
      '把 frontmatter 收敛成顶格的 key: value 两行（name、description），不写嵌套块',
    )
  }

  // L1-1：恰好 name + description 两个键；禁止键交给 L1-4，不重复计一次。
  const requiredKeys = ['name', 'description']
  for (const key of requiredKeys) {
    if (!fm.byKey.has(key)) {
      pushFsIssue(
        SKILL_MD,
        2,
        'L1-1',
        'frontmatter 缺少必需键 ' + key,
        '补一行 ' + key + ':（name 固定为 ' + SKILL_NAME + '，description 写单行用途，不超过 ' + DESCRIPTION_MAX_CODE_POINTS + ' 字符）',
      )
    }
  }
  for (const entry of fm.entries) {
    if (requiredKeys.includes(entry.key)) continue
    if (FORBIDDEN_KEYS.includes(entry.key)) continue
    pushFsIssue(
      SKILL_MD,
      entry.line,
      'L1-1',
      'frontmatter 出现多余键 ' + entry.key + '（只允许 name 与 description 两个键）',
      '删掉 ' + entry.key + '：frontmatter 恰好两键，其余信息写进正文或 references/',
    )
  }

  // L1-2：name 合法。
  const nameEntry = fm.byKey.get('name')
  if (nameEntry) {
    const name = nameEntry.value
    const dirName = path.basename(SKILL_DIR)
    if (name !== SKILL_NAME) {
      pushFsIssue(
        SKILL_MD,
        nameEntry.line,
        'L1-2',
        'name 为 ' + JSON.stringify(name) + '，不等于技能名 ' + SKILL_NAME,
        '把 name 改成 ' + SKILL_NAME + '（Codex 硬要求 frontmatter 名与父目录同名）',
      )
    } else if (name !== dirName) {
      pushFsIssue(
        SKILL_MD,
        nameEntry.line,
        'L1-2',
        'name 为 ' + JSON.stringify(name) + '，不等于父目录名 ' + JSON.stringify(dirName),
        '把 name 改成父目录名，或把目录改名，二者必须一致',
      )
    }
    if (!/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(name)) {
      pushFsIssue(
        SKILL_MD,
        nameEntry.line,
        'L1-2',
        'name 为 ' + JSON.stringify(name) + '，不匹配 ^[a-z0-9]+(?:-[a-z0-9]+)*$',
        '名称只允许小写字母、数字，用单个连字符分隔（kebab-case）',
      )
    }
    const nameCodePoints = [...name].length
    if (nameCodePoints < 1 || nameCodePoints > 64) {
      pushFsIssue(
        SKILL_MD,
        nameEntry.line,
        'L1-2',
        'name 长度 ' + nameCodePoints + ' 个字符，不在 1-64 之间',
        '把技能名收在 1-64 个字符内',
      )
    }
    if (name.includes('--')) {
      pushFsIssue(
        SKILL_MD,
        nameEntry.line,
        'L1-2',
        'name 含连续连字符 --',
        '把连续连字符改成单个 -',
      )
    }
  }

  // L1-3：description 单行、非空、按 code point 计不超过 155。
  const descEntry = fm.byKey.get('description')
  if (descEntry) {
    const description = descEntry.value
    if (description === '') {
      pushFsIssue(
        SKILL_MD,
        descEntry.line,
        'L1-3',
        'description 为空',
        '写一句「什么时候用它」，单行、不超过 ' + DESCRIPTION_MAX_CODE_POINTS + ' 字符',
      )
    }
    if (descEntry.nestedLines.length > 0) {
      pushFsIssue(
        SKILL_MD,
        descEntry.nestedLines[0],
        'L1-3',
        'description 跨了多行（缩进续行从第 ' + descEntry.nestedLines[0] + ' 行开始）',
        '把 description 收成一行；细节写进正文或 references/',
      )
    }
    if (/^[>|][+-]?$/.test(description.trim())) {
      pushFsIssue(
        SKILL_MD,
        descEntry.line,
        'L1-3',
        'description 用了 YAML 块标量（> 或 |），落成多行',
        'description 改成单行纯文本，不用块标量',
      )
    }
    const descCodePoints = [...description].length
    if (descCodePoints > DESCRIPTION_MAX_CODE_POINTS) {
      pushFsIssue(
        SKILL_MD,
        descEntry.line,
        'L1-3',
        'description 共 ' + descCodePoints + ' 个 code point，超过上限 ' + DESCRIPTION_MAX_CODE_POINTS,
        '把 description 压到 ' + DESCRIPTION_MAX_CODE_POINTS + ' 个字符内：只留触发词与覆盖的任务类型',
      )
    }
  }

  // L1-4：禁止键。
  for (const entry of fm.entries) {
    if (!FORBIDDEN_KEYS.includes(entry.key)) continue
    pushFsIssue(
      SKILL_MD,
      entry.line,
      'L1-4',
      'frontmatter 出现禁止键 ' + entry.key,
      '删掉 ' + entry.key + '：宿主专属能力由发布流程按宿主注入，不进源文件（§4.1）',
    )
  }
}

// ---------------------------------------------------------------------------
// L1-5 体积
// ---------------------------------------------------------------------------

function checkVolume(): void {
  if (existsSync(SKILL_MD)) {
    const lineCount = countLines(readText(SKILL_MD))
    if (lineCount > SKILL_MD_MAX_LINES) {
      pushFsIssue(
        SKILL_MD,
        1,
        'L1-5',
        'SKILL.md 共 ' + lineCount + ' 行，超过硬上限 ' + SKILL_MD_MAX_LINES + ' 行',
        '把深度知识移进 references/（一层深、单文件不超过 300 行），SKILL.md 只留预检、分派表与边界',
      )
    }
  }

  for (const entry of listDir(REFS_DIR)) {
    const abs = path.join(REFS_DIR, entry)
    if (isDir(abs)) {
      pushFsIssue(
        abs,
        1,
        'L1-5',
        'references/ 下出现子目录 ' + entry + '，不符合「一层深」',
        '把该目录里的文件平铺到 references/，正文用相对技能根的路径引用',
      )
      continue
    }
    if (!/^[a-z0-9]+(?:-[a-z0-9]+)*\.md$/.test(entry)) {
      pushFsIssue(
        abs,
        1,
        'L1-5',
        'references/ 下文件名 ' + entry + ' 不是 kebab-case 的 .md',
        '文件名改成小写 kebab-case 并以 .md 结尾（如 code-review.md）',
      )
    }
    const lineCount = countLines(readText(abs))
    if (lineCount > REFERENCE_MAX_LINES) {
      pushFsIssue(
        abs,
        1,
        'L1-5',
        'reference 文件共 ' + lineCount + ' 行，超过上限 ' + REFERENCE_MAX_LINES + ' 行',
        '按任务再拆一份 reference，并在 SKILL.md 分派表里加一行',
      )
    }
  }

  for (const file of walkFiles(ASSETS_DIR)) {
    const size = statSync(file).size
    if (size > ASSET_MAX_BYTES) {
      pushFsIssue(
        file,
        1,
        'L1-5',
        'assets 单文件 ' + size + ' 字节，超过上限 ' + ASSET_MAX_BYTES + ' 字节（1MB）',
        '压缩或裁剪该资产，或改为按需生成',
      )
    }
  }
}

// ---------------------------------------------------------------------------
// L1-6 无宿主绑定
// ---------------------------------------------------------------------------

function checkHostBinding(absFile: string, lines: string[], onlyComments: boolean): void {
  lines.forEach((line, index) => {
    if (onlyComments && !line.trim().startsWith('#')) return
    for (const pattern of HOST_BINDING_PATTERNS) {
      if (!line.includes(pattern.needle)) continue
      pushFsIssue(
        absFile,
        index + 1,
        'L1-6',
        '出现宿主绑定 ' + pattern.label,
        '改成相对技能根的路径（如 references/code-review.md）；宿主变量只允许出现在 .claude-plugin/ 清单层',
      )
    }
    if (WINDOWS_ABS_RE.test(line)) {
      pushFsIssue(
        absFile,
        index + 1,
        'L1-6',
        '出现 Windows 盘符绝对路径',
        '改成相对技能根的路径（如 scripts/preflight.sh）',
      )
    }
  })
}

function checkBodyHostBinding(): void {
  if (existsSync(SKILL_MD)) checkHostBinding(SKILL_MD, toLines(readText(SKILL_MD)), false)
  for (const entry of listDir(REFS_DIR)) {
    const abs = path.join(REFS_DIR, entry)
    if (isDir(abs)) continue
    checkHostBinding(abs, toLines(readText(abs)), false)
  }
  for (const file of walkFiles(SCRIPTS_DIR)) {
    if (path.basename(file).startsWith('.')) continue
    checkHostBinding(file, toLines(readText(file)), true)
  }
}

// ---------------------------------------------------------------------------
// L1-7 引用完整性
// ---------------------------------------------------------------------------

function stripTrailingPunctuation(token: string): string {
  return token.replace(/[.,;:!?)\]}>'"\u3002\uff0c\uff1b\uff1a\uff01\uff1f\u3001\uff09\u3011]+$/u, '')
}

function checkReferenceIntegrity(absFile: string, lines: string[]): void {
  const fileDir = path.dirname(absFile)
  const relFileDir = path.relative(SKILL_DIR, fileDir).split(path.sep).join('/')
  lines.forEach((line, index) => {
    const seen = new Set<string>()
    for (const match of line.matchAll(REFERENCE_PATH_RE)) {
      const token = stripTrailingPunctuation(match[1])
      if (token === '' || seen.has(token)) continue
      seen.add(token)
      if (existsSync(path.join(SKILL_DIR, token))) continue
      pushFsIssue(
        absFile,
        index + 1,
        'L1-7',
        '正文引用了 ' + token + '，但该路径不存在',
        '改成实际存在的相对路径（以 references/ scripts/ assets/ 开头），或先补上该文件',
      )
    }
    for (const match of line.matchAll(MARKDOWN_LINK_RE)) {
      const target = stripTrailingPunctuation(match[1])
      if (target === '' || seen.has(target)) continue
      if (/^(?:[a-z][a-z0-9+.-]*:|#|\/)/i.test(target)) continue
      seen.add(target)
      const resolved = path.posix.normalize(path.posix.join(relFileDir, target))
      if (existsSync(path.join(SKILL_DIR, resolved))) continue
      pushFsIssue(
        absFile,
        index + 1,
        'L1-7',
        '正文里 Markdown 链接指向 ' + target + '，但该路径不存在',
        '链接改成实际存在的相对路径，或删掉这条失效链接',
      )
    }
  })
}

function checkReferences(): void {
  if (existsSync(SKILL_MD)) checkReferenceIntegrity(SKILL_MD, toLines(readText(SKILL_MD)))
  for (const entry of listDir(REFS_DIR)) {
    const abs = path.join(REFS_DIR, entry)
    if (isDir(abs)) continue
    checkReferenceIntegrity(abs, toLines(readText(abs)))
  }
}

// ---------------------------------------------------------------------------
// L1-8 单技能形态
// ---------------------------------------------------------------------------

function checkSingleSkill(): void {
  for (const entry of listDir(SKILLS_ROOT)) {
    if (entry === SKILL_NAME) continue
    pushFsIssue(
      path.join(SKILLS_ROOT, entry),
      1,
      'L1-8',
      'skills/ 下出现第二份内容 ' + entry + '（v1 只允许一个技能目录 ' + SKILL_NAME + '）',
      '把该内容并入 skills/' + SKILL_NAME + '/（references/ 或 assets/），或删掉它',
    )
  }
}

// ---------------------------------------------------------------------------
// L1-9 脚本无写操作
// ---------------------------------------------------------------------------

function checkScriptsReadOnly(): void {
  for (const file of walkFiles(SCRIPTS_DIR)) {
    if (path.basename(file).startsWith('.')) continue
    const lines = toLines(readText(file))
    lines.forEach((line, index) => {
      for (const pattern of WRITE_GH_PATTERNS) {
        if (!pattern.re.test(line)) continue
        pushFsIssue(
          file,
          index + 1,
          'L1-9',
          'scripts/ 里出现写操作字面量（' + pattern.label + '）',
          '脚本只做只读采集；写操作写成 SKILL.md / references 里的显式命令，交给宿主审批',
        )
      }
    })
  }
}

// ---------------------------------------------------------------------------

const CHECK_ORDER = ['L1-1', 'L1-2', 'L1-3', 'L1-4', 'L1-5', 'L1-6', 'L1-7', 'L1-8', 'L1-9']

function report(): void {
  if (issues.length === 0) {
    process.stdout.write('L1 OK\n')
    return
  }
  const sorted = issues
    .map((issue, index) => ({ issue, index }))
    .sort((a, b) => {
      if (a.issue.file !== b.issue.file) return a.issue.file < b.issue.file ? -1 : 1
      if (a.issue.line !== b.issue.line) return a.issue.line - b.issue.line
      const ruleDelta = CHECK_ORDER.indexOf(a.issue.rule) - CHECK_ORDER.indexOf(b.issue.rule)
      if (ruleDelta !== 0) return ruleDelta
      return a.index - b.index
    })
    .map((item) => item.issue)
  const out: string[] = []
  for (const issue of sorted) {
    out.push('L1 ' + issue.file + ':' + issue.line + ' ' + issue.rule + ' ' + issue.fact + ' → ' + issue.fix)
  }
  out.push('L1 FAILED ' + sorted.length + ' issue(s)')
  process.stdout.write(out.join('\n') + '\n')
  process.exitCode = 1
}

function main(): void {
  checkFrontmatter()
  checkVolume()
  checkBodyHostBinding()
  checkReferences()
  checkSingleSkill()
  checkScriptsReadOnly()
  report()
}

main()
