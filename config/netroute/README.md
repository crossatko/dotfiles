# netroute: per-app uplinks

Pick the uplink an app uses: "Steam uses the phone tether, the browser uses the wired LAN". Settings > Network routes in
the shell, or `qs ipc call netroute set steam tether`. Every process the app starts (Steam's games, the browser's network
process) uses the same uplink.

## How it works

| Part | Runs as | What it does |
|---|---|---|
| `bin/netroute root-daemon` (`netroute.service`, copy in `/usr/local/lib/netroute/`) | root | routing tables, ip rules, nftables table `inet netroute`, moves the apps; polls every 2 s |
| `/etc/NetworkManager/dispatcher.d/90-netroute` | root | wakes the daemon (SIGUSR1) when a link goes up / down or gets a new lease |
| `/etc/sysctl.d/90-netroute.conf` | root | `src_valid_mark = 1` (replies pass the reverse-path check with their mark), loose `rp_filter` |
| `bin/netroute user-daemon` (`netroute-user.service`) | user | publishes the rules to `$XDG_RUNTIME_DIR/netroute/rules.json`, starts the uplink holders |
| `netroute-hold@<id>.service` | user | holds the slice `netroute-<id>.slice` and a delegated cgroup for the apps |
| `NetRoute.qml`, `SettingsNetRoutes.qml` | shell | saves `netroute.json` next to appearance.json (`QS_NETROUTE_FILE`), shows the live state |

1. **Uplinks** are fixed slots: `lan`, `tether`, `wifi`, `lan2`, `tether2`, `wifi2`. The kind of an interface comes from
   sysfs, not from its name: `wireless/` = Wi-Fi; driver `rndis_host`, `cdc_ether`, `cdc_ncm`, `ipheth` (iPhone),
   `cdc_mbim`, `qmi_wwan` or a wwan device = tether; any other physical Ethernet = LAN. A phone tether that comes back
   under a new interface name is still `tether`. Virtual links (Docker, Tailscale, VPNs, bridges) are never uplinks.
   Override in `/etc/netroute.conf`, one `<ifname> <id>` per line (for example `eth1 lan`).
2. **Slot i** has fwmark `(i+1) << 24` under mask `0x0f000000` and routing table `1001 + i`. The table is a copy of
   the main table's routes of that interface, rebuilt when they change. Two ip rules per slot and family (IPv4 and
   IPv6): priority 5300 `lookup main suppress_prefixlength 0` (LAN, Docker bridges and other specific routes stay
   reachable), priority 5310 `lookup <table>`. **A down uplink has an empty table, so the lookup falls through to the
   main default route** (fall back, never a blackhole).
3. **Marking:** nftables `inet netroute`, output hook (`type route`, so a new mark reroutes the packet):
   `socket cgroupv2 level 5 "user.slice/user-UID.slice/user@UID.service/netroute.slice/netroute-<id>.slice"` sets
   the slot's mark. nft turns the path into a cgroup id when the rules load, so the daemon reloads the table whenever a
   slice appears, disappears or is recreated. Postrouting masquerades marked packets (the source address was picked
   for the default route before the mark rerouted them). The connection keeps the mark (`ct mark`); prerouting
   gives replies that mark back, and with `src_valid_mark = 1` (sysctl drop-in, re-set by the daemon every tick)
   the reverse-path check looks the remote address up in the uplink's table. So replies pass even strict
   `rp_filter = 1`, which ufw sets.
