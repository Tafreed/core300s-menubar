// Two charts on one time axis, with a shared crosshair.
const NS = "http://www.w3.org/2000/svg";
const PAD = { left: 56, right: 12, top: 12, bottom: 26 };
const WHO_24H = 15; // WHO 2021 guideline for the 24-hour average, µg/m³

function el(name, attrs = {}, text) {
  const node = document.createElementNS(NS, name);
  for (const [k, v] of Object.entries(attrs)) node.setAttribute(k, v);
  if (text !== undefined) node.textContent = text;
  return node;
}

function niceStep(max) {
  const raw = max / 4;
  const power = 10 ** Math.floor(Math.log10(raw));
  return Math.max(1, [1, 2, 5, 10].find((m) => m * power >= raw) * power);
}

function timeTicks(h, count) {
  const span = h.end - h.start;
  const steps = [600, 1200, 3600, 3 * 3600, 6 * 3600, 12 * 3600, 86400, 2 * 86400, 5 * 86400, 10 * 86400];
  const step = steps.find((s) => span / s <= count) ?? steps.at(-1);
  const ticks = [];
  // Line ticks up with local midnight, and stay there across clock changes.
  const day = new Date(h.start * 1000);
  day.setHours(0, 0, 0, 0);
  for (let i = 0; ; i++) {
    const at = new Date(day);
    if (step >= 86400) at.setDate(at.getDate() + (i * step) / 86400);
    else at.setSeconds(i * step);
    const t = at / 1000;
    if (t > h.end) break;
    if (t >= h.start) ticks.push(t);
  }
  const format = step >= 86400 ? { month: "short", day: "numeric" }
    : span > 2 * 86400 ? { weekday: "short", hour: "numeric" }
    : step < 3600 ? { hour: "numeric", minute: "2-digit" } : { hour: "numeric" };
  return ticks.map((t) => [t, new Date(t * 1000).toLocaleString([], format)]);
}

// Split into runs of consecutive points that have a value.
function runs(points, key) {
  const out = [[]];
  for (const p of points) {
    if (p[key] === null) out.push([]);
    else out.at(-1).push(p);
  }
  return out.filter((r) => r.length);
}

function frame(box, h, height, yMax, yTicks, label) {
  const width = Math.max(280, box.clientWidth);
  const x = (t) => PAD.left + ((t - h.start) / (h.end - h.start)) * (width - PAD.left - PAD.right);
  const y = (v) => height - PAD.bottom - (v / yMax) * (height - PAD.top - PAD.bottom);
  const svg = el("svg", { height, viewBox: `0 0 ${width} ${height}`, role: "img", tabindex: 0, "aria-label": label });
  for (const [v, text] of yTicks) {
    svg.append(
      el("line", { class: v ? "grid" : "base", x1: PAD.left, x2: width - PAD.right, y1: y(v), y2: y(v) }),
      el("text", { x: PAD.left - 8, y: y(v) + 4, "text-anchor": "end" }, text),
    );
  }
  for (const [t, text] of timeTicks(h, width / 95)) {
    const at = x(t);
    const anchor = at > width - 40 ? "end" : at < PAD.left + 20 ? "start" : "middle";
    svg.append(el("text", { x: at, y: height - 6, "text-anchor": anchor }, text));
  }
  return { svg, x, y, width, height };
}

