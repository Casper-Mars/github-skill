#!/usr/bin/env node
/**
 * 规范化一个「可能还不存在」的路径，用于 run.sh 的删除护栏。
 *
 * 为什么不用 `realpath -m`：macOS / busybox 上不一定有 GNU 版 realpath，行为不一致；
 * 而护栏必须一处实现、处处一致，所以自己算：
 *   1. 先把尾部中不存在的部分剥下来（`path.resolve` 会先做词法规整，含 `..`）；
 *   2. 对最近一个存在的祖先调用 `realpathSync`（真正解析符号链接）；
 *   3. 把剥下来的尾段拼回去。
 *
 * 这样「父目录是指向别处的符号链接」也会被解析出来——这正是评审点名的绕过方式之一。
 *
 * 边界（有意为之，宁严不宽）：
 *   - 符号链接之后的 `..`（如 `/link/../x`）按词法处理，可能与 POSIX realpath 的结果不同；
 *     方向是「可能误判为越界 → 拒绝」，不会误放行；
 *   - run.sh 只对**本函数返回的字符串**执行 `rm -rf`，校验与删除用的是同一个值。
 *
 * 用法：node resolve-path.mjs <path>   → stdout 打印规范化后的绝对路径
 */
import { realpathSync } from 'node:fs'
import path from 'node:path'

const target = process.argv[2]
if (target === undefined || target === '') {
  process.stderr.write('用法：node resolve-path.mjs <path>\n')
  process.exit(64)
}

function resolveLoose(input) {
  let current = path.resolve(input)
  const tail = []
  for (;;) {
    try {
      return path.resolve(realpathSync(current), ...tail.reverse())
    } catch (error) {
      if (error.code !== 'ENOENT' && error.code !== 'ENOTDIR') throw error
      const parent = path.dirname(current)
      // 到文件系统根还不存在（如 /x/../.. 这种），退回纯词法结果
      if (parent === current) return path.resolve(input)
      tail.push(path.basename(current))
      current = parent
    }
  }
}

process.stdout.write(resolveLoose(target) + '\n')
