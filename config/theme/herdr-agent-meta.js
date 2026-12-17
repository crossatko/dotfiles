// Second row of an agent in the shell layout's Agents panel (own code, inserted into the shell-sheet-side copy by theme.py).
// Data comes only from the terminal's labels: ctx (percent), ctxtok (tokens), ctxwin (window) are set by
// config/herdr/claude-ctx.sh (pi sets ctx only). A missing value is left out.
// Also the rows of orchestrated helper terminals (helperRow) and of Claude Code's own subagents (subagentRows, from the
// subagents label that config/herdr/claude-subagents.sh sets).
// The machine an address belongs to: "box/t1sx" -> "box", a local "t1" -> "".
const machineOf = addr => String(addr).includes("/") ? String(addr).split("/")[0] : "";
// A stable accent per machine name (hash into a few ANSI colours; no red or yellow, those mean working and needs-you).
const machineInk = (t, name) => {
  if (!name) return t.muted;
  let h = 0;
  for (const c of name) h = (h * 31 + c.charCodeAt(0)) >>> 0;
  return t[["ansi4", "ansi5", "ansi6", "ansi2", "ansi12", "ansi13"][h % 6]] ?? t.accent;
};
const fmtTokens = n => n >= 1e6 ? `${(n / 1e6).toFixed(1).replace(/\.0$/, "")}M` : n >= 1000 ? `${Math.round(n / 1000)}k` : String(n);

function agentMeta(t, a, k, dim, opts = {}) {
  const l = k?.labels ?? {};
  const pct = Number(l.ctx);
  const tok = Number(l.ctxtok);
  const rest = opts.lead || "";   // a helper's activity text
  const ink = dim ? t.dim : t.muted;
  const hot = !dim && pct >= 85;
  const win = Number(l.ctxwin);   // the context window size, when claude-ctx.sh knew it
  const mname = opts.machine ?? null;   // set only when it is worth saying (agents on 2+ machines)
  const row = h_flex().h(18).w_full().min_w(0).items_center().gap(8).text_color(ink);
  const hasCtx = l.ctx !== undefined && l.ctx !== "" && Number.isFinite(pct);
  if (mname) {
    const ink2 = machineInk(t, mname === "local" ? "" : mname);
    row.child(h_flex().flex_none().items_center().gap(5)
      .child(div().size(6).rounded_full().flex_none().bg(dim ? t.dim : ink2))
      .child(div().text_color(dim ? t.dim : ink2).child(mname)));
  }
  // The text takes the middle; the context group sits at the right edge with fixed widths, so bars line up across rows.
  if (rest || hasCtx) row.child(div().flex_1().min_w(0).truncate().child(rest));
  if (hasCtx) {
    const fill = Math.max(1, Math.min(100, pct)) * 0.46;
    const bar = hot ? t.blocked : ink;
    const used = Number.isFinite(tok) && tok > 0 ? fmtTokens(tok) + (win > 0 ? `/${fmtTokens(win)}` : "") : "";
    row.child(h_flex().flex_none().items_center().gap(6).text_color(hot ? t.blocked : ink)
      .child(div().w(46).h(6).flex_none().bg(bar + "40").child(div().w(fill).h(6).bg(bar)))
      .child(div().w(30).flex_none().text_right().child(`${Math.round(pct)}%`))
      .child(div().w(70).flex_none().text_right().child(used)));
  }
  return hasCtx || rest || mname ? row : null;   // null: the row stays one line
}

// What the helper terminal says it is doing: its status report text, as the app hands it over.
const helperSaid = k => { const r = k?.report ?? k?.status; const m = typeof r === "string" ? null : r?.msg; return typeof m === "string" ? m : ""; };

const helperSince = new Map();   // address -> { status, at, seen }
let helperPrune = 0;

// Tree line cell of a helper row: the vertical line runs the whole row, a branch ends at the row's middle.
function helperLine(t, line, h) {
  const cell = div().w(9).h(h).mr(4).flex_none().relative();
  if (line === "│") return cell.border_l(1.5).border_color(t.input);
  if (line === "└") return cell.child(div().absolute().top(0).left(0).w(9).h(h / 2 + 1).border_l(1.5).border_b(1.5).border_color(t.input));
  if (line === "├") return cell.border_l(1.5).border_color(t.input)
    .child(div().absolute().top(h / 2 - 0.75).left(0).w(9).h(1.5).bg(t.input));
  return cell;
}

