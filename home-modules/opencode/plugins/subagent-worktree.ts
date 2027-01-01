import { Plugin } from "@opencode/plugin"
import { execFile } from "node:child_process"
import { createHash } from "node:crypto"
import { cp, mkdir, readFile, rm, writeFile } from "node:fs/promises"
import { existsSync } from "node:fs"
import { basename, dirname, join } from "node:path"
import { promisify } from "node:util"

const execFileAsync = promisify(execFile)
const PREFIX = "[subagent-worktree]"
const DEFAULT_ISOLATED = ["worker"]
const INDEX_KEY = "swt/index"

interface GitResult {
  code: number
  stdout: string
  stderr: string
}

async function runGit(cwd: string, args: string[], input?: string, env?: Record<string, string>): Promise<GitResult> {
  try {
    const { stdout, stderr } = await execFileAsync("git", args, {
      cwd,
      input,
      env: { ...process.env, ...env },
      maxBuffer: 64 * 1024 * 1024,
    })
    return { code: 0, stdout: String(stdout), stderr: String(stderr) }
  } catch (error: any) {
    return { code: error.code ?? 1, stdout: String(error.stdout ?? ""), stderr: String(error.stderr ?? "") }
  }
}

async function gitOut(cwd: string, args: string[], input?: string, env?: Record<string, string>): Promise<string> {
  const result = await runGit(cwd, args, input, env)
  if (result.code !== 0) throw new Error(`git ${args.join(" ")} failed in ${cwd}: ${result.stderr.trim() || result.stdout.trim()}`)
  return result.stdout
}

interface WtState {
  sessionID: string
  parent: string
  agent: string
  name: string
  repoRoot: string
  path: string
  branch: string
  baseSha: string
  snapshotSha: string
  baselineHash?: string
  state: "running" | "kept" | "removed"
  files?: number
  commits?: number
}

interface SubagentInput {
  agent?: string
  description?: string
  prompt?: string
  sessionID?: string
  model?: string
  background?: boolean
  [key: string]: unknown
}

function randHex(): string {
  return Math.floor(Math.random() * 0xffffffff).toString(16).padStart(8, "0")
}

function worktreeDir(repoRoot: string, name: string): string {
  return join(dirname(repoRoot), `${basename(repoRoot)}.worktrees`, name)
}

function branchFor(name: string): string {
  return `worktree-${name}`
}

// Overlay the parent checkout's uncommitted state (tracked changes, untracked
// files, .worktreeinclude-listed ignored files) into a fresh worktree working
// tree. Nothing is staged or committed: the files stay dirty/untracked.
async function overlayDirtyState(parentDir: string, worktreePath: string): Promise<void> {
  const patch = await runGit(parentDir, ["diff", "HEAD", "--binary"])
  if (patch.code !== 0) throw new Error(`git diff HEAD failed in ${parentDir}: ${patch.stderr.trim()}`)
  if (patch.stdout.trim()) {
    // Apply from a temp file: Bun's execFile ignores the `input` option,
    // so `git apply -` would wait on stdin forever.
    const patchFile = join(worktreePath, ".opencode-overlay.patch")
    await writeFile(patchFile, patch.stdout)
    try {
      await gitOut(worktreePath, ["apply", patchFile])
    } finally {
      await rm(patchFile, { force: true })
    }
  }
  const untracked = await runGit(parentDir, ["ls-files", "-z", "--others", "--exclude-standard"])
  if (untracked.code === 0) {
    for (const rel of untracked.stdout.split("\0").filter(Boolean)) {
      const dest = join(worktreePath, rel)
      await mkdir(dirname(dest), { recursive: true })
      await cp(join(parentDir, rel), dest)
    }
  }
  const includePath = join(parentDir, ".worktreeinclude")
  if (existsSync(includePath)) {
    const lines = (await readFile(includePath, "utf8")).split(/\r?\n/)
    for (const line of lines) {
      if (!line || line.startsWith("#")) continue
      const src = join(parentDir, line)
      if (!existsSync(src)) continue
      const dest = join(worktreePath, line)
      await mkdir(dirname(dest), { recursive: true })
      await cp(src, dest, { recursive: true })
    }
  }
}

