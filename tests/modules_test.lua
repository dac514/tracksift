--[[
  XM, S3M and IT readers, and IT214/IT215 decompression, on synthetic files.
]]

local t = require "tests.helper"
local build = require "tests.fixtures.build"
local bytes = require "src.core.bytes"
local formats = require "src.formats"
local itcomp = require "src.core.itcomp"

local function read(data, name)
  return assert(formats.read(bytes.string_source(data), name))
end

-- s16le of a list of signed 8-bit values (as the readers output them)
local function s16_of_s8(values)
  local out = {}
  for _, v in ipairs(values) do
    out[#out + 1] = "\0" .. string.char(v % 256)
  end
  return table.concat(out)
end

local function s16_of(values)
  local out = {}
  for _, v in ipairs(values) do
    out[#out + 1] = bytes.le16(v % 65536)
  end
  return table.concat(out)
end

-- XM ---------------------------------------------------------------------------

local ramp8 = "\0\10\20\30\40\246\236" -- signed bytes
local wave16 = s16_of { 0, 1000, -1000, 32767, -32768 }
local xm = build.xm("xm tune", {
  {
    name = "Lead",
    samples = {
      { name = "saw", pcm = ramp8, relnote = 12, loop = 1, loop_start = 2, loop_len = 4 },
      { name = "", pcm = wave16, bits = 16, loop = 2, loop_start = 2, loop_len = 4 },
    },
  },
  { name = "Empty", samples = {} },
  { name = "Bass", samples = { { name = "bass", pcm = ramp8, finetune = -128 } } },
})
local xs = read(xm, "tune.xm")
t.eq(xs.format, "xm", "xm: detected")
t.eq(xs.title, "xm tune", "xm: title")
t.eq(#xs.instruments, 2, "xm: instruments without samples skipped")
local lead = xs.instruments[1]
t.eq(lead.name, "Lead", "xm: instrument name")
t.eq(#lead.samples, 2, "xm: two samples")
local saw = lead.samples[1]
t.eq(saw.rate, 16726, "xm: relative note +12 doubles the rate")
t.eq(saw.decode(), "\0\0\0\10\0\20\0\30\0\40\0\246\0\236", "xm: 8-bit delta decoded")
t.eq(saw.loop.mode, "forward", "xm: forward loop")
t.eq(saw.loop.start, 2, "xm: loop start")
t.eq(saw.loop.finish, 6, "xm: loop end")
local w16 = lead.samples[2]
t.eq(w16.name, "Lead", "xm: unnamed sample borrows the instrument name")
t.eq(w16.frames, 5, "xm: 16-bit frames")
t.eq(w16.decode(), wave16, "xm: 16-bit delta decoded")
t.eq(w16.loop.mode, "pingpong", "xm: pingpong loop")
t.eq(w16.loop.start, 1, "xm: 16-bit loop start in frames")
t.eq(w16.loop.finish, 3, "xm: 16-bit loop end in frames")
t.eq(xs.instruments[2].index, 3, "xm: instrument numbering kept")
t.eq(xs.instruments[2].samples[1].rate, 7894, "xm: finetune -128 is half a semitone down")

-- S3M --------------------------------------------------------------------------

local s3m = build.s3m("s3m tune", {
  { name = "hat", pcm = "\128\138\118\128", c2spd = 22050 },
  { name = "pad", pcm = string.rep("\128\255", 8), loop_begin = 4, loop_end = 12 },
})
local ss = read(s3m, "TUNE.S3M")
t.eq(ss.format, "s3m", "s3m: detected")
t.eq(ss.title, "s3m tune", "s3m: title")
t.eq(#ss.instruments, 2, "s3m: two samples")
local hat = ss.instruments[1].samples[1]
t.eq(hat.rate, 22050, "s3m: C2 speed")
t.eq(hat.decode(), "\0\0\0\10\0\246\0\0", "s3m: unsigned 8-bit decoded")
local spad = ss.instruments[2].samples[1]
t.eq(spad.loop and spad.loop.start, 4, "s3m: loop start")
t.eq(spad.loop and spad.loop.finish, 12, "s3m: loop end")

-- IT decompression -----------------------------------------------------------

local values8 = { 0, 5, 10, -20, 127, -128, 3 }
for _, it215 in ipairs { false, true } do
  local data = build.it_compress(values8, false, it215)
  local out = itcomp.decompress(data, 0, #values8, false, it215)
  t.eq(out, s16_of_s8(values8), "itcomp: 8-bit round trip (it215=" .. tostring(it215) .. ")")
end
local values16 = { 0, 1000, -1000, 32767, -32768, 7 }
for _, it215 in ipairs { false, true } do
  local data = build.it_compress(values16, true, it215)
  local out = itcomp.decompress(data, 0, #values16, true, it215)
  t.eq(out, s16_of(values16), "itcomp: 16-bit round trip (it215=" .. tostring(it215) .. ")")
end

-- Width changes, all three methods, 8-bit:
--   9-bit 0x103 -> width 4 (method 3); samples 1, 2 at width 4;
--   4-bit 8 + 3-bit 7 -> width 9 (method 1); 9-bit 0x107 -> width 8 (method 3);
--   8-bit sample 10; 8-bit 131 -> width 9 (method 2); 9-bit 0x0FF = -1.
do
  local put, finish = build.bitwriter()
  put(0x103, 9)
  put(1, 4)
  put(2, 4)
  put(8, 4)
  put(7, 3)
  put(0x107, 9)
  put(10, 8)
  put(131, 8)
  put(0x0FF, 9)
  local data = build.it_block(finish())
  local out = itcomp.decompress(data, 0, 4, false, false)
  t.eq(out, s16_of_s8 { 1, 3, 13, 12 }, "itcomp: width changes, all three methods")
end

-- Two blocks: more than 0x8000 samples.
do
  local many = {}
  for i = 1, 0x8000 + 10 do
    many[i] = (i % 7) - 3
  end
  local first = {}
  for i = 1, 0x8000 do
    first[i] = many[i]
  end
  local second = {}
  for i = 0x8001, #many do
    second[#second + 1] = many[i]
  end
  local data = build.it_compress(first, false, false) .. build.it_compress(second, false, false)
  local out, next_pos = itcomp.decompress(data, 0, #many, false, false)
  t.eq(#out, #many * 2, "itcomp: two blocks, all samples")
  t.eq(next_pos, #data, "itcomp: position after the last block")
  t.check(out == s16_of_s8(many), "itcomp: two blocks, contents")
end

-- IT ---------------------------------------------------------------------------

local it = build.it("it tune", {
  { name = "plain", values = { 0, 1, -1, 64 }, c5speed = 44100, loop = { start = 1, finish = 3 } },
  { name = "squash", values = values8, compressed = true },
  { name = "deep", values = values16, bits = 16, compressed = true, it215 = true },
})
local is = read(it, "tune.it")
t.eq(is.format, "it", "it: detected")
t.eq(is.title, "it tune", "it: title")
t.eq(#is.instruments, 3, "it: three samples")
local plain = is.instruments[1].samples[1]
t.eq(plain.rate, 44100, "it: C5 speed")
t.eq(plain.decode(), s16_of_s8 { 0, 1, -1, 64 }, "it: signed 8-bit")
t.eq(plain.loop and plain.loop.finish, 3, "it: loop end")
t.eq(is.instruments[2].samples[1].decode(), s16_of_s8(values8), "it: IT214 8-bit sample")
t.eq(is.instruments[3].samples[1].decode(), s16_of(values16), "it: IT215 16-bit sample")
t.eq(is.instruments[3].samples[1].bits, 16, "it: bit depth")

t.done()