export function drawCharts(h, { pm, fan, tooltip, fanNames, dateTime }) {
  tooltip.hidden = true;
  if (!h.points.some((p) => p.fan_step !== null || p.pm25 !== null)) {
    for (const box of [pm, fan]) {
      const p = document.createElement("p");
      p.className = "empty-chart";
      p.textContent = "Nothing recorded in this range yet.";
      box.replaceChildren(p);
    }
    return;
  }

  // PM2.5: averages per bucket; the highest reading is in the tooltip and table.
  const top = Math.max(20, ...h.points.map((p) => p.pm25 ?? 0));
  const step = niceStep(top);
  const yMax = Math.ceil(top / step) * step;
  const yTicks = [];
  for (let v = 0; v <= yMax; v += step) yTicks.push([v, String(v)]);
  const a = frame(pm, h, 240, yMax, yTicks, "PM2.5 over time. Arrow keys step through readings.");
  const limit = a.y(WHO_24H);
  a.svg.append(el("line", { class: "limit", x1: PAD.left, x2: a.width - PAD.right, y1: limit, y2: limit }));
  for (const run of runs(h.points, "pm25")) {
    const line = run.map((p) => `${a.x(p.t)},${a.y(p.pm25)}`);
    if (run.length === 1) {
      a.svg.append(el("circle", { class: "dot", cx: a.x(run[0].t), cy: a.y(run[0].pm25), r: 4 }));
      continue;
    }
    a.svg.append(
      el("path", { class: "area", d: `M${a.x(run[0].t)},${a.y(0)}L${line.join("L")}L${a.x(run.at(-1).t)},${a.y(0)}Z` }),
      el("path", { class: "line", d: `M${line.join("L")}` }),
    );
  }

  // Fan: held level per bucket, drawn as steps.
  const b = frame(fan, h, 170, 4, fanNames.map((n, i) => [i, n]), "Fan speed over time. Arrow keys step through readings.");
  for (const run of runs(h.points, "fan_step")) {
    let d = "";
    for (const p of run) d += `${d ? "L" : "M"}${b.x(p.t)},${b.y(p.fan_step)}H${b.x(Math.min(p.t + h.bucket, h.end))}`;
    b.svg.append(el("path", { class: "line", d }));
  }

  const marks = [a, b].map((c) => {
    const cross = el("line", { class: "cross", y1: PAD.top, y2: c.height - PAD.bottom, visibility: "hidden" });
    const dot = el("circle", { class: "dot", r: 5, visibility: "hidden" });
    c.svg.append(cross, dot);
    return { ...c, cross, dot };
  });
  let index = h.points.length - 1;

  function show(i, clientX, clientY) {
    index = Math.max(0, Math.min(h.points.length - 1, i));
    const p = h.points[index];
    marks.forEach((m, k) => {
      const value = k ? p.fan_step : p.pm25;
      m.cross.setAttribute("x1", m.x(p.t));
      m.cross.setAttribute("x2", m.x(p.t));
      m.cross.setAttribute("visibility", "visible");
      m.dot.setAttribute("visibility", value === null ? "hidden" : "visible");
      if (value !== null) {
        m.dot.setAttribute("cx", m.x(p.t));
        m.dot.setAttribute("cy", m.y(value));
      }
    });
    const lines = [["", dateTime(p.t)]];
    if (p.pm25 !== null) lines.push([p.pm25, " µg/m³ average"], [p.pm25_max, " µg/m³ highest"], [WHO_24H, " WHO 24-hour guideline"]);
    if (p.fan_step !== null) lines.push([fanNames[p.fan_step], " fan"]);
    if (lines.length === 1) lines.push(["", "Nothing recorded"]);
    tooltip.replaceChildren(...lines.map(([value, name]) => {
      const row = document.createElement("div");
      const strong = document.createElement("b");
      strong.textContent = value;
      row.append(strong, name);
      return row;
    }));
    tooltip.hidden = false;
    const size = tooltip.getBoundingClientRect();
    const left = clientX + 14 + size.width > innerWidth ? clientX - size.width - 14 : clientX + 14;
    const above = Math.min(clientY + 14, innerHeight - size.height - 8);
    tooltip.style.transform = `translate(${Math.max(4, left)}px, ${Math.max(4, above)}px)`;
  }
  function hide() {
    tooltip.hidden = true;
    for (const m of marks) for (const n of [m.cross, m.dot]) n.setAttribute("visibility", "hidden");
  }

  marks.forEach((m) => {
    const atPoint = (i) => {
      const rect = m.svg.getBoundingClientRect();
      const t = h.points[Math.max(0, Math.min(h.points.length - 1, i))].t;
      show(i, rect.left + (m.x(t) * rect.width) / m.width, rect.top + 20);
    };
    m.svg.addEventListener("pointermove", (e) => {
      const rect = m.svg.getBoundingClientRect();
      const px = ((e.clientX - rect.left) * m.width) / rect.width;
      const t = h.start + ((px - PAD.left) / (m.width - PAD.left - PAD.right)) * (h.end - h.start);
      show(Math.round((t - h.start) / h.bucket), e.clientX, e.clientY);
    });
    m.svg.addEventListener("pointerleave", hide);
    m.svg.addEventListener("blur", hide);
    m.svg.addEventListener("focus", () => { if (m.svg.matches(":focus-visible")) atPoint(index); });
    m.svg.addEventListener("keydown", (e) => {
      const move = { ArrowLeft: -1, ArrowRight: 1 }[e.key];
      if (!move) return;
      e.preventDefault();
      atPoint(index + move);
    });
  });
  for (const [box, c] of [[pm, a], [fan, b]]) {
    const focused = box.contains(document.activeElement);
    box.replaceChildren(c.svg);
    if (focused) c.svg.focus(); // a redraw must not drop keyboard users out of the chart
  }
}
