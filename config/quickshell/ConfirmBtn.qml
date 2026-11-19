import QtQuick

// A Btn that needs two clicks (destructive actions): the first click arms it (red label and edge, `confirmText`), the
// second one within `armMs` emits confirmed(); it disarms by itself after that time or when `enabledLook` goes false.
// `danger` = the label is red even at rest (the action destroys data).
Btn {
    id: cb
    property string confirmText: "Confirm?"
    property string idleText: ""
    property bool danger: false
    property int armMs: 4000
    property bool armed: false
    signal confirmed()

    text: armed ? confirmText : idleText
    ink: armed || danger ? Theme.red : Theme.fg
    border.width: armed ? 1 : 0
    border.color: Theme.dangerEdge
    onClicked: {
        if (!enabledLook) return
        if (armed) { armed = false; confirmed() }
        else armed = true
    }
    onEnabledLookChanged: if (!enabledLook) armed = false
    Timer { interval: cb.armMs; running: cb.armed; onTriggered: cb.armed = false }
}
