pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts

// Settings > Look & feel > Glass style > Customise…: the options of the shell's own glass (slider / toggle / OSD lenses,
// glass lettering, flat card edge, pointer rim), grouped as Lens / Light / Material / Shell, and the tint (A / R / G / B).
// The values are those of the active light / dark mode; each mode keeps its own (GlassTuneCtl, glass.json).
// Everything goes through the GlassTuneCtl singleton: a drag is used live by the shell and saved (debounced) in glass.json.
// A moved slider turns the Glass style choice above into Custom; a preset click puts every value back to a named set.
ColumnLayout {
    id: ga
    readonly property var tune: GlassTuneCtl
    // true for a moment after every slider move: Settings.qml stops the page Flickable from stealing the drag
    readonly property bool dragging: dragHold.running
    Timer { id: dragHold; interval: 300 }
    property real titleW: 120          // label column, so the sliders line up
    readonly property int valueW: 62
    spacing: 12

    function slide(key, v) { dragHold.restart(); tune.set(key, v) }
    function setTint(shift, argb) {
        dragHold.restart()
        if (shift !== 24 && tune.tintFromBg) tune.setTintFromBg(false)   // a colour of its own
        tune.set("tint", argb)
    }
    readonly property bool anyChanged: tune.changedKeys.length > 0

    ColumnLayout {
        Layout.fillWidth: true
        spacing: 12

        Repeater {
            model: ["Lens", "Light", "Material", "Shell"]
            ColumnLayout {
                id: grp
                required property string modelData
                required property int index
                Layout.fillWidth: true
                spacing: 12

                SectionHead {
                    title: grp.modelData
                    Layout.topMargin: grp.index > 0 ? 6 : 0
                    InfoTip { visible: grp.modelData === "Shell"; text: "Card edge and pointer rim, drawn by the shell itself." }
                }
                Repeater {
                    model: ga.tune.opts.filter(o => o.group === grp.modelData)
                    delegate: optRow
                }

                // tint: swatch + A / R / G / B channels (alpha = absorption)
                ArgbRow {
                    visible: grp.modelData === "Material"
                    title: "Tint"
                    alphaName: "Absorption (A)"
                    objectPrefix: "tint"
                    titleW: ga.titleW
                    valueW: ga.valueW
                    value: ga.tune.values.tint
                    defaultValue: GlassTuneCtl.tintDef
                    changed: ga.tune.isChanged("tint")
                    onReset: ga.tune.reset("tint")
                    onEdited: (shift, argb) => ga.setTint(shift, argb)
                    // the colour follows the theme background (on) or is the user's own (off, the channels below)
                    SettingRow {
                        title: "Tint colour"
                        titleWidth: ga.titleW
                        Toggle {
                            objectName: "toggle-tint-from-bg"
                            checked: ga.tune.tintFromBg
                            onToggled: want => ga.tune.setTintFromBg(want)
                        }
                        Label {
                            Layout.fillWidth: true
                            text: ga.tune.tintFromBg ? "From the theme background" : "Own"
                            color: Theme.fgDim; font.pixelSize: Theme.fontSmall
                        }
                    }
                }
            }
        }

        // ---- actions ----
        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: 6
            spacing: 8
            Btn { objectName: "btn-reset-all"; text: "Reset glass"; outerRadius: Theme.radiusPage; inset: 9; implicitHeight: 26; enabledLook: ga.anyChanged; onClicked: ga.tune.reset("all") }
            InfoTip { text: "Saved in glass.json; applied to the shell's own glass at once." }
            Item { Layout.fillWidth: true }
        }
    }

    // one option: title | slider | value | reset
    Component {
        id: optRow
        GlassOptRow {
            id: row
            required property var modelData
            o: modelData
            cur: ga.tune.values[modelData.key]
            title: modelData.label
            titleWidth: ga.titleW
            valueW: ga.valueW
            changed: ga.tune.isChanged(modelData.key)
            onMoved: v => ga.slide(row.modelData.key, v)
            onReset: ga.tune.reset(row.modelData.key)
        }
    }
}
