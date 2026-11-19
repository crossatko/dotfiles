import QtQuick

// One prune action in the Docker popup's clean-up section: glyph, title over what it removes, and a two-click ConfirmBtn
// (`danger` = it destroys data: red label, red glyph). While this kind runs (`busy`) the button gives way to the busy mark.
ListRow {
    id: row

    property string title: ""
    property string sub: ""
    property bool danger: false
    property bool busy: false
    property bool locked: false       // another prune runs: the button is dimmed and inert
    signal confirmed()

    interactive: false
    icon: danger ? Icons.warning : Icons.trash
    iconColor: danger ? Theme.red : Theme.fgDim

    RowText { title: row.title; sub: row.sub }
    RowState { visible: row.busy; busy: true }
    ConfirmBtn {
        visible: !row.busy
        idleText: "Prune"
        danger: row.danger
        enabledLook: !row.locked
        outerRadius: Theme.radiusItem; inset: Theme.pad
        onConfirmed: row.confirmed()
    }
}
