import { Plugin } from "@opencode/plugin/tui"
import { createSignal } from "solid-js"
import fs from "node:fs"
import path from "node:path"
import os from "node:os"

function storedKey(): string {
  for (const base of [process.env.USERPROFILE, os.homedir()]) {
    if (!base) continue
    try {
      const p = path.join(base, ".local", "share", "opencode", "auth.json")
      const j = JSON.parse(fs.readFileSync(p, "utf8")) as Record<string, { key?: string }>
      const k = (j["opencode-go"]?.key ?? "").trim()
      if (k) return k
    } catch {}
  }
  return ""
}

export default Plugin.define({
  id: "go-usage-tui",
  setup(ctx) {
    const [label, setLabel] = createSignal("Go …")

    const load = async () => {
      try {
        const key = (process.env.OPENCODE_GO_API_KEY ?? "").trim() || storedKey()
        if (!key) {
          setLabel("Go no-key")
          return
        }
        const res = await fetch("https://opencode.ai/zen/go/v1/usage", {
          headers: { Authorization: `Bearer ${key}` },
        })
        if (!res.ok) {
          setLabel("Go err")
          return
        }
        const data = (await res.json()) as {
          usage?: Record<string, { percent?: number }>
        }
        const r = data.usage?.rolling?.percent ?? "?"
        const w = data.usage?.weekly?.percent ?? "?"
        const m = data.usage?.monthly?.percent ?? "?"
        setLabel(`Go ${r}%|${w}%|${m}%`)
      } catch {
        setLabel("Go err")
      }
    }

    void load()
    const timer = setInterval(() => void load(), 60_000)
    const stopOk = ctx.data.on("session.execution.succeeded", () => void load())
    const stopErr = ctx.data.on("session.execution.failed", () => void load())

    ctx.ui.slot({ append: "home.footer.status", render: () => <text>{label()}</text> })
    ctx.ui.slot({ append: "prompt.footer.status", render: () => <text>{label()}</text> })

    return () => {
      clearInterval(timer)
      stopOk()
      stopErr()
    }
  },
})
