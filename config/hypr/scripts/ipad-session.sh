#!/bin/bash
# iPad session switch for Sunshine (app prep-cmd: do = "on", undo = "off"). Creates / removes the headless output
# IPAD and flips the mode in Hyprland (scripts/ipad-session.lua: PiP, Twitch player and gta6linux fullscreen on the
# iPad).
#   ipad-session.sh on|off
# Sunshine runs this from its own environment, so the Hyprland instance is looked up here, not inherited: the
# instance whose monitors include the real primary one (description contains $IPAD_SESSION_PRIMARY, default the
# monitor model), so a nested test instance is never picked; fallback = the newest instance.
# Env: IPAD_SESSION_SIGNATURE = use exactly this instance (tests); IPAD_SESSION_PRIMARY = description to look for.
# `on` leaves nothing behind when it fails (Sunshine does not run undo for a failed do).
# Stale output: if Sunshine dies before `off`, IPAD stays until `ipad-session.sh off` is run by hand
# (or Hyprland restarts). Nothing else ever creates it.
set -u

OUTPUT=IPAD
PRIMARY="${IPAD_SESSION_PRIMARY:-Microstep MPG271QX}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
unset HYPRLAND_INSTANCE_SIGNATURE

sig="${IPAD_SESSION_SIGNATURE:-}"
if [ -z "$sig" ]; then
	instances=$(hyprctl instances -j 2>/dev/null)
	for s in $(printf '%s' "$instances" | jq -r 'sort_by(.time) | reverse | .[].instance'); do
		if HYPRLAND_INSTANCE_SIGNATURE="$s" hyprctl monitors -j 2>/dev/null | jq -e --arg p "$PRIMARY" 'any(.[]; (.description // "") | contains($p))' >/dev/null; then
			sig="$s"
			break
		fi
	done
	if [ -z "$sig" ]; then
		sig=$(printf '%s' "$instances" | jq -r 'max_by(.time) | .instance // empty')
	fi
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
	created=0
	if ! has_output; then
		hyprctl output create headless "$OUTPUT" >/dev/null || exit 1
		created=1
	fi
	fail() {
		echo "ipad-session: $1" >&2
		[ "$created" = 1 ] && hyprctl output remove "$OUTPUT" >/dev/null 2>&1
		exit 1
	}
	# the monitor rule (hyprland/monitors.lua) applies on creation; the module applies it again to be sure
	for _ in 1 2 3 4 5 6 7 8 9 10; do
		has_output && break
		sleep 0.2
	done
	has_output || fail "output $OUTPUT did not appear"
	hyprctl eval 'ipad_session(true)' >/dev/null || fail "ipad_session(true) failed"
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
