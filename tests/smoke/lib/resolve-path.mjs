#!/usr/bin/env node
/**
 * 规范化一个「可能还不存在」的路径，用于 run.sh 的删除护栏。
 *
 * 为什么不用 `realpath -m`：macOS / busybox 不保证有 GNU 版，行为不一致；护栏必须一处实现、
 * 处处一致，所以自己算。**按段解析**，所以：
 *   - 中间段是符号链接 → 解析它，再继续走后面的段（POSIX 顺序：`/link/../x` 相对的是链接目标）；
 *   - 符号链接是悬空目标（指向不存在的路径）→ 仍然解析成目标路径，不当成普通目录；
 *   - 尾段不存在 → 按词法拼上去（删除前它可能还没被创建）。
 *
 * 边界：符号链接层数上限 64（防环），超过就报错退出——报错优于猜。
 *
 * 用法：node resolve-path.mjs <path>   → stdout 打印规范化后的绝对路径
 */
import { lstatSync, readlinkSync } from 'node:fs'
import path from 'node:path'

const MAX_SYMLINK_HOPS = 64

const input = process.argv[2]
if (input === undefined || input === '') {
  process.stderr.write('用法：node resolve-path.mjs <path>\n')
  process.exit(64)
}

function resolveLoose(raw, hops) {
  if (hops > MAX_SYMLINK_HOPS) {
    throw new Error('符号链接层数超过 ' + MAX_SYMLINK_HOPS + '：' + raw)
  }
  let current = path.isAbsolute(raw) ? path.sep : process.cwd()
  for (const segment of raw.split(/[\\/]+/)) {
    if (segment === '' || segment === '.') continue
    if (segment === '..') {
      current = path.dirname(current)
      continue
    }
    const next = path.join(current, segment)
    let stat
    try {
      stat = lstatSync(next)
    } catch (error) {
      if (error.code !== 'ENOENT' && error.code !== 'ENOTDIR') throw error
      // 这一段不存在：按词法拼上去，后面还可能继续有 '/..'
      current = next
      continue
    }
    if (!stat.isSymbolicLink()) {
      current = next
      continue
    }
    let target
    try {
      target = readlinkSync(next)
    } catch {
      current = next
      continue
    }
    current = resolveLoose(path.isAbsolute(target) ? target : path.join(current, target), hops + 1)
  }
  return current
}

let resolved
try {
  resolved = resolveLoose(input, 0)
} catch (error) {
  process.stderr.write(String(error && error.message ? error.message : error) + '\n')
  process.exit(1)
}
process.stdout.write(resolved + '\n')
