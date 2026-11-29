-- Config
require("hyprland.apps")
require("hyprland.monitors")
require("hyprland.env")
require("hyprland.autostart")
require("hyprland.settings")
require("hyprland.input")
require("hyprland.binds")
require("hyprland.workspaces")
require("hyprland.rules")
require("hyprland.permissions")
pcall(require, "hyprland.managed") -- Settings > Appearance / Blur / Animations overrides (managed files): keep it after the modules above
pcall(require, "hyprland.herdr-fill") -- workspace 4: a lone Herdr window fills the monitor under the bar

-- Scripts
require("scripts.pip-fix")
require("scripts.pip-orientation")
require("scripts.ipad-session") -- before pip-reserve: it defines ipad_session(), pip-reserve skips the windows it owns
require("scripts.pip-reserve")
require("scripts.tv")
require("scripts.steam-tv-dim")
require("scripts.tv-manual-connect")
require("scripts.steam-launcher-cleanup")
require("scripts.steam-streaming")
require("scripts.modal-windows")
pcall(require, "scripts.video-replay") -- play-once video wallpapers replay on an empty workspace
