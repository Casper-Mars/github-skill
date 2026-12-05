#!/usr/bin/env node
/**
 * 打印一组路径的「存在与否 + mtime」，给 run.sh 做隔离证据：
 * dsh 冒烟跑前跑后各拍一张，两张一致 = 真实 `$HOME/.dsh`、`$HOME/.agents` 没被碰过。
 *
 * 用 node 而不是 `stat -c`：GNU / BSD 的 stat 参数不兼容，护栏与证据不该因平台漂移。
 *
 * 用法：node home-snapshot.mjs <path>...   → 每行 `<path>|<exists|absent>|<mtimeMs|->`
 */
import { statSync } from 'node:fs'

const targets = process.argv.slice(2)
if (targets.length === 0) {
  process.stderr.write('用法：node home-snapshot.mjs <path>...\n')
  process.exit(64)
}

for (const target of targets) {
  let stat
  try {
    stat = statSync(target)
  } catch (error) {
    if (error.code === 'ENOENT' || error.code === 'ENOTDIR') {
      process.stdout.write(target + '|absent|-\n')
      continue
    }
    throw error
  }
  process.stdout.write(target + '|' + (stat.isDirectory() ? 'exists' : 'exists') + '|' + String(stat.mtimeMs) + '\n')
}
