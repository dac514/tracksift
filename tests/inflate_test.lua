--[[
  bytes, crc32 and inflate. The DEFLATE streams were made by Python's zlib, an
  independent implementation; the expected data is regenerated here and compared
  by size and CRC.
]]

local t = require "tests.helper"
local bytes = require "src.core.bytes"
local crc32 = require "src.core.crc32"
local inflate = require "src.core.inflate"
local fixtures = require "tests.fixtures.deflate"

local function unhex(h)
  return (h:gsub("%x%x", function(x)
    return string.char(tonumber(x, 16))
  end))
end

-- bytes ------------------------------------------------------------------------

local s = "\1\2\3\4\255\255\0\128abc\0def  \0"
t.eq(bytes.u8(s, 0), 1, "u8")
t.eq(bytes.u16(s, 0), 0x0201, "u16 little-endian")
t.eq(bytes.u32(s, 0), 0x04030201, "u32 little-endian")
t.eq(bytes.s16(s, 4), -1, "s16 negative")
t.eq(bytes.s8(s, 7), -128, "s8 negative")
t.eq(bytes.u16be(s, 0), 0x0102, "u16 big-endian")
t.eq(bytes.u32(s, 100), 0, "reads past the end give 0")
t.eq(bytes.text(s, 8, 4), "abc", "text stops at NUL")
t.eq(bytes.text(s, 12, 6), "def", "text trims trailing spaces")
t.eq(bytes.le16(0x1234), "\52\18", "le16")
t.eq(bytes.le32(0x12345678), "\120\86\52\18", "le32")

local src = bytes.string_source "0123456789"
t.eq(src:size(), 10, "string_source size")
t.eq(src:read(2, 3), "234", "string_source read is 0-based")
local sl = bytes.slice(src, 4, 4)
t.eq(sl:size(), 4, "slice size")
t.eq(bytes.all(sl), "4567", "slice contents")
t.eq(sl:read(2, 100), "67", "slice read is clipped to the window")

-- crc32 ------------------------------------------------------------------------

t.eq(crc32.of "", 0, "crc32 of empty string")
t.eq(crc32.of "123456789", 0xCBF43926, "crc32 check value")
t.eq(crc32.of "The quick brown fox jumps over the lazy dog", 0x414FA339, "crc32 of the pangram")
t.eq(crc32.update(crc32.of "12345", "6789"), 0xCBF43926, "crc32 is incremental")

-- inflate ----------------------------------------------------------------------

local small = "hello hello hello sononym"
t.eq(inflate.to_string(unhex "cb48cdc9c957c840228bf3f3f2f32a7301"), small, "fixed Huffman block")
t.eq(
  inflate.to_string(unhex "011900e6ff68656c6c6f2068656c6c6f2068656c6c6f20736f6e6f6e796d"),
  small,
  "stored block"
)

local words = { "kick", "snare", "hat", "909", "amen", "bass", "pad", "vox" }
local function gen_text(n)
  local out = {}
  for i = 0, n - 1 do
    out[#out + 1] = words[(i * 7 + math.floor(i / 3)) % 8 + 1]
    out[#out + 1] = (i % 5 ~= 0) and " " or "\n"
  end
  return table.concat(out)
end
local function gen_binary(n)
  local out = {}
  for i = 0, n - 1 do
    out[#out + 1] = string.char((i * 31 + math.floor(i / 8)) % 256)
  end
  return table.concat(out)
end

local expected_text = gen_text(20000)
t.eq(#expected_text, fixtures.dynamic.size, "generator matches the Python one (size)")
t.eq(crc32.of(expected_text), fixtures.dynamic.crc, "generator matches the Python one (crc)")
local got = inflate.to_string(unhex(fixtures.dynamic.hex))
t.eq(#got, fixtures.dynamic.size, "dynamic Huffman: size")
t.check(got == expected_text, "dynamic Huffman: contents")

local expected_bin = gen_binary(70000)
t.eq(crc32.of(expected_bin), fixtures.binary.crc, "binary generator matches the Python one")
local pieces, yields = 0, 0
local out = {}
local n = inflate.inflate(unhex(fixtures.binary.hex), function(chunk)
  pieces = pieces + 1
  out[#out + 1] = chunk
end, {
  yield = function()
    yields = yields + 1
  end,
})
t.eq(n, 70000, "binary: bytes written")
t.check(table.concat(out) == expected_bin, "binary: contents (window wrap-around)")
t.check(pieces >= 1, "binary: sink called")

t.fails(function()
  inflate.to_string(unhex "07")
end, "invalid block type", "rejects block type 3")
t.fails(function()
  inflate.to_string(unhex(fixtures.dynamic.hex):sub(1, 100))
end, "^inflate:", "rejects a truncated stream")

t.done()
