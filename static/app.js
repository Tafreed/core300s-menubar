import { drawCharts } from "/static/charts.js";

const $ = (id) => document.getElementById(id);
const FAN = ["Off", "Sleep", "Speed 1", "Speed 2", "Speed 3"];
const MODES = { auto: "Auto mode", manual: "Manual mode", sleep: "Sleep mode" };
const AUTO = { default: "Default", efficient: "Efficient", quiet: "Quiet" };
const METHODS = { otp: "Authenticator app", email: "Email", backupCode: "Backup code" };
// Icon shape and label carry the level as well as the color.
const LEVEL_ICON = { 1: ["✓", "good"], 2: ["✓", "good"], 3: ["!", "warning"], 4: ["✕", "critical"] };

let range = "24h";
let lastHistory = null;
let lastPoll = null;
let latest = null;
let refreshing = false;

const time = (ts) => new Date(ts * 1000).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
const dateTime = (ts) =>
  new Date(ts * 1000).toLocaleString([], { month: "short", day: "numeric", hour: "numeric", minute: "2-digit" });
const or = (v, dash = "–") => v ?? dash;

function duration(seconds) {
  const m = Math.round(seconds / 60);
  if (m < 60) return `${m} min`;
  const h = Math.floor(m / 60);
  return h < 48 ? `${h} h ${m % 60} min` : `${Math.round(m / 60)} h`;
}

async function api(path, body) {
  const options = body && {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  };
  const response = await fetch(path, options);
  const text = await response.text();
  if (response.headers.get("Content-Type")?.startsWith("application/json")) {
    const data = JSON.parse(text);
    if (!response.ok) throw new Error(data.error);
    return data;
  }
  throw new Error(text || `Request failed (${response.status})`);
}

// --- status ---------------------------------------------------------------
function showStatus(s) {
  const signedIn = s.auth === "signed_in";
  $("demo").hidden = !s.demo;
  $("signin").hidden = signedIn;
  $("logout").hidden = !signedIn;
  $("dashboard").hidden = !signedIn || !s.device;
  if ($("dashboard").hidden) $("tooltip").hidden = true;
  $("problem").hidden = !s.error;
  $("problem").textContent = s.error ?? "";
  $("login-form").hidden = s.auth !== "signed_out";
  $("code-form").hidden = s.auth !== "two_factor";
  if (s.auth === "two_factor") showMethods(s.methods);

  $("name").textContent = s.device?.name ?? "Air purifier";
  latest = s;
  showAge();
  if (s.device) showReading(s.reading, s);
}

// Runs every second, so the page always says how old its numbers are.
function showAge() {
  if (!latest) return;
  const s = latest;
  const parts = [];
  if (s.device) parts.push(s.device.model, s.online ? "Online" : "Offline");
  if (s.reading) {
    const age = Math.max(0, Math.round(Date.now() / 1000 - s.reading.ts));
    parts.push(age < 120 ? `updated ${age} s ago` : `updated ${dateTime(s.reading.ts)}`);
  } else if (s.auth === "signed_in" && !s.error) parts.push("Reading the purifier…");
  if (s.live_used_up) parts.push("updating less often for now, to stay under VeSync's daily limit");
  $("subtitle").textContent = parts.join(" · ");
}

function showReading(r, s) {
  const stale = r && !s.online;
  $("pm25").textContent = or(r?.pm25);
  const icon = LEVEL_ICON[r?.aq_level];
  $("quality").replaceChildren();
  if (icon) {
    const mark = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    mark.setAttribute("width", 18);
    mark.setAttribute("height", 18);
    mark.setAttribute("aria-hidden", "true");
    const dot = document.createElementNS(mark.namespaceURI, "circle");
    for (const [k, v] of Object.entries({ cx: 9, cy: 9, r: 9, fill: `var(--${icon[1]})` })) dot.setAttribute(k, v);
    const glyph = document.createElementNS(mark.namespaceURI, "text");
    const ink = icon[1] === "warning" ? "#0b0b0b" : "#fff";
    for (const [k, v] of Object.entries({ x: 9, y: 13, "text-anchor": "middle", "font-size": 12, "font-weight": 700, fill: ink }))
      glyph.setAttribute(k, v);
    glyph.textContent = icon[0];
    mark.append(dot, glyph);
    $("quality").append(mark, r.aq_name);
  }
  $("pm-note").textContent = !r ? "" : stale ? "Last reading before it went offline."
    : r.is_on ? "Air quality as rated by the purifier." : "The purifier is off, so this may be out of date.";

  $("fan").textContent = r ? or(FAN[r.fan_step]) : "–";
  $("mode").textContent = !r ? "" : r.is_on ? (MODES[r.mode] ?? r.mode) : `${MODES[r.mode] ?? r.mode} when on`;

  const life = r?.filter_life;
  $("filter").textContent = life == null ? "–" : `${life}%`;
  $("meter").setAttribute("aria-valuenow", life ?? 0);
  $("meter").className = `meter ${life == null ? "" : life <= 5 ? "empty" : life <= 15 ? "low" : ""}`;
  $("meter-fill").setAttribute("width", `${life ?? 0}%`);
  $("filter-note").textContent = life == null ? "" : life <= 5 ? "✕ Replace the filter" : life <= 15 ? "! Order a filter soon" : "Remaining";

  const timer = r?.timer_end > Date.now() / 1000 ? `Off at ${time(r.timer_end)}` : "None";
  const settings = r && [
    ["Timer", timer],
    ["Display", r.display_on ? "On" : "Off"],
    ["Child lock", r.child_lock ? "On" : "Off"],
    ["Auto preference", AUTO[r.auto_preference] ?? or(r.auto_preference)],
    ...(s.device.firmware ? [["Firmware", s.device.firmware]] : []),
  ];
  $("settings").replaceChildren(...(settings ?? []).flatMap(([k, v]) => {
    const dt = document.createElement("dt");
    const dd = document.createElement("dd");
    dt.textContent = k;
    dd.textContent = v;
    return [dt, dd];
  }));
}

