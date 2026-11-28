--[[
  Renoise 1.x songs (.rns, RNS015..RNS018). No public spec exists; this layout
  was worked out from real files and checked byte for byte against Renoise's
  own importer (the dev-only oracle in tests/oracle.lua).

  * The file is a series of chunks: ">>> Chunk Start <<<\0" Name "\0" ... body
    ... ">>>  Chunk End  <<<\0". Samples need "Instruments" and "SampleData".
  * Instruments body: 12-byte header, then one record per instrument:
      ["Instrument01\0"  (RNS017+ only)]
      u32 name length (with NUL), name
      120-byte note -> sample-slot map, u32, 16 slot-used flags
      one sample record per used slot: u32 name length, name, then
        RNS017+: u8 ?, u32 ?, f32 volume, f32 panning, u32 frames, u8 channels,
                 s8 finetune, u8 base note, u8 ?, u16 beat-sync lines,
                 u8 loop mode, u32 loop start, u32 loop end, f32 ?   (36 bytes)
        RNS015/16: the same without panning                      (32 bytes)
      then 2 bytes, or plugin data for VST instruments (ignored).
  * SampleData: every sample in record order, 16-bit delta-coded per channel,
    stereo stored planar (all left, then all right). Always 44.1 kHz.
  * The parsed sample sizes must add up to the SampleData size exactly;
    anything else means a layout TrackSift does not know, and nothing is read.
]]

local bytes = require "src.core.bytes"
local names = require "src.core.names"
local pcm = require "src.core.pcm"

local u8, s8, u32 = bytes.u8, bytes.s8, bytes.u32

local M = {
  id = "rns",
  name = "Renoise 1.x (RNS)",
  extensions = { "rns" },
}

local START = ">>> Chunk Start <<<\0"
local END = ">>>  Chunk End  <<<\0"
local TAG = "Instrument01\0"
local RATE = 44100
local LOOP = { [1] = "forward", [2] = "backward", [3] = "pingpong" }

function M.detect(head, _)
  return head:match "^RNS0%d%d" ~= nil
end

---@param data string
---@return table<string, { from: integer, to: integer }> chunk bodies by name (0-based, exclusive end)
local function chunks(data)
  local out = {}
  local pos = 1
  while true do
    local s = data:find(START, pos, true)
    if not s then
      break
    end
    local name_from = s + #START
    local name_to = data:find("\0", name_from, true)
    if not name_to then
      break
    end
    local name = data:sub(name_from, name_to - 1):match "^(%S+)"
    local e = data:find(END, name_to + 1, true)
    local body_to = e and e - 1 or #data
    if name then
      out[name] = { from = name_to, to = body_to } -- 0-based start = name_to (1-based index after NUL)
    end
    if not e then
      break
    end
    pos = e + #END
  end
  return out
end

---IEEE 754 single precision, little-endian, at 0-based `at`.
---@param s string
---@param at integer
---@return number
local function f32(s, at)
  local b0, b1, b2, b3 = s:byte(at + 1, at + 4)
  if not b3 then
    return 0
  end
  local sign = b3 >= 128 and -1 or 1
  local exp = (b3 % 128) * 2 + math.floor(b2 / 128)
  local mant = (b2 % 128) * 65536 + b1 * 256 + b0
  if exp == 0 then
    return 0
  end
  return sign * (1 + mant / 8388608) * 2 ^ (exp - 127)
end

---@class RnsSampleHeader
---@field inst integer
---@field slot integer
---@field iname string
---@field name string
---@field frames integer
---@field channels integer
---@field finetune integer
---@field base_note integer
---@field volume number
---@field panning number?
---@field loop TrackSiftLoop?

---Parse one sample record at 0-based `p`; returns the header and the next offset.
---@param body string
---@param p integer
---@param tagged boolean
---@return table|nil, integer
local function sample_record(body, p, tagged)
  local nl = u32(body, p)
  if nl == 0 or nl > 512 or p + 4 + nl > #body then
    return nil, p
  end
  local name = names.display(bytes.text(body, p + 4, nl))
  local f = p + 4 + nl
  local off = tagged and 4 or 0 -- RNS017+ adds the panning float
  local rec_len = tagged and 36 or 32
  if f + rec_len > #body then
    return nil, p
  end
  local volume = f32(body, f + 5)
  local panning = tagged and f32(body, f + 9) or nil
  local frames = u32(body, f + 9 + off)
  local channels = u8(body, f + 13 + off)
  local finetune = s8(body, f + 14 + off)
  local base_note = u8(body, f + 15 + off)
  local loop_mode = LOOP[u8(body, f + 19 + off)]
  local loop_start = u32(body, f + 20 + off)
  local loop_end = u32(body, f + 24 + off)
  if channels < 1 or channels > 2 then
    return nil, p
  end
  local loop
  if loop_mode and loop_end > loop_start and loop_start < frames then
    loop = { mode = loop_mode, start = loop_start, finish = math.min(loop_end, frames) }
  end
  return {
    name = name,
    frames = frames,
    channels = channels,
    finetune = finetune,
    base_note = math.min(119, base_note),
    volume = volume,
    panning = panning,
    loop = loop,
  },
    f + rec_len
