// Zellij-style modal keys. keys.json sends "zellij-modes.<mode>" (ctrl-p -> pane, ...) to this mod: that is the only
// path that enters, switches or leaves a mode by its entry key. In a mode the mod holds the keyboard
// (handle.focus()), runs app commands on single keys and gives the keyboard back on every exit.
// It also draws the mode indicator (plain text, bottom right).
import { View, div } from "gpui-kit";
import { h_flex } from "gpui-base";
import { run, focused, theme, settings, nextCommand } from "herdr";

const DIRS = { h: "left", j: "down", k: "up", l: "right", left: "left", down: "down", up: "up", right: "right" };
const OPPOSITE = { left: "right", right: "left", up: "down", down: "up" };

// Result: "stay" keeps the mode (the mod takes the keyboard back, the command may have moved it),
// "exit" leaves and hands the keyboard back, "moved" leaves and hands it to the pane the command made or showed, "prompt" leaves without handing it back (the command opened a
// prompt or a confirm that holds the keyboard). A command that returns nothing is an unmapped key.
const MODES = {
  pane: (k) => {
    if (DIRS[k]) return run("pane.go", { direction: DIRS[k] }), "stay";
    if (k === "n" || k === "r") return run("pane.split", { direction: "right" }), "moved";
    if (k === "d") return run("pane.split", { direction: "down" }), "moved";
    if (k === "x") return run("pane.close"), "moved";
    if (k === "f") return run("pane.zoom"), "exit";
    if (k === "c") return run("pane.rename"), "prompt";
  },
  tab: (k) => {
    if (k === "h" || k === "k" || k === "left" || k === "up") return run("tab.prev"), "stay";
    if (k === "j" || k === "l" || k === "right" || k === "down") return run("tab.next"), "stay";
    if (/^[1-9]$/.test(k)) return run("tab.select", { index: Number(k) }), "moved";
    if (k === "n") return run("tab.new"), "moved";
    if (k === "x") return run("tab.close"), "prompt";
    if (k === "r") return run("tab.rename"), "prompt";
  },
  resize: (k, shift) => {
    const d = DIRS[k];
    if (!d) return;
    // zellij: lowercase grows the pane toward the direction, uppercase shrinks it from there. pane.resize moves
    // the nearest border, so shrinking moves that border the opposite way.
    return run("pane.resize", { direction: shift ? OPPOSITE[d] : d }), "stay";
  },
  move: (k) => {
    if (DIRS[k]) return run("pane.swap", { direction: DIRS[k] }), "stay";
  },
  session: (k) => {
    if (k === "n") return run("space.new"), "moved";
    if (k === "r") return run("space.rename"), "prompt";
    if (k === "x") return run("space.close"), "prompt";
    if (k === "h" || k === "k" || k === "left" || k === "up") return run("space.prev"), "stay";
    if (k === "j" || k === "l" || k === "right" || k === "down") return run("space.next"), "stay";
  },
  scroll: (k) => {
    const s = (a) => (run("terminal.scroll", a), "stay");
    if (k === "j" || k === "down") return s({ lines: 1 });
    if (k === "k" || k === "up") return s({ lines: -1 });
    if (k === "d") return s({ pages: 0.5 });
    if (k === "u") return s({ pages: -0.5 });
    if (k === "l" || k === "right" || k === "pagedown") return s({ pages: 1 });
    if (k === "h" || k === "left" || k === "pageup") return s({ pages: -1 });
    if (k === "g") return s({ to: "top" });
    if (k === "G") return s({ to: "bottom" });
  },
};
// Global keys sent as "zellij-modes.<name>" that are not modes: direction for pane.go, tab command at the edge.
const EDGE = { "go-left": ["left", "tab.prev"], "go-right": ["right", "tab.next"] };
// Held keys repeat: fine for "stay" actions, but a one-shot command (split, close, ...) runs once per press.
const LABEL = { normal: "NORMAL", pane: "-- PANE --", tab: "-- TAB --", resize: "-- RESIZE --", move: "-- MOVE --", session: "-- SPACE --", scroll: "-- SCROLL --" };

export default class Modes extends View {
  init(_props, cx) {
    this.handle = cx.focus_handle();
    this.mode = "normal";
    this.prev = null;
    this.watch = null;
    cx.spawn(async (cx) => {
      for (;;) {
        const c = await nextCommand();
        const m = String(c).split(/[.:]/).pop();
        if (EDGE[m]) this.goOrTab(...EDGE[m], cx);
        else if (MODES[m]) this.toggle(m, cx);
        else if (m === "normal") this.leave(cx, true);
        cx.notify();
      }
    });
  }

