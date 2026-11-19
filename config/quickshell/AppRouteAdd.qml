pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import Quickshell
import "launcher/js/NetRoute.js" as NR

// The add form of Settings > Network routes: an app from the installed desktop entries (their executable, one per
// executable, apps with a rule left out) or an executable name typed into the field (it wins when not empty), an
// uplink, Add. A refused name shows the reason in red under the row.
ColumnLayout {
    id: add
    property string uplinkId: "tether"
    property int appIndex: -1
    property string problem: ""
    readonly property var choices: { void NetRoute.rules; return NR.appChoices(DesktopEntries.applications.values, NetRoute.rules) }  // qmllint disable missing-property
    readonly property string exe: typed.text.trim() !== "" ? typed.text.trim()
                                  : appIndex >= 0 && appIndex < choices.length ? choices[appIndex].exe : ""

    Layout.fillWidth: true
    spacing: Theme.gapTight

    function submit() {
        add.problem = NetRoute.setRule(add.exe, add.uplinkId)
        if (add.problem === "") { typed.text = ""; add.appIndex = -1 }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: Theme.controlGap
        DropSelect {
            objectName: "route-add-app"
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignTop
            options: add.choices.map(c => ({ label: c.label, note: c.exe }))
            currentIndex: add.appIndex
            emptyText: "Pick an app"
            maxListHeight: 220
            onPicked: i => { add.appIndex = i; typed.text = ""; add.problem = "" }
        }
        FieldBox {
            id: typed
            objectName: "route-add-exe"
            Layout.preferredWidth: 130
            Layout.alignment: Qt.AlignTop
            implicitHeight: Theme.controlH
            placeholder: "or executable"
            error: add.problem !== ""
            outerRadius: Theme.radiusPage; inset: 9
            onAccepted: add.submit()
            Connections { target: typed.input; function onTextChanged() { add.problem = "" } }
        }
        UplinkPicker {
            objectName: "route-add-uplink"
            uplinkId: add.uplinkId
            onChosen: id => add.uplinkId = id
        }
        Btn {
            objectName: "btn-route-add"
            glyph: Icons.plus
            tip: "Add this rule"
            minWidth: Theme.controlH
            implicitHeight: Theme.controlH
            Layout.alignment: Qt.AlignTop
            enabledLook: add.exe !== ""
            outerRadius: Theme.radiusPage; inset: 9
            onClicked: add.submit()
        }
    }
    Label {
        objectName: "route-add-problem"
        visible: add.problem !== ""
        text: add.problem
        color: Theme.red; font.pixelSize: Theme.fontCaption
        Layout.fillWidth: true; wrapMode: Text.WordWrap
    }
}
