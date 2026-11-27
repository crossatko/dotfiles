pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// Values of the shell's own glass (no Settings UI: glass.json or `qs ipc call glasstune set <key> <value>`): lens, light,
// material and the shell-only options. GlassLens, GlassEdge, RimLight and the glass lettering read them through
// `effective` / `effectiveTint`. Nothing is sent to the compositor.
//   qs ipc call glasstune set <key> <value> | get <key> | reset <key|all> | reload | dump
//
// Per colour mode: glass.json's top-level keys are the dark values, its "light" object the light ones. This page edits
// the ACTIVE mode's set (Theme.mode); a mode switch saves any pending edit to the mode it was made in and loads the
// other set. tint_from_bg (tintFromBg): the tint keeps its alpha but takes its colour from the palette bg (default on
// in light mode, off in dark); moving a colour channel turns it off.
// Persistence: the values the user changed are saved (debounced) in glass.json next to appearance.json
// (${XDG_STATE_HOME:-~/.local/state}/quickshell/glass.json, QS_GLASS_FILE overrides the path). Only keys that were
// changed are in the file; "reset" saves the built-in default of that key as a change, it does not remove the key.
// glass.json also holds the "blur" object (BlurTuneCtl). An old "surfaces" object is dropped at the next save.
//
// Instance guard: the blur pages (BlurTuneCtl, WeatherBlur) call hyprctl with HYPRLAND_INSTANCE_SIGNATURE taken from this
// process' environment. With `nestedOnly` (the dev copy) the guard refuses unless that signature is set, belongs to a
// compositor this shell is a client of (wl_socket == WAYLAND_DISPLAY) and is NOT the live session (wl_socket
// "wayland-1"). The real config sets nestedOnly: false and talks to its own (current) instance.
Singleton {
    id: ctl

    property bool nestedOnly: false
    readonly property string liveSocket: "wayland-1"

    // ---- options ----
    // curve: slider response exponent (>1 gives the low end more room); shell: true = drawn by GlassEdge / RimLight
    readonly property var opts: [
        { key: "refraction",         group: "Lens",     label: "Refraction",      min: 0,   max: 48,  def: 28,   dec: 1, unit: "px" },
        { key: "bulb",               group: "Lens",     label: "Bulb",            min: 4,   max: 256, def: 48,   dec: 1, unit: "px", curve: 2 },
        { key: "depth",              group: "Lens",     label: "Depth",           min: 0,   max: 3,   def: 1,    dec: 2 },
        { key: "edge_curve",         group: "Lens",     label: "Edge curve",      min: 0.2, max: 5,   def: 1,    dec: 2 },
        { key: "aberration",         group: "Lens",     label: "Aberration",      min: 0,   max: 0.25, def: 0.05, dec: 3 },
        { key: "light_angle",        group: "Light",    label: "Light angle",     min: 0,   max: 360, def: 135,  dec: 0, unit: "°" },
        { key: "specular_intensity", group: "Light",    label: "Specular",        min: 0,   max: 3,   def: 1,    dec: 2 },
        { key: "specular_power",     group: "Light",    label: "Specular power",  min: 1,   max: 200, def: 48,   dec: 0, curve: 2 },
        { key: "sheen",              group: "Light",    label: "Sheen",           min: 0,   max: 1,   def: 0.14, dec: 2 },
        { key: "clarity",            group: "Material", label: "Clarity",         min: 0,   max: 1,   def: 1,    dec: 2 },
        { key: "frost",              group: "Material", label: "Frost",           min: 0,   max: 16,  def: 3,    dec: 1, unit: "px" },
        { key: "darkening",          group: "Material", label: "Darkening",       min: 0,   max: 1,   def: 0.35, dec: 2 },
        { key: "saturation",         group: "Material", label: "Saturation",      min: 0,   max: 3,   def: 1.25, dec: 2 },
        { key: "edge",               group: "Shell",    label: "Flat card edge",  min: 0,   max: 1,   def: 0.5,  dec: 2, shell: true },
        { key: "pointer_rim",        group: "Shell",    label: "Pointer rim",     min: 0,   max: 1,   def: 0.5,  dec: 2, shell: true }
    ]
    readonly property int tintDef: 0x14EEF5FF          // 0xAARRGGBB, alpha = absorption
    readonly property var allKeys: opts.map(o => o.key).concat(["tint"])

    // current values; replaced as a whole so bindings update
    property var values: defaults()
    function defaults() {
        const v = {}
        for (const o of opts) v[o.key] = o.def
        v.tint = tintDef
        return v
    }
    function spec(key) { return opts.find(o => o.key === key) }
    function clamp(key, x) {
        const o = spec(key)
        if (key === "tint") return Math.max(0, Math.min(0xFFFFFFFF, Math.round(x)))
        const n = Math.max(o.min, Math.min(o.max, x))
        const p = Math.pow(10, o.dec + 1)      // one digit more than shown: slider drags stay smooth
        return Math.round(n * p) / p
    }
    function defOf(key) { return key === "tint" ? tintDef : spec(key).def }
    function isChanged(key) { return Math.abs(values[key] - defOf(key)) > 1e-6 }
    readonly property var changedKeys: allKeys.filter(k => Math.abs(values[k] - defOf(k)) > 1e-6)

    // the mode `overrides` / `tintFromBg` belong to (glass.json section), and the tint colour source of that mode
    property string loadedMode: ""
    property var tintFromBgSet: undefined           // explicit tint_from_bg of loadedMode, undefined = the mode's default
    readonly property bool tintFromBg: tintFromBgSet !== undefined ? tintFromBgSet : loadedMode === "light"
    function setTintFromBg(on) {
        tintFromBgSet = on
        saver.restart()
    }
    // keys changed by the user (value saved in glass.json)
    property var overrides: ({})
    function set(key, x) {
        if (allKeys.indexOf(key) < 0 || typeof x !== "number" || isNaN(x)) return false
        const c = clamp(key, x)
        const v = Object.assign({}, values)
        v[key] = c
        values = v
        const o = Object.assign({}, overrides)
        o[key] = c
        overrides = o
        saver.restart()
        return true
    }
    function reset(key) {
        if (key === "all") { for (const k of allKeys) set(k, defOf(k)); return true }
        return set(key, defOf(key))
    }

    // what shell-drawn glass (lenses, glass lettering, flat card edge) uses; and the tint as a colour (alpha =
    // absorption), from the theme bg when tintFromBg
    readonly property var effective: values
    readonly property color effectiveTint: {
        const t = effective.tint
        const a = ((t >>> 24) & 255) / 255
        return tintFromBg ? Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, a)
                                         : Qt.rgba(((t >>> 16) & 255) / 255, ((t >>> 8) & 255) / 255, (t & 255) / 255, a)
    }

    // ---- instance guard ----
    readonly property string sig: Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE") || ""
    // "checking" | "ok" | "error"
    property string guard: "checking"
    property string guardError: ""
    // the instance guard passed (hyprctl answers for this instance): what the blur pages (BlurTuneCtl, WeatherBlur) need
    readonly property bool reachable: guard === "ok"
    function fail(msg) { guard = "error"; guardError = msg }
    function checkGuard() {
        guard = "checking"
        if (sig === "") { fail("HYPRLAND_INSTANCE_SIGNATURE is not set: refusing to touch any compositor"); return }
        instProc.running = true
    }
    Process {
        id: instProc
        command: ["hyprctl", "instances", "-j"]
        environment: ({ HYPRLAND_INSTANCE_SIGNATURE: ctl.sig })
        stdout: StdioCollector {
            onStreamFinished: {
                let list = []
                try { list = JSON.parse(text) } catch (e) { ctl.fail("hyprctl instances failed"); return }
                const me = list.find(i => i.instance === ctl.sig)
                const wl = Quickshell.env("WAYLAND_DISPLAY") || ""
                if (!me) ctl.fail("instance " + ctl.sig.slice(-12) + " is not running")
                else if (ctl.nestedOnly && me.wl_socket === ctl.liveSocket) ctl.fail("refusing: " + ctl.sig.slice(-12) + " is the LIVE Hyprland (" + me.wl_socket + ")")
                else if (ctl.nestedOnly && me.wl_socket !== wl) ctl.fail("refusing: instance socket " + me.wl_socket + " is not this shell's display (" + wl + ")")
                else ctl.guard = "ok"
            }
        }
    }

    function fmt(key, x) {
        if (key === "tint") return "0x" + ("00000000" + (x >>> 0).toString(16).toUpperCase()).slice(-8)
        return String(Number(x.toFixed(4)))
    }

    // ---- blur variant + options (BlurTuneCtl.qml) ----
    // glass.json's top-level "blur" object, shared by both modes: {"variant": "acrylic", "acrylic:refraction": 30, ...}
    property var blur: ({})
    function setBlur(obj) {
        blur = obj
        saver.restart()
    }

    // ---- persistence ----
    readonly property string stateFile: {
        const env = Quickshell.env("QS_GLASS_FILE")
        return env ? String(env) : Appearance.dir + "/glass.json"
    }
    Timer { id: saver; interval: 500; onTriggered: ctl.save() }
    // writes loadedMode's section and keeps the other mode's as it is in the file
    function save() {
        let file = {}
        try { file = JSON.parse(store.text()) } catch (e) {}
        if (typeof file !== "object" || file === null || Array.isArray(file)) file = {}
        const o = {}
        for (const k of allKeys) if (overrides[k] !== undefined) o[k] = overrides[k]
        if (tintFromBgSet !== undefined) o.tint_from_bg = tintFromBgSet
        let out
        if (loadedMode === "light") {
            out = Object.assign({}, file, { version: 1, light: o })
        } else {
            out = { version: 1 }
            Object.assign(out, o)
            if (typeof file.light === "object" && file.light !== null) out.light = file.light
        }
        delete out.surfaces
        delete out.blur
        if (Object.keys(blur).length > 0) out.blur = blur
        const dir = stateFile.substring(0, stateFile.lastIndexOf("/")) || "/"
        Quickshell.execDetached(["mkdir", "-p", dir])
        store.setText(JSON.stringify(out) + "\n")
    }
    FileView {
        id: store; path: ctl.stateFile; printErrors: false; blockLoading: true
        watchChanges: true
        onFileChanged: reload()   // theme.py writes the light section once (migration)
    }
    // the saved overrides of the active mode
    function loadSaved() {
        const o = {}
        let fb = undefined
        try {
            const f = JSON.parse(store.text())
            const p = Theme.mode === "light" ? (f.light || {}) : f
            for (const k of allKeys) if (typeof p[k] === "number" && isFinite(p[k])) o[k] = clamp(k, p[k])
            if (typeof p.tint_from_bg === "boolean") fb = p.tint_from_bg
            blur = (typeof f.blur === "object" && f.blur !== null && !Array.isArray(f.blur)) ? f.blur : ({})
        } catch (e) {}
        overrides = o
        tintFromBgSet = fb
        loadedMode = Theme.mode
        values = Object.assign({}, defaults(), o)
    }
    // light / dark switch: a pending edit goes to the mode it was made in, then the other mode's set is loaded
    Connections {
        target: Theme
        function onModeChanged() {
            if (Theme.mode === ctl.loadedMode) return
            if (saver.running) { saver.stop(); ctl.save() }
            ctl.loadSaved()
        }
    }

    Component.onCompleted: { loadSaved(); checkGuard() }

    IpcHandler {
        target: "glasstune"
        function set(key: string, value: string): string { return ctl.set(key, Number(value)) ? "ok" : "bad key/value" }
        function get(key: string): string { return ctl.values[key] === undefined ? "bad key" : ctl.fmt(key, ctl.values[key]) }
        function reset(key: string): string { return ctl.reset(key) ? "ok" : "bad key" }
        function reload(): void { ctl.checkGuard() }
        function dump(): string { return "guard=" + ctl.guard + (ctl.guardError ? " (" + ctl.guardError + ")" : "") + "\n" + JSON.stringify(ctl.values) }
    }
}
