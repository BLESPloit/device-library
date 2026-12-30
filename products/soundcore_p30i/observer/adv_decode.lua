local P30I_ID = "soundcore_p30i_adv"
local GENERIC_ID = "soundcore_generic_adv"
local SOUNDCORE_SERVICES = {
  "0187f5da00001000800000805f9b34fb",
  "020cf5da00001000800000805f9b34fb",
  "0205f5da00001000800000805f9b34fb",
  "021cf5da00001000800000805f9b34fb"
}

local function has_soundcore_service(input)
  for _, uuid in ipairs(SOUNDCORE_SERVICES) do
    if adv.has_uuid(input, uuid) then
      return true
    end
  end
  return false
end

function parse(input)
  local raw_name = input.device_name or ""
  local name = raw_name:lower()
  local is_p30i = name:find("p30i", 1, true) or name:find("r50i", 1, true)
  local is_soundcore = name:find("soundcore", 1, true)
  local service_match = has_soundcore_service(input)

  if not is_soundcore and not is_p30i and not service_match then
    return {}, {}
  end

  if is_p30i then
    local display = "soundcore P30i / R50i NC"
    if name:find("r50i", 1, true) then
      display = "soundcore R50i NC"
    else
      display = "soundcore P30i"
    end
    return {
      {
        id = P30I_ID,
        display_name = display,
        attributes = {
          protocol = "soundcore_p30i",
          model = "A3959",
          family = "soundcore"
        }
      }
    }, {
      device_type = "AUDIO",
      custom_icon = "assets/icon.svg",
      display_name = display,
      display_info = "Soundcore vendor GATT control"
    }
  end

  local display = raw_name ~= "" and raw_name or "Soundcore device"
  return {
    {
      id = GENERIC_ID,
      display_name = display,
      attributes = {
        protocol = "soundcore_generic",
        model = "unknown",
        family = "soundcore"
      }
    }
  }, {
    device_type = "AUDIO",
    custom_icon = "assets/icon.svg",
    display_name = display,
    display_info = "Soundcore device (model not recognized)"
  }
end
