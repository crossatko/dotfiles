import QtQuick

// The Docker chip (Bar.qml widget "docker"; state in Docker.qml): container glyph + number of running containers.
// Hidden while docker is not installed or its daemon is not reachable (and before the first answer). Accent while at
// least one container runs, muted with none; everything muted while the last poll failed. Click = the popup, right click = refresh.
Chip {
    id: chip
    show: Docker.loaded && !Docker.unavailable
    readonly property bool live: Docker.running > 0 && !Docker.stale

    BarIcon { text: Icons.container; color: chip.live ? chip.ink.accent : chip.ink.muted }
    BarLabel { text: String(Docker.running); color: chip.live ? chip.ink.fg : chip.ink.muted }
}
