--[[
  16-bit PCM WAV writer with metadata. Pure Lua.

  Chunks, in order: fmt, data, smpl (root note + loop, read by samplers and
  DAWs), LIST/INFO (title, album, artist, comment: Sononym makes these
  searchable).
]]

local bytes = require "src.core.bytes"
local le16, le32 = bytes.le16, bytes.le32

local M = {}

---@class WavLoop
---@field mode "forward"|"pingpong"|"backward"
---@field start integer first frame, 0-based
---@field finish integer one past the last frame

---@class WavSpec
---@field rate integer
---@field channels integer
---@field pcm string s16le, interleaved
---@field info { [1]: string, [2]: string }[]? ordered INFO tags, e.g. {"INAM", "kick"}
---@field root_note integer? MIDI unity note for the smpl chunk
---@field loop WavLoop?

local LOOP_TYPE = { forward = 0, pingpong = 1, backward = 2 }

---@param id string
---@param body string
---@return string
local function chunk(id, body)
  local pad = (#body % 2 == 1) and "\0" or ""
  return id .. le32(#body) .. body .. pad
end

---@param spec WavSpec
---@return string
local function smpl(spec)
  local loop = spec.loop
  local loops = (loop and loop.finish > loop.start) and 1 or 0
  local body = le32(0) -- manufacturer
    .. le32(0) -- product
    .. le32(math.floor(1e9 / spec.rate + 0.5)) -- sample period (ns)
    .. le32(spec.root_note or 60)
    .. le32(0) -- pitch fraction
    .. le32(0) -- SMPTE format
    .. le32(0) -- SMPTE offset
    .. le32(loops)
    .. le32(0) -- sampler data
  if loops == 1 then
    ---@cast loop WavLoop
    body = body
      .. le32(0) -- cue point id
      .. le32(LOOP_TYPE[loop.mode] or 0)
      .. le32(loop.start)
      .. le32(loop.finish - 1) -- inclusive end
      .. le32(0) -- fraction
      .. le32(0) -- play count (0 = infinite)
  end
  return chunk("smpl", body)
end

---@param tags { [1]: string, [2]: string }[]
---@return string
local function info(tags)
  local parts = {}
  for _, tag in ipairs(tags) do
    local id, text = tag[1], tag[2]
    if text and text ~= "" then
      assert(#id == 4, "INFO ids are four characters")
      parts[#parts + 1] = chunk(id, text .. "\0")
    end
  end
  if #parts == 0 then
    return ""
  end
  return chunk("LIST", "INFO" .. table.concat(parts))
end

---Build a complete WAV file.
---@param spec WavSpec
---@return string
function M.encode(spec)
  local channels = spec.channels or 1
  local block = channels * 2
  local fmt = le16(1) -- PCM
    .. le16(channels)
    .. le32(spec.rate)
    .. le32(spec.rate * block)
    .. le16(block)
    .. le16(16)
  local pcm = spec.pcm
  pcm = pcm:sub(1, #pcm - #pcm % block)
  local body = "WAVE"
    .. chunk("fmt ", fmt)
    .. chunk("data", pcm)
    .. ((spec.root_note or spec.loop) and smpl(spec) or "")
    .. info(spec.info or {})
  return "RIFF" .. le32(#body) .. body
end

return M