4. **Apps into the slice:** the root daemon reads `/run/user/UID/netroute/rules.json` (only a file owned by that UID)
   (only a regular file owned by that UID, at most 64 KiB) and scans `/proc`. A process of that user (real, effective,
   saved and filesystem uid all equal: no setuid helpers), in that user's `session-N.scope` or an `app-*.scope` (never
   a service: systemd would lose its main process), whose executable, `comm` or `argv[0]` name (or that of an
   ancestor) is a rule name moves to `.../netroute-<id>.slice/netroute-hold@<id>.service/app-<name>`. The pid's start
   time is checked again right before the write (no reused pid). The session's spine (Hyprland, Quickshell,
   Xwayland, systemd, D-Bus and all their ancestors, such as the scripts that start Hyprland) never moves, and the
   ancestor walk stops there. Children started later inherit the cgroup. A process already in an app cgroup stays
   there (a game Steam started stays on Steam's uplink). A changed rule moves the app's cgroup members to the new
   uplink; a removed rule moves them back where they came from (kept in `/run/netroute/homes.json` over a daemon
   restart), or into a live session scope of the user when that place is gone.

Why root moves the processes: apps started by Hyprland live in the root-owned session scope
(`user-UID.slice/session-N.scope`). The user may only move processes between cgroups when they own the common
ancestor, which is root's `user-UID.slice`. So `systemd-run --user --scope` and writes to `cgroup.procs` by the user
work only for apps that already run under `user@UID.service`.

## Root setup (once, and after an update of `bin/netroute`)

```
./install.sh --system          # or: --only system; prints the steps with --dry-run
```

It installs the files above, runs `sysctl -p` for the drop-in, enables and (re)starts `netroute.service`. The links
stage (`./install.sh`) links `~/.local/bin/netroute` and the two user units. The shell starts `netroute-user.service`
when a rule exists.

Undo:

```
sudo systemctl disable --now netroute.service      # its stop removes the nft table, the ip rules and the tables
sudo rm /etc/systemd/system/netroute.service /etc/NetworkManager/dispatcher.d/90-netroute \
        /etc/sysctl.d/90-netroute.conf /usr/local/lib/netroute/netroute
sudo systemctl daemon-reload
systemctl --user stop netroute-user.service 'netroute-hold@*.service'
```

Running apps stay in their app cgroups until they exit; without the nft table they use the default route at once.

## Caveats

- **Open connections keep their uplink.** A socket keeps the cgroup it was created in. After a move or a rule change,
  only new connections use the new uplink. Restart the app to move everything.
- **DNS goes over the default route.** The system resolver runs outside the app's slice. An app that does its own DNS
  (DNS over HTTPS in the browser) resolves over its uplink.
- **IPv6:** routed like IPv4 when the uplink has an IPv6 default route; otherwise IPv6 falls through to the main
  default route. There is no IPv6 reverse-path filter to relax.
- **Tailscale:** our rules (5300, 5310) come after Tailscale's (5210-5270), so tailnet addresses (table 52) still go
  through `tailscale0`. With an exit node, table 52 holds a default route and wins: every app uses the exit node.
- **Mullvad / other VPNs:** a VPN that adds rules before 5300 (or more specific routes than `/0` in main, such as
  `0.0.0.0/1`) wins over the app's uplink. Our marks never equal Mullvad's `0x6d6f6c65` under our mask; only our
  four bits of the packet and connection marks are changed.
- **Apps started by a user service** (`*.service`) are not moved; start them from the launcher or Hyprland instead.
- **Docker:** containers are not part of an app's cgroup (dockerd starts them), so they keep the default route. The
  nft table is separate from Docker's chains and masquerades only marked local traffic.
- **Logind:** a moved app leaves the session scope; `loginctl` no longer counts it in the session. It still stops at
  logout (the user manager stops with the last session, unless lingering is on).
- **Names:** a rule matches an executable, `comm` or `argv[0]` basename. Shells, `systemd`, `Hyprland` and other
  session-wide ancestors are refused. A USB Ethernet dongle in `cdc_ether` mode looks like a tether: override it in
  `/etc/netroute.conf`.

## Tests

```
python3 -I -m unittest discover -s config/netroute/tests     # unit tests + an unprivileged netns test (unshare -Urn)
node --test config/quickshell/launcher/js/tests/netroute.test.js
```

The netns test loads the real ip rules, tables and nft ruleset in a user + network namespace with dummy links and
checks a real socket of the test's own cgroup: marked, rerouted through the tether, masqueraded, LAN and a tailnet
route kept, fall back when the tether goes away, clean removal. Test hooks: see the header of `bin/netroute`.
