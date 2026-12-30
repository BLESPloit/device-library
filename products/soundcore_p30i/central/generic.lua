-- Generic Soundcore BLE vendor protocol (0187f5da / 020cf5da / 0205f5da / 021cf5da family)
-- Frame: 08ee000000 | cmd(2) | len(u16 LE) | body | sum8
-- Reply: 09ff0000 01 | cmd(2) | len(u16 LE) | body | sum8

local CHR_W = uuids.CHR_SOUNDCORE_CMD
local CHR_N = uuids.CHR_SOUNDCORE_EVT
local SERVICE_CANDIDATES = {
  uuids.SVC_SOUNDCORE_CTRL,
  uuids.SVC_SOUNDCORE_020C,
  uuids.SVC_SOUNDCORE_0205,
  uuids.SVC_SOUNDCORE_021C
}

local SVC = nil

local function pick_service()
  for _, svc in ipairs(SERVICE_CANDIDATES) do
    if svc and gatt_has_characteristic(svc, CHR_W) == true then
      return svc
    end
  end
  return SERVICE_CANDIDATES[1]
end

SVC = pick_service()

local function ensure_service()
  if not SVC or gatt_has_characteristic(SVC, CHR_W) ~= true then
    SVC = pick_service()
  end
  return SVC
end

local function u8(n)
  return string.format("%02x", math.floor(tonumber(n) or 0) % 256)
end

local function le16(n)
  n = math.floor(tonumber(n) or 0)
  return u8(n % 256) .. u8(math.floor(n / 256) % 256)
end

local function sum8(h)
  local s = 0
  for i = 1, #h, 2 do
    local b = tonumber(h:sub(i, i + 1), 16)
    if b then s = s + b end
  end
  return s % 256
end

