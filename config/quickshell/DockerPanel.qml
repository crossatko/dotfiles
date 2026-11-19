pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts

// Docker popup (Docker chip): running containers first (grouped by compose project), the stopped ones in a folded section,
// then the clean-up section (DockerPrune). Restart / Stop / Start on each row (DockerRow); the result of an action or a
// prune is shown inline until dismissed. Data and actions: Docker.qml -> bin/docker-ctl. Polls faster while it is open.
ColumnLayout {
    id: dp
    spacing: Theme.pad

    readonly property int listMinH: 120     // the container list never shrinks below this; it takes the height the screen leaves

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

    // the list takes the height the card has left (PopupHost caps the card at the screen) and scrolls (wheel, ScrollTrack bar)
    Item {
        visible: Docker.containers.length > 0
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.minimumHeight: visible ? dp.listMinH : 0
        Layout.preferredHeight: visible ? content.implicitHeight : 0

        Flickable {
            id: flick
            anchors.fill: parent
            contentHeight: content.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            ColumnLayout {
                id: content
                width: flick.width - (track.visible ? track.implicitWidth : 0)   // the bar gets its own lane
                spacing: Theme.pad

                EmptyState { visible: Docker.running === 0; icon: Icons.container; text: "Nothing running" }
                Repeater {
                    model: Docker.runningGroups
                    DockerGroup {
                        required property var modelData
                        title: dp.groupTitle(modelData, Docker.runningGroups)
                        ids: modelData.ids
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
                            ids: modelData.ids
                        }
                    }
                }
            }
        }
        ScrollTrack { id: track; target: flick; anchors { right: parent.right; top: parent.top; bottom: parent.bottom } }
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
