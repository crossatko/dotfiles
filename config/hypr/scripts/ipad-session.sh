#!/bin/bash
# iPad session switch for Sunshine (app prep-cmd: do = "on", undo = "off"). Creates / removes the headless output
# IPAD and flips the mode in Hyprland (scripts/ipad-session.lua: PiP + Twitch player fullscreen on the iPad).
#   ipad-session.sh on|off
# Sunshine runs this from its own environment, so the Hyprland instance is looked up here, not inherited:
# the oldest live instance of `hyprctl instances` (a nested test instance is always younger).
# Env: IPAD_SESSION_SIGNATURE = use exactly this instance (tests).
# Stale output: if Sunshine dies before `off`, IPAD stays until `ipad-session.sh off` is run by hand
# (or Hyprland restarts). Nothing else ever creates it.
set -u

OUTPUT=IPAD
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"

sig="${IPAD_SESSION_SIGNATURE:-}"
if [ -z "$sig" ]; then
	sig=$(env -u HYPRLAND_INSTANCE_SIGNATURE hyprctl instances -j 2>/dev/null | jq -r 'min_by(.time) | .instance // empty')
fi
if [ -z "$sig" ]; then
	echo "ipad-session: no running Hyprland instance" >&2
	exit 1
fi
export HYPRLAND_INSTANCE_SIGNATURE="$sig"

has_output() {
	hyprctl monitors -j 2>/dev/null | jq -e --arg n "$OUTPUT" 'any(.[]; .name == $n)' >/dev/null
}

case "${1:-}" in
on)
	has_output || hyprctl output create headless "$OUTPUT" >/dev/null
	# the monitor rule (hyprland/monitors.lua) applies on creation; the module applies it again to be sure
	for _ in 1 2 3 4 5 6 7 8 9 10; do
		has_output && break
		sleep 0.2
	done
	hyprctl eval 'ipad_session(true)' >/dev/null
	;;
off)
	hyprctl eval 'ipad_session(false)' >/dev/null
	has_output && hyprctl output remove "$OUTPUT" >/dev/null
	exit 0
	;;
*)
	echo "usage: ipad-session.sh on|off" >&2
	exit 2
	;;
esac