local function frame(cmd, body)
  body = body or ""
  local total = 10 + (#body / 2)
  local pre = "08ee000000" .. cmd .. le16(total) .. body
  return pre .. u8(sum8(pre))
end

local function send_frame(cmd, body)
  if not ble_connected() then
    gfx_print_text("Not connected")
    return false
  end
  local svc = ensure_service()
  local f = frame(cmd, body)
  local ok, err = ble_write(svc, CHR_W, f, false)
  if not ok then
    ok, err = ble_write(svc, CHR_W, f, true)
  end
  if not ok then
    gfx_print_text("Write failed: " .. tostring(err))
  end
  return ok
end

local function find_frame(raw, want_cmd)
  if type(raw) ~= "string" then return nil end
  local h = raw:lower():gsub("%s+", "")
  local pos = 1
  while true do
    local s = h:find("09ff000001", pos, true)
    if not s then return nil end
    if ((s - 1) % 2) == 0 then
      local cmd = h:sub(s + 10, s + 13)
      local len_lo = tonumber(h:sub(s + 14, s + 15), 16)
      local len_hi = tonumber(h:sub(s + 16, s + 17), 16)
      local len = len_lo and len_hi and (len_lo + len_hi * 256) or nil
      if len and len >= 10 and (s - 1) / 2 + len <= #h / 2 then
        local f = h:sub(s, s + len * 2 - 1)
        if not want_cmd or cmd == want_cmd then
          return f, cmd
        end
      end
    end
    pos = s + 2
  end
end

local function body_of(f)
  local n = hex.len(f)
  if n < 11 then return "" end
  return hex.slice(f, 10, n - 10)
end

local function request(cmd, body, timeout)
  if not ble_connected() then return nil end
  local svc = ensure_service()
  ble_subscribe(svc, CHR_N)
  delay_ms(50)
  start_notify_wait(svc, CHR_N, 30)
  if not send_frame(cmd, body) then return nil end
  local raw = finish_notify_wait(svc, CHR_N, timeout or 1500)
  if not raw then return nil end
  local f = find_frame(raw, cmd) or find_frame(raw)
  return f, raw
end

local function ascii_from(b, start, len)
  return hex.to_ascii(hex.slice(b, start, len))
end

local function fmt_level(v)
  if not v or v == 0xFF then return "not present" end
  return tostring(v) .. " (model scale)"
end

local function spaced_hex(h)
  local parts = {}
  for i = 1, #h, 2 do parts[#parts + 1] = h:sub(i, i + 1) end
  return table.concat(parts, " ")
end

-- ---------- reads ----------

function read_state_raw()
  local f = request("0101", nil, 1500)
  if not f then gfx_print_text("State request timed out") return end
  local b = body_of(f)
  gfx_print_text(string.format("Raw state (%d bytes)\n%s", hex.len(b), spaced_hex(b)))
end

function get_battery()
  local f = request("0103", nil, 1000)
  if not f then gfx_print_text("Battery request timed out") return end
  local b = body_of(f)
  gfx_print_text(string.format(
    "Battery level\nLeft: %s\nRight: %s",
    fmt_level(bits.byte_at(b, 1)), fmt_level(bits.byte_at(b, 2))
  ))
end

function get_firmware()
  local f = request("0105", nil, 1000)
  if not f then gfx_print_text("Firmware request timed out") return end
  local b = body_of(f)
  local fw_l = ascii_from(b, 1, 5)
  local fw_r = ascii_from(b, 6, 5)
  local serial = ascii_from(b, 11, 16)
  gfx_print_text(string.format(
    "Firmware and serial\nLeft: %s\nRight: %s\nSerial: %s",
    fw_l ~= "" and fw_l or "n/a",
    fw_r ~= "" and fw_r or "n/a",
    serial ~= "" and serial or "n/a"
  ))
end

function get_tws()
  local f = request("0102", nil, 1000)
  if not f then gfx_print_text("TWS request timed out") return end
  local b = body_of(f)
  local left = bits.byte_at(b, 1) == 1 and "connected" or "not connected"
  local right = bits.byte_at(b, 2) == 1 and "connected" or "not connected"
  gfx_print_text("TWS status\nLeft: " .. left .. "\nRight: " .. right)
end

function on_connected()
  local svc = ensure_service()
  ble_subscribe(svc, CHR_N)
end

-- ---------- noise control (common 4-byte layout) ----------

function set_normal()
  send_frame("0681", "02000100")
  gfx_print_text("Noise mode: Normal")
end

function set_transparency()
  send_frame("0681", "01000100")
  gfx_print_text("Noise mode: Transparency")
end

function set_anc()
  send_frame("0681", "00010100")
  gfx_print_text("Noise mode: Noise cancelling")
end

local function cycle_text(mask)
  local parts = {}
  if bits.band(mask, 1) ~= 0 then parts[#parts + 1] = "ANC" end
  if bits.band(mask, 2) ~= 0 then parts[#parts + 1] = "Transparency" end
  if bits.band(mask, 4) ~= 0 then parts[#parts + 1] = "Normal" end
  if #parts == 0 then return "none" end
  return table.concat(parts, ", ")
end

function set_cycle(mask)
  local m = tonumber(mask) or 7
  send_frame("0682", u8(m))
  gfx_print_text("Noise-control cycle: " .. cycle_text(m))
end

function open_sound() push_menu("sound") end
function open_cycle() push_menu("cycle") end

-- ---------- equalizer (common 8-band layout, command 02 81) ----------

local EQ_BODIES = {
  [0]  = "00007878787878787878",
  [1]  = "0100a0828c8ca0a0a08c",
  [2]  = "0200a096827878787878",
  [3]  = "0300505a6e7878787878",
  [4]  = "040096966464788c96a0",
  [5]  = "05005a8ca0a0968c7864",
  [6]  = "06008c5a6e828c8c825a",
  [7]  = "07008c8296968c645046",
  [8]  = "0800968c648c828c9696",
  [9]  = "090064646e7878786464",
  [10] = "0a008c966e6e8c6e8c96",
  [11] = "0b008c8c6464788c96a0",
  [12] = "0c0078786464647896aa",
  [13] = "0d006e8ca09678648c82",
  [14] = "0e007896968ca0aa96a0",
  [15] = "0f006e829696826e645a",
  [16] = "1000b48c64648c9696a0",
  [17] = "1100968c6e6e8296a0aa",
  [18] = "1200a0968278645a5050",
  [19] = "13005a64828c8c82785a",
  [20] = "14006464646e828c8ca0",
  [21] = "1500787878645a50503c"
}

local EQ_NAMES = {
  [0] = "Soundcore Signature", [1] = "Acoustic", [2] = "Bass Booster", [3] = "Bass Reducer",
  [4] = "Classical", [5] = "Podcast", [6] = "Dance", [7] = "Deep", [8] = "Electronic",
  [9] = "Flat", [10] = "Hip Hop", [11] = "Jazz", [12] = "Latin", [13] = "Lounge",
  [14] = "Piano", [15] = "Pop", [16] = "R&B", [17] = "Rock", [18] = "Small Speakers",
  [19] = "Spoken Word", [20] = "Treble Booster", [21] = "Treble Reducer"
}

function set_eq(id)
  local pid = tonumber(id) or 0
  local body = EQ_BODIES[pid] or EQ_BODIES[0]
  send_frame("0281", body)
  gfx_print_text("Equalizer preset: " .. (EQ_NAMES[pid] or tostring(pid)))
end

function custom_eq(spec)
  local vals = {}
  local n = 0
  for tok in tostring(spec or ""):gmatch("[^,%s]+") do
    local v = tonumber(tok)
    if v then
      n = n + 1
      if n <= 8 then
        v = math.floor(v * 10 + 0.5)
        if v < -120 then v = -120 end
        if v > 134 then v = 134 end
        vals[n] = v
      end
    end
  end
  if n ~= 8 then
    gfx_print_text("Need 8 comma-separated values")
    return
  end
  local body = le16(0xFEFE)
  for i = 1, 8 do body = body .. u8(vals[i] + 120) end
  send_frame("0281", body)
  gfx_print_text("Equalizer: custom 8-band curve sent")
end

function open_eq() push_menu("eq") end

-- ---------- touch controls ----------

local BUTTON_IDS = { single = 2, double = 0, triple = 5, long = 1 }
local ACTION_IDS = {
  volume_up = 0,
  volume_down = 1,
  previous_song = 2,
  next_song = 3,
  ambient_sound_mode = 4,
  voice_assistant = 5,
  play_pause = 6,
  gaming_mode = 9
}

function set_touch(side, press, action)
  local s = 0
  if tostring(side or ""):upper() == "R" then s = 1 end
  local bid = BUTTON_IDS[tostring(press or ""):lower()]
  local akey = tostring(action or ""):lower()
  local aid = nil
  if akey == "off" then
    aid = -1
  else
    aid = ACTION_IDS[akey]
  end
  if not bid or not aid then
    gfx_print_text("Invalid side/press/action")
    return
  end
  local ab = 0xFF
  if aid >= 0 then ab = 0xF0 + aid end
  send_frame("0481", u8(s) .. u8(bid) .. u8(ab))
  gfx_print_text(string.format(
    "Touch action set\nSide: %s\nPress: %s\nAction: %s",
    s == 0 and "Left" or "Right", tostring(press), tostring(action)
  ))
end

function reset_touch()
  send_frame("0482")
  gfx_print_text("Touch defaults restored")
end

function touch_tone_on()
  send_frame("0183", "01")
  gfx_print_text("Touch tone: On")
end

function touch_tone_off()
  send_frame("0183", "00")
  gfx_print_text("Touch tone: Off")
end

function touch_lock_on()
  send_frame("0486", "01")
  gfx_print_text("Touch lock: On")
end

function touch_lock_off()
  send_frame("0486", "00")
  gfx_print_text("Touch lock: Off")
end

function open_touch() push_menu("touch") end

-- ---------- switches ----------

local function flag_on(cmd)
  send_frame(cmd, "01")
end

local function flag_off(cmd)
  send_frame(cmd, "00")
end

function autoplay_on() flag_on("0181"); gfx_print_text("Auto play/pause: On") end
function autoplay_off() flag_off("0181"); gfx_print_text("Auto play/pause: Off") end
function gaming_on() flag_on("0187"); gfx_print_text("Gaming mode: On") end
function gaming_off() flag_off("0187"); gfx_print_text("Gaming mode: Off") end
function surround_on() flag_on("0286"); gfx_print_text("Surround sound: On") end
function surround_off() flag_off("0286"); gfx_print_text("Surround sound: Off") end
function lowbatt_on() flag_on("1082"); gfx_print_text("Low-battery prompt: On") end
function lowbatt_off() flag_off("1082"); gfx_print_text("Low-battery prompt: Off") end
function ldac_on() flag_on("01ff"); gfx_print_text("LDAC: On") end
function ldac_off() flag_off("01ff"); gfx_print_text("LDAC: Off") end
function voiceprompt_on() flag_on("0190"); gfx_print_text("Chinese voice prompt: On") end
function voiceprompt_off() flag_off("0190"); gfx_print_text("Chinese voice prompt: Off") end
function leakcomp_on() flag_on("1086"); gfx_print_text("Sound leak compensation: On") end
function leakcomp_off() flag_off("1086"); gfx_print_text("Sound leak compensation: Off") end
function wearingtone_on() flag_on("018c"); gfx_print_text("Wearing tone: On") end
function wearingtone_off() flag_off("018c"); gfx_print_text("Wearing tone: Off") end

function ldac_read()
  local f = request("017f", nil, 1000)
  if not f then gfx_print_text("LDAC request timed out") return end
  local b = body_of(f)
  gfx_print_text("LDAC state: " .. (bits.byte_at(b, 1) == 1 and "On" or "Off"))
end

function voiceprompt_read()
  local f = request("0110", nil, 1000)
  if not f then gfx_print_text("Voice prompt request timed out") return end
  local b = body_of(f)
  gfx_print_text("Chinese voice prompt: " .. (bits.byte_at(b, 1) == 1 and "On" or "Off"))
end

function volume_limit(enabled, db)
  local e = tonumber(enabled) or 0
  local d = tonumber(db) or 85
  if e ~= 0 and e ~= 1 then gfx_print_text("Enabled must be 0 or 1") return end
  if d < 75 then d = 75 end
  if d > 100 then d = 100 end
  d = math.floor(d / 5) * 5
  send_frame("2082", u8(e) .. u8(d))
  gfx_print_text(string.format("High-volume limit: %s at %d dB", e == 1 and "On" or "Off", d))
end

function power_off()
  send_frame("0185")
  gfx_print_text("Power off request sent")
end

local AUTO_OFF_MINUTES = { [0] = 10, [1] = 20, [2] = 30, [3] = 60 }

function auto_off(idx)
  local i = tonumber(idx) or 0
  if i < 0 then i = 0 end
  if i > 3 then i = 3 end
  send_frame("0186", u8(1) .. u8(i))
  gfx_print_text("Auto power off: " .. tostring(AUTO_OFF_MINUTES[i]) .. " minutes")
end

function auto_off_off()
  send_frame("0186", "0000")
  gfx_print_text("Auto power off: Disabled")
end

function open_device() push_menu("device") end
function open_auto_off() push_menu("auto_off") end

-- ---------- dual connection ----------

local function mac_bytes(m)
  local h = tostring(m or ""):gsub("[^0-9a-fA-F]", ""):lower()
  if #h ~= 12 then return nil end
  return h
end

function mp_on()
  send_frame("0b84", "01")
  gfx_print_text("Dual connection: On")
end

function mp_off()
  send_frame("0b84", "00")
  gfx_print_text("Dual connection: Off")
end

local function parse_device_list(b)
  local devices = {}
  local n = hex.len(b)
  local i = 1
  while i + 39 <= n do
    if bits.byte_at(b, i) == 0x28 then
      local connected = bits.byte_at(b, i + 1) == 1
      local mac = mac.from_reversed(hex.slice(b, i + 2, 6))
      local name = hex.to_ascii(hex.slice(b, i + 8, 32)):gsub("%z+", ""):gsub("%s+$", "")
      devices[#devices + 1] = {
        name = name ~= "" and name or "(unknown device)",
        mac = mac,
        connected = connected
      }
      i = i + 40
    else
      i = i + 1
    end
  end
  return devices
end

function mp_list()
  local f, raw = request("0b01", nil, 1500)
  if not raw then gfx_print_text("Device list request timed out") return end
  local f2 = find_frame(raw, "0b01")
  local b = f2 and body_of(f2) or body_of(f or "")
  local devices = parse_device_list(b)
  if #devices == 0 then
    gfx_print_text("Dual connection devices\nNo paired devices reported")
    return
  end
  local lines = { "Dual connection devices" }
  for _, d in ipairs(devices) do
    lines[#lines + 1] = string.format("%s\n  %s  (%s)", d.name, d.mac, d.connected and "connected" or "paired")
  end
  gfx_print_text(table.concat(lines, "\n"))
end

function mp_disconnect(mac)
  local m = mac_bytes(mac)
  if not m then gfx_print_text("Invalid MAC address") return end
  send_frame("0b81", m)
  gfx_print_text("Disconnect request sent to " .. mac.format(m))
end

function mp_connect(mac)
  local m = mac_bytes(mac)
  if not m then gfx_print_text("Invalid MAC address") return end
  send_frame("0b82", m)
  gfx_print_text("Connect request sent to " .. mac.format(m))
end

function mp_forget(mac)
  local m = mac_bytes(mac)
  if not m then gfx_print_text("Invalid MAC address") return end
  send_frame("0b83", m)
  gfx_print_text("Forget request sent for " .. mac.format(m))
end

function open_mp() push_menu("mp") end

-- ---------- diagnostics ----------

function usage_stats_clear()
  send_frame("0581")
  gfx_print_text("Usage statistics cleared")
end

function open_diag() push_menu("diagnostics") end
