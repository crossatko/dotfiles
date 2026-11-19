import QtQuick
import QtQuick.Layouts
import "launcher/js/NetRoute.js" as NR

// One uplink of Settings > Network routes (NetRoute.status.uplinks entry): kind glyph, name, interface and
// NetworkManager connection, the live state and a "Default" tag on the one the system routes through now.
ListRow {
    id: ur
    property var uplink: ({})
    readonly property bool up: uplink.state === "up"

    interactive: false
    icon: uplink.kind === "wifi" ? Icons.wifi : uplink.kind === "tether" ? Icons.mobile : Icons.ethernet
    iconColor: up ? Theme.fg : Theme.muted
    RowText {
        title: NR.label(ur.uplink.id)
        sub: [ur.uplink.iface || "", ur.uplink.connection || ""].filter(s => s !== "").join(" · ")
        titleColor: ur.up ? Theme.fg : Theme.fgDim
        Label {
            visible: ur.uplink.default === true
            text: "Default"
            color: Theme.accent
            font.pixelSize: Theme.fontCaption
            Layout.leftMargin: Theme.controlGap
        }
    }
    StatusDot { tint: ur.up ? Theme.green : Theme.muted; Layout.alignment: Qt.AlignVCenter }
    Label {
        text: NR.stateText(ur.uplink.state)
        color: ur.up ? Theme.fgDim : Theme.muted
        font.pixelSize: Theme.fontSmall
        Layout.rightMargin: Theme.padSm
    }
}
