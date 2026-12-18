// OpenCode Go usage pill (Psychoscript window half, contract 1.15).
// Header pill `Usage: N%` (5-hour rolling window) + detail dialog with the
// 5-hour / weekly / monthly bars. The Go key is read from the local server's
// credential store (never logged, never printed) and used only to call the
// usage endpoint. Refresh: every 5 min + after each prompt run + Refresh button.
// Startup failures retry briefly (sidecar can still be booting) before showing err.
const plugin = require("@opencode/plugin");
const ui = require("@opencode/ui");

const USAGE_URL = "https://opencode.ai/zen/go/v1/usage";
const REFRESH_SECONDS = 300;
const MIN_REFRESH_GAP_MS = 120000;
// At app start the sidecar can still be booting: retry transient failures
// briefly before surfacing `err` (seconds, same unit as task.delay).
const STARTUP_RETRY_DELAYS = [1, 2, 3, 5, 8];

function pct(v) {
  if (v === undefined || v === null) return -1;
  const n = typeof v === "number" ? v : Number(v);
  return isFinite(n) ? Math.max(0, Math.min(100, Math.round(n))) : -1;
}

function ms(v) {
  if (v === undefined || v === null || v === "") return 0;
  if (typeof v === "number") return v < 1e12 ? v * 1000 : v;
  const t = Date.parse(v);
  return isFinite(t) ? t : 0;
}

function pad2(n) {
  return n < 10 ? "0" + n : "" + n;
}

// "Resets on 19:40" (today), "Resets on 20/12 at 21:00" (this year),
// "Resets on 20/12/2027 at 21:00" (another year). 24-hour local time.
function fmtReset(t) {
  if (!t) return "Resets: -";
  const d = new Date(t);
  if (isNaN(d.getTime())) return "Resets: -";
  const now = new Date();
  const hm = pad2(d.getHours()) + ":" + pad2(d.getMinutes());
  const sameDay =
    d.getFullYear() === now.getFullYear() &&
    d.getMonth() === now.getMonth() &&
    d.getDate() === now.getDate();
  if (sameDay) return "Resets on " + hm;
  const dm = pad2(d.getDate()) + "/" + pad2(d.getMonth() + 1);
  if (d.getFullYear() === now.getFullYear()) return "Resets on " + dm + " at " + hm;
  return "Resets on " + dm + "/" + d.getFullYear() + " at " + hm;
}

// Monthly pace: the monthly window is ~30 days ending at monthlyResetsAt.
// Project the current monthly percent across the whole window.
function monthProjected(state) {
  if (state.monthly < 0 || !state.monthlyResetsAt) return -1;
  const span = 30 * 24 * 60 * 60 * 1000;
  const left = state.monthlyResetsAt - Date.now();
  if (left <= 0) return state.monthly;
  const elapsed = span - left;
  if (elapsed <= 0) return state.monthly;
  const frac = Math.max(0.05, Math.min(1, elapsed / span));
  return Math.round(state.monthly / frac);
}

function paceText(state) {
  const proj = monthProjected(state);
  if (proj < 0) return "";
  if (proj > 100) {
    return "At this pace, you will exceed the quota before reset (month heading to ~" + proj + "%).";
  }
  return "At this pace, you will stay within the quota (month ending at ~" + proj + "%).";
}

function barColor(p) {
  if (p > 75) return "status-danger";
  if (p >= 50) return "status-warning";
  return "status-success";
}

