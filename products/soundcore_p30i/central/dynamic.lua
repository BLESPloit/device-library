-- soundcore P30i / R50i NC (A3959) central script
-- Vendor GATT: service 0187f5da-…, command 0x7777, events 0x8888.
-- Host frame: 08ee000000 | cmd(2) | len(u16 LE) | body | sum8
-- Device frame: 09ff0000 01 | cmd(2) | len(u16 LE) | body | sum8

local SVC = uuids.SVC_SOUNDCORE_CTRL
local CHR_W = uuids.CHR_SOUNDCORE_CMD
local CHR_N = uuids.CHR_SOUNDCORE_EVT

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
  local f = frame(cmd, body)
  -- The Soundcore firmware answers commands written as Write Request; a Write Command
  -- is accepted by the stack but may not trigger a state notification on 0x8888.
  local ok, err = ble_write(SVC, CHR_W, f, false)
  if not ok then
    ok, err = ble_write(SVC, CHR_W, f, true)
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
  ble_subscribe(SVC, CHR_N)
  delay_ms(50)
  start_notify_wait(SVC, CHR_N, 30)
  if not send_frame(cmd, body) then return nil end
  local raw = finish_notify_wait(SVC, CHR_N, timeout or 1500)
  if not raw then return nil end
  local f = find_frame(raw, cmd) or find_frame(raw)
  return f, raw
end

-- ---------- state ----------

local last_state = nil

local function ascii_from(b, start, len)
  return hex.to_ascii(hex.slice(b, start, len))
end

local function parse_state(f)
  if not f then return nil end
  local b = body_of(f)
  if hex.len(b) < 80 then return nil end
  local info = {}
  info.bat_l = bits.byte_at(b, 3)
  info.bat_r = bits.byte_at(b, 4)
  info.charge_l = bits.byte_at(b, 5)
  info.charge_r = bits.byte_at(b, 6)
  info.fw_l = ascii_from(b, 7, 5)
  info.fw_r = ascii_from(b, 12, 5)
  info.serial = ascii_from(b, 17, 16)
  info.eq_preset = bits.le16(b, 33)
  info.raw = b
  return info
end

-- P30i reports battery as 0..10 steps; 0xFF means the earbud is not present.
local function fmt_bat(v)
  if not v or v == 0xFF or v == nil then return "not present" end
  if v > 10 then v = 10 end
  return tostring(v * 10) .. "%"
end

local function fmt_fw(v)
  if not v or v == "" then return "n/a" end
  return v
end

local function refresh_state(show)
  local f = request("0101", nil, 1500)
  local info = parse_state(f)
  if not info then
    if show then gfx_print_text("State request timed out") end
    return nil
  end
  last_state = info
  if show then
    gfx_print_text(string.format(
      "soundcore P30i state\nBattery: left %s, right %s\nFirmware: left %s, right %s\nSerial: %s",
      fmt_bat(info.bat_l), fmt_bat(info.bat_r), fmt_fw(info.fw_l), fmt_fw(info.fw_r), info.serial
    ))
  end
  return info
end

function read_state()
  refresh_state(true)
end

