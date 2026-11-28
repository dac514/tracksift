--[[
  Test-only builder for synthetic Renoise 1.x (.rns) files, following the
  layout documented in src/formats/rns.lua.
]]

local bytes = require "src.core.bytes"
local le16, le32 = bytes.le16, bytes.le32

local M = {}

---@param x number
---@return string IEEE 754 single, little-endian (enough for 0, 0.5, 1)
local function f32(x)
  if x == 0 then
    return "\0\0\0\0"
  elseif x == 1 then
    return "\0\0\128\63"
  elseif x == 0.5 then
    return "\0\0\0\63"
  end
  error "f32: only 0, 0.5 and 1 in tests"
end

---@param name string
---@param body string
---@return string
local function chunk(name, body)
  return ">>> Chunk Start <<<\0" .. name .. "\0" .. body .. ">>>  Chunk End  <<<\0"
end

---@param s string
---@return string
local function lstr(s)
  return le32(#s + 1) .. s .. "\0"
end

---Delta-code signed 16-bit values.
---@param values integer[]
---@return string
local function delta(values)
  local out, prev = {}, 0
  for _, v in ipairs(values) do
    out[#out + 1] = le16((v - prev) % 65536)
    prev = v
  end
  return table.concat(out)
end

---@class TestRnsSample
---@field name string
---@field left integer[]
---@field right integer[]?
---@field base_note integer?
---@field finetune integer?
---@field loop { mode: integer, start: integer, finish: integer }?

---@param version string "RNS018" or "RNS015"
---@param title string
---@param instruments { name: string, samples: TestRnsSample[], vst: boolean? }[]
---@return string
function M.rns(version, title, instruments)
  local tagged = version >= "RNS017"
  local records, sample_data = {}, {}
  for _, inst in ipairs(instruments) do
    local flags = {}
    for i = 1, 16 do
      flags[i] = i <= #inst.samples and "\1" or "\0"
    end
    local rec = (tagged and "Instrument01\0" or "")
      .. lstr(inst.name)
      .. string.rep("\0", 120)
      .. le32(0)
      .. table.concat(flags)
    for _, s in ipairs(inst.samples) do
      local channels = s.right and 2 or 1
      local loop = s.loop or { mode = 0, start = 0, finish = 1 }
      rec = rec
        .. lstr(s.name)
        .. "\1\0\0\0\0"
        .. f32(1)
        .. (tagged and f32(0.5) or "")
        .. le32(#s.left)
        .. string.char(channels, (s.finetune or 0) % 256, s.base_note or 48, 0)
        .. le16(16)
        .. string.char(loop.mode)
        .. le32(loop.start)
        .. le32(loop.finish)
        .. f32(1)
      sample_data[#sample_data + 1] = delta(s.left)
      if s.right then
        sample_data[#sample_data + 1] = delta(s.right)
      end
    end
    rec = rec .. (inst.vst and "\1Vsti03\0 plugin data, no samples" or "\0\0")
    records[#records + 1] = rec
  end
  local head = version .. "\0 $"
  return head
    .. chunk("Header V02         ", lstr(title) .. "\1\0")
    .. chunk(
      "Instruments V04    ",
      le32(tagged and 4 or 2) .. string.rep("\0", 8) .. table.concat(records)
    )
    .. chunk("SampleData V00     ", table.concat(sample_data))
end

return M
