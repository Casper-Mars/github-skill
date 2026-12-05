/**
 * 冒烟探针：跑在「dsh 自己 boot 起来的 profile 内」，唯一职责是把 dsh 的
 * `SkillRegistry` 真实观测结果打一行 JSON 到 stdout，然后退出。
 *
 * 为什么需要它：dsh CLI 没有「列技能」子命令（`dsh --help` / `dsh plugin --help` 都没有），
 * `--dump-config` 只能看到组合层（plugin 行），看不到技能目录。所以用 dsh 自己的
 * `--patch` overlay 把它插进 profile：技能目录由 dsh 的 registry 合并各 provider 得出，
 * 本文件只负责取值与格式化，不参与判定（判定在 `catalog.mjs`）。
 *
 * 输出契约（run.sh 与 catalog.mjs 依赖它，改格式必须一起改）：
 *   SMOKE_CATALOG {"ok":true,"cwd":"…","complete":true,"entries":[
 *     {"name":"github","source":"npm-package","description":"…","path":"…","bodyChars":1234}]}
 *
 * 失败时退出码 1 并给出 `ok:false` + `error`，run.sh 据此报 FAIL，不会把异常当通过。
 */
import { writeSync } from 'node:fs'

export const name = 'smoke-skill-probe'
export const inject = ['skills']

export function apply(ctx, config = {}) {
  // 目录可能先空一会儿（watcher 尚未稳定），所以轮询；到点仍为空就如实回报空目录。
  const timeoutMs = config.timeoutMs ?? 3000
  const cwd = config.cwd ?? process.cwd()
  const deadline = Date.now() + timeoutMs
  let done = false

  const finish = (payload, code) => {
    if (done) return
    done = true
    writeSync(1, 'SMOKE_CATALOG ' + JSON.stringify(payload) + '\n')
    process.exit(code)
  }

  const collect = async () => {
    const snapshot = await ctx.skills.snapshot({ cwd })
    const entries = []
    for (const item of snapshot.skills) {
      let bodyChars = null
      try {
        const definition = await ctx.skills.get(item.name, { cwd })
        bodyChars = definition === undefined ? 0 : definition.content.length
      } catch {
        // 目录里有、却读不出正文：保留 null 让断言侧看得见，不要静默补 0 冒充成功。
        bodyChars = null
      }
      entries.push({
        name: item.name,
        source: item.source,
        description: item.description,
        path: item.path ?? null,
        bodyChars,
      })
    }
    return { complete: snapshot.complete, entries }
  }

  const poll = async () => {
    if (done) return
    let collected
    try {
      collected = await collect()
    } catch (thrown) {
      finish({ ok: false, error: String(thrown && thrown.message ? thrown.message : thrown), cwd }, 1)
      return
    }
    if (collected.entries.length > 0 || Date.now() >= deadline) {
      finish({ ok: true, error: null, cwd, complete: collected.complete, entries: collected.entries }, 0)
      return
    }
    setTimeout(poll, 100)
  }

  setTimeout(poll, 100)
}