  // alt-h/l: the pane in that direction; at the tab's edge (pane.go moved nothing), the tab on that side.
  goOrTab(dir, tabCmd, cx) {
    const before = focused()?.pane;
    run("pane.go", { direction: dir });
    if (focused()?.pane !== before) return;
    // pane.go may land after the call returns: look again before treating it as the edge.
    cx.timer.after(60, () => { if (focused()?.pane === before) run(tabCmd); });
  }

  async close() {
    this.watch?.cancel();
    this.watch = null;
    this.mode = "normal";
    this.giveBack();
    this.handle.release();
  }

  // The one way the keyboard goes back to a terminal. Only acts if this mod still holds it.
  // onlyCurrent: after a command that made or showed another pane (new tab, split, tab.select), never fall back to
  // the pane the mode started in: focusing it would switch back to its tab.
  giveBack(onlyCurrent = false) {
    if (!this.handle.is_focused()) return;
    const target = focused()?.pane ?? (onlyCurrent ? null : this.prev);
    if (target) run("pane.focus", { pane: target });
  }

  toggle(m, cx) {
    // A stale mode (the keyboard went elsewhere without a re-render) is entered again, not left.
    if (this.mode === m && this.handle.is_focused()) return this.leave(cx, true);
    if (this.mode === "normal") this.prev = focused()?.pane ?? null;
    this.seen = false;
    this.mode = m;
    this.handle.focus();
    // If the keyboard never arrives (window not focused), do not sit in a mode that gets no keys.
    this.watch?.cancel();
    this.watch = cx.timer.after(1500, (cx) => {
      this.watch = null;
      if (this.mode !== "normal" && !this.handle.is_focused()) { this.mode = "normal"; cx.notify(); }
    });
  }

  // handBack: "exit" gives the keyboard back now, "moved" only after the command's new pane is focused,
  // anything else (a prompt or confirm now holds the keyboard) not at all.
  leave(cx, handBack) {
    this.mode = "normal";
    this.watch?.cancel();
    this.watch = null;
    if (!handBack) { this.prev = null; return; }
    // "moved": the pane the mode started in may be gone (closed) or in another tab: never target it.
    if (handBack !== "moved") this.giveBack();
    this.prev = null;
    // A command that moves focus (split, new tab) may land after this call: retry while the mod still holds the keyboard.
    for (const ms of [150, 400, 1000]) {
      cx.timer.after(ms, (cx) => {
        if (this.mode === "normal") this.giveBack(true);
        cx.notify();
      });
    }
  }

  key(e, cx) {
    this.seen = true;
    // The keyboard is ours but there is no mode (a late focus, a reset): give it back.
    if (this.mode === "normal") { this.giveBack(true); return; }
    const ks = e.keystroke;
    cx.stop_propagation();
    // Chords with ctrl/alt/cmd are never mode actions. Entry keys (ctrl-p, ...) arrive through keys.json.
    if (e.modifiers.control || e.modifiers.alt || e.modifiers.platform) { cx.notify(); return; }
    if (ks === "escape" || ks === "enter") {
      if (!e.is_held) this.leave(cx, true);
    } else {
      const shift = e.modifiers.shift;
      const raw = e.key_char && e.key_char.length === 1 ? e.key_char : e.key;
      const base = raw.length === 1 ? raw.toLowerCase() : raw;
      const r = MODES[this.mode](base === "g" && shift ? "G" : base, shift);
      if (r && (!e.is_held || r === "stay")) {
        if (r === "stay") this.handle.focus(); // the command may have moved the keyboard to another pane
        else this.leave(cx, r === "exit" || r === "moved" ? r : false);
      }
    }
    cx.notify();
  }

  render(cx) {
    const t = theme();
    // A global key (alt-j, a click) moved the keyboard elsewhere while a mode was on: the mode is over.
    if (this.handle.is_focused()) this.seen = true;
    else if (this.mode !== "normal" && this.seen) { this.mode = "normal"; this.prev = null; }
    const on = this.mode !== "normal";
    return h_flex().id("modes").track_focus(this.handle).on_key_down((e, cx) => this.key(e, cx))
      // A click on a pane takes the keyboard away without telling us: after any click, a mode that lost it ends.
      .on_window_mouse_up("left", (_e, cx) => {
        if (this.mode !== "normal" && !this.handle.is_focused()) { this.leave(cx, false); cx.notify(); }
      })
      .size_full().px(10).items_center().justify_end().bg(t.chrome).border_t(1).border_color(t.border)
      .child(div().text_size(12).font_family(settings().font_family).font_semibold()
        .text_color(on ? t.accent : t.dim)
        .child(LABEL[this.mode]));
  }
}
