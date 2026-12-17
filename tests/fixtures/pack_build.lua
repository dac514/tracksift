--[[
  Test-only builders for container formats: an MMCMP packer and an Unreal
  package (UMX) writer. They follow the layouts in OpenMPT's ContainerMMCMP.cpp
  and UMXTools.cpp, independently of src/core/mmcmp.lua and src/formats/umx.lua.
  Nothing here ships; nothing here comes from real files.
]]

local bytes = require "src.core.bytes"
local build = require "tests.fixtures.build"
local le16, le32 = bytes.le16, bytes.le32

local M = {}

-- Code tables from the MMCMP format (command thresholds and extra fetch bits
-- for each code width).
local CMD8 = { [0] = 0x01, 0x03, 0x07, 0x0F, 0x1E, 0x3C, 0x78, 0xF8 }
local FETCH8 = { [0] = 3, 3, 3, 3, 2, 1, 0, 0 }
local CMD16 = {
  [0] = 0x01,
  0x03,
  0x07,
  0x0F,
  0x1E,
  0x3C,
  0x78,
  0xF0,
  0x1F0,
  0x3F0,
  0x7F0,
  0xFF0,
  0x1FF0,
  0x3FF0,
  0x7FF0,
  0xFFF0,
}
local FETCH16 = { [0] = 4, 4, 4, 4, 3, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0 }

