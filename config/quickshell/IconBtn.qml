import QtQuick

// A square icon button (Btn) in a Settings page row: control height, concentric corner of the page card. Set `glyph`
// and `tip` (the name of an icon-only button); everything else is Btn's.
Btn {
    minWidth: Theme.controlH
    implicitHeight: Theme.controlH
    outerRadius: Theme.radiusPage
    inset: 9
}
