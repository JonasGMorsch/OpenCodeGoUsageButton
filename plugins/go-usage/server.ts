import { Plugin } from "@opencode/plugin"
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

async function fetchUsage(signal?: AbortSignal) {
  const key = (process.env.OPENCODE_GO_API_KEY ?? "").trim() || storedKey()
  if (!key) return { ok: false as const, error: "MISSING_KEY" }
  try {
    const res = await fetch("https://opencode.ai/zen/go/v1/usage", {
      headers: { Authorization: `Bearer ${key}` },
      signal,
    })
    const text = await res.text()
    if (!res.ok) return { ok: false as const, error: `HTTP_${res.status}` }
    const data = JSON.parse(text) as {
      usage?: Record<string, { status?: string; percent?: number; resetsAt?: string }>
    }
    const u = data.usage ?? {}
    const rolling = u.rolling?.percent ?? -1
    const weekly = u.weekly?.percent ?? -1
    const monthly = u.monthly?.percent ?? -1
    return {
      ok: true as const,
      label: `Go ${rolling}%|${weekly}%|${monthly}%`,
      rolling,
      weekly,
      monthly,
      rollingResetsAt: u.rolling?.resetsAt ?? "",
      weeklyResetsAt: u.weekly?.resetsAt ?? "",
      monthlyResetsAt: u.monthly?.resetsAt ?? "",
    }
  } catch (e) {
    return { ok: false as const, error: `FETCH_ERROR: ${String(e).slice(0, 200)}` }
  }
}

export default Plugin.define({
  id: "go-usage",
  async setup(ctx) {
    await ctx.tool.transform((editor) => {
      editor.add({
        name: "usage",
        description:
          "Show OpenCode Go quota (rolling 5h / weekly / monthly). Reads OPENCODE_GO_API_KEY from env, never prints it.",
        input: {
          type: "object",
          properties: {},
          required: [],
          additionalProperties: false,
        },
        options: { namespace: "go", codemode: true },
        execute: async (_input, context) => {
          const r = await fetchUsage(context.signal)
          if (!r.ok) {
            return {
              content:
                r.error === "MISSING_KEY"
                  ? "MISSING_KEY: stored opencode-go login not found and OPENCODE_GO_API_KEY is empty."
                  : r.error ?? "ERROR",
            }
          }
          return {
            content: [
              `rolling: ${r.rolling}% resetsAt=${r.rollingResetsAt}`,
              `weekly: ${r.weekly}% resetsAt=${r.weeklyResetsAt}`,
              `monthly: ${r.monthly}% resetsAt=${r.monthlyResetsAt}`,
            ].join("\n"),
          }
        },
      })
    })
  },
})
