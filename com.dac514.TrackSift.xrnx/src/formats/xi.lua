--[[
  FastTracker 2 instrument (.xi): one XM instrument on its own. Layout from
  OpenMPT's XIInstrumentHeader: a 298-byte header ("Extended Instrument: ",
  name, 0x1A, tracker name, version 0x0102, the XM instrument block, then the
  sample count at 296), followed by XM sample headers and their data, which the
  XM reader decodes.

  Export only: Renoise loads XI itself, so the Sift view does not list it.
]]

local bytes = require "src.core.bytes"
local names = require "src.core.names"
local xm = require "src.formats.xm"

local u8, u16 = bytes.u8, bytes.u16

local M = {
  id = "xi",
  name = "FT2 (XI)",
  extensions = { "xi" },
  instrument = true,
}

local HEADER = 298

function M.detect(head, _)
  return head:sub(1, 21) == "Extended Instrument: "
end

function M.read(src, ctx)
  local data = bytes.all(src)
  if #data < HEADER then
    error("file too short for an XI header", 0)
  end
  if u16(data, 64) ~= 0x0102 then
    ctx.warn(("unusual XI version 0x%04X"):format(u16(data, 64)))
  end
  local iname = names.display(bytes.text(data, 21, 22))
  local count = u16(data, 296)
  local keymap = {}
  for n = 0, 95 do
    keymap[n] = u8(data, 66 + n) + 1
  end
  local samples = xm._samples(data, HEADER, count, 40, iname, "", ctx)
  local instruments = {}
  if #samples > 0 then
    instruments[1] = {
      index = 1,
      name = iname ~= "" and iname or "Instrument",
      samples = samples,
      keymap = keymap,
    }
  end
  return {
    title = iname,
    instruments = instruments,
    single_instrument = true,
  }
end

return M
