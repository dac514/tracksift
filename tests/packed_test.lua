--[[
  Containers: MMCMP-packed modules and Unreal UMX packages. The packed files
  come from tests/fixtures/pack_build.lua, written from the format description,
  not from the unpacker.
]]

local t = require "tests.helper"
local build = require "tests.fixtures.build"
local packb = require "tests.fixtures.pack_build"
local bytes = require "src.core.bytes"
local formats = require "src.formats"
local mmcmp = require "src.core.mmcmp"

-- Data with every byte value, runs of small values and 16-bit waves, so the
-- packer exercises escapes and width changes in both directions.
local parts = {}
for i = 0, 255 do
  parts[#parts + 1] = string.char(i)
end
for i = 0, 99 do
  parts[#parts + 1] = string.char(i % 3)
end
local stored_and_8 = table.concat(parts) -- 356 bytes
local wave = {}
for i = 0, 299 do
  local v = math.floor(math.sin(i / 7) * (i % 50 == 0 and 32767 or 3000)) % 65536
  wave[#wave + 1] = bytes.le16(v)
end
wave[#wave + 1] = bytes.le16(0x7FF8) .. bytes.le16(0x8000) .. bytes.le16(0xFFFF) .. bytes.le16(0)
local words = table.concat(wave) -- 608 bytes
local original = "HEAD"
  .. stored_and_8
  .. stored_and_8
  .. words
  .. words
  .. words
  .. words
  .. "TAIL"

local o = 4
local blocks = {
  { pos = 0, size = 4, mode = "stored" },
  { pos = o, size = 356, mode = "8" },
  { pos = o + 356, size = 356, mode = "8", delta = true, split = 100, num_bits = 2 },
  { pos = o + 712, size = 608, mode = "16", delta = true },
  { pos = o + 1320, size = 608, mode = "16", abs16 = true, num_bits = 3 },
  { pos = o + 1928, size = 608, mode = "16", end_marker = true },
  { pos = o + 2536, size = 608, mode = "16", delta = true, endian = true, num_bits = 0 },
  { pos = o + 3144, size = 4, mode = "8", end_marker = true },
}
t.eq(o + 3148, #original, "fixture: blocks cover the data")
local packed = packb.mmcmp(original, blocks)
t.check(mmcmp.detect(packed), "mmcmp: detected")
local ok, unpacked = pcall(mmcmp.unpack, packed)
t.check(ok, "mmcmp: unpacks (" .. tostring(not ok and unpacked or "") .. ")")
t.eq(#unpacked, #original, "mmcmp: size")
t.check(unpacked == original, "mmcmp: round trip of stored, 8-bit and 16-bit blocks")
if unpacked ~= original and ok then
  for i = 1, #original do
    if unpacked:byte(i) ~= original:byte(i) then
      print(("  first difference at byte %d"):format(i - 1))
      break
    end
  end
end

-- Out-of-order blocks land at their positions.
local swapped = packb.mmcmp(original, { blocks[2], blocks[1], blocks[3] })
local partial = mmcmp.unpack(swapped)
t.eq(partial, original:sub(1, o + 712), "mmcmp: blocks in any order")

t.fails(function()
  mmcmp.unpack(packed:sub(1, 30))
end, "past the end", "mmcmp: truncated file refused")
local bad = packed:sub(1, 14) .. bytes.le32(0x7FFFFFFF) .. packed:sub(19)
t.fails(function()
  mmcmp.unpack(bad)
end, "bad header", "mmcmp: absurd size refused")

-- A packed module reads like the module itself.
local s3m = build.s3m("packed tune", { { name = "ramp", pcm = string.rep("\0\64\128\192", 64) } })
local packed_s3m = packb.mmcmp(s3m, {
  { pos = 0, size = 96, mode = "stored" },
  { pos = 96, size = #s3m - 96, mode = "8", delta = true },
})
local song = assert(formats.read(bytes.string_source(packed_s3m), "TUNE.S3M"))
local plain = assert(formats.read(bytes.string_source(s3m), "tune.s3m"))
t.eq(song.format, "s3m", "mmcmp: inner format")
t.eq(song.container, "mmcmp", "mmcmp: container noted")
t.eq(song.title, "packed tune", "mmcmp: title")
t.eq(
  song.instruments[1].samples[1].decode(),
  plain.instruments[1].samples[1].decode(),
  "mmcmp: same audio"
)
local _, err = formats.read(bytes.string_source(packed_s3m:sub(1, 40)), "x.s3m")
t.check(err ~= nil, "mmcmp: broken file gives an error")

-- UMX -----------------------------------------------------------------------

t.eq(packb.index(0), "\0", "umx fixture: index 0")
t.eq(packb.index(-1), "\129", "umx fixture: index -1")
t.eq(packb.index(100), "\100\1", "umx fixture: two-byte index")

local it = build.it("unreal tune", {
  { name = "kick", values = { 0, 64, 127, -128, -64 } },
  { name = "pad", values = { 1, 2, 3, 4 }, bits = 16 },
})
local umx = packb.umx(it, "Mech8")

---Inner file name that the UMX unwrapper reports.
---@param data string
---@return string
local function umx_inner(data)
  local _, name = require("src.formats.umx").unwrap(bytes.string_source(data))
  return name
end
t.eq(umx_inner(umx), "Mech8.it", "umx: object and format name")
local us = assert(formats.read(bytes.string_source(umx), "Mech8.umx"))
t.eq(us.format, "it", "umx: inner module read by the IT reader")
t.eq(us.container, "umx", "umx: container noted")
t.eq(us.title, "unreal tune", "umx: title")
t.eq(#us.instruments, 2, "umx: samples")
local its = assert(formats.read(bytes.string_source(it), "x.it"))
t.eq(
  us.instruments[2].samples[1].decode(),
  its.instruments[2].samples[1].decode(),
  "umx: same audio"
)

local s3m_umx = packb.umx(s3m, "Song", "s3m")
t.eq(assert(formats.read(bytes.string_source(s3m_umx), "a.umx")).format, "s3m", "umx: S3M inside")

t.eq(umx_inner(packb.umx(s3m, "Old", "MOD")), "Old.mod", "umx: inner name carries the format")

local _, uerr = formats.read(bytes.string_source(umx:sub(1, 60)), "cut.umx")
t.check(uerr ~= nil, "umx: truncated package gives an error")

t.done()