// Hash the worktree's dirty state (tracked diff vs HEAD + non-ignored
// untracked file contents). Used to distinguish pre-existing parent overlay
// files from changes the worker actually made.
async function worktreeStateHash(worktreePath: string): Promise<string> {
  const hash = createHash("sha256")
  const diff = await runGit(worktreePath, ["diff", "HEAD", "--binary"])
  hash.update(diff.stdout)
  const untracked = await runGit(worktreePath, ["ls-files", "-z", "--others", "--exclude-standard"])
  const files = untracked.stdout.split("\0").filter(Boolean).sort()
  for (const rel of files) {
    hash.update("\0" + rel + "\0")
    try {
      hash.update(await readFile(join(worktreePath, rel)))
    } catch {
      hash.update("<unreadable>")
    }
  }
  return hash.digest("hex")
}

function note(state: WtState, fresh: boolean): string {
  return [
    fresh ? "You are a subagent spawned by another session." : undefined,
    "",
    "[Worktree isolation] You are running in your own temporary git worktree.",
    `- Worktree path: ${state.path}`,
    `- Branch: ${state.branch} (based on parent HEAD @ ${state.baseSha.slice(0, 8)}${state.snapshotSha !== state.baseSha ? `, including a snapshot of the parent's uncommitted state @ ${state.snapshotSha.slice(0, 8)}` : ", with the parent's uncommitted/ignored files copied into the working tree, left uncommitted"})`,
    "- Work and run commands only inside this path. The parent checkout is off limits: edits and git commands against it are refused.",
    "- When you are done, commit your work on this branch, staging only the files you changed (no `git add -A` / `git add .`). If you change nothing, the worktree is removed automatically.",
    `- End your report with the branch name (${state.branch}) and a one-line \`git diff --stat ${state.snapshotSha.slice(0, 8)}..HEAD\` summary.`,
    "",
    "Task:",
    "",
  ]
    .filter((line) => line !== undefined)
    .join("\n")
}

function statusLine(state: WtState): string {
  const head = `[worktree] session ${state.sessionID} (${state.agent}) — ${state.path}, branch ${state.branch}, base ${state.baseSha.slice(0, 8)}:`
  switch (state.state) {
    case "running":
      return `${head} running`
    case "removed":
      return `${head} finished clean, worktree and branch removed`
    case "kept":
      return `${head} kept — ${state.files ?? 0} changed file(s), ${state.commits ?? 0} commit(s) ahead of base`
  }
}

