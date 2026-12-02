#!/bin/bash
# Sends a WoL magic packet to wake the TV, waits (bounded, no background
# loop) for it to answer over ADB, records that in the `reachable` state file
# that steam-tv-dim.lua reads, and then calls hypr_tv_dim_force_resync(true)
# once to complete the enable/dim/input-switch sequence.
#
# One switch at a time matters: two overlapping triggers raced in the past,
# causing two racing tv-input.sh hdmi2 invocations (adb shares one server
# process across every call) that left the TV's own input framework in limbo
# -- dumpsys tv_input reported no active session at all afterward, and the TV
# visibly sat on its home screen instead of HDMI2. So this script is the only
# path that forces a re-apply (steam-tv-dim.lua, on-wake.sh and monitors.lua
# call a bare resync that changes nothing when the dim is already applied,
# and on-wake.sh starts this script rather than resyncing itself). A lock
# makes a second concurrent run exit at once (the first one resyncs).
#
# TV_WAKE_NO_RESYNC=1 (set by gamescope-sleep-signal-listener.sh, which
# drives tv-input.sh itself right after) sends the WoL packets only: no ADB
# wait, no state file, no resync.

# TV_ADB (host:port) and TV_MAC live in the git-ignored tv.local: this repo is public.
[ -f "$HOME/.config/hypr/tv.local" ] && . "$HOME/.config/hypr/tv.local"
[ -n "$TV_ADB" ] && [ -n "$TV_MAC" ] || { echo "tv-wake-and-resync: TV_ADB/TV_MAC missing in ~/.config/hypr/tv.local" >&2; exit 1; }
MAC="$TV_MAC"
STATE_DIR="$HOME/.local/state/androidtv-remote"
REACHABLE_FILE="$STATE_DIR/reachable"
DEBUG_LOG="$STATE_DIR/poll-debug.log"
# How long to wait for the TV to answer over ADB after the WoL loop, in
# one-second-ish steps (each step also costs up to a 2s adb connect timeout).
WAIT_STEPS=30
mkdir -p "$STATE_DIR"

# Cap the debug log: it is appended to by every TV script, so once it passes
# ~5 MB keep only the newest lines. Truncating in place (not mv) keeps the
# inode, so appenders holding it open stay valid.
trim_debug_log() {
	local size
	size=$(stat -c %s "$DEBUG_LOG" 2>/dev/null || echo 0)
	if [ "$size" -gt 5242880 ]; then
		tail -n 20000 "$DEBUG_LOG" >"$DEBUG_LOG.tmp" && cat "$DEBUG_LOG.tmp" >"$DEBUG_LOG"
		rm -f "$DEBUG_LOG.tmp"
	fi
}
trim_debug_log

exec 202>"$STATE_DIR/tv-wake-and-resync.lock"
flock -n 202 || {
	echo "$(date +%s.%N) WOL another wake-and-resync is running, exiting" >>"$DEBUG_LOG"
	exit 0
}

# Resolved fresh (not inherited): this script also runs from systemd units
# and long-lived listeners whose environment may carry a stale or missing
# HYPRLAND_INSTANCE_SIGNATURE. `hyprctl instances -j` reads the live control
# sockets, so it targets whichever compositor is running right now. Empty =
# no live compositor (e.g. a gamescope-only session): nothing to resync.
current_instance_signature() {
	hyprctl instances -j 2>/dev/null | jq -r 'sort_by(.time) | last | .instance // empty'
}

# Called right after a system resume, when this machine's own network
# interface hasn't necessarily reconnected yet -- the driver/link needs to
# come back and NetworkManager needs to re-associate (WiFi) or renegotiate
# (ethernet) before there's even a route to broadcast on, and that can
# take longer than a couple seconds. Wait for a default route first
# instead of guessing a fixed delay.
for i in $(seq 1 30); do
	ip route show default 2>/dev/null | grep -q . && break
	sleep 1
