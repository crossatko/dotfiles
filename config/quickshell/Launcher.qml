pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import Quickshell.Widgets
import QtQuick.Effects
import "launcher"
import "launcher/js/Ranker.js" as Ranker
import "launcher/js/Frecency.js" as Frecency

// Raycast-style launcher (beside Menu.qml, which stays on SUPER+D): a ModalMenu card (layer "qs-launcher") with a
// search field, a ranked result list (apps, commands, web-search fallbacks), quick-run badges and an action panel.
//   qs ipc call launcher toggle | show | hide
// Items come from sources (launcher/*Source.qml): each has `items` (static array), optionally dynamic(query) and
// run(item). To add a source: declare it below, add it to `sourceList`. Ranking and frecency: launcher/js/.
// State: ~/.local/state/launcher/usage.json (usage map), history.json (last 20 queries);
// optional ~/.config/launcher/config.json = { "aliases": { "<item id>": ["alias", ...] }, "screen": "<model substring>", "vmDir": "~/VMs",
// "isoDirs": ["~/Downloads", ...] }.
ModalMenu {
    id: lc

    kind: "launcher"
    animated: Motion.launcherMotion          // Settings -> Animations "Launcher": popup speed / curve / style
    cardWidth: launcherW
    // always the main display (Hyprland's monitors.primary = monitor1 sits at 0,0 on the workstation / VM hosts), and
    // inside its usable area (bar reserve + monitor reserved_area), so the card centres there
    // host override: config.json { "screen": "<text>" } = case-insensitive substring of a screen's model or name (e.g. its
    // model "MPG271QX", not the connector, which can change); no match / unset = the screen at 0,0
    property string screenMatch: ""
    property string vmDir: ""                       // config.json "vmDir": folder of the quickemu VMs (VmSource; default ~/VMs)
    property var vmIsoDirs: []                      // config.json "isoDirs": where VmSource looks for local .iso files
    fixedScreen: {
        const m = screenMatch.toLowerCase()
        const byMatch = m === "" ? null : Quickshell.screens.find(s => (s.model || "").toLowerCase().includes(m) || (s.name || "").toLowerCase() === m)
        return byMatch || Quickshell.screens.find(s => s.x === 0 && s.y === 0) || Quickshell.screens[0]
    }
    respectReserved: true
    focusItem: input
    // header follows the context: action panel (item name), argument prompt (item name), section, prefix mode, else "Launcher"
    readonly property var modeSource: section === "" && !argItem && query.trim() !== ""
        ? (sourceList.find(s => s.exclusive && s.exclusive(query.trim(), query)) || null) : null
    readonly property string rocket: Icons.rocket
    title: actionsOpen && current ? current.name
        : argItem ? argItem.name
        : section !== "" ? secSrc.header(section)
        : modeSource ? modeSource.modeTitle : "Launcher"
    titleSub: actionsOpen || argItem ? "" : section !== "" ? secSrc.headerSub(section) : ""
    icon: actionsOpen ? rocket
        : argItem ? (argItem.argGlyph || argItem.glyph || rocket)
        : section !== "" ? (secSrc.glyph(section) || rocket)
        : modeSource ? modeSource.modeGlyph : rocket
    // a section whose glyph is a brand mark (Twitch) draws its header icon with the brand font
    iconFamily: !actionsOpen && !argItem && section !== "" && secSrc.brand(section) ? Theme.brandFont : Theme.iconFont

    property string query: ""
    property var results: []
    property int sel: 0
    property int first: 0                           // first visible result (scroll offset)
    property bool actionsOpen: false
    property int asel: 0                            // selected action
    readonly property int afirst: Math.max(0, Math.min(asel - numResults + 1, actions.length - numResults))   // first visible action (the panel scrolls past numResults)
    property var usage: ({})
    property var history: []                        // last 20 queries, newest first
    property int histPos: -1                        // -1 = not recalling
    property var aliases: ({})
    property var argItem: null                      // item waiting for its text argument (item.argument set)
    property string argQuery: ""                    // the search text before the argument prompt
    property string argNote: ""                     // footer note under an argument prompt (e.g. a Wi-Fi password that is too short)
    readonly property bool argSecret: !!(argItem && argItem.secret)   // masked prompt (Wi-Fi password): never kept in history

    property string section: ""                     // "" = main list; else the open sub-menu (SectionsSource: sound-output, sound-input, power, twitch, screenshot, record)
    property bool sectionDirect: false              // section opened by IPC / keybind (openSection), not from the main list: Ctrl+C closes instead of going back
    property string confirmId: ""                   // section item waiting for a second Enter (destructive power actions)

    // scroll / selection memory per view (main list, each section, nested levels): saved before leaving a view, restored when Left / Backspace / Ctrl+C
    // comes back to it; cleared whenever the launcher opens. Key = the view's identity (viewKey).
    property var viewMem: ({})
    readonly property string viewKey: section + "|" + jfSrc.depth + "|" + vpnSrc.country + "|" + vmSrc.depth + "|" + secSrc.vodActive
    function saveView() {
        const it = results[sel]
        viewMem[viewKey] = { id: it ? it.id : "", sel: sel, first: first, query: input.text, order: results.map(r => r.id) }
    }
    // after refresh() of the view just returned to: same row selected, same scroll offset (false = nothing remembered)
    function restoreView() {
        const m = viewMem[viewKey]
        if (!m || results.length === 0) return false
        // entering a row re-ranks the main list (frecency), so put the rows back in the order they were left in: nothing shifts
        const pos = {}
        m.order.forEach((id, k) => { pos[id] = k })
        const at = r => pos[r.id] === undefined ? 1e9 : pos[r.id]
        results = results.map((r, k) => ({ r: r, k: k })).sort((x, y) => at(x.r) - at(y.r) || x.k - y.k).map(e => e.r)
        let i = m.id === "" ? -1 : results.findIndex(r => r.id === m.id)
        if (i < 0) i = Math.min(m.sel, results.length - 1)
        sel = i
        first = Math.max(0, Math.min(m.first, i), i - numResults + 1, 0)
        first = Math.min(first, Math.max(0, results.length - numResults))
        return true
    }

    readonly property int launcherW: 640                // the card: room for a title, its sub line, a shortcut and the badges on one row
    readonly property int numResults: 8                 // rows in view; the list scrolls past them
    readonly property int rowH: Theme.rowH
    readonly property int fieldH: Theme.rowH - Theme.gapTight   // 40: the search field, the one prominent control (taller than controlH)
    readonly property int progressW: 90                 // the meter of a progress row (VM downloads)
    readonly property int scrollW: 3                    // the scroll position mark at the list's right edge
    readonly property string stateDir: Quickshell.env("HOME") + "/.local/state/launcher"
    readonly property var current: results[sel]

    // sources: add new ones here
    AppsSource { id: appsSrc }
    CommandsSource { id: cmdSrc }
    WebSource { id: webSrc }
    ScriptSource { id: scriptSrc; active: lc.shown }
    CalcSource { id: calcSrc; onUpdated: lc.refreshKeep() }
    WindowSource { id: winSrc; active: lc.shown }
    EmojiSource { id: emojiSrc }
    // the file browser (launcher/FileBrowser.qml), one instance per mode (launcher/js/Fs.js MODES)
    FileBrowser { id: pathSrc; mode: "browse"; active: lc.shown; onUpdated: lc.refreshKeep() }     // "/..." or "~/...": browse a folder
    FileBrowser { id: findSrc; mode: "find"; active: lc.shown; onUpdated: lc.refreshKeep() }       // "f <text>": name search under ~
    ClipboardSource { id: clipSrc; active: lc.shown; onUpdated: lc.refreshKeep() }
    FileBrowser { id: projSrc; mode: "projects"; active: lc.shown; onUpdated: lc.refreshKeep() }   // "code <text>": projects, opened in zellij
    JellyfinSource { id: jfSrc; onUpdated: lc.refreshKeep() }
    NetSource { id: netSrc; active: lc.shown; section: lc.section; onUpdated: lc.refreshKeep(); onFinished: lc.close() }   // Network / Bluetooth sections (closes after a connect)
    WebappSource {                                  // Install webapp section: opens its own text prompts, closes after installing
        id: waSrc
        onUpdated: lc.refreshKeep()
        onFinished: lc.close()
        // a new prompt replaces an open webapp prompt (address -> name), but never a non-empty filter the user is typing in
        onPrompt: item => {
            if (!lc.shown || lc.section !== "webapp" || lc.actionsOpen) return
            if (lc.argItem ? !waSrc.owns(lc.argItem) : lc.query !== "") return
            lc.argItem = null
            lc.runItem(item)
        }
        // lookup done: the open name prompt gets the new row; the suggestion goes into the field only while it is empty,
        // so a name typed meanwhile stays exactly as typed
        onSuggest: (item, text) => {
            if (!lc.shown || lc.section !== "webapp" || lc.actionsOpen) return
            if (lc.argItem && lc.argItem.kind === item.kind) {
                lc.argItem = item
                if (input.text === "" && text !== "") { input.text = text; input.cursorPosition = text.length }
            } else if (!lc.argItem && lc.query === "") lc.runItem(item)
        }
    }
    VpnSource { id: vpnSrc; sw: VpnSwitch; active: lc.shown; section: lc.section; onUpdated: lc.refreshKeep() }   // Tailscale / Mullvad sections
    Binding { target: vmSrc; property: "pkgHint"; value: OptionalPackages.isMissing("virtualization") ? OptionalPackages.hintRow("virtualization") : null }
    Binding { target: secSrc; property: "gamingHint"; value: OptionalPackages.isMissing("gaming") ? OptionalPackages.hintRow("gaming", { name: "Switch to Gamescope", subtitle: "Not installed  ·  Enter copies the install command" }) : null }
    Connections { target: lc; function onShownChanged() { if (lc.shown) OptionalPackages.refresh() } }
    Binding { target: VmService; property: "launcherOpen"; value: vmSrc.current }   // job progress polls at 1 s only while the VM section is shown
    VmSource {                                      // quickemu VMs section
        id: vmSrc
        active: lc.shown; section: lc.section; cfgDir: lc.vmDir; cfgIsoDirs: lc.vmIsoDirs
        jobs: VmService.allJobs
        onJobStart: (os, rel, ed, ram, cores, disk) => VmService.startJob(os, rel, ed, ram, cores, disk)
        onJobCancel: id => VmService.cancel(id)
        onUpdated: lc.refreshKeep()
        onFinished: lc.close()                      // a VM from a local ISO was created and is booting
        onSelect: id => {                           // the VM made with "Create only" appeared: select it
            const i = lc.results.findIndex(r => r.id === id)
            if (i >= 0) { lc.sel = i; if (i < lc.first) lc.first = i; else if (i >= lc.first + lc.numResults) lc.first = i - lc.numResults + 1 }
        }
    }
    SectionsSource { id: secSrc; font: Theme.font; binds: Binds; jf: jfSrc; vpn: vpnSrc; net: netSrc; web: waSrc; vm: vmSrc; onUpdated: lc.refreshKeep() }
    readonly property var sourceList: [appsSrc, winSrc, cmdSrc, secSrc, jfSrc, netSrc, vpnSrc, vmSrc, waSrc, scriptSrc, calcSrc, emojiSrc, pathSrc, findSrc, clipSrc, projSrc, webSrc]

    readonly property var allItems: {
        const out = []
        for (const s of sourceList)
            for (const it of s.items) {
                const al = aliases[it.id]
                out.push(al && al.length ? Object.assign({}, it, { aliases: al }) : it)
            }
        return out
    }
    onAllItemsChanged: if (shown && section === "") refresh()   // section rows do not depend on the main list

    // Sources may be async: they emit updated() and the launcher calls refreshKeep() (same list, selection kept).
    // A source with exclusive(q) true (prefix modes: ":" emoji, "/" files) owns the whole list for that query.
    // dynamic() items with `top: true` go above the ranked results.
    function refresh(keep) {
        const q = argItem ? argQuery : query.trim()     // under a text prompt the field holds the argument, not a filter
        if (section !== "") {                           // inside a section: only its rows, filtered with the ranker (no usage)
            if (section === "twitch") secSrc.search(q)   // channel search for channels that are not followed (debounced, async; no-op without app support)
            let rows = section === "jellyfin" ? jfSrc.listFor(q) : section === "vms" ? vmSrc.listFor(q) : secSrc.rows(section)   // jellyfin: nested level / server search, no usage ranking
            if (q !== "" && section !== "jellyfin" && !(section === "vms" && vmSrc.unranked(q))) rows = secSrc.extra(section, q).concat(Ranker.rank(rows, q, {}, Date.now(), { limit: 50 }).map(r => r.item))
            if (q !== "" && section === "twitch") rows = rows.concat(secSrc.searchTail(section, q, rows))   // channels that are not followed, below the followed matches
            const prevId = keep && results[sel] ? results[sel].id : ""
            const hadStop = results.some(r => r.kind === "rec-stop")
            // a status block (Loading / error / Try again rows) that gets replaced hands the selection to the row now at its first position,
            // e.g. Try again -> Loading... -> the first loaded row, instead of whatever row slid under the old index
            const isStatus = r => r && (r.kind === "info" || r.kind === "jf-retry")
            let statusAt = sel
            while (isStatus(results[sel]) && statusAt > 0 && isStatus(results[statusAt - 1])) statusAt--
            const fromStatus = isStatus(results[sel])
            results = rows.map(it => it.id === confirmId
                ? Object.assign({}, it, { name: it.confirmText || ("Confirm: " + it.name), subtitle: it.confirmSub || "Press Enter again to confirm", glyph: Icons.warning, iconColor: "red" })
                : it)
            let i = 0
            if (keep) {                                 // same row stays selected (rows can shift: Stop recording appears once the status is known)
                i = results.findIndex(r => r.id === prevId)
                if (i < 0) i = Math.min(fromStatus ? statusAt : sel, results.length - 1)
                if (!hadStop && q === "" && results.some(r => r.kind === "rec-stop")) i = 0
            } else if (q === "") i = secSrc.startSel(section)   // sections reopen on the last used capture mode
            sel = Math.max(0, i)
            first = keep ? Math.min(first, sel) : 0
            if (sel >= first + numResults) first = sel - numResults + 1
            if (section === "jellyfin") jfSrc.nearEnd(sel, results.length)   // a page that just loaded may leave the selection near the end
            return
        }
        let list, top = [], tail = []
        const ex = q === "" ? null : sourceList.find(s => s.exclusive && s.exclusive(q, query))   // 2nd arg: raw (untrimmed) text
        if (ex) list = ex.dynamic(q, query)
        else {
            list = Ranker.rank(allItems, q, usage, Date.now(), { limit: 50 }).map(r => r.item)
            if (q !== "")
                for (const s of sourceList)
                    if (s.dynamic)
                        for (const it of s.dynamic(q, query)) (it.top ? top : tail).push(it)
            list = top.concat(list, tail)
        }
        results = list
        if (keep) { sel = Math.min(sel, Math.max(0, list.length - 1)); first = Math.min(first, sel) }
        else { sel = 0; first = 0 }
    }
    function refreshKeep() { if (shown) refresh(true) }   // also under a prompt: rows behind it stay current (lookup / connect progress)

    function clearConfirm() { if (confirmId !== "") { confirmId = ""; if (shown) refresh(true) } }
    onQueryChanged: { confirmId = ""; jfSrc.track(query, section); if (shown && !argItem) refresh() }
    onSelChanged: { clearConfirm(); if (section === "jellyfin") jfSrc.nearEnd(sel, results.length) }   // Jellyfin: next page of a long library
    onOpening: {
        actionsOpen = false; histPos = -1; argItem = null; confirmId = ""; viewMem = ({})
        jfSrc.reset()
        Binds.load()                                    // shortcut hints on the rows
        section = presetSection
        sectionDirect = section !== ""
        if (section !== "") secSrc.enter(section)
        presetSection = ""
        query = preset; input.text = preset; preset = ""
        refresh()
        replayWallpaper()
    }

    // opening on an EMPTY workspace advances that monitor's play-once video wallpaper by one burst (like a workspace switch,
    // hypr/scripts/video-replay.lua); theme/mpv/replay.py (= `theme.py video replay`, ~5 ms instead of ~50) debounces itself
    // and does nothing for loop / image wallpapers
    property string replayConn: ""
    function replayWallpaper() {
        const m = Hyprland.focusedMonitor, ws = m ? m.activeWorkspace : null
        if (!ws || ws.toplevels.values.length > 0 || replay.running) return
        const c = m.name
        if (typeof c !== "string" || !/^[A-Za-z0-9_.-]+$/.test(c) || c.length > 40) return
        replayConn = c
        replay.running = true
    }
    Process {
        id: replay
        command: ["python3", "-I", "-S", Quickshell.env("HOME") + "/.config/theme/mpv/replay.py", lc.replayConn]
    }

    // ---- sections (sub-menus: sound output / input, power, twitch) ------------------------------------------------
    property string presetSection: ""
    function enterSection(name) {
        if (!secSrc.title(name)) return
        saveView()
        section = name; sectionDirect = false; confirmId = ""; actionsOpen = false; histPos = -1
        secSrc.enter(name)
        input.text = ""
        refresh()
    }
    // qs ipc call launcher section <name>: open straight inside the section; a second call for the same section closes
    function openSection(name) {
        if (!secSrc.title(name)) return
        if (shown) {
            if (argItem || actionsOpen) return
            if (section === name) close(); else { enterSection(name); sectionDirect = true }
            return
        }
        presetSection = name
        open()
    }
    // Left / Ctrl+C: one level back (section -> main list), at the root close
    function back() {
        if (section === "") { close(); return }
        if (section === "jellyfin" && jfSrc.depth > 0) { backJellyfin(); return }
        if (section === "mullvad" && vpnSrc.country !== "") {   // nested city level -> the country list, country stays selected
            const id = "vpn:mv:cc:" + vpnSrc.country
            vpnSrc.leaveCountry()
            confirmId = ""; histPos = -1
            input.text = ""
            refresh()
            const i = results.findIndex(r => r.id === id)
            if (!restoreView() && i > 0) { sel = i; first = Math.max(0, i - numResults + 1) }
            return
        }
        if (section === "vms" && vmSrc.depth > 0) {     // VMs: nested level (OS / release / edition / snapshots) -> its parent, row re-selected
            const id = vmSrc.pop()
            confirmId = ""; histPos = -1
            input.text = ""
            refresh()
            const i = results.findIndex(r => r.id === id)
            if (!restoreView() && i > 0) { sel = i; first = Math.max(0, i - numResults + 1) }
            return
        }
        if (section === "twitch" && secSrc.vodActive) {  // nested "Past broadcasts" level -> the channel list, channel stays selected
            const id = "sec:twitch:" + secSrc.vodLogin
            secSrc.leaveVods()
            confirmId = ""; histPos = -1
            // a channel that came from the channel search is not in the plain list: keep the query so the row is still there
            const mem = viewMem[viewKey]
            input.text = mem && mem.query !== "" && !secSrc.twitchRows.some(r => r.id === id) ? mem.query : ""
            refresh()
            const i = results.findIndex(r => r.id === id)
            if (!restoreView() && i > 0) { sel = i; first = Math.max(0, i - numResults + 1) }
            return
        }
        section = ""; sectionDirect = false; confirmId = ""; histPos = -1
        const m = viewMem[viewKey]
        input.text = m ? m.query : ""                   // the main list comes back with its filter, row and scroll offset
        refresh()
        restoreView()
    }
    // Jellyfin nested level -> its parent (filter text and selected row restored); leaving the last level of a "jf " prefix search returns to it
    function backJellyfin() {
        const r = jfSrc.pop()
        confirmId = ""; histPos = -1
        if (jfSrc.depth === 0 && jfSrc.fromPrefix) { section = ""; sectionDirect = false }
        input.text = r.text
        input.cursorPosition = input.text.length
        refresh()
        const i = results.findIndex(x => x.id === r.selId)
        if (!restoreView() && i > 0) { sel = i; first = Math.max(0, i - numResults + 1) }
    }
    // after an action pushed a nested level (Twitch past broadcasts, Jellyfin browse): fresh list, empty filter
    function afterEnter() {
        if (section === "" && jfSrc.depth > 0) { section = "jellyfin"; sectionDirect = false }   // browsing from the "jf " prefix mode
        actionsOpen = false; confirmId = ""; histPos = -1
        input.text = ""
        refresh()
    }
    // Key handlers shared by the search field's Keys.onPressed.
    // Esc always closes the launcher (Left goes back). Ctrl+C: a section entered from the main list goes one level back, a section
    // opened directly (keybind / IPC) closes
    function keyCancel() {
        if (section !== "" && !sectionDirect) back(); else close()
    }
    // Left = one level back: action panel -> list, nested level -> its parent list, section -> main list. Outside the panel only when
    // it would not move the text caret (empty filter, or caret at 0 without selection)
    function keyLeft() {
        if (argItem) return false
        if (actionsOpen) { actionsOpen = false; return true }
        if (section === "") return false
        if (input.text !== "" && (input.cursorPosition !== 0 || input.selectionStart !== input.selectionEnd)) return false
        back()
        return true
    }
    // Right = into the selected item's options, only when it would not move the text caret (empty filter, or caret at the end without
    // selection): a Twitch channel goes straight to its past broadcasts, any other item with actions opens the action panel (Ctrl+K)
    function keyRight() {
        if (actionsOpen || argItem || !current) return false
        const jfBrowse = jfSrc.rightHintFor(current)
        const cities = current.kind === "vpn-country" || !!current.vmNav   // Mullvad country -> its cities, VMs: New VM / OS / release -> next level
        if (!jfBrowse && !cities && actions.length < 2) return false
        if (input.text !== "" && (input.cursorPosition !== input.text.length || input.selectionStart !== input.selectionEnd)) return false
        if (cities) runItem(current)
        else if (current.actions && current.actions.some(a => a.id === "twitch-vods")) doAction("twitch-vods")
        else if (jfBrowse) doAction("jf-browse")
        else openActions()
        return true
    }
    // Backspace on an empty filter inside a section goes back like Left
    function keyBackspace() {
        if (section === "" || actionsOpen || argItem || input.text !== "") return false
        back()
        return true
    }
    // footer hint for Right ("" = the selected row has no options)
    readonly property string rightHint: actionsOpen || argItem || !current || (actions.length < 2 && !jfSrc.rightHintFor(current) && current.kind !== "vpn-country" && !current.vmNav) ? ""
        : current.kind === "vpn-country" ? "→ cities" : current.vmNav ? "→ open" : current.actions && current.actions.some(a => a.id === "twitch-vods") ? "→ broadcasts" : jfSrc.rightHintFor(current) ? "→ browse" : "→ options"

    // Tab in a path query ("/..." or "~/..."): shell-like completion of the last component (FileBrowser.complete); elsewhere Tab moves down
    function completePath() {
        const t = pathSrc.complete(input.text, current)
        if (t !== null && t !== input.text) { histPos = -1; input.text = t; input.cursorPosition = t.length }
    }
    // footer hint for Ctrl+Enter: a row's secondary run action (`alt: { id, hint }`, an id of its Ctrl+K actions; file rows: open in zellij)
    readonly property string altHint: !actionsOpen && !argItem && current && current.alt ? "Ctrl+Enter " + current.alt.hint : ""

    // open with the search field prefilled (qs ipc call launcher query "v "); on an open launcher just sets the text
    property string preset: ""
    function openWith(q) {
        if (shown && !argItem && !actionsOpen) { input.text = q; input.cursorPosition = q.length; return }
        preset = q
        open()
        input.cursorPosition = input.text.length
    }

    function move(d) {
        if (results.length === 0) return
        sel = Math.max(0, Math.min(results.length - 1, sel + d))
        if (sel < first) first = sel
        else if (sel >= first + numResults) first = sel - numResults + 1
    }

    // ---- running -----------------------------------------------------------------------------------------
    function runItem(item, arg) {
        if (!item) { close(); return }
        if (item.kind === "info" || item.kind === "bind") return   // loading / error rows in a section
        if (item.kind === "pkg-hint") {                  // optional bundle missing: copy the install command, stay open
            Quickshell.execDetached(["sh", "-c", "printf '%s' \"$1\" | wl-copy; notify-send -a Launcher 'Copied install command' \"$1\"", "sh", item.installCommand])
            return
        }
        if (item.descend !== undefined) {                // file browser: a folder row descends (query = its path + "/"), nothing recorded
            input.text = item.descend; input.cursorPosition = input.text.length
            return
        }
        if (item.kind === "section") {                   // root row: push the section (the entry itself is recorded)
            usage = Frecency.record(usage, item.id, query.trim().toLowerCase(), Date.now())
            saveUsage.restart()
            enterSection(item.section)
            return
        }
        if (item.kind === "jf-nav" || item.kind === "vpn-country" || item.vmNav) saveView()
        if (item.kind === "jf-nav" || item.kind === "jf-retry") {   // Jellyfin: open a nested level / reload (not recorded, launcher stays open)
            const r = jfSrc.action(item.kind === "jf-nav" ? "jf-browse" : "jf-retry", item)
            if (r === "enter") afterEnter(); else refresh(true)
            return
        }
        if (item.kind === "vpn-country") {               // Mullvad: descend to the cities of a country (not recorded, launcher stays open)
            vpnSrc.enterCountry(item.cc)
            afterEnter()
            return
        }
        if (item.vmNav) {                                // VMs: New VM / OS / release rows open the next level (not recorded, launcher stays open)
            vmSrc.push(item)
            afterEnter()
            return
        }
        if (item.kind === "rec-opt") {                   // recording options: toggle, save, stay open
            secSrc.run(item)
            refresh(true)
            return
        }
        if (item.confirm && confirmId !== item.id) {     // destructive: ask for a second Enter first
            confirmId = item.id
            refresh(true)
            return
        }
        if (item.argument && arg === undefined) {       // ask for the argument first
            argQuery = query.trim(); argNote = ""; argItem = item
            input.text = item.argInit || ""             // e.g. the suggested web app name, editable
            input.cursorPosition = input.text.length
            return
        }
        const inPlace = [netSrc, vpnSrc, waSrc, vmSrc].find(s => s.owns(item))
        if (inPlace) {                                  // Network / Bluetooth / Install webapp rows act in place: progress and errors show on the row
            const r = inPlace.activate(item, arg)
            if (typeof r === "string") { argNote = r; return }   // the prompt stays, with this note in the footer
            const prompt = argItem !== null
            argItem = null; argNote = ""; confirmId = ""
            if (prompt) { input.text = argQuery; input.cursorPosition = input.text.length }   // also wipes the password from the field
            refresh(true)
            const i = results.findIndex(r => r.id === item.id)   // the text change above re-ran refresh(): stay on the row that is connecting
            if (i >= 0) { sel = i; if (sel < first) first = sel; else if (sel >= first + numResults) first = sel - numResults + 1 }
            return
        }
        const q = argItem ? argQuery : query.trim()
        argItem = null
        shown = false
        for (const s of sourceList)
            if (s.run && s.run(item, arg)) break
        if (item.kind !== "web" && !item.transient) {
            usage = Frecency.record(usage, item.id, q.toLowerCase(), Date.now())
            saveUsage.restart()
        }
        if (q !== "" && !item.private) {                 // private items (clipboard): the query text is never kept
            history = [q].concat(history.filter(h => h !== q)).slice(0, 20)
            saveHistory.restart()
        }
    }

    // shortcut of a row, from the Hyprland binds (Binds.keysFor): a section row = `launcher section <name>`, a command row = its command
    function hintFor(it) {
        const k = Binds.cmdKeys                         // read for the binding: rows update when the binds arrive
        if (it.kind === "app") return Binds.progKeys && it.argv && it.argv.length ? Binds.keysForApp(it.argv) : []   // progKeys read for the binding
        const cmd = it.kind === "section" ? "qs ipc call launcher section " + it.section
            : it.kind === "command" ? String(it.command).replace(/^sleep [0-9.]+; /, "") : ""
        return cmd !== "" && k[cmd] ? k[cmd] : []
    }

    function runIndex(i) { if (i >= 0 && i < results.length) runItem(results[i]) }

    // ---- actions (Ctrl+K) ----------------------------------------------------------------------------------
    readonly property var actions: {
        const it = current
        if (!it) return []
        const u = usage[it.id] || {}
        const a = [{ id: "run", label: it.runLabel || "Run", glyph: Icons.play }]
        if (it.kind !== "web" && !it.transient) {
            a.push({ id: "pin", label: u.pinned ? "Unpin" : "Pin", glyph: Icons.thumbtack })       // thumbtack
            a.push({ id: "hide", label: "Hide", glyph: Icons.eyeOff })                        // eye-slash
        }
        if (it.kind === "app") a.push({ id: "reveal", label: "Open .desktop location", glyph: Icons.folderOpen })   // folder-open
        return a.concat(it.actions || [])
    }

    function doAction(id) {
        const it = current
        if (!it) { actionsOpen = false; return }
        if (id === "run") { runItem(it); return }
        const def = actions.find(a => a.id === id)
        if (def && def.confirm && actionConfirm !== id) { actionConfirm = id; return }
        actionConfirm = ""
        if (id === "pin") {
            usage = Frecency.setPinned(usage, it.id, !(usage[it.id] && usage[it.id].pinned))
            saveUsage.restart()
        } else if (id === "hide") {
            usage = Frecency.setHidden(usage, it.id, true)
            saveUsage.restart()
        } else if (id === "reveal") {
            shown = false
            appsSrc.reveal(it)
            return
        } else {                                        // item-specific actions (it.actions), handled by the source
            saveView()                                  // may push a nested level (Twitch past broadcasts, Jellyfin browse)
            for (const s of sourceList)
                if (s.action) {
                    const r = s.action(id, it)
                    if (r === "keep") { actionsOpen = false; refresh(true); return }   // stays open (e.g. clipboard delete)
                    if (r === "enter") { afterEnter(); return }   // pushed a nested level (Twitch past broadcasts, Jellyfin browse)
                    if (r && typeof r === "object") { actionsOpen = false; runItem(r); return }   // an item to run now, e.g. a text prompt (VMs: type a RAM value)
                    if (r) { shown = false; return }
                }
        }
        actionsOpen = false
        refresh()
    }

    function openActions() {
        if (!current) return
        asel = 0; actionConfirm = ""
        actionsOpen = true
    }
    // action-panel entries with `confirm: true` (Uninstall webapp) need a second Enter; moving or closing the panel disarms
    property string actionConfirm: ""
    onAselChanged: actionConfirm = ""
    onActionsOpenChanged: actionConfirm = ""

    // ---- state files -------------------------------------------------------------------------------------
    Component.onCompleted: mkdir.running = true
    Process {
        id: mkdir
        command: ["mkdir", "-p", lc.stateDir, Quickshell.env("HOME") + "/.config/launcher"]
        onExited: { usageFile.reload(); historyFile.reload(); configFile.reload() }
    }
    Timer { id: saveUsage; interval: 300; onTriggered: usageFile.setText(JSON.stringify(lc.usage) + "\n") }
    Timer { id: saveHistory; interval: 300; onTriggered: historyFile.setText(JSON.stringify(lc.history) + "\n") }

    FileView {
        id: usageFile
        path: lc.stateDir + "/usage.json"
        printErrors: false
        atomicWrites: true
        onLoaded: {
            try {
                const u = JSON.parse(text())
                if (u && typeof u === "object" && !Array.isArray(u)) lc.usage = Frecency.prune(u, Date.now())
            } catch (e) {}
            if (lc.shown) lc.refresh()
        }
    }
    FileView {
        id: historyFile
        path: lc.stateDir + "/history.json"
        printErrors: false
        atomicWrites: true
        onLoaded: {
            try {
                const h = JSON.parse(text())
                if (Array.isArray(h)) lc.history = h.filter(s => typeof s === "string").slice(0, 20)
            } catch (e) {}
        }
    }
    FileView {
        id: configFile
        path: Quickshell.env("HOME") + "/.config/launcher/config.json"
        printErrors: false
        onLoaded: {
            try {
                const c = JSON.parse(text())
                if (c && c.aliases && typeof c.aliases === "object") lc.aliases = c.aliases
                if (c && typeof c.screen === "string") lc.screenMatch = c.screen
                if (c && typeof c.vmDir === "string") lc.vmDir = c.vmDir
                if (c && Array.isArray(c.isoDirs)) lc.vmIsoDirs = c.isoDirs.filter(d => typeof d === "string")
            } catch (e) {}
        }
    }

    // ---- search field: a hairline box, a soft accent edge while it has the focus ----
    Rectangle {
        Layout.fillWidth: true
        implicitHeight: lc.fieldH
        radius: Theme.radiusModal
        color: Theme.alpha(Theme.fg, 0.07)
        border.width: 1
        border.color: input.activeFocus ? Theme.alpha(Theme.accent, 0.4) : Theme.alpha(Theme.overlay, 0.45)
        Behavior on border.color { ColorAnimation { duration: Motion.hoverMs; easing.type: Motion.easeHover } }

        RowLayout {
            anchors { fill: parent; leftMargin: Theme.pad; rightMargin: Theme.pad }
            spacing: Theme.padSm
            Icon { text: lc.argSecret ? Icons.key : Icons.search; font.pixelSize: Theme.iconMd; color: Theme.muted; horizontalAlignment: Text.AlignHCenter; Layout.preferredWidth: Theme.iconCol }   // magnifying-glass (key while a Wi-Fi password is typed)
            TextInput {
                id: input
                Layout.fillWidth: true
                clip: true
                color: Theme.fg
                selectionColor: Theme.accentHover
                selectedTextColor: Theme.fg
                font.family: Theme.font
                font.pixelSize: Theme.fontLead
                // Wi-Fi password prompt: masked, no input-method prediction / learning
                echoMode: lc.argSecret ? TextInput.Password : TextInput.Normal
                passwordCharacter: "\u2022"
                inputMethodHints: lc.argSecret ? Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase : Qt.ImhNone
                onTextChanged: { lc.query = text; if (lc.argNote !== "") lc.argNote = "" }
                onTextEdited: lc.histPos = -1

                Label {
                    visible: input.text === ""
                    anchors.verticalCenter: parent.verticalCenter
                    text: lc.argItem ? lc.argItem.name + ": " + lc.argItem.argument : lc.section !== "" ? "Filter..." : "Search apps, windows, commands · : emoji · / files · code projects"
                    color: Theme.muted
                    font.pixelSize: Theme.fontLead
                }

                function recall(pos) {
                    lc.histPos = pos
                    text = pos < 0 ? "" : lc.history[pos]
                    cursorPosition = text.length
                }

                Keys.onPressed: ev => {
                    const ctrl = ev.modifiers & Qt.ControlModifier
                    const k = ev.key
                    ev.accepted = true
                    if (lc.argItem) {
                        if (k === Qt.Key_Escape) lc.close()
                        else if (ctrl && k === Qt.Key_C) { lc.argItem = null; lc.argNote = ""; text = lc.argQuery }
                        else if (k === Qt.Key_Return || k === Qt.Key_Enter) lc.runItem(lc.argItem, text)
                        else ev.accepted = false
                        return
                    }
                    if (lc.actionsOpen) {
                        const n = lc.actions.length
                        if (k === Qt.Key_Escape) lc.close()
                        else if (ctrl && k === Qt.Key_K) lc.actionsOpen = false
                        else if (k === Qt.Key_Left) lc.keyLeft()
                        else if (k === Qt.Key_Return || k === Qt.Key_Enter) lc.doAction(lc.actions[lc.asel].id)
                        else if (k === Qt.Key_Down || k === Qt.Key_Tab || (ctrl && (k === Qt.Key_N || k === Qt.Key_J))) lc.asel = Math.min(n - 1, lc.asel + 1)
                        else if (k === Qt.Key_Up || k === Qt.Key_Backtab || (ctrl && k === Qt.Key_P)) lc.asel = Math.max(0, lc.asel - 1)
                        else ev.accepted = false
                        return
                    }
                    if (k === Qt.Key_Escape) lc.close()
                    else if (ctrl && k === Qt.Key_C) lc.keyCancel()
                    else if (k === Qt.Key_Left && !ctrl && !(ev.modifiers & Qt.ShiftModifier) && lc.keyLeft()) {}
                    else if (k === Qt.Key_Right && !ctrl && !(ev.modifiers & Qt.ShiftModifier) && lc.keyRight()) {}
                    else if (k === Qt.Key_Backspace && !ctrl && lc.keyBackspace()) {}
                    else if ((k === Qt.Key_Return || k === Qt.Key_Enter) && ctrl && lc.current && lc.current.alt) lc.doAction(lc.current.alt.id)
                    else if (k === Qt.Key_Return || k === Qt.Key_Enter) lc.runIndex(lc.sel)
                    else if (ctrl && k === Qt.Key_K) lc.openActions()
                    else if (ctrl && k >= Qt.Key_1 && k <= Qt.Key_9) lc.runIndex(lc.first + (k - Qt.Key_1))
                    else if (k === Qt.Key_Tab && !ctrl && lc.section === "" && lc.modeSource === pathSrc) lc.completePath()
                    else if (k === Qt.Key_Down || k === Qt.Key_Tab || (ctrl && (k === Qt.Key_N || k === Qt.Key_J))) {
                        if (lc.histPos >= 0) recall(lc.histPos - 1)
                        else lc.move(1)
                    }
                    else if (k === Qt.Key_Up || k === Qt.Key_Backtab || (ctrl && k === Qt.Key_P)) {
                        if ((text === "" || lc.histPos >= 0) && lc.sel === 0 && lc.history.length > 0)
                            recall(Math.min(lc.history.length - 1, lc.histPos + 1))
                        else lc.move(-1)
                    }
                    else if (k === Qt.Key_PageDown) lc.move(lc.numResults)
                    else if (k === Qt.Key_PageUp) lc.move(-lc.numResults)
                    else if (ctrl && k === Qt.Key_U) text = ""
                    else if (ctrl && k === Qt.Key_W) text = text.replace(/\s*\S*\s*$/, "")
                    else ev.accepted = false
                }
            }
            Label { visible: !lc.argSecret; text: lc.results.length; color: Theme.muted; font.pixelSize: Theme.fontCaption }
        }
    }

    // ---- results (a window of numResults rows over `results`) ----------------------------------------------
    Item {
        id: list
        Layout.fillWidth: true
        readonly property int gap: Theme.gapTight
        readonly property bool scrolls: lc.results.length > lc.numResults
        readonly property int scrollInset: scrolls ? Theme.padSm : 0   // room for the scroll mark at the right
        implicitHeight: lc.numResults * lc.rowH + (lc.numResults - 1) * gap

        // a section / the action panel swapped in: the rows arrive (not on every keystroke: typing must stay instant)
        Reveal { id: listReveal; rise: 6 }
        Connections {
            target: lc
            function onSectionChanged() { listReveal.play() }
            function onActionsOpenChanged() { listReveal.play() }
        }
        // the selection is one marker gliding between rows (GlideHighlight), not a fill switching row by row: the
        // selected row's accent fill and outline
        GlideHighlight {
            glide: false   // arrow keys move the tint instantly
            visible: !lc.actionsOpen && lc.results.length > 0 && lc.sel >= lc.first && lc.sel < lc.first + lc.numResults
            want: Qt.rect(0, (lc.sel - lc.first) * (lc.rowH + list.gap), list.width - list.scrollInset, lc.rowH)
            radius: Theme.radiusModal
            color: Theme.alpha(Theme.accent, 0.26)
            border.width: 1
            border.color: Theme.accentEdge
        }
        GlideHighlight {
            glide: false   // arrow keys move the tint instantly
            visible: lc.actionsOpen && lc.actions.length > 0
            want: Qt.rect(0, (lc.asel - lc.afirst) * (lc.rowH + list.gap), list.width, lc.rowH)
            radius: Theme.radiusModal
            color: Theme.alpha(Theme.accent, 0.26)
            border.width: 1
            border.color: Theme.accentEdge
        }

        WheelHandler {
            enabled: !lc.actionsOpen
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            onWheel: ev => lc.move(ev.angleDelta.y < 0 ? 1 : -1)
        }

        Column {
            visible: !lc.actionsOpen
            width: parent.width - list.scrollInset
            spacing: list.gap
            Repeater {
                model: lc.results.slice(lc.first, lc.first + lc.numResults)
                ListRow {
                    id: row
                    required property var modelData
                    required property int index
                    readonly property bool sel: lc.first + index === lc.sel
                    readonly property string iconPath: modelData.icon ? Quickshell.iconPath(modelData.icon, true) : ""

                    width: parent.width
                    rowH: lc.rowH
                    radius: Theme.radiusModal
                    readonly property string avatar: modelData.avatar || ""      // local image (twitch profile picture), drawn in the icon slot
                    // the leading glyph: the item's own (an emoji row's character: Qt's font fallback draws it), circle-info for a
                    // status row without one, else a cube; a brand mark (Twitch) comes from the brand font
                    icon: iconPath === "" && avatar === "" ? (modelData.glyph || (modelData.keys ? "" : modelData.kind === "info" ? Icons.info : Icons.cube)) : ""
                    iconFamily: modelData.brand ? Theme.brandFont : Theme.iconFont
                    iconSize: Theme.iconLg
                    // the dim ink at rest, accent on the selected row, muted for what is off, red / green only with meaning
                    iconColor: modelData.iconColor === "red" ? Theme.red : modelData.iconColor === "green" ? Theme.green : sel ? Theme.accent : modelData.iconColor === "muted" ? Theme.muted : Theme.fgDim
                    color: !sel && hovered ? Theme.itemHover : Theme.alpha(Theme.itemHover, 0)   // selected: the GlideHighlight under it
                    onClicked: { lc.sel = lc.first + index; lc.runIndex(lc.sel) }

                    IconImage {
                        visible: row.iconPath !== ""
                        source: row.iconPath
                        implicitSize: Theme.iconCol
                        Layout.preferredWidth: Theme.iconCol
                        Layout.preferredHeight: Theme.iconCol
                    }
                    Item {
                        visible: row.avatar !== ""
                        Layout.preferredWidth: Theme.iconCol
                        Layout.preferredHeight: Theme.iconCol
                        Image {
                            id: avatarImg
                            anchors.fill: parent
                            source: row.avatar !== "" ? "file://" + row.avatar : ""
                            sourceSize: Qt.size(2 * Theme.iconCol, 2 * Theme.iconCol)
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            visible: false
                        }
                        MultiEffect {
                            anchors.fill: parent
                            source: avatarImg
                            visible: avatarImg.status === Image.Ready
                            saturation: row.modelData.avatarLive ? 0 : -1
                            opacity: row.modelData.avatarLive ? 1 : 0.6
                            maskEnabled: true
                            maskSource: avatarMask
                        }
                        Rectangle {
                            id: avatarMask
                            anchors.fill: parent
                            radius: Math.min(width / 2, Theme.radiusItem)
                            layer.enabled: true
                            visible: false
                        }
                    }
                    RowText { title: row.modelData.name; sub: row.modelData.subtitle || ""; titleColor: row.modelData.watched ? Theme.fgDim : Theme.fg }
                    Meter {                                  // a started broadcast (item.vodProgress 0..1): thin accent bar along the row's bottom edge
                        parent: row
                        visible: (row.modelData.vodProgress ?? 0) > 0
                        implicitHeight: 3
                        x: Theme.pad; y: row.height - height - 3
                        width: row.width - 2 * Theme.pad
                        value: row.modelData.vodProgress ?? 0
                    }
                    Meter {                                  // progress rows (VM downloads): item.progress 0..1
                        visible: row.modelData.progress !== undefined
                        Layout.preferredWidth: lc.progressW; Layout.alignment: Qt.AlignVCenter
                        value: row.modelData.progress ?? 0
                        animMs: Motion.emphasisMs
                    }
                    Row {                                    // keybinds section: the key combination instead of source label / number badge
                        visible: !!row.modelData.keys
                        spacing: Theme.gapTight
                        Repeater { model: row.modelData.keys || []; KeyBadge { required property string modelData; text: modelData; sel: row.sel } }
                    }
                    Row {                                    // the item's Hyprland shortcut: keycap chips, same names as the Keybinds section
                        readonly property var hint: lc.hintFor(row.modelData)
                        visible: hint.length > 0 && !row.modelData.keys
                        spacing: Theme.gapTight
                        Layout.rightMargin: Theme.controlGap
                        Repeater { model: parent.hint; KeyBadge { required property string modelData; text: modelData; outlined: true; sel: row.sel } }
                    }
                    Icon {                                   // favourite Twitch channel (item.favorite): a small star before the source label
                        visible: !!row.modelData.favorite
                        text: ""                       // star
                        font.pixelSize: Theme.fontCaption
                        color: Theme.yellow
                    }
                    Icon {                                   // a watched broadcast (item.watched): check mark before the source label
                        visible: !!row.modelData.watched
                        text: "\ue0ab"                       // check
                        font.pixelSize: Theme.fontCaption
                        color: Theme.green
                    }
                    Label {
                        visible: !row.modelData.keys
                        text: (lc.usage[row.modelData.id] && lc.usage[row.modelData.id].pinned ? "• " : "") + row.modelData.source
                        color: row.modelData.recording ? Theme.red : Theme.muted   // the broadcast that is live now
                        font.pixelSize: Theme.fontCaption
                    }
                    KeyBadge { visible: row.index < 9 && !row.modelData.keys; text: String(row.index + 1); sel: row.sel }
                }
            }
        }

        // action panel for the selected item
        Column {
            visible: lc.actionsOpen
            width: parent.width
            spacing: list.gap
            Repeater {
                model: lc.actions.slice(lc.afirst, lc.afirst + lc.numResults)
                ListRow {
                    id: arow
                    required property var modelData
                    required property int index
                    readonly property bool sel: index + lc.afirst === lc.asel
                    readonly property bool arming: lc.actionConfirm === modelData.id
                    width: parent.width
                    rowH: lc.rowH
                    radius: Theme.radiusModal
                    icon: arming ? Icons.warning : modelData.glyph
                    iconSize: Theme.iconLg
                    iconColor: arming ? Theme.red : sel ? Theme.accent : Theme.fgDim
                    color: !sel && hovered ? Theme.itemHover : Theme.alpha(Theme.itemHover, 0)   // selected: the GlideHighlight under it
                    onClicked: lc.doAction(modelData.id)
                    RowText {
                        title: arow.arming ? (arow.modelData.confirmText || "Confirm: " + arow.modelData.label) : arow.modelData.label
                        sub: arow.arming ? "Press Enter again to confirm" : (arow.modelData.sub || "")
                    }
                }
            }
        }

        // scroll position: a tertiary-ink mark at the right edge
        Rectangle {
            visible: list.scrolls && !lc.actionsOpen
            anchors.right: parent.right
            width: lc.scrollW
            radius: Math.min(lc.scrollW / 2, Theme.radius)
            color: Theme.muted
            height: Math.max(Theme.iconLg, list.height * lc.numResults / Math.max(1, lc.results.length))
            y: lc.results.length <= lc.numResults ? 0
                : (list.height - height) * lc.first / (lc.results.length - lc.numResults)
            Behavior on y { NumberAnimation { duration: Motion.hoverMs; easing.type: Motion.easeMove } }
        }

        EmptyState {
            visible: lc.results.length === 0 && !lc.actionsOpen
            anchors { left: parent.left; right: parent.right; top: parent.top }
            icon: Icons.search
            text: "No matches"
        }
    }

    Label {
        Layout.fillWidth: true
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WordWrap
        text: lc.argItem ? (lc.argNote !== "" ? lc.argNote + " · " : "") + "Enter " + (lc.argItem.argVerb || "run") + " · Ctrl+C cancel · Esc close"
            : lc.actionsOpen ? "↑↓ select · Enter do · ← back · Esc close"
            : lc.section === "binds" ? "↑↓ scroll · type to filter (key or name) · ← / Backspace back · Esc close"
            : lc.section !== "" ? "↑↓ select · Enter run · " + (lc.rightHint ? lc.rightHint + " · " : "") + "← / Backspace back · Esc close"
            : "↑↓ select · Enter run · " + (lc.altHint ? lc.altHint + " · " : "") + (lc.rightHint ? lc.rightHint + " · " : "") + "Ctrl+1-9 quick run · Esc close"
        color: lc.argNote !== "" ? Theme.red : Theme.muted
        font.pixelSize: Theme.fontCaption
    }

}
