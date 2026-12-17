--[[
  Test-only builders for synthetic files: zip archives and tracker modules.
  Nothing here ships; nothing here comes from real songs.
]]

local bytes = require "src.core.bytes"
local crc32 = require "src.core.crc32"
local le16, le32 = bytes.le16, bytes.le32

local M = {}

---Fixed-width, NUL-padded text field.
---@param s string
---@param n integer
---@return string
function M.field(s, n)
  s = s:sub(1, n)
  return s .. string.rep("\0", n - #s)
end

---@class TestZipEntry
---@field name string
---@field data string? uncompressed contents (stored)
---@field deflated string? raw deflate stream (method 8); then `size` and `crc` are required
---@field size integer?
---@field crc integer?

---Build a zip archive.
---@param entries TestZipEntry[]
---@return string
function M.zip(entries)
  local body, central = {}, {}
  local offset = 0
  for _, e in ipairs(entries) do
    local method, payload, size, crc
    if e.deflated then
      method, payload, size, crc = 8, e.deflated, assert(e.size), assert(e.crc)
    else
      method, payload, size, crc = 0, e.data or "", #(e.data or ""), crc32.of(e.data or "")
    end
    local lh = "PK\3\4"
      .. le16(20)
      .. le16(0)
      .. le16(method)
      .. le16(0)
      .. le16(0)
      .. le32(crc)
      .. le32(#payload)
      .. le32(size)
      .. le16(#e.name)
      .. le16(0)
      .. e.name
    central[#central + 1] = "PK\1\2"
      .. le16(20)
      .. le16(20)
      .. le16(0)
      .. le16(method)
      .. le16(0)
      .. le16(0)
      .. le32(crc)
      .. le32(#payload)
      .. le32(size)
      .. le16(#e.name)
      .. le16(0)
      .. le16(0)
      .. le16(0)
      .. le16(0)
      .. le32(0)
      .. le32(offset)
      .. e.name
    body[#body + 1] = lh .. payload
    offset = offset + #lh + #payload
  end
  local cd = table.concat(central)
  return table.concat(body)
    .. cd
    .. "PK\5\6"
    .. le16(0)
    .. le16(0)
    .. le16(#entries)
    .. le16(#entries)
    .. le32(#cd)
    .. le32(offset)
    .. le16(0)
end

---@class TestModSample
---@field name string
---@field data string signed 8-bit, or the stored bytes (e.g. "ADPCM" + table + nibbles)
---@field length integer? sample length in bytes when `data` is not plain PCM
---@field finetune integer?
---@field volume integer?
---@field loop_start integer? bytes
---@field loop_len integer? bytes

---Build a 31-sample ProTracker module with one empty pattern.
---@param title string
---@param samples TestModSample[]
---@param sig string? signature (default "M.K.")
---@return string
function M.mod(title, samples, sig)
  local be16 = function(n)
    return string.char(math.floor(n / 256) % 256, n % 256)
  end
  local parts = { M.field(title, 20) }
  for i = 1, 31 do
    local s = samples[i]
    if s then
      parts[#parts + 1] = M.field(s.name, 22)
        .. be16((s.length or #s.data) / 2)
        .. string.char((s.finetune or 0) % 16, s.volume or 64)
        .. be16((s.loop_start or 0) / 2)
        .. be16(math.max(1, (s.loop_len or 0) / 2))
    else
      parts[#parts + 1] = string.rep("\0", 22) .. be16(0) .. "\0\64" .. be16(0) .. be16(1)
    end
  end
  parts[#parts + 1] = "\1\127" .. string.rep("\0", 128) .. (sig or "M.K.")
  local channels = tonumber((sig or ""):match "^(%d+)C") or 4
  parts[#parts + 1] = string.rep("\0", 64 * channels * 4)
  for i = 1, 31 do
    if samples[i] then
      parts[#parts + 1] = samples[i].data
    end
  end
  return table.concat(parts)
end

---@param n integer
---@param size integer
---@return string
local function zeros(n, size)
  return string.rep("\0", size - n)
end

---Pad `s` with NULs to `size` bytes.
---@param s string
---@param size integer
---@return string
function M.padded(s, size)
  assert(#s <= size, "field too long")
  return s .. zeros(#s, size)
end

---@class TestXmSample
---@field name string
---@field pcm string? raw signed 8-bit or s16le (not delta coded); omit with `raw`
---@field bits integer? 8 or 16
---@field relnote integer?
---@field finetune integer?
---@field loop integer? 0 none, 1 forward, 2 pingpong
---@field loop_start integer? bytes
---@field loop_len integer? bytes
---@field raw string? stored bytes as-is (with `length` and `packing`, e.g. ADPCM)
---@field length integer? length field when `raw` is given
---@field packing integer? header byte 17 (0xAD = ModPlug ADPCM)

---XM sample headers (40 bytes each) and their delta-coded data.
---@param samples TestXmSample[]
---@return string headers, string data
function M.xm_samples(samples)
  local headers, datas = {}, {}
  for _, smp in ipairs(samples) do
    local is16 = smp.bits == 16
    local data = smp.raw
    local plain = smp.pcm or ""
    if not data then
      local delta = {}
      local prev = 0
      if is16 then
        for i = 1, #plain - 1, 2 do
          local v = plain:byte(i) + plain:byte(i + 1) * 256
          local d = (v - prev) % 65536
          prev = v
          delta[#delta + 1] = le16(d)
        end
      else
        for i = 1, #plain do
          local v = plain:byte(i)
          delta[#delta + 1] = string.char((v - prev) % 256)
          prev = v
        end
      end
      data = table.concat(delta)
    end
    datas[#datas + 1] = data
    headers[#headers + 1] = le32(smp.length or #plain)
      .. le32(smp.loop_start or 0)
      .. le32(smp.loop_len or 0)
      .. string.char(64, (smp.finetune or 0) % 256, (smp.loop or 0) + (is16 and 16 or 0), 128)
      .. string.char((smp.relnote or 0) % 256, smp.packing or 0)
      .. M.field(smp.name, 22)
  end
  return table.concat(headers), table.concat(datas)
end

---Build an XM with one instrument per entry of `instruments` (each a sample list).
---@param title string
---@param instruments { name: string, samples: TestXmSample[] }[]
---@return string
function M.xm(title, instruments)
  local parts = {
    "Extended Module: " .. M.field(title, 20) .. "\26" .. M.field("test", 20) .. le16(0x104),
  }
  local header = le32(276)
    .. le16(1)
    .. le16(0)
    .. le16(4)
    .. le16(0) -- patterns
    .. le16(#instruments)
    .. le16(1)
    .. le16(6)
    .. le16(125)
  parts[#parts + 1] = M.padded(header, 276)
  for _, inst in ipairs(instruments) do
    local ih = le32(263) .. M.field(inst.name, 22) .. "\0" .. le16(#inst.samples) .. le32(40)
    parts[#parts + 1] = M.padded(ih, 263)
    local headers, data = M.xm_samples(inst.samples)
    parts[#parts + 1] = headers
    parts[#parts + 1] = data
  end
  return table.concat(parts)
end

---Build an XI (FastTracker 2 instrument). Every key plays sample 1.
---@param name string
---@param samples TestXmSample[]
---@return string
function M.xi(name, samples)
  local head = "Extended Instrument: "
    .. M.field(name, 22)
    .. "\26"
    .. M.field("test", 20)
    .. le16(0x102)
  head = M.padded(head, 296) .. le16(#samples)
  local headers, data = M.xm_samples(samples)
  return head .. headers .. data
end

---Build an S3M (unsigned samples, ffi 2) with 8-bit mono samples.
---@param title string
---@param samples { name: string, pcm: string, c2spd: integer?, loop_begin: integer?, loop_end: integer?, pack: integer?, length: integer? }[] pcm: unsigned 8-bit, or the stored bytes when `pack` is set (with `length` in frames)
---@return string
function M.s3m(title, samples)
  local n = #samples
  local head = M.field(title, 28)
    .. "\26\16\0\0"
    .. le16(2)
    .. le16(n)
    .. le16(0)
    .. le16(0)
    .. le16(0x1320)
    .. le16(2)
    .. "SCRM"
  head = M.padded(head, 96) .. "\255\255"
  local pp_at = #head
  local first = math.ceil((pp_at + 2 * n) / 16) * 16
  local headers_size = n * 80
  local data_at = math.ceil((first + headers_size) / 16) * 16
  local pointers, headers, datas = {}, {}, {}
  local at = data_at
  for i, smp in ipairs(samples) do
    pointers[i] = le16((first + (i - 1) * 80) / 16)
    local seg = at / 16
    local flags = (smp.loop_end and 1 or 0)
    headers[i] = "\1"
      .. M.field("", 12)
      .. string.char(math.floor(seg / 65536))
      .. le16(seg % 65536)
      .. le32(smp.length or #smp.pcm)
      .. le32(smp.loop_begin or 0)
      .. le32(smp.loop_end or 0)
      .. string.char(64, 0, smp.pack or 0, flags)
      .. le32(smp.c2spd or 8363)
      .. M.field("", 12)
      .. M.field(smp.name, 28)
      .. "SCRS"
    local padded_len = math.ceil(#smp.pcm / 16) * 16
    datas[i] = M.padded(smp.pcm, padded_len)
    at = at + padded_len
  end
  local out = head .. table.concat(pointers)
  out = M.padded(out, first) .. table.concat(headers)
  out = M.padded(out, data_at) .. table.concat(datas)
  return out
end

---LSB-first bit writer.
---@return fun(value: integer, width: integer), fun(): string
function M.bitwriter()
  local out, acc, n = {}, 0, 0
  local function put(value, width)
    for b = 0, width - 1 do
      if math.floor(value / 2 ^ b) % 2 == 1 then
        acc = acc + 2 ^ n
      end
      n = n + 1
      if n == 8 then
        out[#out + 1] = string.char(acc)
        acc, n = 0, 0
      end
    end
  end
  local function finish()
    if n > 0 then
      out[#out + 1] = string.char(acc)
    end
    return table.concat(out)
  end
  return put, finish
end

---Wrap a bit stream as one IT compressed block.
---@param stream string
---@return string
function M.it_block(stream)
  return le16(#stream) .. stream
end

---Compress samples IT214/IT215-style using only the widest bit width.
---@param values integer[] sample values (signed 8 or 16 bit)
---@param is16 boolean
---@param it215 boolean
---@return string
function M.it_compress(values, is16, it215)
  local mod = is16 and 65536 or 256
  local width = is16 and 17 or 9
  local put, finish = M.bitwriter()
  local p1, p2 = 0, 0
  for _, v in ipairs(values) do
    local d1 = (v - p1) % mod
    local stored = d1
    if it215 then
      stored = (d1 - p2) % mod
    end
    p1, p2 = v % mod, d1
    put(stored, width)
  end
  return M.it_block(finish())
end

---@class TestItSample
---@field name string
---@field values integer[] signed sample values
---@field bits integer? 8 or 16
---@field compressed boolean?
---@field it215 boolean?
---@field c5speed integer?
---@field loop { start: integer, finish: integer, pingpong: boolean? }?
---@field raw string? stored bytes as-is (then `length` and `cvt` describe them)
---@field length integer?
---@field cvt integer?

---Build an IT in sample mode.
---@param title string
---@param samples TestItSample[]
---@param opts { magic: string?, cwtv: integer?, orders: string? }? header overrides (old MPTM)
---@return string
function M.it(title, samples, opts)
  opts = opts or {}
  local n = #samples
  local head = (opts.magic or "IMPM")
    .. M.field(title, 26)
    .. le16(0x1004)
    .. le16(1) -- orders
    .. le16(0) -- instruments
    .. le16(n)
    .. le16(0) -- patterns
    .. le16(opts.cwtv or 0x0214)
    .. le16(0x0214)
    .. le16(1) -- flags: stereo, sample mode
  head = M.padded(head, 0xC0) .. (opts.orders or "\255")
  local table_at = #head
  local headers_at = table_at + n * 4
  local data_at = headers_at + n * 0x50
  local offsets, headers, datas = {}, {}, {}
  local at = data_at
  for i, smp in ipairs(samples) do
    local is16 = smp.bits == 16
    local data
    if smp.raw then
      data = smp.raw
    elseif smp.compressed then
      data = M.it_compress(smp.values, is16, smp.it215 or false)
    else
      local raw = {}
      for _, v in ipairs(smp.values) do
        raw[#raw + 1] = is16 and le16(v % 65536) or string.char(v % 256)
      end
      data = table.concat(raw)
    end
    local flags = 1 + (is16 and 2 or 0) + (smp.compressed and 8 or 0)
    if smp.loop then
      flags = flags + 16 + (smp.loop.pingpong and 64 or 0)
    end
    local cvt = smp.cvt or (1 + (smp.it215 and 4 or 0))
    offsets[i] = le32(headers_at + (i - 1) * 0x50)
    headers[i] = "IMPS"
      .. M.field("", 12)
      .. "\0\64"
      .. string.char(flags, 64)
      .. M.field(smp.name, 26)
      .. string.char(cvt, 0)
      .. le32(smp.length or #smp.values)
      .. le32(smp.loop and smp.loop.start or 0)
      .. le32(smp.loop and smp.loop.finish or 0)
      .. le32(smp.c5speed or 8363)
      .. le32(0)
      .. le32(0)
      .. le32(at)
      .. "\0\0\0\0"
    datas[i] = data
    at = at + #data
  end
  return head .. table.concat(offsets) .. table.concat(headers) .. table.concat(datas)
end

return M
