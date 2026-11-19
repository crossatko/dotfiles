pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts

// Docker popup (Docker chip): running containers first (grouped by compose project), the stopped ones in a folded section,
// then the clean-up section (DockerPrune). Restart / Stop / Start on each row (DockerRow); the result of an action or a
// prune is shown inline until dismissed. Data and actions: Docker.qml -> bin/docker-ctl. Polls faster while it is open.
ColumnLayout {
    id: dp
    spacing: Theme.pad

    readonly property int listMaxH: 440     // the container list scrolls beyond this height
    readonly property var groups: Docker.runningGroups

    Binding { target: Docker; property: "panelOpen"; value: true }
    Component.onCompleted: Docker.refresh()

    // a project heading only where it says something: the single anonymous group needs none
    function groupTitle(g, list) { return g.project !== "" ? g.project : list.length > 1 ? "No project" : "" }

    PanelHeader {
        title: "Docker"
        showStatus: true
        status: Docker.stale ? "Offline" : Docker.loaded ? Docker.running + " running" : "Loading…"
        statusColor: Docker.stale ? Theme.orange : Theme.fgDim
        Btn {
            icon: true
            text: Icons.retry
            tip: "Refresh"
            onClicked: Docker.refresh()
        }
    }

    EmptyState {
        visible: Docker.loaded && Docker.containers.length === 0
        icon: Icons.container
        text: "No containers"
    }

    Flickable {
        id: flick
        visible: Docker.containers.length > 0
        Layout.fillWidth: true
        Layout.preferredHeight: visible ? Math.min(dp.listMaxH, content.implicitHeight) : 0
        contentHeight: content.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
            id: content
            width: flick.width
            spacing: Theme.pad

            EmptyState { visible: Docker.running === 0; icon: Icons.container; text: "Nothing running" }
            Repeater {
                model: Docker.runningGroups
                DockerGroup {
                    required property var modelData
                    title: dp.groupTitle(modelData, Docker.runningGroups)
                    items: modelData.items
                }
            }
            FoldSection {
                visible: Docker.stopped > 0
                title: "Stopped"
                detail: String(Docker.stopped)
                Repeater {
                    model: Docker.stoppedGroups
                    DockerGroup {
                        required property var modelData
                        title: dp.groupTitle(modelData, Docker.stoppedGroups)
                        items: modelData.items
                    }
                }
            }
        }
    }

    Notice {
        visible: Docker.notice !== ""
        danger: Docker.noticeError
        padY: Theme.padSm
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.gapRow
            Label {
                Layout.fillWidth: true
                text: Docker.notice
                color: Docker.noticeError ? Theme.red : Theme.fg
                font.pixelSize: Theme.fontSmall
                wrapMode: Text.Wrap
            }
            Btn { icon: true; text: Icons.xmark; tip: "Dismiss"; outerRadius: Theme.radiusItem; inset: Theme.pad; onClicked: Docker.notice = "" }
        }
    }

    DockerPrune { Layout.fillWidth: true }
}
