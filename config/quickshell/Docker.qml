pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// Docker containers (bar chip + popup). bin/docker-ctl (Python, the `docker` CLI) lists containers and runs stop / start /
// restart and the prune actions; this singleton polls it every 10 s only while the chip is shown (every 2 s while the
// popup is open, every 30 s while docker is unavailable), never otherwise. The chip hides while docker is not installed
// or its daemon is not reachable (`unavailable`; the helper also treats a stopped docker.service as down, so polling never
// socket-activates the daemon); any other failed poll keeps the last answer, shown muted (`stale`).
// The popup's rows are keyed by container id: `containers` / `byId` change only when the helper's answer changed, and
// `runningGroups` / `stoppedGroups` (compose project + container ids) only when the grouping changed, so a poll that
// brings nothing new rebuilds no row (hover and clicks survive).
// Actions and prunes run one at a time (a queue), the rows involved show `busy` until the list that follows the action
// has arrived; the result is `notice` (reclaimed space or the error). QS_DOCKER_HELPER overrides the script (tests; the
// helper itself takes QS_DOCKER_BIN = a fake docker).
Singleton {
    id: docker

    readonly property string script: Quickshell.env("QS_DOCKER_HELPER") || (Quickshell.shellDir + "/bin/docker-ctl")

    property var containers: []              // the last good answer: [{id, name, image, state, running, status, project, ports}]
    property var byId: ({})                  // the same by id
    property var runningGroups: []           // [{project, ids}] of the running containers
    property var stoppedGroups: []           // the same for the stopped ones
    property bool loaded: false              // a good answer has arrived at least once
    property bool failing: false             // the latest poll failed (containers, if any, are old)
    property bool unavailable: false         // docker missing / daemon down: the chip is hidden
    property string error: ""
    property bool panelOpen: false           // DockerPanel is showing: faster polling

    readonly property bool stale: loaded && failing
    readonly property int running: containers.filter(c => c.running).length
    readonly property int stopped: containers.length - running

    property var busy: ({})                  // container id -> "stop" | "start" | "restart" while queued, running or settling
    property string pruning: ""              // prune kind while queued or running
    property string notice: ""               // the last action's result or error, shown in the popup until dismissed
    property bool noticeError: false

    readonly property bool chipShown: BarWidgets.shown("docker")
    readonly property int pollMs: panelOpen ? 2000 : unavailable ? 30000 : 10000

    // consecutive containers with the same compose project (docker-ctl sorts by project) -> [{project, ids}]
    function groupsOf(list) {
        const out = []
        for (const c of list) {
            const last = out[out.length - 1]
            if (last && last.project === c.project) last.ids.push(c.id)
            else out.push({ project: c.project, ids: [c.id] })
        }
        return out
    }
    function nameOf(id) { return byId[id]?.name ?? id }

    property string lastText: ""             // the helper's last good answer, verbatim: equal text = nothing to assign
    property string layoutKey: ""
    function apply(list, text) {
        lastText = text
        const m = {}
        for (const c of list) m[c.id] = c
        byId = m
        containers = list
        const run = groupsOf(list.filter(c => c.running))
        const stp = groupsOf(list.filter(c => !c.running))
        const key = JSON.stringify([run, stp])
        if (key !== layoutKey) { layoutKey = key; runningGroups = run; stoppedGroups = stp }
    }

    // ---- polling ----
    property bool again: false               // a refresh was asked while one ran: run once more (the first may predate an action)
    property var listSettle: []              // ids that were settling when the running poll started: its answer ends their busy mark
    property bool listWaiting: false         // a list process started and its answer has not been handled yet
    property var settling: ({})              // id -> true: the action is done, its busy mark waits for the next list
    // a new list starts only after the old one's answer was handled, so listSettle always belongs to the run that answers
    function refresh() {
        if (listWaiting && !listProc.running && !listReap.running) listWaiting = false   // the run never started or never reported: do not freeze polling
        if (listProc.running || listWaiting) { again = true; return }
        listSettle = Object.keys(settling)
        listWaiting = true
        listProc.command = ["python3", "-I", script, "list"]
        listProc.running = true
    }
    function listDone() {
        listWaiting = false
        if (again && !listProc.running) { again = false; refresh() }
    }
    function settled() {
        if (listSettle.length === 0) return
        const b = Object.assign({}, busy), s = Object.assign({}, settling)
        for (const id of listSettle) { delete b[id]; delete s[id] }
        busy = b; settling = s; listSettle = []
    }
    Component.onCompleted: if (chipShown) refresh()   // singletons load lazily: with the chip shown this is its first moment
    onChipShownChanged: if (chipShown) refresh()
    onPanelOpenChanged: { if (panelOpen) refresh(); else notice = "" }
    onUnavailableChanged: if (unavailable && Popups.name === "docker") Popups.close()
    Timer { interval: docker.pollMs; repeat: true; running: docker.chipShown; onTriggered: docker.refresh() }

    Process {
        id: listProc
        stdout: StdioCollector {
            onStreamFinished: {
                let d = null
                try { d = JSON.parse(text) } catch (e) {}
                if (d && d.ok === true) {
                    if (text !== docker.lastText) docker.apply(d.containers, text)
                    docker.loaded = true
                    docker.failing = false
                    docker.unavailable = false
                    docker.error = ""
                } else {
                    docker.failing = true
                    docker.error = d ? String(d.error || "failed") : "docker-ctl failed"
                    docker.unavailable = d !== null && (d.kind === "missing" || d.kind === "daemon")
                }
                docker.settled()
                docker.listDone()
            }
        }
        // the process is gone: if its stream never reports (it did not start), stop waiting for it
        onRunningChanged: if (!running) { if (docker.listWaiting) listReap.restart(); else docker.listDone() }
    }
    Timer { id: listReap; interval: 500; onTriggered: if (!listProc.running) docker.listDone() }

    // ---- actions and prunes (one at a time) ----
    property var queue: []                   // [{argv, id, kind}]
    property var current: null
    property bool killed: false              // the watchdog killed a process whose stream has not reported yet: its output is stale

    function act(action, id) {
        if (busy[id]) return
        busy = Object.assign({}, busy, { [id]: action })
        notice = ""
        enqueue({ argv: [action, id], id: id, kind: "" })
    }
    function prune(kind) {
        if (pruning !== "") return
        pruning = kind
        notice = ""
        enqueue({ argv: ["prune", kind], id: "", kind: kind })
    }
    function enqueue(job) { queue = queue.concat([job]); next() }
    function next() {
        if (current !== null || jobProc.running || killed || queue.length === 0) return   // the last job must be finished, its process gone and its stream reported
        current = queue[0]
        queue = queue.slice(1)
        jobProc.command = ["python3", "-I", script].concat(current.argv)
        jobProc.running = true
        watchdog.restart()
    }
    // d = the helper's answer, null = none (the process died, never started or hung): the busy marks always clear
    function finish(d, why) {
        const job = current
        if (job === null) return            // already finished (the stream and the exit both report)
        watchdog.stop()
        current = null
        const ok = d !== null && d.ok === true
        const err = d ? String(d.error || "failed") : why
        if (job.id !== "") {
            if (ok) { const s = Object.assign({}, settling); s[job.id] = true; settling = s }   // busy stays until the next list
            else {
                const b = Object.assign({}, busy); delete b[job.id]; busy = b
                notice = nameOf(job.id) + ": " + err; noticeError = true
            }
        } else {
            pruning = ""
            noticeError = !ok
            notice = !ok ? "Prune failed: " + err
                : d.reclaimed !== "" && d.reclaimed !== "0B" ? "Pruned " + job.kind + ": reclaimed " + d.reclaimed
                : "Pruned " + job.kind + ": nothing to reclaim"
        }
        refresh()
        next()
    }
    Process {
        id: jobProc
        stdout: StdioCollector {
            onStreamFinished: {
                if (docker.killed) { docker.killed = false; docker.next(); return }   // output of the killed job, not of the current one
                let d = null
                try { d = JSON.parse(text) } catch (e) {}
                docker.finish(d, "docker-ctl gave no answer")
            }
        }
        // the process is gone: give the stream a moment to report, then finish without an answer
        onRunningChanged: if (!running) reap.restart()
    }
    Timer { id: reap; interval: 500; onTriggered: if (!jobProc.running) { docker.killed = false; docker.finish(null, "docker-ctl exited without an answer"); docker.next() } }
    Timer { id: watchdog; interval: 150000; onTriggered: {
            // only a process that still runs can report late; else killed would never clear and block every later job
            if (jobProc.running) { docker.killed = true; jobProc.running = false }
            docker.finish(null, "docker-ctl did not finish")
        } }

    IpcHandler {
        target: "docker"
        function get(): string {
            return JSON.stringify({ running: docker.running, stopped: docker.stopped, loaded: docker.loaded, stale: docker.stale,
                                    unavailable: docker.unavailable, error: docker.error, notice: docker.notice,
                                    busy: docker.busy, names: docker.containers.map(c => c.name) })
        }
        function refresh(): void { docker.refresh() }
    }
}
