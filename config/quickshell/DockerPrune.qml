pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts

// The clean-up section of the Docker popup: a folded FoldSection with one DockerPruneRow per prune kind of bin/docker-ctl
// (each needs a second click to confirm; the volumes one is marked as destroying data). Docker.pruning = the kind running.
FoldSection {
    id: pr

    readonly property var kinds: [
        { kind: "containers", title: "Stopped containers", sub: "Remove every container that is not running" },
        { kind: "images", title: "Dangling images", sub: "Untagged images no container uses" },
        { kind: "networks", title: "Unused networks", sub: "Networks no container is attached to" },
        { kind: "buildcache", title: "Build cache", sub: "Cached build layers" },
        { kind: "volumes", title: "Unused volumes", sub: "Deletes their data, named volumes too", danger: true },
        { kind: "all", title: "Everything above, except volumes", sub: "Same as docker system prune" }
    ]

    title: "Clean up"
    bodySpacing: Theme.gapRow

    Repeater {
        model: pr.kinds
        DockerPruneRow {
            required property var modelData
            Layout.fillWidth: true
            title: modelData.title
            sub: modelData.sub
            danger: modelData.danger ?? false
            busy: Docker.pruning === modelData.kind
            locked: Docker.pruning !== ""
            onConfirmed: Docker.prune(modelData.kind)
        }
    }
}
