#!/usr/bin/env node
/**
 * prepack：把本包的两份生成物一次做完（只由 `npm pack` / `pnpm pack` 触发）。
 *
 *   1. 编译 src/index.ts -> lib/（tsc，root devDependency；清空 lib 后再编，避免旧产物残留）
 *   2. 把仓库根 skills/ 整棵目录同步到包内 skills/（先删后拷，保证没有源里已删的残留）
 *
 * 生成物边界只有这一处（技术方案 §3）：包内 skills/ 是 prepack 拷贝产物、进 .gitignore，
 * 其目录树哈希必须与源 skills/ 相等——这条由 tools/check-parity.mts 的 L2-6 断言。
 * 本脚本不计算哈希，也不写任何清单：哈希比对发生在 parity 里且保持只读。
 */
import { spawnSync } from 'node:child_process'
import { cpSync, existsSync, rmSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const PACKAGE_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const REPO_ROOT = path.resolve(PACKAGE_DIR, '..', '..')
const SOURCE_SKILLS = path.join(REPO_ROOT, 'skills')
const GENERATED_SKILLS = path.join(PACKAGE_DIR, 'skills')
const LIB_DIR = path.join(PACKAGE_DIR, 'lib')
const TSCONFIG = path.join(PACKAGE_DIR, 'tsconfig.json')

/** 从包内或 workspace 根的 node_modules/.bin 找 tsc；两处都没有就给出可执行的修法。 */
function resolveTsc() {
  const binDirs = [
    path.join(PACKAGE_DIR, 'node_modules', '.bin'),
    path.join(REPO_ROOT, 'node_modules', '.bin'),
  ]
  for (const dir of binDirs) {
    const candidate = path.join(dir, process.platform === 'win32' ? 'tsc.cmd' : 'tsc')
    if (existsSync(candidate)) return { command: candidate, binDirs }
  }
  return { command: null, binDirs }
}

function fail(message) {
  process.stderr.write('prepack FAILED: ' + message + '\n')
  process.exit(1)
}

const tsc = resolveTsc()
if (tsc.command === null) {
  fail('找不到 tsc：先在仓库根跑 pnpm install --store-dir /workspace/.pnpm-store（typescript 是 root devDependency）')
}

if (!existsSync(SOURCE_SKILLS)) {
  fail('源目录 ' + SOURCE_SKILLS + ' 不存在：技能正文只有一份，必须从 <repo>/skills 拷入')
}

rmSync(LIB_DIR, { recursive: true, force: true })
const compiled = spawnSync(tsc.command, ['-p', TSCONFIG], {
  cwd: PACKAGE_DIR,
  stdio: 'inherit',
  env: {
    ...process.env,
    PATH: [...tsc.binDirs, process.env.PATH ?? ''].join(path.delimiter),
  },
})
if (compiled.error) fail('tsc 启动失败：' + compiled.error.message)
if (compiled.status !== 0) fail('tsc 退出码 ' + compiled.status + '（上面的 error TS 行就是原因）')
if (!existsSync(path.join(LIB_DIR, 'index.js'))) fail('编译后没有 lib/index.js，检查 tsconfig.json 的 outDir')

rmSync(GENERATED_SKILLS, { recursive: true, force: true })
cpSync(SOURCE_SKILLS, GENERATED_SKILLS, { recursive: true })

// TEMP-PROBE（红侧证据，随即 revert）：故意少拷一个目录，验证 CI 的 L2-6 能真红。
rmSync(path.join(GENERATED_SKILLS, 'github', 'assets'), { recursive: true, force: true })

process.stdout.write(
  'prepack OK: lib/index.js + skills/ 已生成（源 ' + SOURCE_SKILLS + ' → ' + GENERATED_SKILLS + '）\n',
)
