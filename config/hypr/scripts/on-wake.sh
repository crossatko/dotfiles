#!/bin/bash
# Reconciles display brightness + TV input after waking from sleep.
#
# This used to independently re-implement the dim/restore decision here
# (pgrep for gamescope, then blindly ddcutil-dim or restore) -- that was
# wrong: it dimmed monitors just because a gamescope process existed
# *anywhere*, without checking whether the TV was actually the active
# session, and a sleep/wake cycle can silently drift real hardware state out
# from under steam-tv-dim.lua's `dimmed` flag. That combination once dimmed
# both non-TV monitors to near-black while the TV wasn't even in use and
# never recovered, forcing a hard reboot.
#
# steam-tv-dim.lua already has the correct, single-source-of-truth decision
# (tv-connected AND big-picture-active), so just force it to recompute here
# instead of duplicating it.
#
# While Big Picture runs, the TV may have gone off during the suspend and the
# `reachable` file cannot know. So start tv-wake-and-resync.sh instead (in the
# background: it holds a lock, re-checks the TV over ADB, wakes it if needed
# and then fires the one resync). Otherwise a bare resync is enough: it is
# idempotent and only restores/disables.
big_picture_running() {
	hyprctl clients -j 2>/dev/null | jq -e '
		any(.[]; ((.class // "" | ascii_downcase | contains("steam")) or ((.class // "" | ascii_downcase) == "gamescope")
			or (.initialClass // "" | ascii_downcase | contains("steam")) or ((.initialClass // "" | ascii_downcase) == "gamescope"))
			and (((.title // "") + " " + (.initialTitle // "")) | ascii_downcase | (contains("big picture") or contains("gamepadui"))))' >/dev/null 2>&1
}

if big_picture_running; then
	~/.config/hypr/scripts/tv-wake-and-resync.sh >/dev/null 2>&1 &
else
	hyprctl eval 'hypr_tv_dim_force_resync()' >/dev/null 2>&1
fi
