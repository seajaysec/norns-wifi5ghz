# wifi5ghz

norns mod that locks the active wifi connection to 5 GHz only.

## Why

Some mesh APs (notably TP-Link Deco firmwares) have a bug where the
2.4 GHz radio of certain nodes silently drops inbound L2 frames to
associated STAs. The STA gets an IP via DHCP and can ping the gateway,
but it is unreachable from the LAN. Cold-boot band-steering decides
the band, so the bug appears non-deterministically after reboot.

This mod prevents norns from ever associating to a 2.4 GHz radio.

## What it does

- Adds **SYSTEM > MODS > wifi5ghz** menu page.
- **K3** toggles the lock ON/OFF.
- Stores state in `~/dust/data/wifi5ghz/state`.
- When ON, sets `802-11-wireless.band = a` on the currently-active
  NM wifi-station connection and re-ups the connection.
- When OFF, clears the band restriction (back to NM default).
- Reconciles at every boot via `system_post_startup` hook.

The lock is per-NM-connection — it lives in the connection's keyfile
under `/etc/NetworkManager/system-connections/`. Switching to a
different SSID gets the default behavior on that profile until you
toggle the mod ON while connected to it.

## Travel scenario

At a 2.4-only network:
1. Front panel: SYSTEM > MODS > wifi5ghz
2. K3 to toggle OFF
3. NM reconnects without the band restriction
4. Toggle back ON when you're home

If you ever get locked out (mod is ON, no 5 GHz available), recovery
is one button press at the device — no SSH needed.

## Install

From the repo root:

```sh
tools/publish.sh wifi5ghz
```

Then reboot the norns so matron loads the mod, and enable it via
SYSTEM > MODS > wifi5ghz menu.

## Notes

- `nmcli` writes succeed without `sudo` because norns ships
  `/etc/NetworkManager/conf.d/200-disable-nmcli-auth.conf`
  (`auth-polkit=false`).
- The boot reconcile runs after `system_post_startup`, by which
  point NM has typically autoconnected. The mod's `nmcli con up`
  is idempotent — if band is already correct, no action.
