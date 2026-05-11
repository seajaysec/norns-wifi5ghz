-- wifi5ghz: norns mod that locks the active wifi connection to 5 GHz
-- only. Adds SYSTEM > MODS > wifi5ghz menu with K3 toggle.
--
-- Background: on some mesh-AP setups (e.g. TP-Link Deco), cold-boot
-- band-steering can land norns on the 2.4 GHz radio of a node where
-- inbound L2 forwarding is broken, making the device unreachable
-- despite having a valid IP. Locking the NM connection to band=a
-- prevents association to any 2.4 GHz radio.
--
-- The lock is per-NM-connection (stored in the connection's keyfile),
-- so you can have HappyWifi locked while a travel SSID stays default.
-- Toggle OFF when visiting a 2.4-only network; toggle ON when back home.

local mod = require 'core/mods'

local MOD_NAME = "wifi5ghz"
local DATA_DIR = "/home/we/dust/data/" .. MOD_NAME
local STATE_FILE = DATA_DIR .. "/state"

local state = { force_5ghz = false }
local status = { active = "(unknown)", band = "(unknown)", bssid = "(unknown)", freq = "" }

-- ------------------------------------------------------------
-- shell helpers (matron's `we` user can run nmcli without sudo
-- thanks to /etc/NetworkManager/conf.d/200-disable-nmcli-auth.conf)
-- ------------------------------------------------------------

local function capture(cmd)
  local f = io.popen(cmd .. " 2>/dev/null")
  if not f then return "" end
  local out = f:read("*all") or ""
  f:close()
  return out
end

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

-- ------------------------------------------------------------
-- state persistence
-- ------------------------------------------------------------

local function ensure_data_dir()
  os.execute("mkdir -p '" .. DATA_DIR .. "'")
end

local function load_state()
  ensure_data_dir()
  local f = io.open(STATE_FILE, "r")
  if f then
    state.force_5ghz = (trim(f:read("*all") or "") == "on")
    f:close()
  else
    state.force_5ghz = false
  end
end

local function save_state()
  ensure_data_dir()
  local f = io.open(STATE_FILE, "w")
  if f then
    f:write(state.force_5ghz and "on" or "off")
    f:close()
  end
end

-- ------------------------------------------------------------
-- NM queries
-- ------------------------------------------------------------

-- returns name of currently-active wifi-station connection, or nil.
-- excludes Hotspot by name (cheap heuristic — AP-mode connection on
-- this device is always called "Hotspot" by norns/core/wifi.lua).
local function active_wifi_sta()
  local out = capture("nmcli -t -f NAME,TYPE connection show --active")
  for line in out:gmatch("[^\n]+") do
    local name, typ = line:match("([^:]+):([^:]+)")
    if name and typ == "802-11-wireless" and name ~= "Hotspot" then
      return name
    end
  end
  return nil
end

-- returns current band setting for a connection ("a", "bg", or "")
local function get_band(conn)
  local raw = capture("nmcli -t -f 802-11-wireless.band connection show '" .. conn .. "'")
  local v = raw:match(":(.*)") or ""
  return trim(v)
end

-- iw dev wlan0 link → bssid / freq, used for display
local function read_link()
  local out = capture("/sbin/iw dev wlan0 link")
  local bssid = out:match("Connected to ([0-9a-f:]+)") or "(none)"
  local freq = out:match("freq: (%d+)") or ""
  return bssid, freq
end

-- ------------------------------------------------------------
-- apply state
-- ------------------------------------------------------------

local function apply_state()
  local conn = active_wifi_sta()
  if not conn then
    print("wifi5ghz: no active wifi-station connection; nothing to apply")
    status.active = "(none)"
    status.band = ""
    return
  end

  local current = get_band(conn)
  local target = state.force_5ghz and "a" or ""

  status.active = conn
  status.band = current

  if current == target then
    print("wifi5ghz: " .. conn .. " band already '" .. (target == "" and "default" or target) .. "'")
    return
  end

  print(string.format("wifi5ghz: %s band '%s' -> '%s'",
    conn, current == "" and "default" or current,
    target == "" and "default" or target))

  -- nmcli requires empty-string argument for clearing; quote it
  if target == "" then
    os.execute("nmcli con mod '" .. conn .. "' 802-11-wireless.band ''")
  else
    os.execute("nmcli con mod '" .. conn .. "' 802-11-wireless.band " .. target)
  end

  -- re-up the connection so the new band restriction takes effect now.
  -- run async (&) so the matron event loop doesn't block on it.
  os.execute("nmcli --wait 5 con up '" .. conn .. "' >/dev/null 2>&1 &")
  status.band = target
end

-- ------------------------------------------------------------
-- menu
-- ------------------------------------------------------------

local m = {}

m.key = function(n, z)
  if n == 2 and z == 1 then
    _menu.set_page("MODS")
  elseif n == 3 and z == 1 then
    state.force_5ghz = not state.force_5ghz
    save_state()
    apply_state()
    _menu.redraw()
  end
end

m.enc = function(n, d) end

m.redraw = function()
  -- refresh link info on each redraw (cheap)
  status.bssid, status.freq = read_link()

  screen.clear()
  screen.level(15)
  screen.move(64, 10)
  screen.text_center("wifi 5 GHz lock")

  screen.level(state.force_5ghz and 15 or 4)
  screen.move(64, 24)
  screen.text_center(state.force_5ghz and "ON" or "OFF")

  screen.level(3)
  screen.move(0, 38)
  screen.text("conn:  " .. (status.active or "(none)"))
  screen.move(0, 46)
  screen.text("band:  " .. (status.band == "" and "default" or status.band))
  screen.move(0, 54)
  local freq_label = status.freq == "" and "" or
    (tonumber(status.freq) and tonumber(status.freq) > 5000 and " (5GHz)" or " (2.4GHz)")
  screen.text("bssid: " .. status.bssid .. freq_label)

  screen.level(8)
  screen.move(64, 62)
  screen.text_center("K2 back   K3 toggle")
  screen.update()
end

m.init = function()
  load_state()
  status.active = active_wifi_sta() or "(none)"
  if status.active ~= "(none)" then
    status.band = get_band(status.active)
  end
  status.bssid, status.freq = read_link()
end

m.deinit = function() end

mod.menu.register(MOD_NAME, m)

-- ------------------------------------------------------------
-- boot hook: reconcile NM connection state to match saved toggle
-- ------------------------------------------------------------

-- system_post_startup fires ~5s after matron init, often before NM has
-- finished bringing up wifi. Use clock to retry until an active wifi-sta
-- appears, or give up after ~30s. apply_state is idempotent.
mod.hook.register("system_post_startup", "wifi5ghz_reconcile", function()
  load_state()
  clock.run(function()
    for i = 1, 15 do
      if active_wifi_sta() then
        apply_state()
        return
      end
      clock.sleep(2)
    end
    print("wifi5ghz: gave up waiting for active wifi-sta (30s); NM profile already carries band=a so the fix is still in effect")
  end)
end)