module.exports = plugin.defineWindow((ctx) => {
  const Server = ctx.GetService("Server");
  const Http = ctx.GetService("Http");
  const Dialog = ctx.GetService("Dialog");
  const Models = ctx.GetService("Models");
  const changed = ctx.CreateSignal();

  const state = {
    rolling: -1,
    weekly: -1,
    monthly: -1,
    rollingLimited: false,
    weeklyLimited: false,
    monthlyLimited: false,
    rollingResetsAt: 0,
    weeklyResetsAt: 0,
    monthlyResetsAt: 0,
    error: "",
    lastOk: 0,
    busy: false,
  };

  function label() {
    if (state.error) return "Usage: err";
    if (state.rolling >= 0) return "Usage: " + state.rolling + "%";
    return "Usage: ...";
  }

  function detailText() {
    if (state.rolling < 0) return state.error || "OpenCode Go usage";
    return state.rolling + "% 5h . " + state.weekly + "% wk . " + state.monthly + "% mo";
  }

  async function credentialKey() {
    const res = await Server.RequestAsync("GET", "/api/credential");
    if (!res || !res.ok) return "";
    const body = res.json;
    const list = body && Array.isArray(body.data) ? body.data : [];
    for (let i = 0; i < list.length; i++) {
      const c = list[i];
      if (!c || c.integrationID !== "opencode-go" || !c.active) continue;
      const v = c.value || {};
      if (v.type === "key" && typeof v.key === "string" && v.key) return v.key;
      if (v.type === "oauth" && typeof v.access === "string" && v.access) return v.access;
    }
    return "";
  }

  function publish() {
    try {
      if (Models && typeof Models.SetGoUsage === "function" && state.rolling >= 0) {
        Models.SetGoUsage({
          rolling: { percent: state.rolling, limited: state.rollingLimited, resetsAt: state.rollingResetsAt },
          weekly: { percent: state.weekly, limited: state.weeklyLimited, resetsAt: state.weeklyResetsAt },
          monthly: { percent: state.monthly, limited: state.monthlyLimited, resetsAt: state.monthlyResetsAt },
        });
      }
    } catch (e) {}
  }

  let retryTimer = null;
  let retryAttempt = 0;

  function clearRetry() {
    if (retryTimer) {
      try {
        task.cancel(retryTimer);
      } catch (e) {}
      retryTimer = null;
    }
  }

  function scheduleRetry() {
    const delay = STARTUP_RETRY_DELAYS[retryAttempt];
    if (delay === undefined) return false;
    retryAttempt++;
    clearRetry();
    retryTimer = task.delay(delay, () => {
      retryTimer = null;
      task.spawn(() => refresh(true));
    });
    return true;
  }

  function fail(msg) {
    const text = msg || "error";
    // Startup races the sidecar, so retry first without flashing `err`.
    // After a previous success keep showing the error while retrying.
    if (scheduleRetry()) {
      if (state.lastOk) {
        state.error = text;
        changed.Fire();
      }
      return;
    }
    state.error = text;
    changed.Fire();
  }

  async function refresh(force) {
    const now = Date.now();
    if (state.busy) return;
    if (!force && state.lastOk && now - state.lastOk < MIN_REFRESH_GAP_MS) return;
    clearRetry();
    state.busy = true;
    changed.Fire();
    try {
      const key = await credentialKey();
      if (!key) {
        fail("MISSING_KEY");
        return;
      }
      const res = await Http.FetchAsync({
        url: USAGE_URL,
        headers: {
          Authorization: "Bearer " + key,
          Accept: "application/json",
          // opencode.ai answers 403 to non-browser user agents.
          "User-Agent":
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
        },
        timeout: 20,
      });
      if (!res || !res.ok) {
        fail("HTTP_" + (res ? res.status : 0));
        return;
      }
      let data = res.json;
      if (!data) {
        try {
          data = JSON.parse(res.text || "{}");
        } catch (e) {
          data = null;
        }
      }
      const u = data && data.usage;
      if (!u) {
        fail("BAD_RESPONSE");
        return;
      }
      const r = u.rolling || {};
      const w = u.weekly || {};
      const m = u.monthly || {};
      state.rolling = pct(r.percent);
      state.weekly = pct(w.percent);
      state.monthly = pct(m.percent);
      state.rollingLimited = r.status === "rate-limited";
      state.weeklyLimited = w.status === "rate-limited";
      state.monthlyLimited = m.status === "rate-limited";
      state.rollingResetsAt = ms(r.resetsAt);
      state.weeklyResetsAt = ms(w.resetsAt);
      state.monthlyResetsAt = ms(m.resetsAt);
      state.error = "";
      retryAttempt = 0;
      state.lastOk = Date.now();
      publish();
      changed.Fire();
    } catch (e) {
      fail(e && e.message ? String(e.message).slice(0, 160) : String(e).slice(0, 160));
    } finally {
      state.busy = false;
      changed.Fire();
    }
  }

  let timer = null;
  function tick() {
    timer = task.delay(REFRESH_SECONDS, () => {
      task.spawn(() => refresh(false));
      tick();
    });
  }

  ctx.Disposing.Connect(() => {
    clearRetry();
    if (timer) {
      try {
        task.cancel(timer);
      } catch (e) {}
      timer = null;
    }
    try {
      Models.SetGoUsage(null);
    } catch (e) {}
  });

  Server.OnEvent("session.execution.succeeded").Connect(() => {
    task.spawn(() => refresh(false));
  });
  Server.OnEvent("session.execution.failed").Connect(() => {
    task.spawn(() => refresh(false));
  });

  function row(name, percent, resetsAt) {
    const p = percent >= 0 ? percent : 0;
    return ui.col({ gap: 4, w: "full" }, [
      ui.row({ justify: "between", align: "center", w: "full" }, [
        ui.text(name, { size: 13, color: "text-base" }),
        ui.text(percent >= 0 ? percent + "%" : "-", { size: 13, color: "text-base", tabular: true }),
      ]),
      ui.row({ h: 6, w: "full", fill: "surface-3", radius: 3, clip: 3 }, [
        ui.box({ h: 6, w: `${p}%`, fill: barColor(percent), radius: 3 }),
      ]),
      ui.text(fmtReset(resetsAt), { size: 12, color: "text-base" }),
    ]);
  }

  ctx.AddSlot({
    id: "pill",
    at: "session.header",
    order: 10,
    render: (view) => {
      return view.Memo("pill", changed.Version(), () =>
        ui.tooltip({}, [
          ui.pill({
            text: label(),
            onPress: view.Handler(() => {
              Dialog.Open("detail");
              task.spawn(() => refresh(false));
            }),
          }),
          ui.text(detailText()),
        ])
      );
    },
  });

  ctx.AddDialog({
    id: "detail",
    title: "OpenCode Go usage",
    size: "normal",
    render: (view) => {
      return view.Memo("detail", changed.Version(), () => {
        const content = [
          row("5h", state.rolling, state.rollingResetsAt),
          row("Week", state.weekly, state.weeklyResetsAt),
          row("Month", state.monthly, state.monthlyResetsAt),
        ];
        const pace = paceText(state);
        if (pace) content.push(ui.text(pace, { size: 13, color: "text-base", wrap: true }));
        content.push(ui.text("Aggregate limits, no per-model breakdown.", { size: 12, color: "text-base" }));
        if (state.error) {
          content.push(ui.text("Error: " + state.error, { size: 12, color: "status-danger" }));
        }
        return ui.col({ gap: 14, pad: 16, w: "full", align: "center" }, [
          ui.col({ gap: 12, w: "full", maxW: 420 }, content),
          ui.row({ justify: "center", gap: 8, w: "full" }, [
            ui.button({
              text: "Refresh",
              size: "small",
              loading: state.busy,
              onPress: view.Handler(() => refresh(true)),
            }),
            ui.button({
              text: "Close",
              variant: "contrast",
              size: "small",
              onPress: view.Handler(() => Dialog.Close()),
            }),
          ]),
        ]);
      });
    },
  });

  ctx.AddCommand({
    id: "show",
    title: "Show Go usage",
    description: "OpenCode Go allowance: 5-hour, weekly and monthly windows",
    keywords: "go usage quota limits",
    group: "Go",
    run: () => {
      Dialog.Open("detail");
      task.spawn(() => refresh(false));
    },
  });

  task.spawn(() => refresh(true));
  tick();
});
