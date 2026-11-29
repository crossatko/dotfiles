-- iPad session (Battlestation): while a Sunshine session streams the headless output IPAD to the iPad, the browser
-- Picture-in-picture window and the Twitch player go to that output and fill it (fullscreen). Driven by
-- scripts/ipad-session.sh (Sunshine app prep-cmd: `on` creates the output and calls ipad_session(true), `off` calls
-- ipad_session(false) and removes the output). The output rule is in hyprland/monitors.lua.
--
-- Active = the state file says "1" AND the output IPAD exists. The file survives `hyprctl reload` (which re-runs
-- all Lua and resets globals; scripts/pip-fix.lua reloads for every PiP window). The output check makes a stale
-- file harmless (Sunshine died, `off` never ran): nothing is created from here, nothing happens without the output.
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
local STATE_FILE = (os.getenv("XDG_RUNTIME_DIR") or "/tmp") .. "/hypr-ipad-session"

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
		or window.initial_class == "gta6linux"
		or (window.class == "org.quickshell" and type(title) == "string" and title:find("^Twitch %- ") ~= nil)
end

function M.owns(window)
	return is_target(window) and active()
end

local function is_fullscreen(w)
	return w.fullscreen ~= nil and w.fullscreen ~= 0 and w.fullscreen ~= false
end

local function on_ipad(w)
	return w.monitor ~= nil and w.monitor.name == OUTPUT
end

-- Addresses of the windows taken, oldest first: the last one is the newest video.
local order = rawget(_G, "__ipad_session_order")
if type(order) ~= "table" then
	order = {}
	rawset(_G, "__ipad_session_order", order)
end

local function forget(address)
	for i = #order, 1, -1 do
		if order[i] == address then
			table.remove(order, i)
		end
	end
end

local function fullscreen_toggle(w)
	hl.dispatch(hl.dsp.window.fullscreen({ action = "toggle", window = "address:" .. w.address }))
end

-- Hyprland keeps one fullscreen window per workspace: when none of ours is, the newest one becomes it.
local function ensure_fullscreen(skip)
	if not active() then
		return
	end
	local mine = {}
	for _, w in ipairs(hl.get_windows()) do
		if w.address ~= skip and on_ipad(w) and is_target(w) then
			if is_fullscreen(w) then
				return
			end
			mine[w.address] = w
		end
	end
	for i = #order, 1, -1 do
		local w = mine[order[i]]
		if w ~= nil then
			fullscreen_toggle(w)
			return
		end
	end
	for _, w in pairs(mine) do
		fullscreen_toggle(w)
		return
	end
end

-- Move a target window to the workspace shown on IPAD and make it fullscreen there (the newest wins). A window that
-- is already on IPAD is left as it is (a title change must not steal fullscreen back).
local function take(w)
	local mon = ipad_monitor()
	if mon == nil or mon.active_workspace == nil or not is_target(w) or on_ipad(w) then
		return
	end
	local selector = "address:" .. w.address
	-- a pinned window keeps its monitor however it is moved: unpin first (pip-reserve.lua heal does the same)
	if w.pinned then
		hl.dispatch(hl.dsp.window.pin({ window = selector, action = false }))
	end
	hl.dispatch(hl.dsp.window.move({ window = selector, workspace = mon.active_workspace.id, silent = true }))
	forget(w.address)
	order[#order + 1] = w.address
	fullscreen_toggle(w)
end

local function sweep()
	if not active() then
		return
	end
	for _, w in ipairs(hl.get_windows()) do
		if is_target(w) and not on_ipad(w) then
			take(w)
		end
	end
	ensure_fullscreen(nil)
end

-- Off: leave fullscreen and hand the windows back to the pinned-box logic (pip-reserve.lua heal, run through
-- pip_bar_changed(): a pinned video window off the secondary monitor is sent back into the box).
local function release()
	for _, w in ipairs(hl.get_windows()) do
		if is_target(w) and on_ipad(w) then
			local selector = "address:" .. w.address
			if is_fullscreen(w) then
				fullscreen_toggle(w)
			end
			if not w.pinned then
				hl.dispatch(hl.dsp.window.pin({ window = selector, action = true }))
			end
		end
	end
	order = {}
	rawset(_G, "__ipad_session_order", order)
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

local function opened(w)
	if w ~= nil and active() and is_target(w) then
		take(w)
		ensure_fullscreen(nil)
	end
end
on("window.open", opened)
on("window.title", opened)

-- window.close does not fire for every way a window can disappear (see pip-orientation.lua); the closing window can
-- still be listed while its event runs, so it is skipped
local function closed(w)
	local ok, addr = pcall(function()
		return w ~= nil and w.address or nil
	end)
	if ok and type(addr) == "string" then
		forget(addr)
	end
	ensure_fullscreen(ok and addr or nil)
end
on("window.close", closed)
on("window.kill", closed)
on("window.destroy", closed)

-- After a reload the state comes from the file: windows opened in the gap are picked up once the config is loaded.
hl.timer(sweep, { timeout = 100, type = "oneshot" })

return M