done

# Sent silently for years with no way to tell if it actually worked --
# fixed now that a real failure mode showed up (see above). WoL packets
# are cheap, harmless to resend, and idempotent -- a few retries here is
# just extra margin in case the route above appeared before the interface
# was fully usable.
#
# Stops as soon as the TV is actually up, and checks BEFORE sending, so an
# already-awake TV costs one ping and nothing else. This loop used to run all
# ten iterations unconditionally, and because gamescope-session-wake.sh chained
# the HDMI input switch *behind* this script, those ten seconds were the single
# largest source of "the TV lit up instantly but stayed on the wrong input
# until after Steam's intro had played" -- worst precisely when the TV was
# already on and the wake was pointless.
#
# Two things the readiness check must NOT be, both measured here:
#
#   wol.py's own exit status. It does sendto() on a broadcast socket and then
#   prints "sent magic packet" unconditionally -- no response to read, no error
#   path, and every historical log line is identical. Breaking on that would
#   send exactly one packet every time, which is the behaviour this retry loop
#   exists to avoid: a frame sent while the interface is still settling is
#   silently lost.
#
#   Network reachability (ping / adb connect). This TV has two distinct
#   "off" states and reachability cannot tell them apart. After tv-sleep.sh's
#   KEYCODE_SLEEP the panel is dark but the Android stack stays fully up, so it
#   answers ping and adb happily while showing nothing -- and WoL is exactly
#   what wakes it from there (confirmed: mWakefulness went Asleep -> Awake
#   within 2s of a single packet, with no keyevent involved). Breaking on
#   reachability would therefore skip the packet that does the work and leave
#   the panel dark.
#
# The panel's own power state is the real event, and the only signal that
# distinguishes those two cases. Unreachable (genuinely powered down) makes this
# fail fast and fall through to sending, which is correct -- that is the case
# WoL is actually for.
tv_awake() {
	timeout 2 adb connect "$TV_ADB" 202>&- >/dev/null 2>&1 || return 1
	timeout 5 adb -s "$TV_ADB" shell dumpsys power 202>&- 2>/dev/null |
		grep -q 'mWakefulness=Awake'
}

for i in $(seq 1 10); do
	if tv_awake; then
		echo "$(date +%s.%N) WOL[$i] panel already awake, stopping early" >>"$DEBUG_LOG"
		break
	fi
	out="$(~/.local/state/androidtv-remote/venv/bin/python3 ~/.local/state/androidtv-remote/wol.py "$MAC" 2>&1)"
	echo "$(date +%s.%N) WOL[$i] $out" >>"$DEBUG_LOG"
	sleep 1
done

# Wait (bounded) for the TV to answer over ADB, then record it and resync
# once. A TV that never answers is recorded as unreachable and gets no resync
# (nothing to enable); the next Big Picture window event tries again.
# 202>&-: adb's background server must not inherit (and keep holding) the lock.
if [ -n "$TV_WAKE_NO_RESYNC" ]; then
	exit 0
fi

tv_reachable=0
for i in $(seq 1 "$WAIT_STEPS"); do
	if timeout 2 adb connect "$TV_ADB" 202>&- >/dev/null 2>&1; then
		tv_reachable=1
		break
	fi
	sleep 1
done

echo "$tv_reachable" >"$REACHABLE_FILE"
if [ "$tv_reachable" = 1 ]; then
	echo "$(date +%s.%N) WOL TV reachable, firing resync once" >>"$DEBUG_LOG"
	sig="$(current_instance_signature)"
	if [ -n "$sig" ]; then
		HYPRLAND_INSTANCE_SIGNATURE="$sig" hyprctl eval 'hypr_tv_dim_force_resync(true)' >/dev/null 2>&1
	fi
else
	echo "$(date +%s.%N) WOL TV never became reachable, no resync" >>"$DEBUG_LOG"
fi
