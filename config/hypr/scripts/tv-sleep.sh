#!/bin/bash
# Puts the living room TV to sleep on the way out of a gamescope-session
# (see gamescope-session-wake.service's ExecStop). Same adb address as
# tv-input.sh. KEYCODE_SLEEP forces standby regardless of
# current state -- unlike KEYCODE_POWER, which just toggles -- so this is
# always "off", never an accidental wake.
#
# Also records "TV is off" in the `reachable` state file that
# steam-tv-dim.lua reads (nothing polls the TV, so this is how that file
# learns the TV went off through this path).

# TV_ADB (host:port) lives in the git-ignored tv.local: this repo is public.
[ -f "$HOME/.config/hypr/tv.local" ] && . "$HOME/.config/hypr/tv.local"
[ -n "$TV_ADB" ] || { echo "tv-sleep: TV_ADB missing in ~/.config/hypr/tv.local" >&2; exit 1; }
TV="$TV_ADB"
STATE_DIR="$HOME/.local/state/androidtv-remote"

timeout 3 adb connect "$TV" >/dev/null 2>&1 && timeout 3 adb -s "$TV" shell input keyevent KEYCODE_SLEEP >/dev/null 2>&1
mkdir -p "$STATE_DIR" && echo 0 >"$STATE_DIR/reachable"