function get_battery()
  local f = request("0103", nil, 1000)
  if not f then gfx_print_text("Battery request timed out") return end
  local b = body_of(f)
  gfx_print_text(string.format(
    "Battery level\nLeft: %s\nRight: %s",
    fmt_bat(bits.byte_at(b, 1)), fmt_bat(bits.byte_at(b, 2))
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
    fmt_fw(fw_l), fmt_fw(fw_r), serial ~= "" and serial or "n/a"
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
  ble_subscribe(SVC, CHR_N)
  refresh_state(false)
end

-- ---------- noise control ----------

local function sound_body(ambient, manual, adaptive, ncmode, wind, sens, scene)
  return u8(ambient)
    .. u8(bits.bor(bits.lshift(manual or 5, 4), adaptive or 5))
    .. u8(ambient)
    .. u8(ncmode)
    .. u8(wind or 0)
    .. u8(sens or 255)
    .. u8(scene or 1)
end

local SCENE_NAMES = { "Transport", "Outdoor", "Indoor" }

local function cycle_text(mask)
  local parts = {}
  if bits.band(mask, 1) ~= 0 then parts[#parts + 1] = "ANC" end
  if bits.band(mask, 2) ~= 0 then parts[#parts + 1] = "Transparency" end
  if bits.band(mask, 4) ~= 0 then parts[#parts + 1] = "Normal" end
  if #parts == 0 then return "none" end
  return table.concat(parts, ", ")
end

function set_normal()
  send_frame("0681", sound_body(2, 5, 5, 0, 0, 255, 1))
  gfx_print_text("Noise mode: Normal")
end

function set_transparency()
  send_frame("0681", sound_body(1, 5, 5, 0, 0, 255, 1))
  gfx_print_text("Noise mode: Transparency")
end

function set_anc_adaptive()
  send_frame("0681", sound_body(0, 5, 5, 1, 1, 255, 1))
  gfx_print_text("Noise mode: ANC Adaptive")
end

function set_anc_manual(level)
  local n = tonumber(level) or 3
  if n < 1 then n = 1 end
  if n > 5 then n = 5 end
  send_frame("0681", sound_body(0, n, 5, 0, 1, 255, 1))
  gfx_print_text("Noise mode: ANC Manual (" .. tostring(n) .. "/5)")
end

function set_anc_scene(scene)
  local s = tonumber(scene) or 1
  if s < 0 then s = 0 end
  if s > 2 then s = 2 end
  send_frame("0681", sound_body(0, 5, 5, 2, 1, 255, s))
  gfx_print_text("Noise mode: ANC Multi-scene (" .. SCENE_NAMES[s + 1] .. ")")
end

function set_cycle(mask)
  local m = tonumber(mask) or 7
  send_frame("0682", u8(m))
  gfx_print_text("Noise-control cycle: " .. cycle_text(m))
end

function open_sound() push_menu("sound") end
function open_cycle() push_menu("cycle") end

-- ---------- equalizer ----------

local EQ_BODIES = {
  [0]  = "00007878787878787878780078787878787878787800",
  [1]  = "0100a0828c8ca0a0a08c78007d767b787c7a7c797800",
  [2]  = "0200a09682787878787878007b7a7878787878787800",
  [3]  = "0300505a6e7878787878780075767878787878787800",
  [4]  = "040096966464788c96a078007a7c7477787a797d7800",
  [5]  = "05005a8ca0a0968c78647800747b7a7b797a78757800",
  [6]  = "06008c5a6e828c8c825a78007c7378787a797b737800",
  [7]  = "07008c8296968c64504678007a777b797b7676737800",
  [8]  = "0800968c648c828c969678007a7b737d777a7a7b7800",
  [9]  = "090064646e7878786464780076777778787976767800",
  [10] = "0a008c966e6e8c6e8c967800797c76767d747b7b7800",
  [11] = "0b008c8c6464788c96a07800797b7577787a797d7800",
  [12] = "0c0078786464647896aa78007879767776787a7e7800",
  [13] = "0d006e8ca09678648c827800767a7b7a78747c787800",
  [14] = "0e007896968ca0aa96a07800777b7a787b7c787d7800",
  [15] = "0f006e829696826e645a780077797a7a797777757800",
  [16] = "1000b48c64648c9696a078007e7976757b7a797d7800",
  [17] = "1100968c6e6e8296a0aa78007a7a7677797a7a7e7800",
  [18] = "1200a0968278645a505078007b7a7879767675747800",
  [19] = "13005a64828c8c82785a780076767a797a7879747800",
  [20] = "14006464646e828c8ca0780076777777797a787d7800",
  [21] = "1500787878645a50503c780078787976777577717800"
}

local DRC_S = 0.85
local DRC_L = 0.95
local DRC = {
  { 1.26, -0.71 * DRC_S, 0.177, -0.0494, 0.0345, -0.0197, 0.0075, -0.00217 },
  { -0.71 * DRC_S, 1.73 * DRC_L, 0.0, 0.204, -0.068, 0.045, -0.0235, 0.0075 },
  { 0.177, -0.81 * DRC_S, 1.73 * DRC_L, -0.81 * DRC_S, 0.208, -0.07, 0.045, -0.0197 },
  { -0.0494, 0.204, 0.0, 1.73 * DRC_L, -0.82 * DRC_S, 0.208, -0.068, 0.0345 },
  { 0.0345, -0.068, 0.208, -0.82 * DRC_S, 1.73 * DRC_L, 0.0, 0.204, -0.0494 },
  { -0.0197, 0.045, -0.07, 0.208, -0.81 * DRC_S, 1.73 * DRC_L, -0.81 * DRC_S, 0.177 },
  { 0.0075, -0.0235, 0.045, -0.068, 0.204, 0.0, 1.83 * DRC_L, -0.71 * DRC_S },
  { -0.00217, 0.0075, -0.0197, 0.0345, -0.0494, 0.177, -0.71 * DRC_S, 1.5 }
}

local function round(x)
  return math.floor(x + 0.5)
end

local function drc10(vals)
  local adj = {}
  for i = 1, 10 do adj[i] = (vals[i] or 0) / 10.0 end
  local lows = adj[3] * 0.81 * DRC_S
  local highs = adj[6] * 0.81 * DRC_S
  local out = {}
  for bi = 1, 8 do
    local acc = 0
    for idx = 1, 8 do
      if (bi == 2 or bi == 4) and idx == 3 then
        acc = acc - lows
      elseif (bi == 5 or bi == 7) and idx == 6 then
        acc = acc - highs
      else
        acc = acc + adj[idx] * DRC[bi][idx]
      end
    end
    out[bi] = round(acc)
  end
  out[9] = 0
  out[10] = -120
  return out
end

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
  send_frame("0283", body)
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
        v = round(v * 10)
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
  vals[9] = 0
  vals[10] = -120
  local body = le16(0xFEFE)
  for i = 1, 10 do body = body .. u8(vals[i] + 120) end
  local d = drc10(vals)
  for i = 1, 10 do body = body .. u8(d[i] + 120) end
  send_frame("0283", body)
  gfx_print_text("Equalizer: custom 8-band curve sent")
end

function open_eq() push_menu("eq") end

-- ---------- touch ----------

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

function disable_touch_all()
  for s = 0, 1 do
    for _, bid in ipairs({ 2, 0, 5, 1 }) do
      send_frame("0481", u8(s) .. u8(bid) .. "ff")
    end
  end
  gfx_print_text("All touch actions disabled")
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

function open_touch() push_menu("touch") end

-- ---------- device toggles ----------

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
      local mac_raw = hex.slice(b, i + 2, 6)
      local mac = mac.from_reversed(mac_raw)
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

-- ---------- find device ----------

function find_start()
  send_frame("1089", "010100")
  gfx_print_text("Find earbuds: beeping started")
end

function find_left()
  send_frame("1089", "010000")
  gfx_print_text("Find earbuds: left beep started")
end

function find_right()
  send_frame("1089", "000100")
  gfx_print_text("Find earbuds: right beep started")
end

function find_stop()
  send_frame("1089", "000000")
  gfx_print_text("Find earbuds: beeping stopped")
end

function open_find() push_menu("find") end

-- ---------- diagnostics ----------

local function fit_result(v)
  if v == 1 then return "good seal" end
  if v == 2 then return "poor seal" end
  return "unknown (" .. tostring(v) .. ")"
end

function fit_test()
  local f = request("0901", "0a", 4000)
  if not f then
    gfx_print_text("Ear fit test: no result")
    return
  end
  local b = body_of(f)
  gfx_print_text(string.format(
    "Ear fit test\nLeft: %s\nRight: %s",
    fit_result(bits.byte_at(b, 1)), fit_result(bits.byte_at(b, 2))
  ))
end

function usage_stats_clear()
  send_frame("0581")
  gfx_print_text("Usage statistics cleared")
end

function open_diag() push_menu("diagnostics") end
