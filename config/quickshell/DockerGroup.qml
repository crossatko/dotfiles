pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts

// One compose project's containers in the Docker popup: a SectionHead with the project name (no head while `title` is
// empty) over a DockerRow per container. `ids` = the container ids (rows read their data from Docker.byId, so a poll that
// changes a status text updates the row in place instead of rebuilding it); Docker.busy says which rows are busy.
ColumnLayout {
    id: grp
    property string title: ""
    property var ids: []

    Layout.fillWidth: true
    spacing: Theme.gapRow

    SectionHead { visible: grp.title !== ""; title: grp.title; detail: String(grp.ids.length) }
    Repeater {
        model: grp.ids
        DockerRow {
            id: dr
            required property string modelData
            Layout.fillWidth: true
            c: Docker.byId[modelData] ?? ({ id: modelData, name: modelData, image: "", running: false, status: "", ports: [] })
            busyAction: Docker.busy[modelData] ?? ""
            onAction: name => Docker.act(name, dr.modelData)
        }
    }
}
