#!/usr/bin/env node
/**
 * 断言探针输出（`SMOKE_CATALOG` 那一行）里的技能目录，并把结论化成一行给人看。
 *
 * 只读文件、不联网、不碰 dsh：判定与取值分开，探针负责取、这里负责判。
 *
 * 用法（run.sh 调用）：
 *   node catalog.mjs --file <probe.out> --skill github --expect absent
 *   node catalog.mjs --file <probe.out> --skill github --expect present \
 *     --source npm-package --path-prefix <dir> --require-body
 *
 * 退出码：0 符合期望；1 不符合（stderr 直接给出差异，run.sh 把它当首个失败点打印）。
 */
import { readFileSync } from 'node:fs'

const MARKER = 'SMOKE_CATALOG '

function readArg(flag, fallback) {
  const index = process.argv.indexOf(flag)
  if (index === -1) return fallback
  const value = process.argv[index + 1]
  if (value === undefined) die('缺少 ' + flag + ' 的值')
  return value
}

function die(message) {
  process.stderr.write(message + '\n')
  process.exit(1)
}

const file = readArg('--file')
if (file === undefined) die('用法：node catalog.mjs --file <probe.out> --skill <name> --expect present|absent [...]')
const skill = readArg('--skill', 'github')
const expect = readArg('--expect', 'present')
const source = readArg('--source')
const pathPrefix = readArg('--path-prefix')
const requireBody = process.argv.includes('--require-body')

if (expect !== 'present' && expect !== 'absent') die('--expect 只接受 present 或 absent，收到 ' + expect)

let raw
try {
  raw = readFileSync(file, 'utf8')
} catch (thrown) {
  die('读不到探针输出 ' + file + '：' + thrown.message)
}
const marked = raw.split('\n').filter(line => line.startsWith(MARKER))
if (marked.length === 0) die('探针输出里没有 ' + MARKER.trim() + ' 行（文件 ' + file + '）')

let payload
try {
  payload = JSON.parse(marked[marked.length - 1].slice(MARKER.length))
} catch (thrown) {
  die('探针输出不是合法 JSON：' + thrown.message)
}
if (payload.ok !== true) {
  die('探针自身报告失败：' + String(payload.error ?? '未给 error') + '（cwd=' + payload.cwd + '）')
}

const entries = Array.isArray(payload.entries) ? payload.entries : []
const match = entries.find(entry => entry.name === skill)
const listing = entries.length === 0 ? '空' : entries.map(entry => entry.name).join(', ')

if (expect === 'absent') {
  if (match !== undefined) {
    die(skill + ' 仍在技能目录里：source=' + match.source + ' path=' + match.path + '（目录共 ' +
      entries.length + ' 项：' + listing + '）')
  }
  // 「目录里没有」只有在观测完整时才算技能真的消失：provider 的 list() 抛错会让 registry 返回
  // 不完整观测（complete=false），此时空目录既可能是"技能没了"也可能是"根根本没读到"。
  // 这是全套唯一的负向断言，必须是强断言。
  if (payload.complete !== true) {
    die(skill + ' 的缺席不可信：探针观测不完整（complete=' + String(payload.complete) +
      '），空目录不能证明技能已消失（目录共 ' + entries.length + ' 项：' + listing + '）')
  }
  process.stdout.write(skill + ' 不在技能目录里（目录共 ' + entries.length + ' 项：' + listing +
    '，观测完整 complete=true）\n')
  process.exit(0)
}

if (match === undefined) {
  die(skill + ' 不在技能目录里（目录共 ' + entries.length + ' 项：' + listing + '）')
}
if (source !== undefined && match.source !== source) {
  die(skill + ' 的 source=' + match.source + ' ≠ 期望 ' + source + '（path=' + match.path + '）')
}
if (pathPrefix !== undefined && !String(match.path ?? '').startsWith(pathPrefix)) {
  die(skill + ' 的 path=' + match.path + ' 不在期望前缀 ' + pathPrefix + ' 下（说明命中的不是这一份）')
}
if (requireBody && !(typeof match.bodyChars === 'number' && match.bodyChars > 0)) {
  die(skill + ' 的 SKILL.md 正文没读出来：bodyChars=' + String(match.bodyChars) + '（目录里有、正文读不到不等于装好）')
}

process.stdout.write(
  skill + ' ← ' + match.source + '（正文 ' + String(match.bodyChars) + ' 字符）path=' + match.path + '\n',
)
