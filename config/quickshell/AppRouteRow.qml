import QtQuick
import QtQuick.Layouts

// One app rule of Settings > Network routes: the executable, how many of its processes are routed now (from the
// root daemon), its uplink (UplinkPicker: a pick saves at once) and a remove button. State is NetRoute.
ColumnLayout {
    id: ar
    required property string app
    readonly property string uplinkId: NetRoute.rules[app] || ""
    readonly property int moved: (NetRoute.status.moved || {})[app] || 0

    Layout.fillWidth: true
    spacing: Theme.gapTight

    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.controlGap
        ColumnLayout {
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignTop
            spacing: 0
            Label { text: ar.app; elide: Text.ElideRight; Layout.fillWidth: true; Layout.preferredHeight: 18 }
            Label {
                text: ar.moved > 0 ? (ar.moved === 1 ? "1 process" : ar.moved + " processes") : "Not running"
                color: Theme.muted; font.pixelSize: Theme.fontCaption
            }
        }
        UplinkPicker {
            objectName: "route-uplink-" + ar.app
            uplinkId: ar.uplinkId
            onChosen: id => NetRoute.setRule(ar.app, id)
        }
        Btn {
            objectName: "btn-route-remove-" + ar.app
            glyph: Icons.xmark
            tip: "Remove this rule"
            minWidth: Theme.controlH
            implicitHeight: Theme.controlH
            Layout.alignment: Qt.AlignTop
            outerRadius: Theme.radiusPage; inset: 9
            onClicked: NetRoute.unsetRule(ar.app)
        }
    }
}
