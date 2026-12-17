--[[
  Light XML helpers shared by the Renoise readers (Song.xml in XRNS,
  Instrument.xml in XRNI). Pure Lua. Not a parser: they pull leaf values and
  split sibling blocks, which is all the readers need, and every field stays
  optional because Renoise's doc versions vary a lot.
]]

local names = require "src.core.names"

local M = {}

local ENTITIES = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'" }

---Decode XML entities (named and numeric) into UTF-8.
---@param s string
---@return string
function M.unescape(s)
  return (
    s:gsub("&(#?x?)(%w+);", function(kind, body)
      if kind == "" then
        return ENTITIES[body] or ("&" .. body .. ";")
      end
      local code = tonumber(body, kind == "#x" and 16 or 10)
      if not code or code > 0x10FFFF then
        return ""
      end
      if code < 0x80 then
        return string.char(code)
      elseif code < 0x800 then
        return string.char(0xC0 + math.floor(code / 64), 0x80 + code % 64)
      elseif code < 0x10000 then
        return string.char(
          0xE0 + math.floor(code / 4096),
          0x80 + math.floor(code / 64) % 64,
          0x80 + code % 64
        )
      end
      return string.char(
        0xF0 + math.floor(code / 262144),
        0x80 + math.floor(code / 4096) % 64,
        0x80 + math.floor(code / 64) % 64,
        0x80 + code % 64
      )
    end)
  )
end

---Text of the first direct `<tag>` in `xml` (no nesting awareness needed for leaves).
---@param xml string
---@param tag string
---@return string|nil
function M.leaf(xml, tag)
  local v = xml:match("<" .. tag .. ">([^<]*)</" .. tag .. ">")
  return v and M.unescape(v)
end

---Split `xml` into the bodies of consecutive top-level `<tag>...</tag>` blocks.
---Nested elements with the same name are skipped by counting depth.
---@param xml string
---@param tag string
---@return string[]
function M.blocks(xml, tag)
  local out = {}
  local open_pat, close_tok = "<" .. tag .. "[%s>]", "</" .. tag .. ">"
  local pos = 1
  while true do
    local s = xml:find(open_pat, pos)
    if not s then
      break
    end
    local body_start = xml:find(">", s, true) + 1
    local depth, scan = 1, body_start
    local finish
    while depth > 0 do
      local o = xml:find(open_pat, scan)
      local c = xml:find(close_tok, scan, true)
      if not c then
        return out
      end
      if o and o < c then
        depth = depth + 1
        scan = o + 1
      else
        depth = depth - 1
        scan = c + #close_tok
        finish = c
      end
    end
    out[#out + 1] = xml:sub(body_start, finish - 1)
    pos = scan
  end
  return out
end

local LOOP_MODES = { Forward = "forward", PingPong = "pingpong", Backward = "backward" }

---@class RenoiseSampleProps
---@field name string?
---@field volume number?
---@field panning number?
---@field base_note integer?
---@field transpose integer?
---@field finetune integer?
---@field loop_mode string?
---@field loop_start integer?
---@field loop_end integer?

---Properties of each `<Sample>` inside an instrument's `<Samples>` (in file
---order, so entry N+1 belongs to `SampleData/.../SampleN (...)`).
---@param inst string body of an instrument element (or a whole Instrument.xml)
---@return RenoiseSampleProps[]
function M.samples(inst)
  local samples = {}
  local samples_xml = inst:match "<Samples>(.*)</Samples>" or ""
  for j, s in ipairs(M.blocks(samples_xml, "Sample")) do
    samples[j] = {
      name = M.leaf(s, "Name"),
      volume = tonumber(M.leaf(s, "Volume") or ""),
      panning = tonumber(M.leaf(s, "Panning") or ""),
      base_note = tonumber(M.leaf(s, "BaseNote") or ""),
      transpose = tonumber(M.leaf(s, "Transpose") or ""),
      finetune = tonumber(M.leaf(s, "Finetune") or ""),
      loop_mode = LOOP_MODES[M.leaf(s, "LoopMode") or ""],
      loop_start = tonumber(M.leaf(s, "LoopStart") or ""),
      loop_end = tonumber(M.leaf(s, "LoopEnd") or ""),
    }
  end
  return samples
end

---The instrument's own `<Name>`, which comes before its `<Samples>` block.
---@param inst string
---@return string|nil
function M.instrument_name(inst)
  local head = inst:match "^(.-)<Samples>" or inst
  return M.leaf(head, "Name")
end

---A TrackSift sample for one stored sample file, merging its XML properties.
---@param e ZipEntry
---@param index integer 1-based sample index
---@param fallback_name string name from the file name
---@param ext string
---@param sp RenoiseSampleProps
---@param copy fun(sink: fun(chunk: string), yield: fun()?)
---@return TrackSiftSample
function M.file_sample(e, index, fallback_name, ext, sp, copy)
  local loop
  if sp.loop_mode and sp.loop_start and sp.loop_end and sp.loop_end > sp.loop_start then
    -- The XML stores the start 0-based and the end exclusive (Renoise shows
    -- LoopStart 0 / LoopEnd 674 as loop 1-674): checked against Renoise's own
    -- loading of the same file.
    loop = { mode = sp.loop_mode, start = sp.loop_start, finish = sp.loop_end }
  end
  return {
    index = index,
    name = names.display(sp.name or fallback_name),
    kind = "file",
    ext = ext:lower(),
    size = e.size,
    crc = e.crc,
    loop = loop,
    base_note = sp.base_note,
    volume = sp.volume,
    panning = sp.panning,
    transpose = sp.transpose,
    finetune = sp.finetune,
    copy = copy,
  }
end

return M
