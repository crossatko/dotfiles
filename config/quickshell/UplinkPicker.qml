import QtQuick
import QtQuick.Layouts
import "launcher/js/NetRoute.js" as NR

// Uplink chooser of Settings > Network routes: a DropSelect over NetRoute.uplinkIds, each with a state dot (green =
// connected, muted = no route / absent) and its interface as the note. `uplinkId` = the one shown; picking emits
// chosen(id) and never changes uplinkId itself.
DropSelect {
    id: up
    property string uplinkId: ""
    signal chosen(string id)

    readonly property var ids: NetRoute.uplinkIds
    // one fixed width, so the pickers of the rule rows and the add form line up
    Layout.fillWidth: false
    Layout.preferredWidth: 190
    Layout.alignment: Qt.AlignTop
    options: ids.map(i => {
        const u = NetRoute.uplink(i)
        return { label: NR.label(i), color: u && u.state === "up" ? Theme.green : Theme.muted, note: u && u.iface ? u.iface : "" }
    })
    currentIndex: ids.indexOf(uplinkId)
    emptyText: "Pick an uplink"
    onPicked: i => up.chosen(up.ids[i])
}
