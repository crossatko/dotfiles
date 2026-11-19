.pragma library

// Pure helpers of Settings > Network routes (NetRoute.qml, config/netroute): the rule names, the uplink labels and the
// executable a desktop entry starts. Rule names and ids must match what config/netroute/bin/netroute accepts
// (APP_RE, DENY_APPS, SLOTS); its tests and these are kept in step by hand.
var SLOTS = ["lan", "tether", "wifi", "lan2", "tether2", "wifi2"]
var DENY = ["systemd", "Hyprland", "hyprland", "start-hyprland", "Xwayland", "quickshell", "qs", "uwsm",
            "dbus-broker", "dbus-broker-launch", "dbus-daemon", "login", "sudo", "su", "sh", "bash", "zsh", "fish"]
var NAMES = { lan: "Wired LAN", tether: "Phone tether", wifi: "Wi-Fi" }
var STATES = { up: "Connected", noroute: "No route", down: "Down", nolink: "Not present" }

function basename(p) { const s = String(p); return s.substring(s.lastIndexOf("/") + 1) }

// "" = a valid rule name, else the reason
function checkApp(name, rules) {
    const n = String(name || "").trim()
    if (n === "") return "Pick an app or type its executable"
    if (!/^[A-Za-z0-9._+-]{1,64}$/.test(n) || n === "." || n === "..") return "Only letters, digits and . _ + -"
    if (DENY.indexOf(n) >= 0) return "“" + n + "” runs the whole session: not allowed"
    if (rules && Object.prototype.hasOwnProperty.call(rules, n)) return "“" + n + "” already has a rule"
    return ""
}

// a desktop entry's command (list) -> the executable name its process has, "" when it cannot be known (flatpak)
function exeOf(command) {
    const c = (command || []).map(String)
    let i = 0
    if (c.length && basename(c[0]) === "env") {
        i = 1
        while (i < c.length && (c[i].indexOf("=") > 0 || c[i].charAt(0) === "-")) i++
    }
    if (i >= c.length) return ""
    const exe = basename(c[i])
    if (exe === "flatpak" || exe === "") return ""
    return /^[A-Za-z0-9._+-]{1,64}$/.test(exe) ? exe : ""
}

// "tether2" -> "Phone tether 2"
function label(id) {
    const s = String(id)
    const kind = s.replace(/2$/, "")
    const base = NAMES[kind] || s
    return s !== kind ? base + " 2" : base
}

function stateText(st) { return STATES[st] || "Unknown" }

// How well a desktop entry stands for its executable: 0 = its id or name IS the executable (steam.desktop), 1 = a plain
// launcher (no URL-like argument), 2 = a shortcut that opens something (steam steam://rungameid/1234, a game).
function entryRank(e, exe) {
    const id = String(e.id || "").replace(/\.desktop$/, "").toLowerCase()
    if (id === exe.toLowerCase() || String(e.name || "").toLowerCase() === exe.toLowerCase()) return 0
    return (e.command || []).some(a => /^[A-Za-z][A-Za-z0-9+.-]*:\/\//.test(String(a))) ? 2 : 1
}

// [{name, command, id?, icon?}] -> rows the add form offers: one per executable, sorted by label, minus taken ones. Of
// the entries sharing an executable the best one names the row (see entryRank, then the first); a row backed only by
// shortcuts (rank 2) is named after the executable, not after one of them.
function appChoices(entries, rules) {
    const best = {}
    const order = []
    for (const e of entries || []) {
        const exe = exeOf(e.command)
        if (exe === "" || DENY.indexOf(exe) >= 0) continue
        if (rules && Object.prototype.hasOwnProperty.call(rules, exe)) continue
        const rank = entryRank(e, exe)
        if (!best[exe]) order.push(exe)
        if (!best[exe] || rank < best[exe].rank) best[exe] = { rank: rank, entry: e }
    }
    const out = order.map(exe => {
        const b = best[exe]
        const named = b.rank < 2
        return { label: named ? String(b.entry.name || exe) : exe, exe: exe, icon: named ? String(b.entry.icon || "") : "" }
    })
    out.sort((a, b) => a.label.toLowerCase() < b.label.toLowerCase() ? -1 : a.label.toLowerCase() > b.label.toLowerCase() ? 1 : 0)
    return out
}
