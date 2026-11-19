pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts

// Settings -> Network routes: which uplink an app uses (config/netroute, README there). Uplinks = the live list
// (UplinkRow, refreshed every 3 s while the page is open), App rules = one AppRouteRow per rule + the AppRouteAdd
// form. A Notice says when the root part is not running (rules are then saved but nothing is routed). PageReset =
// NetRoute.resetAll() (every app back on the default route).
Item {
    id: pg
    implicitHeight: col.implicitHeight

    Component.onCompleted: { NetRoute.watchers++; NetRoute.refresh() }
    Component.onDestruction: NetRoute.watchers--

    ColumnLayout {
        id: col
        width: parent.width
        spacing: Theme.pad

        Notice {
            objectName: "netroute-root-missing"
            visible: NetRoute.statusOk && !NetRoute.status.root
            Label {
                text: "The root part is not running"
                font.bold: true
            }
            Label {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                color: Theme.fgDim; font.pixelSize: Theme.fontSmall
                text: "Rules are saved, but apps keep the default route. Install it once (config/netroute/README.md):"
            }
            Label { text: "./install.sh --system"; color: Theme.fg; font.pixelSize: Theme.fontSmall }
        }
        Notice {
            objectName: "netroute-vpn"
            visible: NetRoute.statusOk && NetRoute.status.root && !!NetRoute.status.vpn
            Label {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                text: "Paused while Mullvad is connected: all apps use the VPN"
            }
        }
        Notice {
            objectName: "netroute-missing"
            visible: !NetRoute.statusOk
            danger: true
            Label {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                text: "The netroute program did not answer. Run ./install.sh to link it."
            }
        }

        SectionHead {
            title: "Uplinks"
            InfoTip { text: "Detected from the hardware: Wi-Fi, a USB phone tether, any other wired port. An app on an uplink that is down uses the default route until it is back." }
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.gapTight
            Repeater {
                model: NetRoute.status.uplinks || []
                UplinkRow {
                    required property var modelData
                    Layout.fillWidth: true
                    uplink: modelData
                }
            }
        }

        SectionHead {
            title: "Apps"
            detail: NetRoute.apps.length > 0 ? String(NetRoute.apps.length) : ""
            InfoTip { text: "An app and every process it starts use the chosen uplink. A running app moves at once: its open connections stay where they are, new ones use the new uplink. DNS still goes through the default route." }
        }
        EmptyState {
            visible: NetRoute.apps.length === 0
            icon: Icons.sitemap
            text: "No app rules"
            hint: "Every app uses the default route."
        }
        Repeater {
            model: NetRoute.apps
            AppRouteRow {
                required property string modelData
                app: modelData
            }
        }
        AppRouteAdd { objectName: "route-add" }

        PageReset {
            objectName_: "btn-netroute-reset"
            dirty: NetRoute.changed
            info: "Saved in netroute.json."
            onReset: NetRoute.resetAll()
        }
    }
}