// --- history --------------------------------------------------------------
function showHistory(h) {
  lastHistory = h;
  if (!h) return;
  const s = h.summary;
  $("avg").textContent = or(s.pm25_avg);
  $("peak").textContent = or(s.pm25_peak?.value);
  $("peak-at").textContent = s.pm25_peak ? `µg/m³, ${dateTime(s.pm25_peak.ts)}` : "µg/m³";
  $("runtime").textContent = duration(s.on_seconds);
  $("recorded").textContent = `of ${duration(s.recorded_seconds)} recorded`;
  drawCharts(h, { pm: $("pm-chart"), fan: $("fan-chart"), tooltip: $("tooltip"), fanNames: FAN, dateTime });
  showLevels(s.levels);
  $("rows").replaceChildren(...h.points.filter((p) => p.fan_step !== null || p.pm25 !== null).reverse().map((p) => {
    const tr = document.createElement("tr");
    for (const v of [dateTime(p.t), or(p.pm25), or(p.pm25_max), or(FAN[p.fan_step])]) tr.insertCell().textContent = v;
    return tr;
  }));
}

function showLevels(levels) {
  const total = levels.reduce((sum, l) => sum + l.seconds, 0);
  $("levels").replaceChildren(...levels.map((l) => {
    const share = total ? (100 * l.seconds) / total : 0;
    const row = document.createElement("div");
    row.className = "level";
    const name = document.createElement("span");
    name.textContent = l.name;
    const bar = document.createElement("div");
    bar.className = "bar";
    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    svg.setAttribute("width", "100%");
    svg.setAttribute("height", 8);
    svg.setAttribute("aria-hidden", "true");
    const fill = document.createElementNS(svg.namespaceURI, "rect");
    for (const [k, v] of Object.entries({ width: `${share}%`, height: 8, rx: 4 })) fill.setAttribute(k, v);
    svg.append(fill);
    bar.append(svg);
    const amount = document.createElement("span");
    const percent = share > 0 && share < 1 ? "<1" : Math.round(share);
    amount.textContent = l.seconds ? `${percent}% · ${duration(l.seconds)}` : "0%";
    row.append(name, bar, amount);
    return row;
  }));
}

async function loadHistory(dim = true) {
  const wanted = range;
  if (dim) $("history").classList.add("loading");
  try {
    const h = await api(`/api/history?range=${wanted}`);
    if (wanted === range) showHistory(h);
  } finally {
    if (wanted === range) $("history").classList.remove("loading");
  }
}

async function refresh(status) {
  if (refreshing && !status) return;
  refreshing = true;
  try {
    const s = status ?? await api("/api/status");
    showStatus(s);
    // History only grows when a new reading arrives.
    // Hold it while someone is reading a chart, so the tooltip isn't pulled away.
    if (s.device && (!lastHistory || (s.reading?.ts !== lastPoll && $("tooltip").hidden))) {
      lastPoll = s.reading?.ts;
      await loadHistory(false);
    }
  } catch {
    $("problem").hidden = false;
    $("problem").textContent = "The dashboard server isn't responding. Is run.sh still running?";
  } finally {
    refreshing = false;
  }
}

// --- sign-in --------------------------------------------------------------
function showMethods(methods) {
  if ($("method").options.length === methods.length) return;
  $("method").replaceChildren(...methods.map((m) => new Option(METHODS[m] ?? m, m)));
  $("send-code").hidden = $("method").value !== "email";
}

async function step(button, path, body, done = "") {
  button.disabled = true;
  $("signin-message").textContent = "";
  try {
    const s = await api(path, body);
    $("signin-message").textContent = done;
    lastHistory = null;
    await refresh(s);
  } catch (error) {
    $("signin-message").textContent = error.message;
    await refresh();
  } finally {
    button.disabled = false;
  }
}

$("login-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const body = { email: $("email").value, password: $("password").value };
  $("password").value = "";
  await step(e.submitter, "/api/login", body);
});
$("code-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const body = { code: $("code").value, method: $("method").value };
  $("code").value = "";
  await step(e.submitter, "/api/two-factor", body);
});
$("method").addEventListener("change", () => { $("send-code").hidden = $("method").value !== "email"; });
$("send-code").addEventListener("click", (e) => step(e.target, "/api/two-factor/email", {}, "Code sent. Check your email."));
$("restart").addEventListener("click", (e) => step(e.target, "/api/logout", {}));
$("logout").addEventListener("click", (e) => step(e.target, "/api/logout", {}));

function setRange(value) {
  range = value;
  for (const b of $("ranges").children) b.setAttribute("aria-pressed", b.dataset.range === range);
}
$("ranges").addEventListener("click", (e) => {
  if (!e.target.dataset.range) return;
  setRange(e.target.dataset.range);
  loadHistory().catch(() => refresh());
});
let resizing;
addEventListener("resize", () => {
  clearTimeout(resizing);
  resizing = setTimeout(() => showHistory(lastHistory), 100);
});

setRange(range);
refresh();
// Asking for the status is what keeps the server on its fast pace, so stop when hidden.
setInterval(() => { if (!document.hidden) refresh(); }, 2_000);
setInterval(showAge, 1_000);
document.addEventListener("visibilitychange", () => { if (!document.hidden) refresh(); });