end

---Parse one instrument record at 0-based `p`.
---@param body string
---@param p integer
---@param tagged boolean
---@return { name: string, samples: table[] }|nil, integer next offset (when known)
local function instrument_record(body, p, tagged)
  if tagged then
    if body:sub(p + 1, p + #TAG) ~= TAG then
      return nil, p
    end
    p = p + #TAG
  end
  local nl = u32(body, p)
  if nl == 0 or nl > 512 or p + 4 + nl + 140 > #body then
    return nil, p
  end
  local name = names.display(bytes.text(body, p + 4, nl))
  p = p + 4 + nl
  local flags_at = p + 124
  p = p + 140
  local samples = {}
  for slot = 0, 15 do
    if u8(body, flags_at + slot) ~= 0 then
      local s, next_p = sample_record(body, p, tagged)
      if not s then
        return nil, p
      end
      s.slot = slot + 1
      samples[#samples + 1] = s
      p = next_p
    end
  end
  return { name = name, samples = samples }, p + 2
end

function M.read(src, ctx)
  local data = bytes.all(src)
  local list = chunks(data)
  local ins, sd = list.Instruments, list.SampleData
  if not (ins and sd) then
    error("no instruments or sample data in this RNS file", 0)
  end
  local body = data:sub(ins.from + 1, ins.to)
  local tagged = body:sub(13, 12 + #TAG) == TAG
  local records = {}
  if tagged then
    -- Records start at every tag; VST instruments carry plugin data after their samples.
    local pos = 13
    while true do
      local s = body:find(TAG, pos, true)
      if not s then
        break
      end
      local rec = instrument_record(body, s - 1, true)
      records[#records + 1] = rec or { name = "", samples = {} }
      pos = s + #TAG
    end
  else
    local p = 12
    while p < #body and #records < 256 do
      local rec, next_p = instrument_record(body, p, false)
      if not rec then
        break
      end
      records[#records + 1] = rec
      p = next_p
    end
  end

  -- The sample sizes must tile the SampleData chunk exactly.
  local total = 0
  for _, rec in ipairs(records) do
    for _, s in ipairs(rec.samples) do
      total = total + s.frames * 2 * s.channels
    end
  end
  local sd_len = sd.to - sd.from
  if total ~= sd_len then
    error(
      ("unrecognised RNS layout (samples %d bytes, sample data %d bytes)"):format(total, sd_len),
      0
    )
  end

  local instruments = {}
  local offset = sd.from
  for i, rec in ipairs(records) do
    local samples = {}
    for k, s in ipairs(rec.samples) do
      local at, frames, channels = offset, s.frames, s.channels
      offset = offset + frames * 2 * channels
      if frames > 0 then
        local display = s.name ~= "" and s.name or (rec.name ~= "" and rec.name or ("Sample " .. k))
        samples[#samples + 1] = {
          index = k,
          name = display,
          kind = "pcm",
          frames = frames,
          rate = RATE,
          channels = channels,
          bits = 16,
          loop = s.loop,
          base_note = s.base_note,
          finetune = s.finetune ~= 0 and s.finetune or nil,
          volume = s.volume,
          panning = s.panning,
          decode = function(yield)
            local n = frames * 2
            if channels == 1 then
              return pcm.undelta16(data:sub(at + 1, at + n))
            end
            local left = pcm.undelta16(data:sub(at + 1, at + n))
            if yield then
              yield()
            end
            local right = pcm.undelta16(data:sub(at + n + 1, at + 2 * n))
            return pcm.interleave(left, right)
          end,
        }
      end
    end
    if #samples > 0 then
      instruments[#instruments + 1] = {
        index = i,
        name = rec.name ~= "" and rec.name or samples[1].name,
        samples = samples,
      }
    end
  end
  local _ = ctx
  -- Header body: u32 length (with NUL), then the song title.
  local title = ""
  if list.Header then
    local h = data:sub(list.Header.from + 1, list.Header.to)
    local n = u32(h, 0)
    if n > 0 and n < 256 then
      title = names.display(bytes.text(h, 4, n))
    end
  end
  return {
    title = title,
    instruments = instruments,
  }
end

return M
