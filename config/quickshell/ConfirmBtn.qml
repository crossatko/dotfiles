import QtQuick

// A Btn that needs two clicks (destructive actions): the first click arms it (red label, `confirmText`), the second one
// emits confirmed(). The second click counts only after `minArmMs` (a double-click must not confirm) and only from the left
// button (or the keyboard); the button disarms by itself after `armMs` or when `enabledLook` goes false.
// `danger` = the label is red even at rest (the action destroys data); `edge` = the armed button also gets a red outline.
Btn {
    id: cb
    property string confirmText: "Confirm?"
    property string idleText: ""
    property bool danger: false
    property bool edge: true
    property int armMs: 4000
    property int minArmMs: 400
    property bool armed: false
    property double armedAt: 0
    signal confirmed()

    text: armed ? confirmText : idleText
    ink: armed || danger ? Theme.red : Theme.fg
    border.width: armed && edge ? 1 : 0
    border.color: Theme.dangerEdge
    onClicked: mouse => {
        if (!enabledLook || (mouse && mouse.button !== Qt.LeftButton)) return
        if (!armed) { armed = true; armedAt = Date.now() }
        else if (Date.now() - armedAt >= minArmMs) { armed = false; confirmed() }
    }
    onEnabledLookChanged: if (!enabledLook) armed = false
    Timer { interval: cb.armMs; running: cb.armed; onTriggered: cb.armed = false }
}
