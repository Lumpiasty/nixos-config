import { Plugin } from "@opencode/plugin"

const MAX_DESCRIPTION = 160

function summarize(text) {
  const flat = text.replace(/\s+/g, " ").trim()
  return flat.length <= MAX_DESCRIPTION ? flat : `${flat.slice(0, MAX_DESCRIPTION - 1).trimEnd()}…`
}

// Code Mode keeps tool schemas out of the prompt and exposes a searchable
// catalog instead. Models often don't realize what is in that catalog, so add
// a compact namespace/tool/description index to the system prompt on every
// model call without expanding the full schemas.
export default Plugin.define({
  id: "codemode-tool-index",
  async setup(ctx) {
    await ctx.session.hook("context", async (event) => {
      const tools = await ctx.tool.list()
      const groups = new Map()

      for (const tool of tools) {
        const namespace = tool.options?.namespace
        if (!namespace || tool.options?.codemode === false) continue
        const entries = groups.get(namespace) ?? []
        entries.push(tool)
        groups.set(namespace, entries)
      }

      if (groups.size === 0) return

      const lines = [
        "<codemode_tool_index>",
        "These tools are available lazily through Code Mode. Call them inside `execute` as `tools.<namespace>.<tool>(...)`. Use `search({ namespace: \"<namespace>\" })` or `search({ query: \"...\" })` inside `execute` to load exact signatures before calling.",
      ]

      for (const [namespace, entries] of [...groups.entries()].sort(([a], [b]) => a.localeCompare(b))) {
        const items = entries
          .slice()
          .sort((a, b) => a.name.localeCompare(b.name))
          .map((tool) => `${tool.name} (${summarize(tool.description ?? "")})`)
        lines.push(`- ${namespace}: ${items.join("; ")}`)
      }

      lines.push("</codemode_tool_index>")
      event.system.push({ type: "text", text: lines.join("\n") })
    })
  },
})