// An orchestrated helper terminal under its agent. Name and ticket (the tab it lives in), the activity or a
// two-line form with the context group when there is something to say; done and idle ones are grey, a
// helper that needs you has a red tint. Click focuses it (or peeks it when it has no pane).
function helperRow(t, parent, { terminal: k, status, lines }, shown, listed, byPriority) {
  const dim = (status === "done" || status === "idle") && k.address !== shown;
  const name = k.name || k.template || k.program?.name || k.address;
  const tab = String(k.labels?.where ?? "").split(" / ").slice(1).join(" / ");
  const num = /\d+/.exec(name)?.[0];
  const ticket = /^\d*$/.test(tab) ? "" : (num && tab.startsWith(`#${num} `) ? tab.slice(num.length + 2) : tab);   // a bare tab number says nothing
  const meta = agentMeta(t, {}, k, dim, { lead: helperSaid(k), machine: machineOf(k.address) !== machineOf(parent) ? machineOf(k.address) || "local" : null });
  const h = meta ? 46 : 30;
  // The app gives no state-change time for a terminal: count from when this panel first saw the status.
  const seen = helperSince.get(k.address);
  const stamp = Date.now();
  helperSince.set(k.address, { status, at: seen?.status === status ? seen.at : stamp, seen: stamp });
  if (stamp - helperPrune > 30000) {   // forget terminals that have not been drawn for a minute
    helperPrune = stamp;
    for (const [addr, v] of helperSince) if (stamp - v.seen > 60000) helperSince.delete(addr);
  }
  const since = helperSince.get(k.address).at;
  const pic = appIcon(k.program, 14, t, dim);
  const ink = k.address === shown || status === "working" || status === "blocked" ? t.foreground : dim ? t.dim : t.muted;
  const focus = () => run(listed.has(k.address) ? "pane.focus" : "terminal.peek", { terminal: k.address });
  const row = h_flex().id(`helper-${parent}-${k.address}`).h(h).pl(28).pr(8).rounded(0).flex_none().items_center()
    .when(k.address === shown, el => el.bg(t.selected))
    .when(status === "blocked" && k.address !== shown, el => el.bg(t.blocked + "1a"))
    .hover(s => s.bg(t.hover)).cursor_pointer()
    .tooltip([name, k.title, tab].filter(Boolean).join(" · "))
    .on_click(focus)
    .children(lines.map(line => helperLine(t, line, h)))
    .child(v_flex().flex_1().min_w(0).justify_center().gap(3)
      .child(h_flex().w_full().min_w(0).items_center().gap(8)
        .when(Boolean(pic), el => el.child(pic))
        .child(div().min_w(0).truncate().text_color(ink).child(name))
        .child(div().flex_1().min_w(0).truncate().text_color(t.dim).child(ticket ? `· ${ticket}` : ""))
        .child(div().flex_none().text_size(11.5).text_color(t.dim).child(age(Date.now() - since)))
        .child(mark(t, status, byPriority)))
      .when(Boolean(meta), el => el.child(h_flex().w_full().min_w(0).pl(22).child(meta))));
  // A helper that is a Claude agent can have subagents of its own (its subagents label).
  const subs = subagentRows(t, { address: k.address, space_name: name }, k, Date.now(), focus);
  return subs.length ? v_flex().flex_none().child(row).children(subs) : row;
}

// Claude Code's in-process subagents of one agent: "id~description~model~start epoch;... (the model is not shown)" from the subagents label of its
// terminal. They have no terminal of their own, so a click focuses the agent's pane. A dim dot marks them apart from helpers.
function subagentRows(t, a, k, now, focus) {
  const raw = String(k?.labels?.subagents ?? "");
  if (!raw) return [];
  return raw.split(";").map(item => item.split("~")).filter(p => p.length >= 4 && p[1] && now - Number(p[3]) * 1000 < 6 * 3600e3).map(([id, desc, , start]) => {
    const secs = Number(start);
    return h_flex().id(`subagent-${a.address}-${id}`).h(26).pl(41).pr(8).gap(8).rounded(0).flex_none().items_center()
      .hover(s => s.bg(t.hover)).cursor_pointer()
      .tooltip(`Subagent of ${a.space_name}: ${desc}`)
      .on_click(focus)
      .child(h_flex().w(14).flex_none().justify_center().child(div().size(4).rounded_full().bg(t.dim)))
      .child(div().flex_1().min_w(0).truncate().text_color(t.muted).child(desc))
      .when(Number.isFinite(secs) && secs > 0, el => el.child(div().flex_none().text_size(11.5).text_color(t.dim).child(age(now - secs * 1000))))
      .child(div().w(14).flex_none());
  });
}
