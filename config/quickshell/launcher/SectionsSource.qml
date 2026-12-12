import QtQuick
import Quickshell
import Quickshell.Io

// Source: native sub-menus ("sections") of the launcher: Sound output, Sound input, Power, Twitch (more below: network, jellyfin, tailscale / mullvad via VpnSource, vms via VmSource).
// `items` = the root rows (kind "section"); Launcher.enterSection(name) calls enter(name) (starts loading) and
// then asks rows(name) for the list. Async sections emit updated() when their data arrives.
// Section rows are `transient` + `private` (never in usage.json / history.json). Mirrors the old menus:
//   sound-output / sound-input: (pactl list, current first and ticked,
//     select = set default + move all streams)
//     (twitch-qs-follows --json, text-line parser as fallback; select = watch/login). Tools are probed once when the section opens; channels
//     are watched with twitch-qs-mpv, else `mpv https://www.twitch.tv/<login>`, else xdg-open of that URL. Without
//     twitch-qs-follows the section shows "Open Twitch in browser" plus a "Watch <typed login>" row (extra()).
//     Twitch tokens are handled inside the twitch-qs-* scripts only; this file never sees them.
//     Channel rows carry the item action "Past broadcasts" (action()): it pushes a nested level inside the twitch section
//     (vodLogin != ""; Launcher.back() leaves it): `twitch-qs-mpv vods <login> --json` -> VOD rows, Enter plays with
//     `twitch-qs-mpv vod <id>`, else mpv / xdg-open on https://www.twitch.tv/videos/<id>. Without the app the action opens
//     https://www.twitch.tv/<login>/videos in the browser.
//     Watch state (fields of the vods JSON, absent in an older app = plain rows; loaded with the level, never polled): started = thin accent
//     progress bar + "<[h:]mm:ss> left" in the sub line, watched = check mark + dimmed row (still plays), recording = red "Recording" label.
//     With an app that has `fav` (probe: `twitch-qs-mpv fav list` exits 0 = twFav; its output = the favourites when twitch-qs-follows has no `favorite` field) channel rows get a second action, "Add to favourites" /
//     "Remove from favourites" (`twitch-qs-mpv fav toggle <login>` prints on|off; the row is updated in place, no reload, launcher stays open;
//     a failure leaves the row as is and shows a notification; a successful toggle is remembered in favPending until the section opens
//     again, so a slower follows run cannot show the old state). Favourite rows (`favorite: true` in the --json row) show a star in Launcher.qml.
//     With an app that has `add` (probe: `twitch-qs-mpv --help` has a line starting `  add <login>` = twAdd) LIVE channel rows get "Add to multi view" (`twitch-qs-mpv add <login>`, detached
//     like watch; the app opens the player or adds a tile). The launcher stays open ("keep"); a notification after `add` exits says "Added <login>" or the error, so several channels can be added in a row.
//     With an app that has `search` (probe: `twitch-qs-mpv --help` has a line starting `  search <query>` = twSearch) a typed query of 2+ chars in the
//     twitch section (not the nested broadcasts level; follows loaded) also runs `twitch-qs-mpv search <query> --json` (300 ms debounce, a running
//     search is stopped when the query changes, stale results are ignored). Channels that are not followed are appended as normal channel rows
//     (sub line "... not followed") BELOW the ranked followed matches (Launcher.refresh -> search() / searchTail()). Errors show nothing extra.
//   screenshot / record: the former standalone menus. Rows start hypr/scripts/screenshot.sh <mode> /
//     screenrec.sh <mode> --fps N --format F --audio-source off|desktop|mic|both. The launcher closes first (Launcher.runItem sets
//     shown=false before run()), and the script starts after a short sleep so the layer is unmapped before slurp /
//     the recorder; record also has a "Stop recording" row while one runs (screenrec.sh status) and option rows
//     (frame rate, format, audio source: off / desktop / microphone / both) that stay open and save to $XDG_STATE_HOME/quickshell/screenrec.conf.
// Test hooks: $LAUNCHER_TWITCH_DIR replaces ~/code/crossatko/twitch-qs-mpv/bin; $QS_SHOT_SCRIPT / $QS_RECORD_SCRIPT
// replace the capture scripts.
QtObject {
    id: src

    signal updated()
    property var binds: null                        // Binds singleton (set by Launcher): the "binds" section lists its items (rows are not filtered by the ranker with an empty query)
    property var bindsConn: Connections { target: src.binds; function onRefreshed() { src.updated() } }

    property var jf: null                           // JellyfinSource (set by Launcher): the "jellyfin" section delegates header / glyph / enter to it
    property var web: null                          // WebappSource (set by Launcher): the "webapp" section delegates enter / rows / headerSub to it
    property var vpn: null                          // VpnSource (set by Launcher): the "tailscale" / "mullvad" sections delegate enter / rows / headerSub to it
    property var net: null                          // NetSource (set by Launcher): the "network" / "bluetooth" sections delegate rows / headerSub to it
    property var vm: null                           // VmSource (set by Launcher): the "vms" section delegates enter / header / glyph / headerSub (rows: Launcher -> vm.listFor)

    readonly property var sections: ({
        "sound-output": { title: "Sound output", header: "Audio output", glyph: "\ue12b", sub: "Choose the default audio output",   // volume-high
                          aliases: ["speaker", "speakers", "headphones"], words: ["audio", "sink", "output", "volume"] },
        "sound-input":  { title: "Sound input", header: "Audio input", glyph: "\ue10f", sub: "Choose the default microphone",   // microphone
                          aliases: ["mic", "microphone"], words: ["audio", "source", "input"] },
        "power":        { title: "Power", glyph: "\ue126", sub: "Sleep, shut down, restart, log out, switch session",   // power-off
                          aliases: ["shutdown", "reboot", "logout", "suspend"], words: ["poweroff", "restart", "log out", "sleep", "exit", "session"] },
        "twitch":       { title: "Twitch", header: "Streams", glyph: "\uf1e8", sub: "Followed channels",   // twitch (brand font, see brand())
                          aliases: ["stream", "streams"], words: ["live", "channels", "watch"] },
        "jellyfin":     { title: "Jellyfin", glyph: "\ue1e7", sub: "Movies, shows and music",   // film
                          aliases: ["jf", "movies", "shows", "tv", "music", "media", "video", "films"], words: ["jellyfin", "series", "episodes", "albums", "watch", "listen"] },
        "network":      { title: "Network", glyph: "\ue117", sub: "Wi-Fi networks and wired connections",   // wifi
                          aliases: ["wifi", "wi-fi", "wlan", "ethernet", "wired", "internet"], words: ["network", "wireless", "ssid", "lan", "connect"] },
        "bluetooth":    { title: "Bluetooth", glyph: "\ue148", sub: "Connect, pair and scan for devices",   // bluetooth
                          aliases: ["bt", "bluez", "pair"], words: ["bluetooth", "devices", "headset", "earbuds", "mouse", "keyboard", "controller"] },
        "tailscale":    { title: "Tailscale", glyph: "\ue111", sub: "Switch Tailscale, copy or ssh to machines on the tailnet",   // sitemap
                          aliases: ["ts", "tailnet"], words: ["vpn", "machines", "peers", "ssh", "magicdns", "ip", "node"] },
        "mullvad":      { title: "Mullvad", glyph: "\ue623", sub: "Switch Mullvad VPN and choose its location",   // shield-halved
                          aliases: ["mv"], words: ["vpn", "location", "country", "city", "relay", "connect", "reconnect"] },
        "vms":          { title: "Virtual machines", glyph: "\ue0d3", sub: "Start, stop and create quickemu VMs",   // desktop
                          aliases: ["vm", "vms", "qemu", "quickemu", "quickget"], words: ["virtual", "machine", "kvm", "linux", "windows", "snapshot", "iso"] },
        "binds":        { title: "Keybinds", glyph: "\ue120", sub: "Keyboard shortcuts from the Hyprland config",   // keyboard
                          aliases: ["keys", "keybinds", "shortcuts", "bindings", "hotkeys", "cheatsheet"], words: ["keyboard", "bind", "shortcut", "key", "cheat", "sheet", "super", "help"] },
        "webapp":       { title: "Install webapp", header: "Install web app", glyph: "\ue0c2", sub: "Brave app window for a site, with its own icon",   // globe
                          aliases: ["webapp", "web app", "pwa"], words: ["install", "brave", "app", "website", "shortcut"] },
        "screenshot":   { title: "Screenshot", glyph: "\ue105", sub: "Region, window or screen",   // camera
                          aliases: ["print", "grab", "snip", "capture"], words: ["screen", "region", "window", "monitor", "image"] },
        "record":       { title: "Record", glyph: "\ue128", sub: "Screen recording: region, window or screen",   // video
                          aliases: ["screenrec", "video", "screencast", "recording", "capture"], words: ["screen", "region", "window", "monitor", "fps", "audio", "mic", "stop"] }
    })

    readonly property var items: Object.keys(sections).map(k => ({
        id: "sec:" + k, name: sections[k].title, subtitle: sections[k].sub, keywords: sections[k].words, aliases: sections[k].aliases,
        kind: "section", source: "Menu", glyph: sections[k].glyph, brand: brand(k), section: k
    }))

    function title(name) { return sections[name] ? sections[name].title : "" }
    // the section's glyph is a brand mark (Launcher draws it with the brand font): Twitch, until its nested broadcasts level
    function brand(name) { return name === "twitch" && !vodActive }
    // launcher header while inside the section (defaults to the title) and its icon (the root row glyph)
    function header(name) { const s = sections[name]; if (name === "jellyfin" && jf) return jf.header(); if (name === "vms" && vm) return vm.header(); if (name === "mullvad" && vpn && vpn.country !== "") return vpn.countryName(); return name === "twitch" && vodActive ? "Past broadcasts" : s ? (s.header || s.title) : "" }
    function glyph(name) { if (name === "jellyfin" && jf) return jf.glyph(); if (name === "vms" && vm) return vm.glyph(); if (name === "mullvad" && vpn && vpn.country !== "") return "\ue10e"; return name === "twitch" && vodActive ? "\ue22f" : sections[name] ? sections[name].glyph : "" }   // location-dot, circle-play

    // ---- state ---------------------------------------------------------------------------------------------
    property var outRows: []
    property var inRows: []
    property bool outLoading: false
    property bool inLoading: false
    property string outError: ""
    property string inError: ""
    property var twitchRows: []
    property bool twitchLoading: false
    property string twitchError: ""
    property string twAppPath: ""                   // twitch-qs-mpv (empty = not installed)
    property string font: "Paper Mono"             // the UI font handed to the Twitch app (Launcher.qml binds Theme.font)
    property string twFollowsPath: ""               // twitch-qs-follows (empty = not installed)
    property bool twMpv: false                      // mpv on PATH
    property bool twProbed: false
    property var twFavList: []                      // lowercase logins from `fav list` (probe)
    property var favPending: ({})                   // login -> bool, set by a successful toggle, cleared when the section opens
    property bool twFav: false                      // the installed app has the `fav` command
    property bool twAdd: false                      // the installed app has the `add` command (its --help lists `  add <login>`)
    property bool twSearch: false                   // the installed app has the `search` command (its --help lists `  search <query>`)
    property bool twVods: false                   // the installed app has the `vods` command (bin/twitch-qs-vods next to twitch-qs-mpv)
    property string vodLogin: ""                    // non-empty = the nested "Past broadcasts" level of the twitch section is open
    property string vodName: ""
    property var vodRows: []
    property bool vodLoading: false
    property string vodError: ""
    property bool vodOld: false                     // twitch-qs-mpv too old for the `vods` command (or it failed with exit 1 / could not start)
    property int vodCode: 0                         // exit code of the failed `vods` run
    property string vodOldNote: ""
    property bool vodRestart: false
    readonly property bool vodActive: vodLogin !== ""

    function enter(name) {
        if (name === "jellyfin" && jf) jf.enter()
        if (name === "webapp" && web) web.enter()
        if ((name === "tailscale" || name === "mullvad") && vpn) vpn.enter(name)
        if (name === "vms" && vm) vm.enter()
        if (name === "binds") if (binds) binds.load()
        if (name === "record") { Quickshell.execDetached(["mkdir", "-p", src.prefsDir]); prefs.reload(); recording = false; statusProc.running = false; statusProc.running = true }
        if (name === "sound-output") { outRows = []; outError = ""; outLoading = true; outProc.running = false; outProc.running = true }
        else if (name === "sound-input") { inRows = []; inError = ""; inLoading = true; inProc.running = false; inProc.running = true }
        else if (name === "twitch") {
            leaveVods(); searchStop()
            twitchRows = []; twitchError = ""; twitchLoading = true; twProbed = false; twSearch = false; twVods = false; twFav = false; twAdd = false; twFavList = []; favPending = ({})
            twitchProc.running = false; twitchTextProc.running = false; twitchProbe.running = false; twitchProbe.running = true
        }
    }

    function info(id, name, sub, glyph) {
        return { id: "sec:" + id, name: name, subtitle: sub, kind: "info", source: "", glyph: glyph, transient: true, private: true }
    }

    function rows(name) {
        if (name === "sound-output") return audioRows(outLoading, outError, outRows, "No output devices found")
        if (name === "sound-input") return audioRows(inLoading, inError, inRows, "No input devices found")
        if (name === "power") return powerRows
        if (name === "screenshot") return shotRows
        if (name === "binds") return binds && binds.loaded ? binds.items : [info("loading", "Loading keybinds...", "", "")]
        if (name === "record") return recordRows()
        if ((name === "network" || name === "bluetooth") && net) return net.rows(name)
        if (name === "webapp" && web) return web.rows()
        if ((name === "tailscale" || name === "mullvad") && vpn) return vpn.rows(name)
        if (name === "vms" && vm) return vm.rows()
        if (name === "twitch") {
            if (vodActive) return vodList()
            if (twitchLoading) return [info("loading", "Loading followed channels...", "", "\ue0f6")]   // spinner
            if (twitchError !== "") return [info("error", "Could not load Twitch", twitchError, "\ue101")]   // triangle-exclamation
            if (twFollowsPath === "") return [twitchWeb]
            return twitchRows
        }
        return []
    }

    // rows that stay above the ranked list while filtering (typed channel when there is no follows list)
    // A VOD id or https://www.twitch.tv/videos/<id> URL: the listed row when the open list has it, else a row that plays it.
    // Unlisted bare numbers need 8+ digits, so a number from a title or a year is still an ordinary search.
    function vodRefRows(q) {
        const m = /^(?:(?:https?:\/\/)?(?:www\.|m\.)?twitch\.tv\/videos\/)?([0-9]{1,15})(?:[/?#].*)?$/i.exec(q.trim())
        if (!m) return []
        const id = m[1], listed = vodActive ? vodRows.find(r => r.vodId === id) : undefined
        if (listed) return [listed]
        if (!/\/videos\//i.test(q) && id.length < 8) return []
        return [{ id: "sec:twitch:vod-ref:" + id, name: "Play video " + id, subtitle: "https://www.twitch.tv/videos/" + id, kind: "twitch-vod", source: "",
                  glyph: "", transient: true, private: true, vodId: id }]   // circle-play
    }
    function extra(name, q) {
        if (name === "twitch") { const vod = vodRefRows(q); if (vod.length > 0) return vod }
        if (name !== "twitch" || vodActive || twitchLoading || twFollowsPath !== "" || !/^[A-Za-z0-9_]{1,25}$/.test(q)) return []
        const login = q.toLowerCase()
        return [{ id: "sec:twitch:typed", name: "Watch " + login, subtitle: "Open the channel with " + twitchPlayerLabel(), kind: "twitch", source: "",
                  glyph: "\uf1e8", brand: true, transient: true, private: true, login: login }]   // twitch (brand font)
    }
    // small dim text next to the section header
    function headerSub(name) {
        if (name === "jellyfin") return jf ? jf.headerSub() : ""
        if ((name === "network" || name === "bluetooth") && net) return net.headerSub(name)
        if (name === "webapp" && web) return web.headerSub()
        if ((name === "tailscale" || name === "mullvad") && vpn) return vpn.headerSub(name)
        if (name === "vms" && vm) return vm.headerSub()
        if (name === "twitch" && vodActive) return vodName
        return name === "twitch" && twProbed ? "Player: " + twitchPlayerLabel() : ""
    }

    function audioRows(loading, error, list, empty) {
        if (loading) return [info("loading", "Loading devices...", "", "\ue0f6")]   // spinner
        if (error !== "") return [info("error", "Could not list devices", error, "\ue101")]   // triangle-exclamation
        if (list.length === 0) return [info("empty", empty, "", "\ue101")]   // triangle-exclamation
        return list
    }

    // ---- sound (pactl) ---------------------------------------------------------------------------------------
    function shortName(v) {
        return v.replace(/ \(.*/, "").replace(/ Analog Stereo.*/, "").replace(/ Digital Stereo.*/, "").replace(/ Headphones \/.*/, "")
    }

    // `pactl list sinks|sources` text -> rows, current default first (like the awk in the old scripts); monitors dropped for sources
    function parseAudio(text, current, kind) {
        const cur = [], rest = []
        for (const blk of text.split(/\n\s*\n/)) {
            let name = "", desc = ""
            for (const line of blk.split("\n")) {
                let m = /^\s*Name: (.*)$/.exec(line); if (m) name = m[1]
                m = /^\s*Description: (.*)$/.exec(line); if (m) desc = m[1]
            }
            if (name === "" || name === "screenrec_mix" || (kind === "sound-in" && /\.monitor$/.test(name))) continue
            const isCur = name === current
            const row = {
                id: "sec:" + kind + ":" + name, name: shortName(desc === "" ? name : desc),
                subtitle: isCur ? "Current default" : "", kind: kind, source: isCur ? "Default" : "",
                glyph: isCur ? "\ue0ab" : (kind === "sound-in" ? "\ue10f" : "\ue12b"),   // check, microphone, volume-high
                transient: true, private: true, device: name
            };
            (isCur ? cur : rest).push(row)
        }
        return cur.concat(rest)
    }

    function failText(err, code) {
        const l = (err || "").trim().split("\n")[0]
        return l !== "" ? l : "exit code " + code
    }
    // like failText, with a fallback per twitch-qs-mpv exit code; long token-like strings are masked, line capped
    function vodFailText(err, code) {
        let l = (err || "").trim().split("\n")[0].replace(/[A-Za-z0-9_\-]{30,}/g, "***").slice(0, 160)
        if (l === "") l = code === 2 ? "Not logged in (run twitch-qs-mpv login)" : code === 3 ? "Network or API error" : code === 4 ? "Unknown channel" : "exit code " + code
        return l
    }

    property var outProc: Process {
        command: ["sh", "-c", "cur=$(pactl get-default-sink 2>/dev/null); printf '%s\\n' \"$cur\"; pactl list sinks"]
        environment: ({ LC_ALL: "C" })
        stdout: StdioCollector { id: outOut }
        stderr: StdioCollector { id: outErr }
        onExited: code => {
            src.outLoading = false
            if (code !== 0) src.outError = src.failText(outErr.text, code)
            else {
                const t = outOut.text, i = t.indexOf("\n")
                src.outRows = src.parseAudio(t.slice(i + 1), t.slice(0, i), "sound-out")
            }
            src.updated()
        }
    }
    property var inProc: Process {
        command: ["sh", "-c", "cur=$(pactl get-default-source 2>/dev/null); printf '%s\\n' \"$cur\"; pactl list sources"]
        environment: ({ LC_ALL: "C" })
        stdout: StdioCollector { id: inOut }
        stderr: StdioCollector { id: inErr }
        onExited: code => {
            src.inLoading = false
            if (code !== 0) src.inError = src.failText(inErr.text, code)
            else {
                const t = inOut.text, i = t.indexOf("\n")
                src.inRows = src.parseAudio(t.slice(i + 1), t.slice(0, i), "sound-in")
            }
            src.updated()
        }
    }

    // ---- power -----------------------------------------------------
    function power(id, name, sub, glyph, command, confirm) {
        return { id: "sec:power:" + id, name: name, subtitle: sub, kind: "power", source: "", glyph: glyph,
                 transient: true, private: true, confirm: confirm, command: command }
    }
    property var gamingHint: null            // replaces the Gamescope row while gamescope is missing (hint row, Enter copies the install command); set by Launcher
    readonly property var powerRows: [
        power("sleep", "Sleep", "Suspend the computer", "\ue0d4", "~/.config/hypr/scripts/suspend.sh", false),   // moon
        power("shutdown", "Shut down", "Power off", "\ue126", "hyprshutdown -t 'Shutting down...' --post-cmd 'shutdown now'", true),   // power-off
        power("reboot", "Restart", "Reboot the computer", "\ue0dc", "hyprshutdown -t 'Restarting...' --post-cmd 'reboot'", true),   // rotate-right
        power("exit", "Exit Hyprland", "End the session", "\ue0ce", "hyprshutdown", true),   // right-from-bracket
        gamingHint || power("gamescope", "Switch to Gamescope", "Log out into the Gamescope session", "\ue265",   // gamepad
              "echo gamescope > ~/.local/state/next-session && hyprshutdown -t 'Switching to Gamescope...'", true),
        power("kde", "Switch to KDE", "Log out into the KDE session", "\ue0d3",   // desktop
              "echo kde > ~/.local/state/next-session && hyprshutdown -t 'Switching to KDE...'", true)
    ]

    // ---- twitch (twitch-qs-follows --json) -----------------------------------------
    readonly property string twitchDir: Quickshell.env("LAUNCHER_TWITCH_DIR") || (Quickshell.env("HOME") + "/code/crossatko/twitch-qs-mpv/bin")

    function twitchPlayerLabel() { return twAppPath !== "" ? "twitch-qs-mpv" : twMpv ? "mpv" : "browser" }
    readonly property var twitchWeb: ({ id: "sec:twitch:web", name: "Open Twitch in browser", subtitle: "Following list, in your default browser",
                                        kind: "twitch-web", source: "", glyph: "\ue0c2", keywords: ["twitch", "browser", "following", "streams"],   // globe
                                        transient: true, private: true, url: "https://www.twitch.tv/directory/following" })

    // twitch-qs-follows --json: [{kind: live|offline|favorite|login|none, login, name, game, viewers, stale, avatar}]
    // avatar = local image path or null; the launcher draws it in the row icon slot (grayscale unless live)
    function viewersText(n) {
        return n >= 10000 ? Math.floor(n / 1000) + "k" : n >= 1000 ? (Math.floor(n / 100) / 10) + "k" : String(n)
    }
    function twitchSpecial(kind, label) {
        if (kind === "none") return info("none", label, "Check the network and try again", "")
        if (twAppPath === "") return info("login", "Log in to Twitch", "Needs twitch-qs-mpv, which is not installed", "\ue101")   // triangle-exclamation
        return loginRow(label)
    }
    function loginRow(label) {
        return { id: "sec:twitch:login", name: "Log in to Twitch", subtitle: label, kind: "twitch-login", source: "",
                 glyph: "", transient: true, private: true }
    }
    function twitchActions(fav, live) {
        const a = [{ id: "twitch-vods", label: twAppPath !== "" ? "Past broadcasts" : "Past broadcasts (browser)", glyph: "\ue22f" }]   // circle-play
        if (twFav && twAppPath !== "") a.push(fav ? { id: "twitch-fav", label: "Remove from favourites", glyph: "\ue6a6" }   // star-minus
                                                  : { id: "twitch-fav", label: "Add to favourites", glyph: "\ue6a7" })      // star-plus
        if (twAdd && twAppPath !== "" && live) a.push({ id: "twitch-add", label: "Add to multi view", glyph: "\ue173" })   // columns-2 (live channels only)
        return a
    }
    // favourite state of a login: a toggle made in this session wins, else the follows field, else the app's `fav list`
    function favOf(login, field) {
        const k = login.toLowerCase()
        if (favPending[k] !== undefined) return favPending[k]
        return typeof field === "boolean" ? field : twFavList.indexOf(k) >= 0
    }
    function twitchRow(login, name, sub, live, avatar, fav) {
        return { id: "sec:twitch:" + login, name: name, subtitle: sub, kind: "twitch", source: live ? "Live" : "",
                 avatar: avatar || "", avatarLive: live,    // local profile picture path ("" = generic glyph); full colour only while live
                 glyph: "", iconColor: live ? "red" : "muted", transient: true, private: true, login: login, keywords: [login],   // login: the ranker only sees the name (may differ, e.g. CJK)
                 favorite: fav === true, actions: twitchActions(fav === true, live) }
    }
    // returns the rows, or null when the text is not a JSON array (an older twitch-qs-follows)
    function parseTwitchJson(text) {
        let arr
        try { arr = JSON.parse(text) } catch (e) { return null }
        if (!Array.isArray(arr)) return null
        const out = []
        const hasField = arr.some(e => e && typeof e.favorite === "boolean")   // an older twitch-qs-follows has none
        for (const e of arr) {
            if (!e || typeof e !== "object") continue
            const kind = e.kind, name = String(e.name || e.login || "")
            if (kind === "login" || kind === "none") { out.push(twitchSpecial(kind, name)); continue }
            const login = String(e.login || "")
            if (!/^[A-Za-z0-9_]{2,25}$/.test(login)) continue
            const stale = e.stale ? "stale" : ""
            const parts = []
            if (kind === "live") {
                if (e.game) parts.push(String(e.game))
                if (typeof e.viewers === "number") parts.push(viewersText(e.viewers))
            } else parts.push(kind === "favorite" ? "favorite" : "offline")
            if (stale) parts.push(stale)
            out.push(twitchRow(login, name || login, parts.join("  \u00b7  "), kind === "live", typeof e.avatar === "string" && e.avatar.startsWith("/") ? e.avatar : "", favOf(login, hasField ? e.favorite === true : undefined)))
        }
        return out
    }
    // old text format "Name: game [viewers]<TAB>login" (fallback for a twitch-qs-follows without --json)
    function parseTwitch(text) {
        const out = []
        for (const line of text.split("\n")) {
            const t = line.indexOf("\t")
            if (t < 0) continue
            const label = line.slice(0, t), login = line.slice(t + 1).trim()
            if (login === "__none__" || login === "__login__") { out.push(twitchSpecial(login === "__none__" ? "none" : "login", label)); continue }
            if (!/^[A-Za-z0-9_]{2,25}$/.test(login)) continue
            const c = label.indexOf(": ")
            out.push(twitchRow(login, c > 0 ? label.slice(0, c) : label, c > 0 ? label.slice(c + 2) : "", !/\[(offline|favorite)\]/.test(label), "", favOf(login, undefined)))
        }
        return out
    }

    // which tools exist (once per section open): prefers the files in $twitchDir, else PATH
    property var twitchProbe: Process {
        command: ["sh", "-c",
            "for t in twitch-qs-mpv twitch-qs-follows; do p=; if [ -x \"$1/$t\" ]; then p=\"$1/$t\"; else p=$(command -v \"$t\"); fi; printf '%s=%s\\n' \"$t\" \"$p\"; " +
            "if [ \"$t\" = twitch-qs-mpv ] && [ -n \"$p\" ]; then d=$(dirname \"$(readlink -f \"$p\")\"); [ -x \"$d/twitch-qs-vods\" ] && echo vods=1; h=$(timeout 5 \"$p\" --help 2>/dev/null); printf '%s\\n' \"$h\" | grep -q '^  add <login>' && echo add=1; printf '%s\\n' \"$h\" | grep -q '^  search <query>' && echo search=1; l=$(timeout 5 \"$p\" fav list 2>/dev/null) && { echo fav=1; printf 'favlist=%s\\n' \"$(printf '%s' \"$l\" | tr '\\n' ',')\"; }; fi; done; " +
            "printf 'mpv=%s\\n' \"$(command -v mpv)\"", "sh", src.twitchDir]
        stdout: StdioCollector { id: tpOut }
        onExited: code => {
            let app = "", fol = "", mpv = "", vods = false, fav = false, add = false, search = false, favs = []
            for (const l of tpOut.text.split("\n")) {
                const i = l.indexOf("=")
                if (i < 0) continue
                const k = l.slice(0, i), v = l.slice(i + 1).trim()
                if (k === "twitch-qs-mpv") app = v; else if (k === "twitch-qs-follows") fol = v; else if (k === "mpv") mpv = v; else if (k === "vods") vods = v === "1"; else if (k === "fav") fav = v === "1"; else if (k === "add") add = v === "1"; else if (k === "search") search = v === "1"; else if (k === "favlist") favs = v.split(",").filter(x => x !== "")
            }
            src.twAppPath = app; src.twFollowsPath = fol; src.twMpv = mpv !== ""; src.twVods = vods; src.twFav = fav; src.twAdd = add; src.twSearch = search; src.twFavList = favs; src.twProbed = true
            if (fol !== "") twitchProc.running = true
            else { src.twitchLoading = false; src.updated() }
        }
    }

    function twitchDone(rows, err, code) {
        twitchLoading = false
        if (code !== 0) twitchError = failText(err, code)
        else if (rows.length === 0) twitchError = "No followed channels returned"
        else twitchRows = rows
        updated()
    }

    // `twitch-qs-follows --json`; an install without it (usage error or non-JSON output) is re-run once in text mode
    property var twitchProc: Process {
        command: [src.twFollowsPath, "--json"]
        stdout: StdioCollector { id: twOut }
        stderr: StdioCollector { id: twErr }
        onExited: code => {
            const rows = code === 0 ? src.parseTwitchJson(twOut.text) : null
            if (rows === null) src.twitchTextProc.running = true
            else src.twitchDone(rows, twErr.text, code)
        }
    }
    property var twitchTextProc: Process {
        command: [src.twFollowsPath]
        stdout: StdioCollector { id: twTextOut }
        stderr: StdioCollector { id: twTextErr }
        onExited: code => src.twitchDone(code === 0 ? src.parseTwitch(twTextOut.text) : [], twTextErr.text, code)
    }

    // ---- twitch: past broadcasts (twitch-qs-mpv vods <login> --json) ---------------------------------------------
    // [{id, title, game, duration, duration_s, created_at, views, url, state: new|started|watched, position_s, progress 0..1, watched_at,
    //   recording}], newest first (the watch-state fields are absent in an older twitch-qs-mpv: such rows look as plain rows)
    readonly property var monthNames: ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    function countText(n) {
        return n >= 1000000 ? (Math.floor(n / 100000) / 10) + "M" : n >= 10000 ? Math.floor(n / 1000) + "k" : n >= 1000 ? (Math.floor(n / 100) / 10) + "k" : String(n)
    }
    function durationText(e) {
        if (typeof e.duration === "string" && e.duration !== "") return e.duration
        const s = Number(e.duration_s)
        if (!(s >= 0)) return ""
        const h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60)
        return h > 0 ? h + "h" + (m < 10 ? "0" : "") + m + "m" : m > 0 ? m + "m" : Math.floor(s) + "s"
    }
    function dateText(iso, now) {
        const d = new Date(iso)
        if (isNaN(d.getTime())) return ""
        const day = x => Math.floor(new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime() / 86400000 + 0.5)
        const n = now || new Date(), diff = day(n) - day(d)
        if (diff === 0) return "today"
        if (diff === 1) return "yesterday"
        if (diff > 1 && diff < 7) return diff + " days ago"
        return d.getDate() + " " + monthNames[d.getMonth()] + (d.getFullYear() !== n.getFullYear() ? " " + d.getFullYear() : "")
    }
    function clockText(s) {                         // 3723 -> "1:02:03", 125 -> "2:05"
        s = Math.max(0, Math.floor(s))
        const h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60), x = s % 60
        return (h > 0 ? h + ":" + (m < 10 ? "0" : "") : "") + m + ":" + (x < 10 ? "0" : "") + x
    }
    // returns the rows, or null when the text is not a JSON array
    function parseVods(text) {
        let arr
        try { arr = JSON.parse(text) } catch (e) { return null }
        if (!Array.isArray(arr)) return null
        const out = []
        for (const e of arr) {
            if (!e || typeof e !== "object") continue
            const id = String(e.id === undefined ? "" : e.id)
            if (!/^[0-9]{1,15}$/.test(id)) continue
            const game = e.game ? String(e.game) : ""
            const parts = []
            if (game) parts.push(game)
            const dur = durationText(e); if (dur) parts.push(dur)
            const state = e.state === "watched" || e.state === "started" ? e.state : "new"
            const prog = typeof e.progress === "number" && e.progress > 0 && e.progress < 1 ? e.progress : 0
            const total = Number(e.duration_s), pos = Number(e.position_s)
            if (state === "started" && total > 0 && pos >= 0 && pos < total) parts.push(clockText(total - pos) + " left")
            const date = e.created_at ? dateText(String(e.created_at)) : ""; if (date) parts.push(date)
            if (typeof e.views === "number") parts.push(countText(e.views) + (e.views === 1 ? " view" : " views"))
            out.push({ id: "sec:twitch:vod:" + id, name: String(e.title || "Untitled broadcast"), subtitle: parts.join("  \u00b7  "), kind: "twitch-vod", source: e.recording === true ? "Recording" : "",
                       glyph: "\ue22f", keywords: game ? [game] : [], transient: true, private: true, vodId: id,
                       watched: state === "watched", vodProgress: state === "started" ? prog : 0, recording: e.recording === true,
                       iconColor: state === "watched" ? "muted" : "" })   // circle-play
        }
        return out
    }
    function videosUrl(login) { return "https://www.twitch.tv/" + login.toLowerCase() + "/videos" }
    function vodList() {
        if (vodLoading) return [info("vod-loading", "Loading...", "", "")]
        if (vodOld) return [info("vod-old", "Update twitch-qs-mpv for past broadcasts", vodOldNote !== "" ? vodOldNote : "This version has no `vods` command", "\ue101"),   // triangle-exclamation
                            { id: "sec:twitch:vod-web", name: "Open past broadcasts in browser", subtitle: vodName, kind: "twitch-web", source: "", glyph: "\ue0c2",   // globe
                              transient: true, private: true, url: videosUrl(vodLogin) }]
        if (vodError !== "") {
            if (vodCode === 2) return [info("vod-error", "Not logged in", vodError, "\ue101"), loginRow("Run twitch-qs-mpv login")]   // triangle-exclamation
            return [info("vod-error", vodCode === 3 ? "Could not reach Twitch" : vodCode === 4 ? "Unknown channel" : "Could not load past broadcasts", vodError, "\ue101")]   // triangle-exclamation
        }
        if (vodRows.length === 0) return [info("vod-empty", "No past broadcasts", vodName, "")]
        return vodRows
    }
    function enterVods(login, name) {
        vodLogin = login; vodName = name || login; vodRows = []; vodError = ""; vodOld = false; vodOldNote = ""; vodCode = 0; vodLoading = true
        if (!twVods) { vodLoading = false; vodOld = true; return }          // no bin/twitch-qs-vods next to the app: too old
        if (vodProc.running) { vodRestart = true; vodProc.running = false } else vodProc.running = true
    }
    function leaveVods() {
        vodLogin = ""; vodRows = []; vodError = ""; vodOld = false; vodOldNote = ""; vodCode = 0; vodLoading = false; vodRestart = false
        vodProc.running = false
    }
    // Support is decided by the probe (twVods), never by sniffing output: an old app answers an unknown command with its usage text and
    // exit 2, the same code as "not logged in". After that the real exit codes are used: 2 not logged in, 3 network / API, 4 unknown
    // login, 1 (usage error / missing program) or anything else (could not start, killed) = update note + browser row.
    property var vodProc: Process {
        command: [src.twAppPath, "vods", src.vodLogin, "--json"]
        stdout: StdioCollector { id: vodOut }
        stderr: StdioCollector { id: vodErr }
        onExited: code => {
            if (src.vodRestart) { src.vodRestart = false; vodProc.running = true; return }
            if (!src.vodActive) return
            src.vodLoading = false
            if (code === 0) {
                const rows = src.parseVods(vodOut.text)
                if (rows === null) src.vodError = "Unexpected output from twitch-qs-mpv"
                else src.vodRows = rows
            } else if (code === 2 || code === 3 || code === 4) { src.vodCode = code; src.vodError = src.vodFailText(vodErr.text, code) }
            else { src.vodOld = true; src.vodOldNote = src.vodFailText(vodErr.text, code) }
            src.updated()
        }
    }

    // ---- twitch: channel search (twitch-qs-mpv search <query> --json) ------------------------------------------------
    // Typing >= 2 chars in the twitch section (not the nested broadcasts level) also searches channels that are not followed. Launcher.refresh()
    // calls search(q) on every refresh (idempotent) and appends searchTail(q) after the ranked followed matches. 300 ms debounce; a running
    // search is stopped when the query changes (its exit is ignored: the next run starts from onExited); results only show for the query they
    // were made for. Any failure shows nothing extra. Rows are twitchRow() rows (watch, past broadcasts, favourites, add to multi view).
    property string searchWant: ""                  // the trimmed query the user wants results for ("" = none)
    property string searchRun: ""                   // the query of the running / last started search
    property string searchDone: ""                  // the query searchRows belong to
    property var searchRows: []
    property bool searchRestart: false
    function searchOk(q) {
        return twSearch && twAppPath !== "" && twFollowsPath !== "" && !twitchLoading && twitchError === ""
            && q.length >= 2 && q.length <= 100 && !/[\x00-\x1f\x7f]/.test(q)
    }
    // searchRun is cleared so the exit of the process killed here is never taken for a result
    function searchStop() {
        searchWant = ""; searchRun = ""; searchDone = ""; searchRows = []; searchRestart = false; searchTimer.stop(); searchProc.running = false
    }
    function search(q) {
        if (vodActive) return                       // the nested broadcasts level keeps the state: back restores the same rows
        if (!searchOk(q)) { if (searchWant !== "" || searchRows.length > 0) searchStop(); return }
        if (q === searchWant) return
        searchWant = q
        searchTimer.restart()
    }
    property var searchTimer: Timer {
        interval: 300
        onTriggered: {
            if (src.searchWant === "" || src.searchWant === src.searchDone) return
            if (searchProc.running) { src.searchRestart = true; searchProc.running = false; return }   // the exit starts the new run
            src.searchRun = src.searchWant
            searchProc.running = true
        }
    }
    property var searchProc: Process {
        command: [src.twAppPath, "search", src.searchRun, "--json"]
        stdout: StdioCollector { id: seOut }
        onExited: code => {
            if (src.searchRestart) { src.searchRestart = false; src.searchRun = src.searchWant; if (src.searchWant !== "") searchProc.running = true; return }
            // only a finished run for the query that is still wanted counts (a killed run exits non-zero and has searchRun cleared)
            if (code !== 0 || src.searchRun === "" || src.searchRun !== src.searchWant) return
            const rows = src.parseSearch(seOut.text)
            src.searchDone = src.searchWant
            src.searchRows = rows === null ? [] : rows
            src.updated()
        }
    }
    // [{kind: live|offline, login, name, game, title, viewers: null, avatar, favorite}] -> rows; null when it is not a JSON array
    function parseSearch(text) {
        let arr
        try { arr = JSON.parse(text) } catch (e) { return null }
        if (!Array.isArray(arr)) return null
        const out = [], seen = {}
        for (const e of arr) {
            if (!e || typeof e !== "object") continue
            const login = String(e.login || "")
            if (!/^[A-Za-z0-9_]{2,25}$/.test(login) || seen[login.toLowerCase()]) continue
            seen[login.toLowerCase()] = true
            const live = e.kind === "live"
            const sub = (live ? (e.game ? String(e.game) : "live") : "offline") + "  ·  not followed"
            out.push(twitchRow(login, String(e.name || login), sub, live, typeof e.avatar === "string" && e.avatar.startsWith("/") ? e.avatar : "", favOf(login, e.favorite === true)))
        }
        return out
    }
    // rows for the query q that are not in the follows list; they go below the ranked followed matches
    // `shown` = the rows already in the list (the ranked followed matches). A followed channel the ranker did not keep (beyond its limit)
    // is shown here as its followed row; one that is already shown is skipped.
    function searchTail(name, q, shown) {
        if (name !== "twitch" || vodActive || searchDone === "" || searchDone !== q || !searchOk(q)) return []
        const followed = {}, have = {}
        for (const r of twitchRows) if (r.login) followed[String(r.login).toLowerCase()] = r
        for (const r of shown) if (r.login) have[String(r.login).toLowerCase()] = true
        const fol = [], rest = []   // followed channels first, whatever order Helix returned
        for (const r of searchRows) {
            const k = String(r.login).toLowerCase()
            if (have[k]) continue
            if (followed[k]) fol.push(followed[k]); else rest.push(r)
        }
        return fol.concat(rest)
    }

    // ---- screenshot / record (the former standalone menus) -------------------------------------------
    readonly property string shotScript: Quickshell.env("QS_SHOT_SCRIPT") || (Quickshell.env("HOME") + "/.config/hypr/scripts/screenshot.sh")
    readonly property string recScript: Quickshell.env("QS_RECORD_SCRIPT") || (Quickshell.env("HOME") + "/.config/hypr/scripts/screenrec.sh")
    readonly property string prefsDir: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/quickshell"
    readonly property real launchDelay: 0.25     // seconds between the launcher closing and the capture starting (old menus: 200 ms)

    readonly property var captureModes: [
        { id: "region", name: "Region", sub: "Drag a rectangle", glyph: "\ue3ac" },   // crop
        { id: "window", name: "Window", sub: "Click a window",   glyph: "\ue02e" },   // window-maximize
        { id: "output", name: "Screen", sub: "Whole monitor",    glyph: "\ue0d3" }   // desktop
    ]
    property int lastShot: 0                     // the sections reopen on the last used mode
    property int lastRec: 0
    property int fps: 60                         // saved choices (screenrec.conf, shared with screenrec.sh)
    property string format: "mp4"
    property string audio: "off"                 // off | desktop | mic | both
    readonly property var audioSources: [
        { id: "off",     name: "Off",                  glyph: "\ue129" },   // volume-off
        { id: "desktop", name: "Desktop",              glyph: "\ue12b" },   // volume-high
        { id: "mic",     name: "Microphone",           glyph: "\ue10f" },   // mic
        { id: "both",    name: "Desktop + microphone", glyph: "\ue10f" }
    ]
    readonly property var audioInfo: audioSources.find(a => a.id === audio) || audioSources[0]
    property bool recording: false

    function modeRows(kind, prefix, verb) {
        return captureModes.map((m, i) => ({ id: "sec:" + prefix + ":" + m.id, name: m.name, subtitle: m.sub, kind: kind, source: "",
                                             glyph: m.glyph, transient: true, private: true, mode: m.id, modeIndex: i }))
    }
    readonly property var shotRows: modeRows("shot", "shot")
    function recordRows() {
        const out = []
        if (recording)
            out.push({ id: "sec:rec:stop", name: "Stop recording", subtitle: "A recording is running", kind: "rec-stop", source: "Recording",
                       glyph: "\ue0e5", iconColor: "red", transient: true, private: true })   // stop
        const modes = modeRows("rec", "rec")
        for (const m of modes) out.push(m)
        out.push({ id: "sec:rec:opt:fps", name: "Frame rate", subtitle: "Enter switches between 30 and 60", kind: "rec-opt", opt: "fps",
                   source: fps + " fps", glyph: "\ue1e7", transient: true, private: true })   // film
        out.push({ id: "sec:rec:opt:format", name: "Format", subtitle: "Enter switches between MP4 and WebM", kind: "rec-opt", opt: "format",
                   source: format === "mp4" ? "MP4" : "WebM", glyph: "\ue41d", transient: true, private: true })   // file-video
        out.push({ id: "sec:rec:opt:audio", name: "Audio", subtitle: "Enter cycles off, desktop, microphone, both", kind: "rec-opt", opt: "audio",
                   source: audioInfo.name, glyph: audioInfo.glyph, transient: true, private: true })
        return out
    }
    // row to highlight when a section opens: the last used mode (after the Stop row while recording)
    function startSel(name) {
        if (name === "screenshot") return lastShot
        if (name === "record") return lastRec + (recording ? 1 : 0)
        return 0
    }

    function setOption(opt) {
        if (opt === "fps") fps = fps === 60 ? 30 : 60
        else if (opt === "format") format = format === "mp4" ? "webm" : "mp4"
        else if (opt === "audio") audio = audioSources[(audioSources.findIndex(a => a.id === audio) + 1) % audioSources.length].id
        saver.restart()
    }

    // run a capture script after the launcher is gone (Launcher.runItem has already hidden the layer)
    function later(argv) { Quickshell.execDetached(["sh", "-c", "sleep " + launchDelay + "; exec \"$@\"", "sh"].concat(argv)) }

    property var statusProc: Process {
        command: [src.recScript, "status"]
        onExited: code => { src.recording = code === 0; src.updated() }
    }
    property var saver: Timer {
        interval: 400
        onTriggered: prefs.setText("fps=" + src.fps + "\nformat=" + src.format + "\naudio=" + src.audio + "\n")
    }
    property var prefs: FileView {
        path: src.prefsDir + "/screenrec.conf"
        printErrors: false
        onLoaded: {
            for (const line of text().split("\n")) {
                const i = line.indexOf("=")
                if (i < 0) continue
                const k = line.slice(0, i).trim(), v = line.slice(i + 1).trim()
                if (k === "fps" && ["30", "60"].includes(v)) src.fps = parseInt(v)
                else if (k === "format" && ["mp4", "webm"].includes(v)) src.format = v
                else if (k === "audio" && ["off", "desktop", "mic", "both"].includes(v)) src.audio = v
                else if (k === "audio" && (v === "0" || v === "1")) src.audio = v === "1" ? "desktop" : "off"
            }
            src.updated()
        }
    }

    // channel -> twitch-qs-mpv watch, else mpv on the channel URL, else the URL in the default browser.
    // The login is validated again here and only ever passed as an argv element / positional parameter.
    function watchTwitch(login) {
        if (!/^[A-Za-z0-9_]{1,25}$/.test(login)) return
        const url = "https://www.twitch.tv/" + login.toLowerCase()
        if (twAppPath !== "") Quickshell.execDetached(["env", "TWITCH_QS_FONT=" + src.font, twAppPath, "watch", login])
        else if (twMpv) mpvToast(url)
        else Quickshell.execDetached(["xdg-open", url])
    }
    // a quick non-zero exit (offline channel, yt-dlp missing) becomes a notification
    function mpvToast(url) {
        Quickshell.execDetached(["sh", "-c",
            "s=$(date +%s); mpv \"$1\"; rc=$?; " +
            "if [ \"$rc\" -ne 0 ] && [ $(( $(date +%s) - s )) -lt 15 ]; then m=\"mpv exited with $rc\"; " +
            "command -v yt-dlp >/dev/null 2>&1 || m=\"$m (yt-dlp is not installed)\"; " +
            "notify-send -a Launcher Twitch \"$m\"; fi", "sh", url])
    }
    // past broadcast -> twitch-qs-mpv vod <id>, else mpv on the video URL, else the URL in the browser (id validated, argv only)
    function playVod(id) {
        if (!/^[0-9]{1,15}$/.test(id)) return
        const url = "https://www.twitch.tv/videos/" + id
        if (twAppPath !== "") Quickshell.execDetached(["env", "TWITCH_QS_FONT=" + src.font, twAppPath, "vod", id])
        else if (twMpv) mpvToast(url)
        else Quickshell.execDetached(["xdg-open", url])
    }

    // item actions (Launcher.doAction): returns true = done and close, "enter" = a nested level was pushed, false = not ours
    // ---- twitch: favourites (twitch-qs-mpv fav toggle <login>, prints on|off) ----------------------------------------
    property string favLogin: ""                    // the login being toggled ("" = idle; a second toggle meanwhile is ignored)
    function setFavorite(login, on) {
        const k = login.toLowerCase()
        favPending[k] = on
        const upd = r => r.kind === "twitch" && String(r.login).toLowerCase() === k ? Object.assign({}, r, { favorite: on, actions: twitchActions(on, r.source === "Live") }) : r
        twitchRows = twitchRows.map(upd)
        searchRows = searchRows.map(upd)
        updated()
    }
    property var favProc: Process {
        command: ["sh", "-c", "timeout 10 \"$1\" fav toggle \"$2\"", "sh", src.twAppPath, src.favLogin]
        stdout: StdioCollector { id: favOut }
        onExited: code => {
            const login = src.favLogin, v = favOut.text.trim()
            src.favLogin = ""
            if (code === 0 && (v === "on" || v === "off")) src.setFavorite(login, v === "on")
            else Quickshell.execDetached(["notify-send", "-a", "Launcher", "Twitch", "Could not change favourites for " + login])
        }
    }
    function action(id, item) {
        if (id === "twitch-fav") {
            if (!twFav || twAppPath === "" || favLogin !== "" || item.kind !== "twitch" || !/^[a-z0-9_]{2,25}$/.test(String(item.login || "").toLowerCase())) return false
            favLogin = String(item.login).toLowerCase(); favProc.running = true
            return "keep"
        }
        if (id === "twitch-add") {
            const login = String(item.login || "")
            if (!twAdd || twAppPath === "" || item.kind !== "twitch" || item.source !== "Live" || !/^[A-Za-z0-9_]{2,25}$/.test(login)) return false
            // `add` returns once the player took the channel (or was started), so the toast reports the real result
            Quickshell.execDetached(["sh", "-c", 'if err=$(env TWITCH_QS_FONT="$1" "$2" add "$3" 2>&1); then notify-send -a Launcher Twitch "Added $3 to multi view"; '
                                     + 'else notify-send -a Launcher -u critical Twitch "Could not add $3: ${err:-error}"; fi', "sh", src.font, twAppPath, login])
            return "keep"
        }
        if (id !== "twitch-vods" || item.kind !== "twitch" || !/^[A-Za-z0-9_]{1,25}$/.test(item.login || "")) return false
        if (twAppPath === "") { Quickshell.execDetached(["xdg-open", videosUrl(item.login)]); return true }
        enterVods(item.login, item.name)
        return "enter"
    }

    // ---- run -------------------------------------------------------------------------------------------------
    function run(item) {
        if (item.kind === "sound-out" || item.kind === "sound-in") {
            const out = item.kind === "sound-out"
            const setCmd = out ? "set-default-sink" : "set-default-source"
            const listCmd = out ? "sink-inputs" : "source-outputs"
            const moveCmd = out ? "move-sink-input" : "move-source-output"
            Quickshell.execDetached(["sh", "-c",
                "pactl " + setCmd + " \"$1\"; pactl list short " + listCmd + " | cut -f1 | while read -r i; do " +
                "[ -n \"$i\" ] && pactl " + moveCmd + " \"$i\" \"$1\"; done", "sh", item.device])
            return true
        }
        if (item.kind === "shot") { lastShot = item.modeIndex; later([shotScript, item.mode]); return true }
        if (item.kind === "rec") {
            lastRec = item.modeIndex
            later([recScript, item.mode, "--fps", String(fps), "--format", format, "--audio-source", audio])
            return true
        }
        if (item.kind === "rec-stop") { Quickshell.execDetached([recScript, "stop"]); return true }
        if (item.kind === "rec-opt") { setOption(item.opt); return true }
        if (item.kind === "power") { Quickshell.execDetached(["sh", "-c", item.command]); return true }
        if (item.kind === "twitch") { watchTwitch(item.login); return true }
        if (item.kind === "twitch-vod") { playVod(item.vodId); return true }
        if (item.kind === "twitch-web") { Quickshell.execDetached(["xdg-open", item.url]); return true }
        if (item.kind === "twitch-login" && twAppPath !== "") {
            Quickshell.execDetached(["env", "TWITCH_QS_FONT=" + src.font, src.twAppPath, "login"])
            return true
        }
        return false
    }
}
