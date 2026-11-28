--[[
  ProTracker and friends (.mod): 31-sample modules with a 4-byte signature at
  1080 (M.K., FLT4, 8CHN, 10CH...), and the older 15-sample Soundtracker layout
  with no signature. Samples are signed 8-bit; lengths and loops count words.
]]

local bytes = require "src.core.bytes"
local names = require "src.core.names"
local pcm = require "src.core.pcm"
local pitch = require "src.core.pitch"

local u8, u16be = bytes.u8, bytes.u16be

local M = {
  id = "mod",
  name = "ProTracker (MOD)",
  extensions = { "mod" },
}

local FIXED = {
  ["M.K."] = 4,
  ["M!K!"] = 4,
  ["M&K!"] = 4,
  ["N.T."] = 4,
  ["FLT4"] = 4,
  ["FLT8"] = 8,
  ["CD81"] = 8,
  ["OKTA"] = 8,
  ["OCTA"] = 8,
}

---Channel count from the signature at 1080, or nil when it is not a 31-sample MOD.
---@param sig string
---@return integer|nil
local function channels_of(sig)
  if FIXED[sig] then
    return FIXED[sig]
  end
  local n = sig:match "^(%d)CHN$"
  if n then
    return tonumber(n)
  end
  n = sig:match "^(%d%d)C[HN]$"
  if n then
    return tonumber(n)
  end
  n = sig:match "^TDZ(%d)$"
  if n then
    return tonumber(n)
  end
  return nil
end

---A plausible 15-sample Soundtracker header: printable names, sane values.
---@param data string
---@return boolean
local function looks_like_soundtracker(data)
  if #data < 600 then
    return false
  end
  local song_len = u8(data, 470)
  if song_len == 0 or song_len > 128 then
    return false
  end
  for i = 0, 14 do
    local p = 20 + i * 30
    if u8(data, p + 25) > 64 then -- volume
      return false
    end
  end
  for i = 0, 127 do
    if u8(data, 472 + i) > 63 then
      return false
    end
  end
  return true
end

function M.detect(head, ext)
  if #head >= 1084 and channels_of(head:sub(1081, 1084)) then
    return true
  end
  return ext == "mod" and looks_like_soundtracker(head)
end

function M.read(src, ctx)
  local data = bytes.all(src)
  local channels = #data >= 1084 and channels_of(data:sub(1081, 1084))
  local num_samples, orders_at, header_len
  if channels then
    num_samples, orders_at, header_len = 31, 952, 1084
  else
    channels, num_samples, orders_at, header_len = 4, 15, 472, 600
  end
  local patterns = 0
  for i = 0, 127 do
    patterns = math.max(patterns, u8(data, orders_at + i) + 1)
  end
  local pos = header_len + patterns * 64 * channels * 4

  local instruments = {}
  for i = 1, num_samples do
    local h = 20 + (i - 1) * 30
    local length = u16be(data, h + 22) * 2
    local finetune = u8(data, h + 24) % 16
    if finetune >= 8 then
      finetune = finetune - 16
    end
    local volume = math.min(u8(data, h + 25), 64)
    local loop_start = u16be(data, h + 26) * 2
    local loop_len = u16be(data, h + 28) * 2
    if num_samples == 15 then
      loop_start = loop_start / 2 -- Soundtracker stores loop start in bytes
    end
    local offset = pos
    pos = pos + length
    if length > 2 then
      local available = math.max(0, math.min(length, #data - offset))
      if available < length then
        ctx.warn(("sample %d truncated (%d of %d bytes)"):format(i, available, length))
      end
      if available > 0 then
        local loop
        if loop_len > 2 and loop_start < available then
          loop = {
            mode = "forward",
            start = loop_start,
            finish = math.min(loop_start + loop_len, available),
          }
        end
        local name = names.display(bytes.text(data, h, 22))
        local display = name ~= "" and name or ("Sample " .. i)
        instruments[#instruments + 1] = {
          index = i,
          name = display,
          samples = {
            {
              index = 1,
              name = display,
              kind = "pcm",
              frames = available,
              rate = pitch.mod_rate(finetune),
              channels = 1,
              bits = 8,
              loop = loop,
              base_note = pitch.RENOISE_C4,
              volume = volume / 64,
              decode = function()
                return pcm.from_s8(data:sub(offset + 1, offset + available))
              end,
            },
          },
        }
      end
    end
  end
  return {
    title = names.display(bytes.text(data, 0, 20)),
    instruments = instruments,
  }
end

return M
