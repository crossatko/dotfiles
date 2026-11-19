import QtQuick

// One container in the Docker popup: a ListRow with the container glyph (accent while running, muted while stopped),
// name over "image · status", and the actions on the right: Restart + Stop for a running one, Start for a stopped one.
// While an action runs (`busyAction` = "stop" | "start" | "restart") the buttons give way to the pulsing busy mark.
ListRow {
    id: row

    property var c: ({ id: "", name: "", image: "", running: false, status: "", ports: [] })
    property string busyAction: ""
    readonly property bool busy: busyAction !== ""
    signal action(string name)

    interactive: false
    icon: Icons.container
    iconColor: c.running ? Theme.accent : Theme.muted
    opacity: c.running ? 1 : Theme.dimOpacity + 0.15

    RowText {
        title: row.c.name
        titleColor: row.c.running ? Theme.fg : Theme.fgDim
        sub: row.c.image + "  ·  " + row.c.status
    }
    Label {
        visible: !row.busy && row.c.ports.length > 0
        text: row.c.ports[0] ?? ""
        color: Theme.muted
        font.pixelSize: Theme.fontCaption
    }
    RowState { visible: row.busy; busy: true }
    Btn {
        visible: !row.busy && row.c.running
        icon: true; text: Icons.retry; tip: "Restart"
        outerRadius: Theme.radiusItem; inset: Theme.pad
        onClicked: row.action("restart")
    }
    Btn {
        visible: !row.busy && row.c.running
        icon: true; text: Icons.stop; tip: "Stop"
        outerRadius: Theme.radiusItem; inset: Theme.pad
        onClicked: row.action("stop")
    }
    Btn {
        visible: !row.busy && !row.c.running
        icon: true; text: Icons.play; tip: "Start"
        outerRadius: Theme.radiusItem; inset: Theme.pad
        onClicked: row.action("start")
    }
}
