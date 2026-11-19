pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import "launcher/js/NetRoute.js" as NR

// Per-app uplinks (Settings > Network routes; the mechanism is config/netroute, README there). This singleton is the
// only writer of netroute.json next to appearance.json (QS_NETROUTE_FILE overrides; atomic, watched):
//   { "version": 1, "rules": { "steam": "tether", "brave": "lan" } }      executable name -> uplink id
// The user daemon (netroute-user.service, started here while a rule exists; QS_NETROUTE_START = a sh -c command
// instead) reads the file every 2 s and hands the rules to the root daemon, which moves the apps.
// `status` = `netroute status` (QS_NETROUTE_BIN overrides the program): {uplinks: [{id, kind, iface, state, default,
// connection, table}], rules, root (the root part runs), vpn (paused: a Mullvad tunnel is up), moved: {app: processes}}; refreshed every 3 s while
// `watchers` > 0 (the Settings page counts itself in).
//   qs ipc call netroute get | set <app> <uplink> | unset <app> | status
Singleton {
    id: nr

    readonly property string filePath: {
        const env = Quickshell.env("QS_NETROUTE_FILE")
        return env ? String(env) : Appearance.dir + "/netroute.json"
    }
    readonly property string dir: filePath.substring(0, filePath.lastIndexOf("/")) || "/"
    readonly property string bin: Quickshell.env("QS_NETROUTE_BIN") || (Quickshell.env("HOME") + "/.local/bin/netroute")
    readonly property string startCmd: Quickshell.env("QS_NETROUTE_START") || "systemctl --user start netroute-user.service"

    property var rules: ({})
    readonly property var apps: Object.keys(rules).sort()
    property var status: ({ uplinks: [], rules: {}, root: false, moved: {}, vpn: false })
    property bool statusOk: false            // the program ran and answered (false: not installed / failed)
    property int watchers: 0
    readonly property bool changed: apps.length > 0

    // uplink ids the pickers offer: the detected ones plus lan / tether / wifi (a rule may name an absent uplink)
    readonly property var uplinkIds: {
        const ids = (status.uplinks || []).map(u => u.id)
        for (const k of ["lan", "tether", "wifi"]) if (ids.indexOf(k) < 0) ids.push(k)
        return NR.SLOTS.filter(s => ids.indexOf(s) >= 0)
    }
    function uplink(id) { return (status.uplinks || []).find(u => u.id === id) || null }

    // ---- edits ("" = done, else the reason) ----
    function setRule(app, id) {
        const a = String(app || "").trim()
        if (NR.SLOTS.indexOf(String(id)) < 0) return "Unknown uplink “" + id + "”"
        const others = Object.assign({}, rules)
        delete others[a]
        const err = NR.checkApp(a, others)
        if (err !== "") return err
        const r = Object.assign({}, rules)
        r[a] = String(id)
        rules = r
        save()
        return ""
    }
    function unsetRule(app) {
        if (!Object.prototype.hasOwnProperty.call(rules, app)) return "No rule for “" + app + "”"
        const r = Object.assign({}, rules)
        delete r[app]
        rules = r
        save()
        return ""
    }
    function resetAll() { rules = {}; save() }

    // ---- file ----
    function parse(text) {
        let o = null
        try { o = JSON.parse(text) } catch (e) {}
        const src = o !== null && typeof o === "object" && o.rules !== null && typeof o.rules === "object" ? o.rules : {}
        const out = {}
        for (const k of Object.keys(src))
            if (NR.checkApp(k, out) === "" && NR.SLOTS.indexOf(String(src[k])) >= 0) out[k] = String(src[k])
        rules = out
    }
    function serialize() { return JSON.stringify({ version: 1, rules: rules }) + "\n" }
    property string lastText: ""
    function save() { saver.restart() }
    Timer {
        id: saver
        interval: 300
        onTriggered: mkdir.running = true
    }
    // the write waits for the folder: it exists when mkdir has exited
    Process {
        id: mkdir
        command: ["mkdir", "-p", nr.dir]
        onExited: { nr.lastText = nr.serialize(); fileView.setText(nr.lastText); nr.startDaemon(); nr.refresh() }
    }
    // on every save (removing the last rule too: the daemon must publish the empty list), and at start while a rule exists
    function startDaemon() { Quickshell.execDetached(["sh", "-c", startCmd]) }

    Component.onCompleted: { fileView.text(); if (apps.length > 0) startDaemon() }
    FileView {
        id: fileView
        path: nr.filePath
        blockLoading: true
        printErrors: false
        watchChanges: true
        atomicWrites: true
        onFileChanged: reload()
        onLoaded: if (!saver.running && !mkdir.running && text() !== nr.lastText) { nr.parse(text()); nr.lastText = text() }
        onLoadFailed: if (!saver.running && !mkdir.running) nr.parse("")
    }

    // ---- live status ----
    function refresh() { if (!proc.running) proc.running = true }
    Timer { interval: 3000; repeat: true; running: nr.watchers > 0; triggeredOnStart: true; onTriggered: nr.refresh() }
    Process {
        id: proc
        command: [nr.bin, "status"]
        environment: ({ NETROUTE_RULES_FILE: nr.filePath })
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const d = JSON.parse(text)
                    nr.status = d
                    nr.statusOk = true
                } catch (e) {
                    nr.statusOk = false
                }
            }
        }
        onExited: code => { if (code !== 0) nr.statusOk = false }
    }

    IpcHandler {
        target: "netroute"
        function get(): string { return JSON.stringify({ rules: nr.rules }) }
        function set(app: string, uplink: string): string { const e = nr.setRule(app, uplink); return e === "" ? "ok" : e }
        function unset(app: string): string { const e = nr.unsetRule(app); return e === "" ? "ok" : e }
        function status(): string { nr.refresh(); return JSON.stringify(nr.status) }
    }
}
