pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// Docker containers (bar chip + popup). bin/docker-ctl (Python, the `docker` CLI) lists containers and runs stop / start /
// restart and the prune actions; this singleton polls it every 10 s only while the chip is shown (every 2 s while the
// popup is open, every 30 s while docker is unavailable), never otherwise. The chip hides while docker is not installed
// or its daemon is not reachable (`unavailable`); any other failed poll keeps the last answer, shown muted (`stale`).
// Actions and prunes run one at a time (a queue), the rows involved show `busy`; the result is `notice` (reclaimed
// space or the error). QS_DOCKER_HELPER overrides the script (tests; the helper itself takes QS_DOCKER_BIN = a fake docker).
Singleton {
    id: docker

    readonly property string script: Quickshell.env("QS_DOCKER_HELPER") || (Quickshell.shellDir + "/bin/docker-ctl")

    property var containers: []              // the last good answer: [{id, name, image, state, running, status, project, ports}]
    property bool loaded: false              // a good answer has arrived at least once
    property bool failing: false             // the latest poll failed (containers, if any, are old)
    property bool unavailable: false         // docker missing / daemon down: the chip is hidden
    property string error: ""
    property bool panelOpen: false           // DockerPanel is showing: faster polling

    readonly property bool stale: loaded && failing
    readonly property var runningList: containers.filter(c => c.running)
    readonly property var stoppedList: containers.filter(c => !c.running)
    readonly property int running: runningList.length
    readonly property int stopped: stoppedList.length
    readonly property var runningGroups: groupsOf(runningList)
    readonly property var stoppedGroups: groupsOf(stoppedList)

    property var busy: ({})                  // container id -> "stop" | "start" | "restart" while queued or running
    property string pruning: ""              // prune kind while queued or running
    property string notice: ""               // the last action's result or error, shown in the popup until dismissed
    property bool noticeError: false

    readonly property bool chipShown: BarWidgets.shown("docker")
    readonly property int pollMs: panelOpen ? 2000 : unavailable ? 30000 : 10000

    // consecutive items with the same compose project (docker-ctl sorts by project) -> [{project, items}]
    function groupsOf(list) {
        const out = []
        for (const c of list) {
            const last = out[out.length - 1]
            if (last && last.project === c.project) last.items.push(c)
            else out.push({ project: c.project, items: [c] })
        }
        return out
    }
    function nameOf(id) { const c = containers.find(x => x.id === id); return c ? c.name : id }

    // ---- polling ----
    property bool again: false               // a refresh was asked while one ran: run once more (the first may predate an action)
    function refresh() {
        if (listProc.running) { again = true; return }
        listProc.command = ["python3", "-I", script, "list"]
        listProc.running = true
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
                    docker.containers = d.containers
                    docker.loaded = true
                    docker.failing = false
                    docker.unavailable = false
                    docker.error = ""
                } else {
                    docker.failing = true
                    docker.error = d ? String(d.error || "failed") : "docker-ctl failed"
                    docker.unavailable = d !== null && (d.kind === "missing" || d.kind === "daemon")
                }
            }
        }
        onRunningChanged: if (!running && docker.again) { docker.again = false; docker.refresh() }
    }

    // ---- actions and prunes (one at a time) ----
    property var queue: []                   // [{argv, id, kind}]
    property var current: null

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
        if (current !== null || jobProc.running || queue.length === 0) return   // the last job must be finished and its process gone
        current = queue[0]
        queue = queue.slice(1)
        jobProc.command = ["python3", "-I", script].concat(current.argv)
        jobProc.running = true
    }
    function finish(d) {
        const job = current
        const ok = d !== null && d.ok === true
        if (job.id !== "") {
            const b = Object.assign({}, busy); delete b[job.id]; busy = b
            if (!ok) { notice = nameOf(job.id) + ": " + (d ? String(d.error || "failed") : "docker-ctl failed"); noticeError = true }
        } else {
            pruning = ""
            noticeError = !ok
            notice = !ok ? "Prune failed: " + (d ? String(d.error || "failed") : "docker-ctl failed")
                : d.reclaimed !== "" && d.reclaimed !== "0B" ? "Pruned " + job.kind + ": reclaimed " + d.reclaimed
                : "Pruned " + job.kind + ": nothing to reclaim"
        }
        current = null
        refresh()
        next()
    }
    Process {
        id: jobProc
        stdout: StdioCollector {
            onStreamFinished: {
                let d = null
                try { d = JSON.parse(text) } catch (e) {}
                docker.finish(d)
            }
        }
        onRunningChanged: if (!running) docker.next()
    }

    IpcHandler {
        target: "docker"
        function get(): string {
            return JSON.stringify({ running: docker.running, stopped: docker.stopped, loaded: docker.loaded, stale: docker.stale,
                                    unavailable: docker.unavailable, error: docker.error, notice: docker.notice,
                                    names: docker.containers.map(c => c.name) })
        }
        function refresh(): void { docker.refresh() }
    }
}