---Encode a list of code values with adaptive code widths.
---@param values integer[] 0..255 (8-bit) or 0..0xFFFF (16-bit)
---@param wide boolean 16-bit tables
---@param start integer initial width (the block's num_bits)
---@param end_marker boolean emit the explicit end code after the values
---@return string
local function encode(values, wide, start, end_marker)
  local CMD, FETCH = wide and CMD16 or CMD8, wide and FETCH16 or FETCH8
  local max_w = wide and 15 or 7
  local esc_bits, esc_all = wide and 4 or 3, wide and 0x0F or 7
  local esc_base = wide and 0xFFF0 or 0xF8
  local put, finish = build.bitwriter()
  local w = start
  local function code(newbits)
    -- d >= CMD[w]: newbits = fetch + (d - CMD[w]) << FETCH[w]
    local f = FETCH[w]
    put(CMD[w] + math.floor(newbits / 2 ^ f), w + 1)
    put(newbits % 2 ^ f, f)
  end
  for _, v in ipairs(values) do
    if v >= esc_base then
      code(w) -- same width = escape
      if v - esc_base < esc_all then
        put(v - esc_base, esc_bits)
      else
        put(esc_all, esc_bits)
        put(0, 1)
      end
    else
      local want = max_w
      for k = 0, max_w do
        if v < CMD[k] then
          want = k
          break
        end
      end
      if want ~= w then
        code(want)
        w = want
      end
      put(v, w + 1)
    end
  end
  if end_marker then
    code(w)
    put(esc_all, esc_bits)
    put(1, 1)
  end
  return finish()
end

---@class TestMmcmpBlock
---@field pos integer 0-based position of the (single) sub-block
---@field size integer bytes
---@field mode "stored"|"8"|"16"
---@field delta boolean?
---@field abs16 boolean? 16-bit: values are plain (otherwise sign-flipped)
---@field endian boolean? 16-bit: big-endian output
---@field num_bits integer? starting code width
---@field end_marker boolean?
---@field split integer? split into two sub-blocks at this many bytes

---Pack `data` into an MMCMP file made of the given blocks.
---@param data string
---@param blocks TestMmcmpBlock[]
---@return string
function M.mmcmp(data, blocks)
  local bodies = {}
  for i, b in ipairs(blocks) do
    local chunk = data:sub(b.pos + 1, b.pos + b.size)
    local subs = { { b.pos, b.size } }
    if b.split then
      subs = { { b.pos, b.split }, { b.pos + b.split, b.size - b.split } }
    end
    local flags, tt, packed = 0, "", chunk
    local num_bits = 0
    if b.mode == "8" then
      flags = 1 + (b.delta and 2 or 0)
      -- Identity value table, so each code is the byte (or the delta) itself.
      local t = {}
      for k = 0, 255 do
        t[#t + 1] = string.char(k)
      end
      tt = table.concat(t)
      local values, prev = {}, 0
      for k = 1, #chunk do
        local v = chunk:byte(k)
        values[k] = b.delta and (v - prev) % 256 or v
        prev = v
      end
      num_bits = b.num_bits or 7
      packed = encode(values, false, num_bits, b.end_marker)
    elseif b.mode == "16" then
      flags = 1 + 4 + (b.delta and 2 or 0) + (b.abs16 and 0x200 or 0) + (b.endian and 0x400 or 0)
      local values, prev = {}, 0
      for k = 1, #chunk - 1, 2 do
        local lo, hi = chunk:byte(k), chunk:byte(k + 1)
        if b.endian then
          lo, hi = hi, lo
        end
        local word = lo + hi * 256
        local s -- signed value the decoder must produce before delta/sign flip
        if b.delta then
          s = (word - prev) % 65536
          prev = word
        elseif b.abs16 then
          s = word
        else
          s = (word + 0x8000) % 65536 -- undo the xor 0x8000
        end
        if s >= 0x8000 then
          s = s - 0x10000
        end
        values[#values + 1] = s >= 0 and 2 * s or -2 * s - 1
      end
      num_bits = b.num_bits or 15
      packed = encode(values, true, num_bits, b.end_marker)
    end
    local sub = {}
    for _, sb in ipairs(subs) do
      sub[#sub + 1] = le32(sb[1]) .. le32(sb[2])
    end
    bodies[i] = le32(b.size)
      .. le32(#tt + #packed)
      .. le32(0)
      .. le16(#subs)
      .. le16(flags)
      .. le16(#tt)
      .. le16(num_bits)
      .. table.concat(sub)
      .. tt
      .. packed
  end
  local table_at = 24
  local first = table_at + 4 * #blocks
  local pointers, at = {}, first
  for i, body in ipairs(bodies) do
    pointers[i] = le32(at)
    at = at + #body
  end
  return "ziRCONia"
    .. le16(14)
    .. le16(0x1310)
    .. le16(#blocks)
    .. le32(#data)
    .. le32(table_at)
    .. "\0\0"
    .. table.concat(pointers)
    .. table.concat(bodies)
end

---Unreal compact index.
---@param v integer
---@return string
function M.index(v)
  local sign = v < 0 and 0x80 or 0
  v = math.abs(v)
  if v < 0x40 then
    return string.char(sign + v)
  end
  local out = { string.char(sign + 0x40 + v % 0x40) }
  v = math.floor(v / 0x40)
  while v > 0 do
    local b = v % 0x80
    v = math.floor(v / 0x80)
    out[#out + 1] = string.char(b + (v > 0 and 0x80 or 0))
  end
  return table.concat(out)
end

---Build a UT-style Unreal package (version 68) holding `module` as a Music
---object named `name`, after an unrelated export that must be skipped.
---@param module string
---@param name string
---@param format string? format name stored with the object ("it", "s3m", "mod")
---@return string
function M.umx(module, name, format)
  local idx = M.index
  local names = { "None", "Music", "Core", "Class", "Texture", name, format or "it" }
  local name_tbl = {}
  for _, n in ipairs(names) do
    name_tbl[#name_tbl + 1] = idx(#n + 1) .. n .. "\0" .. le32(0)
  end
  local name_data = table.concat(name_tbl)
  -- Imports (0-based names): Core.Class "Texture" (-1), Core.Class "Music" (-2).
  local imports = idx(2) .. idx(3) .. le32(0) .. idx(4) .. idx(2) .. idx(3) .. le32(0) .. idx(1)
  -- The Music object: "None" property terminator, its format name and 4 more
  -- bytes (UT), then the size.
  local object = idx(0) .. idx(6) .. le32(0) .. idx(#module) .. module
  local filler = "texture bytes"
  local header_len = 36
  local name_off = header_len
  local import_off = name_off + #name_data
  local filler_off = import_off + #imports
  local object_off = filler_off + #filler
  local export_off = object_off + #object
  local exports = idx(-1) -- class: Texture import
    .. idx(0)
    .. le32(0)
    .. idx(4)
    .. le32(0)
    .. idx(#filler)
    .. idx(filler_off)
    .. idx(-2) -- class: Music import
    .. idx(0)
    .. le32(0)
    .. idx(5)
    .. le32(0)
    .. idx(#object)
    .. idx(object_off)
  return "\193\131\42\158"
    .. le16(68)
    .. le16(0)
    .. le32(0)
    .. le32(#names)
    .. le32(name_off)
    .. le32(2)
    .. le32(export_off)
    .. le32(2)
    .. le32(import_off)
    .. name_data
    .. imports
    .. filler
    .. object
    .. exports
end

return M
