-- iPad session (Battlestation): while a Sunshine session streams the headless output IPAD to the iPad, the browser
-- Picture-in-picture window and the Twitch player go to that output and fill it (fullscreen); gta6linux stays in its
-- box on the secondary monitor (pip-reserve.lua). Driven by
-- scripts/ipad-session.sh (Sunshine app prep-cmd: `on` creates the output and calls ipad_session(true), `off` calls
-- ipad_session(false) and removes the output). The output rule is in hyprland/monitors.lua.
--
-- Active = the state file says "1" AND the output IPAD exists. The file survives `hyprctl reload` (which re-runs
-- all Lua and resets globals; scripts/pip-fix.lua reloads for every PiP window). The output check makes a stale
-- file harmless (Sunshine died, `off` never ran): nothing is created from here, nothing happens without the output.
--
-- A window this module has taken carries the tag "ipadseq<N>" (N counts up: the highest N is the newest video).
-- Tags live on the window, so the order and "taken" survive a reload.
--
-- Other scripts ask `require("scripts.ipad-session").owns(window)` and leave a window alone while it is true
-- (pip-reserve.lua: no placing, no healing, no reserved space for it).
local host = require("hyprland.host")

local M = {}

function M.owns()
	return false
end

if not host.is_battlestation then
	return M
end

local OUTPUT = "IPAD"
local TAG = "ipadseq"
local STATE_FILE = (os.getenv("XDG_RUNTIME_DIR") or "/tmp") .. "/hypr-ipad-session"
local FULLSCREEN = 2 -- Hyprland fullscreen state: 0 none, 1 maximized, 2 fullscreen

local function flag_set()
	local f = io.open(STATE_FILE, "r")
	if f == nil then
		return false
	end
	local text = f:read(16)
	f:close()
	return text ~= nil and text:match("^%s*1") ~= nil
end

local function write_flag(on)
	local f = io.open(STATE_FILE, "w")
	if f ~= nil then
		f:write(on and "1\n" or "0\n")
		f:close()
	end
end

local function ipad_monitor()
	return hl.get_monitor(OUTPUT)
end

local function active()
	return flag_set() and ipad_monitor() ~= nil
end

-- Same identification as pip-reserve.lua / pip-orientation.lua: the Twitch player is a Quickshell window whose
-- title is empty at open ("Twitch - <channel>" arrives with a later window.title event).
local function is_target(window)
	if window == nil then
		return false
	end
	local title = window.title
	return title == "Picture in picture"
		or (window.class == "org.quickshell" and type(title) == "string" and title:find("^Twitch %- ") ~= nil)
end

function M.owns(window)
	return is_target(window) and active()
end

local function on_ipad(w)
	return w.monitor ~= nil and w.monitor.name == OUTPUT
end

-- The sequence number of a taken window, nil when it is not one of ours.
local function seq_of(w)
	local ok, tags = pcall(function()
		return w.tags
	end)
	if ok and type(tags) == "table" then
		for _, t in ipairs(tags) do
			local n = tostring(t):match("^" .. TAG .. "(%d+)")
			if n ~= nil then
				return tonumber(n), t
			end
		end
	end
	return nil
end

local function next_seq()
	local top = 0
	for _, w in ipairs(hl.get_windows()) do
		top = math.max(top, seq_of(w) or 0)
	end
	return top + 1
end

local function find(address)
	for _, w in ipairs(hl.get_windows()) do
		if w.address == address then
			return w
		end
	end
	return nil
end

local function fullscreen_toggle(w)
	hl.dispatch(hl.dsp.window.fullscreen({ action = "toggle", window = "address:" .. w.address }))
end

-- Real fullscreen, whatever the window is now: a game may open fullscreen already (a toggle would undo that), a
-- maximized window (state 1) needs a toggle too. The window is read again after each toggle.
local function make_fullscreen(address)
	for _ = 1, 2 do
		local w = find(address)
		if w == nil or w.fullscreen == FULLSCREEN then
			return
		end
		fullscreen_toggle(w)
	end
end

-- Hyprland keeps one fullscreen window per workspace: when none of ours is, the newest one becomes it.
local function ensure_fullscreen(skip)
	if not active() then
		return
	end
	local newest, newest_seq = nil, -1
	for _, w in ipairs(hl.get_windows()) do
		if w.address ~= skip and on_ipad(w) and is_target(w) then
			if w.fullscreen == FULLSCREEN then
				return
			end
			local s = seq_of(w) or 0
			if s > newest_seq then
				newest, newest_seq = w, s
			end
		end
	end
	if newest ~= nil then
		make_fullscreen(newest.address)
	end
