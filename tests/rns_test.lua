--[[
  Renoise 1.x (.rns) reader on synthetic files, both layouts (RNS015/016
  without instrument tags and panning, RNS017/018 with them).
]]

local t = require "tests.helper"
local bytes = require "src.core.bytes"
local formats = require "src.formats"
local rns_build = require "tests.fixtures.rns_build"

local function s16(values)
  local out = {}
  for _, v in ipairs(values) do
    out[#out + 1] = bytes.le16(v % 65536)
  end
  return table.concat(out)
end

local kick = { 0, 1000, -1000, 32767, -32768, 5 }
local left, right = { 1, 2, 3, 4 }, { -1, -2, -3, -4 }

for _, version in ipairs { "RNS018", "RNS015" } do
  local file = rns_build.rns(version, "old tune", {
    { name = "Kick", samples = { { name = "kick", left = kick, base_note = 60, finetune = 11 } } },
    { name = "", samples = {} },
    { name = "VSTi", samples = {}, vst = version == "RNS018" }, -- old files: no tag to resync on
    {
      name = "Pad",
      samples = {
        { name = "pad L", left = left, right = right, loop = { mode = 3, start = 1, finish = 4 } },
        { name = "", left = kick, loop = { mode = 1, start = 2, finish = 6 } },
      },
    },
  })
  local song, err = formats.read(bytes.string_source(file), "old.rns")
  t.check(song ~= nil, version .. ": read (" .. tostring(err) .. ")")
  if song then
    t.eq(song.format, "rns", version .. ": detected")
    t.eq(song.title, "old tune", version .. ": title")
    t.eq(#song.instruments, 2, version .. ": empty and VST instruments skipped")
    local k = song.instruments[1].samples[1]
    t.eq(k.name, "kick", version .. ": sample name")
    t.eq(k.rate, 44100, version .. ": rate")
    t.eq(k.base_note, 60, version .. ": base note")
    t.eq(k.finetune, 11, version .. ": finetune")
    t.eq(k.decode(), s16(kick), version .. ": 16-bit delta decoded")
    local pad = song.instruments[2]
    t.eq(pad.index, 4, version .. ": instrument numbering kept")
    t.eq(pad.samples[1].channels, 2, version .. ": stereo")
    t.eq(
      pad.samples[1].decode(),
      s16 { 1, -1, 2, -2, 3, -3, 4, -4 },
      version .. ": planar stereo interleaved"
    )
    t.eq(pad.samples[1].loop.mode, "pingpong", version .. ": ping-pong loop")
    t.eq(pad.samples[2].loop.mode, "forward", version .. ": forward loop")
    t.eq(pad.samples[2].loop.start, 2, version .. ": loop start")
    t.eq(pad.samples[2].name, "Pad", version .. ": unnamed sample borrows the instrument name")
    if version == "RNS018" then
      t.eq(k.panning, 0.5, version .. ": panning")
    else
      t.eq(k.panning, nil, version .. ": no panning in old files")
    end
  end
  -- Cut off part of the sample data: the layout no longer tiles, nothing is read.
  local tail = ">>>  Chunk End  <<<\0"
  local broken = file:sub(1, #file - #tail - 4) .. tail -- (Lua 5.1 patterns stop at NUL: no gsub)
  local none, why = formats.read(bytes.string_source(broken), "old.rns")
  t.eq(none, nil, version .. ": refuses a layout that does not tile")
  t.check(why and why:find "unrecognised", version .. ": says why (" .. tostring(why) .. ")")
end

t.done()
