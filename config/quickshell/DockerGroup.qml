pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts

// One compose project's containers in the Docker popup: a SectionHead with the project name (no head while `title` is
// empty) over a DockerRow per container. `items` = the helper's container objects; Docker.busy says which rows are busy.
ColumnLayout {
    id: grp
    property string title: ""
    property var items: []

    Layout.fillWidth: true
    spacing: Theme.gapRow

    SectionHead { visible: grp.title !== ""; title: grp.title; detail: String(grp.items.length) }
    Repeater {
        model: grp.items
        DockerRow {
            required property var modelData
            Layout.fillWidth: true
            c: modelData
            busyAction: Docker.busy[modelData.id] ?? ""
            onAction: name => Docker.act(modelData.id, name)
        }
    }
}