end

-- Move a target window to the workspace shown on IPAD and make it fullscreen there (the newest wins). A window that
-- is already tagged was taken before: a title change (or a window the user moved away again) is left alone.
-- Returns true when it took the window.
local function take(w)
	local mon = ipad_monitor()
	if mon == nil or mon.active_workspace == nil or not is_target(w) or seq_of(w) ~= nil then
		return false
	end
	local selector = "address:" .. w.address
	if not on_ipad(w) then
		-- a pinned window keeps its monitor however it is moved: unpin first (pip-reserve.lua heal does the same)
		if w.pinned then
			hl.dispatch(hl.dsp.window.pin({ window = selector, action = false }))
		end
		hl.dispatch(hl.dsp.window.move({ window = selector, workspace = mon.active_workspace.id, silent = true }))
	end
	hl.dispatch(hl.dsp.window.tag({ tag = "+" .. TAG .. next_seq(), window = selector }))
	make_fullscreen(w.address)
	return true
end

local function sweep()
	if not active() then
		return
	end
	local took = false
	for _, w in ipairs(hl.get_windows()) do
		if take(w) then
			took = true
		end
	end
	if took then
		ensure_fullscreen(nil)
	end
end

-- Off: every window of ours (on IPAD or moved elsewhere, whatever its title is now) leaves fullscreen,
-- is pinned again and loses its tag; then pip-reserve.lua's heal (run through pip_bar_changed()) sends the
-- pinned video windows from IPAD back into the box on the secondary monitor.
local function release()
	for _, w in ipairs(hl.get_windows()) do
		local seq, tag = seq_of(w)
		if seq ~= nil or (is_target(w) and on_ipad(w)) then
			local selector = "address:" .. w.address
			-- a fullscreen window cannot be pinned, so leave fullscreen first (also one the user moved off IPAD)
			for _ = 1, 2 do
				local cur = find(w.address)
				if cur == nil or cur.fullscreen == 0 or cur.fullscreen == nil then
					break
				end
				fullscreen_toggle(cur)
			end
			if not w.pinned and w.floating == true then -- only a floating window can be pinned
				hl.dispatch(hl.dsp.window.pin({ window = selector, action = true }))
			end
			if tag ~= nil then
				hl.dispatch(hl.dsp.window.tag({ tag = "-" .. tag, window = selector }))
			end
		end
	end
	if pip_bar_changed then
		pip_bar_changed()
	end
end

function ipad_session(on)
	if on then
		write_flag(true)
		if ipad_monitor() == nil then
			return -- no output, nothing to do (never create it from here)
		end
		-- the runtime set-up can be lost (reload before the output existed): apply the rule again
		local okm, monitors = pcall(require, "hyprland.monitors")
		if okm and type(monitors) == "table" and monitors.ipad ~= nil then
			hl.monitor(monitors.ipad)
		end
		sweep()
	else
		-- the flag goes first: from here on the windows are no longer ours (pip-reserve.lua places them again)
		local was = active()
		write_flag(false)
		if was then
			release()
		end
	end
end

-- A reload that keeps the Lua state must not leave the previous load's handlers running next to these.
do
	local old = rawget(_G, "__ipad_session_subs")
	if type(old) == "table" then
		for _, sub in ipairs(old) do
			pcall(function()
				sub:remove()
			end)
		end
	end
	rawset(_G, "__ipad_session_subs", {})
end
local function on(ev, fn)
	local sub = hl.on(ev, fn)
	if sub ~= nil then
		table.insert(rawget(_G, "__ipad_session_subs"), sub)
	end
end

-- take() fullscreens the window it takes, so nothing else is forced here: fullscreen the user turned off by hand
-- stays off.
local function opened(w)
	if w ~= nil and active() then
		take(w)
	end
end
on("window.open", opened)
on("window.title", opened)

-- window.close does not fire for every way a window can disappear (see pip-orientation.lua); the closing window can
-- still be listed while its event runs, so it is skipped. Only the end of one of OUR windows promotes the next one.
local function closed(w)
	if not active() then
		return
	end
	local ok, addr, ours = pcall(function()
		return w.address, seq_of(w) ~= nil
	end)
	if ok and ours then
		ensure_fullscreen(addr)
	end
end
on("window.close", closed)
on("window.kill", closed)
on("window.destroy", closed)

-- After a reload the state comes from the file: windows opened in the gap are picked up once the config is loaded.
hl.timer(sweep, { timeout = 100, type = "oneshot" })

return M