export default Plugin.define({
  id: "subagent-worktree",
  async setup(ctx) {
    const configured = (ctx.options as any)?.isolatedAgents
    const isolatedAgents: string[] =
      Array.isArray(configured) && configured.every((a) => typeof a === "string") ? configured : DEFAULT_ISOLATED

    const states = new Map<string, WtState>()
    const log = (level: "info" | "warn" | "error", message: string, extra?: unknown) => {
      const line = extra === undefined ? `${PREFIX} ${message}` : `${PREFIX} ${message}: ${extra instanceof Error ? extra.message : JSON.stringify(extra)}`
      if (level === "error") console.error(line)
      else if (level === "warn") console.warn(line)
      else console.log(line)
    }

    async function load(): Promise<void> {
      const index = ((await ctx.storage.get(INDEX_KEY).catch(() => undefined)) as string[] | undefined) ?? []
      for (const id of index) {
        const state = await ctx.storage.get(`swt/${id}`).catch(() => undefined)
        if (state) states.set(id, state as WtState)
      }
    }

    async function save(state: WtState): Promise<void> {
      states.set(state.sessionID, state)
      await ctx.storage.set(`swt/${state.sessionID}`, state)
      await ctx.storage.set(INDEX_KEY, [...states.keys()])
    }

    async function finish(sessionID: string): Promise<WtState | undefined> {
      const state = states.get(sessionID)
      if (!state || state.state !== "running") return state
      // Unlock only our own lock.
      const listed = await runGit(state.repoRoot, ["worktree", "list", "--porcelain"])
      const entry = listed.stdout.split(/\r?\n/).find((l, i, arr) => arr[i - 1] === `worktree ${state.path}` && l.startsWith("locked"))
      if (entry && entry.includes(`subagent-worktree:${sessionID}`)) {
        await runGit(state.repoRoot, ["worktree", "unlock", state.path])
      }
      if (!existsSync(state.path)) {
        state.state = "removed"
        await save(state)
        return state
      }
      const status = await runGit(state.path, ["status", "--porcelain", "--untracked-files=all"])
      const ahead = await runGit(state.path, ["rev-list", "--count", `${state.snapshotSha}..HEAD`])
      if (status.code !== 0 || ahead.code !== 0) {
        log("warn", `could not inspect ${state.path}; keeping it`, (status.stderr || ahead.stderr).trim())
        state.state = "kept"
        await save(state)
        return state
      }
      let files = status.stdout.split(/\r?\n/).filter((l) => l.trim()).length
      const commits = Number.parseInt(ahead.stdout.trim(), 10) || 0
      if (state.baselineHash) {
        try {
          if ((await worktreeStateHash(state.path)) === state.baselineHash) files = 0
        } catch (error) {
          log("warn", `could not hash ${state.path}; treating as changed`, error)
        }
      }
      state.files = files
      state.commits = commits
      if (files === 0 && commits === 0) {
        const removed = await runGit(state.repoRoot, ["worktree", "remove", "--force", state.path])
        if (removed.code === 0) {
          await runGit(state.repoRoot, ["branch", "-D", state.branch])
          state.state = "removed"
        } else {
          log("warn", `worktree remove failed for ${state.path}; keeping it`, removed.stderr.trim())
          state.state = "kept"
        }
      } else {
        state.state = "kept"
      }
      await save(state)
      return state
    }

    async function prepareNew(callerSessionID: string, input: SubagentInput): Promise<SubagentInput> {
      const agent = input.agent!
      const parent: any = await ctx.session.get({ sessionID: callerSessionID })
      const directory: string | undefined = parent?.location?.directory
      if (!directory) throw new Error("could not determine the calling session's directory")
      const repoRoot = (await gitOut(directory, ["rev-parse", "--show-toplevel"])).trim()
      const baseSha = (await gitOut(directory, ["rev-parse", "HEAD"])).trim()

      let name = ""
      for (let attempt = 0; attempt < 20; attempt++) {
        name = `${agent}-${randHex()}`
        if (!existsSync(worktreeDir(repoRoot, name))) break
        if (attempt === 19) throw new Error("could not allocate a unique worktree name")
      }
      const state: WtState = {
        sessionID: "",
        parent: callerSessionID,
        agent,
        name,
        repoRoot,
        path: worktreeDir(repoRoot, name),
        branch: branchFor(name),
        baseSha,
        snapshotSha: baseSha,
        state: "running",
      }
      await mkdir(dirname(state.path), { recursive: true })
      await gitOut(repoRoot, ["worktree", "add", "-b", state.branch, state.path, baseSha])
      try {
        await overlayDirtyState(directory, state.path)
        state.baselineHash = await worktreeStateHash(state.path)
        const child: any = await ctx.session.create({ parentID: callerSessionID, agent, title: input.description })
        state.sessionID = child.id
        await save(state)
        await runGit(repoRoot, ["worktree", "lock", "--reason", `subagent-worktree:${state.sessionID}`, state.path])
        await ctx.session.move({ sessionID: child.id, directory: state.path })
      } catch (error) {
        await runGit(repoRoot, ["worktree", "remove", "--force", state.path])
        await runGit(repoRoot, ["branch", "-D", state.branch])
        if (state.sessionID) states.delete(state.sessionID)
        throw error
      }
      log("info", `created worktree ${state.path} (${state.branch}) from HEAD@${baseSha.slice(0, 8)} for ${state.sessionID}`)
      const { model: _model, ...rest } = input
      return { ...rest, sessionID: state.sessionID, prompt: note(state, true) + (input.prompt ?? "") }
    }

    async function prepareContinuation(input: SubagentInput): Promise<SubagentInput | undefined> {
      const state = states.get(input.sessionID!)
      if (!state) return undefined
      if (!existsSync(state.path)) {
        await mkdir(dirname(state.path), { recursive: true })
        await gitOut(state.repoRoot, ["worktree", "add", state.path, state.branch])
        await ctx.session.move({ sessionID: state.sessionID, directory: state.path })
        log("info", `recreated worktree ${state.path} for ${state.sessionID}`)
      }
      state.state = "running"
      await save(state)
      return { ...input, prompt: note(state, false) + (input.prompt ?? "") }
    }

    const registrations = [
      await ctx.tool.hook("execute.before", async (event) => {
        if (event.tool !== "subagent") return
        const input = event.input as SubagentInput
        if (!input.agent || !isolatedAgents.includes(input.agent)) return
        await load()
        if (input.sessionID) {
          const prepared = await prepareContinuation(input)
          if (prepared) event.input = prepared
          return
        }
        event.input = await prepareNew(event.sessionID, input)
      }),

      await ctx.tool.hook("execute.after", async (event) => {
        if (event.tool !== "subagent" || (event as any).status !== "completed") return
        const childID = (event.input as SubagentInput | undefined)?.sessionID
        if (!childID || !states.get(childID)) return
        const output: any = (event.result as any)?.output
        if (output?.status === "running") return
        const state = await finish(childID)
        if (!state) return
        const text = statusLine(state) + (state.state === "kept" ? `\nMerge: git -C ${state.repoRoot} merge ${state.branch}, then git -C ${state.repoRoot} worktree remove ${state.path} && git -C ${state.repoRoot} branch -d ${state.branch}` : "")
        const content = (event.result as any).content
        if (Array.isArray(content) && content.some((part: any) => part?.text === text)) return
        event.result = {
          ...event.result,
          content: Array.isArray(content) ? [...content, { type: "text", text }] : `${content ?? ""}\n\n${text}`,
        } as any
      }),

      await ctx.permission.hook("evaluate", (event) => {
        const state = states.get(event.sessionID)
        if (!state || state.state === "removed") return
        if (event.action !== "edit") return
        for (const resource of event.resources ?? []) {
          if (resource === state.repoRoot || resource.startsWith(state.repoRoot + "/")) {
            event.effect = "deny"
            event.message = `Worktree isolation: edit the worktree at ${state.path}, not the parent checkout at ${state.repoRoot}.`
            return
          }
        }
      }),

      await ctx.shell.hook("create.before", (event) => {
        for (const state of states.values()) {
          if (state.state === "removed") continue
          const cwd = (event as any).cwd as string | undefined
          if (!cwd || !(cwd === state.path || cwd.startsWith(state.path + "/"))) continue
          const command = ((event as any).command as string | undefined) ?? ""
          if (command.includes(state.repoRoot)) {
            throw new Error(`Worktree isolation: shell command references the parent checkout ${state.repoRoot}; work inside ${state.path} instead.`)
          }
        }
      }),
    ]

    const abort = new AbortController()
    void (async () => {
      while (!abort.signal.aborted) {
        try {
          for await (const event of ctx.event.subscribe({ signal: abort.signal })) {
            const sessionID: string | undefined = (event as any)?.data?.sessionID
            if (!sessionID || !states.get(sessionID)) continue
            if ((event as any).type === "session.execution.succeeded" || (event as any).type === "session.execution.failed" || (event as any).type === "session.execution.interrupted") {
              await finish(sessionID).catch((error) => log("error", `finish failed for ${sessionID}`, error))
            }
          }
        } catch (error) {
          if (abort.signal.aborted) return
          log("error", "event stream failed; retrying", error)
        }
        if (!abort.signal.aborted) await new Promise((resolve) => setTimeout(resolve, 1000))
      }
    })()

    return async () => {
      abort.abort()
      await Promise.allSettled(registrations.map((registration) => registration.dispose()))
    }
  },
})
