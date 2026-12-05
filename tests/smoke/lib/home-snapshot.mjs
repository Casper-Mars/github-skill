#!/usr/bin/env node
/**
 * 递归快照：给 run.sh 做「真实 HOME / 调用方 dsh 根 / agents 根没被碰过」的证据。
 *
 * 只看顶层目录的 mtime 是不够的——往里新增一个文件、或改写一个已存在文件（例如 harness 真会写的
 * `cordis.patch.yml`），顶层 mtime 都不变。所以这里逐条记录每个后代条目：
 *
 *   <root>|<type>|mt=<mtimeNs>|size=<bytes>|ino=<inode>      目录/文件
 *   <root>::<rel>|<type>|...                                 后代（按相对路径）
 *   <root>|link|target=<...>                                 符号链接（不跟随，防环）
 *   <root>|absent                                           不存在
 *
 * 用 bigint stat → 纳秒级 mtime，避免同毫秒改写被漏掉。
 *
 * `--skip <name>` 跳过这些目录名：并发会话的运行时目录（sessions / cache / logs 等）会自然变化，
 * 那不是"我们写的"，留着会让证据变成噪声。跳过项写进 README 的覆盖边界。
 *
 * 用法：node home-snapshot.mjs [--skip <name>]... <root>...
 */
import { lstatSync, readdirSync, readlinkSync } from 'node:fs'
import path from 'node:path'

const skips = new Set()
const roots = []
const argv = process.argv.slice(2)
for (let index = 0; index < argv.length; index += 1) {
  if (argv[index] === '--skip') {
    index += 1
    if (argv[index] === undefined) {
      process.stderr.write('--skip 缺少目录名\n')
      process.exit(64)
    }
    skips.add(argv[index])
    continue
  }
  roots.push(argv[index])
}
if (roots.length === 0) {
  process.stderr.write('用法：node home-snapshot.mjs [--skip <name>]... <root>...\n')
  process.exit(64)
}

function describe(target) {
  const stat = lstatSync(target, { bigint: true })
  if (stat.isSymbolicLink()) {
    let targetPath
    try {
      targetPath = readlinkSync(target)
    } catch {
      targetPath = '<unreadable>'
    }
    return 'link|target=' + targetPath
  }
  const kind = stat.isDirectory() ? 'dir' : 'file'
  return kind + '|mt=' + String(stat.mtimeNs) + '|size=' + String(stat.size) + '|ino=' + String(stat.ino)
}

function walk(target, root, lines) {
  let stat
  try {
    stat = lstatSync(target, { bigint: true })
  } catch (error) {
    if (error.code === 'ENOENT' || error.code === 'ENOTDIR') {
      lines.push(root + '|absent')
      return
    }
    throw error
  }
  const relative = path.relative(root, target)
  const label = relative === '' ? root : root + '::' + relative
  lines.push(label + '|' + describe(target))
  if (!stat.isDirectory()) return
  let entries
  try {
    entries = readdirSync(target, { withFileTypes: true }).map(entry => entry.name).sort()
  } catch {
    return
  }
  for (const name of entries) {
    if (skips.has(name)) {
      lines.push(root + '::' + path.relative(root, path.join(target, name)) + '|skipped')
      continue
    }
    walk(path.join(target, name), root, lines)
  }
}

const output = []
for (const root of roots) {
  const lines = []
  walk(path.resolve(root), path.resolve(root), lines)
  lines.sort()
  output.push(...lines)
}
process.stdout.write(output.join('\n') + '\n')
