--[[
  Raw DEFLATE decoder (RFC 1951), pure Lua for LuaJIT. Renoise's API has no zip
  support, and XRNS songs store most samples deflated.

  Output is streamed to a `sink(chunk)` in pieces of about 256 KB, and an
  optional `yield()` is called between pieces so long entries can run inside a
  coroutine without stalling Renoise.
]]

local bit = require "bit"
local band, bor, lshift, rshift = bit.band, bit.bor, bit.lshift, bit.rshift
local byte, char, concat = string.byte, string.char, table.concat
local unpack = unpack

local M = {}

-- stylua: ignore start
local LEN_BASE = { [0] = 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59,
  67, 83, 99, 115, 131, 163, 195, 227, 258 }
local LEN_EXTRA = { [0] = 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4,
  5, 5, 5, 5, 0 }
local DIST_BASE = { [0] = 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385,
  513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577 }
local DIST_EXTRA = { [0] = 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10,
  10, 11, 11, 12, 12, 13, 13 }
local CL_ORDER = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }
-- stylua: ignore end

local FLUSH_BYTES = 4096 -- bytes per string.char(unpack(...)) call
local SINK_BYTES = 262144 -- bytes per sink() call (and per yield)

---@param code integer
---@param len integer
---@return integer
local function reverse(code, len)
  local r = 0
  for _ = 1, len do
    r = bor(lshift(r, 1), band(code, 1))
    code = rshift(code, 1)
  end
  return r
end

---Build a direct lookup table for a canonical Huffman code. Entries are
---`symbol * 16 + length`, indexed by the next `maxlen` input bits (LSB first).
---@param lengths table<integer, integer> code length per symbol, 0-based
---@param n integer number of symbols
---@return table<integer, integer>|nil table, integer maxlen
local function build(lengths, n)
  local count = {}
  for l = 0, 15 do
    count[l] = 0
  end
  local maxlen = 0
  for s = 0, n - 1 do
    local l = lengths[s] or 0
    if l > 0 then
      count[l] = count[l] + 1
      if l > maxlen then
        maxlen = l
      end
    end
  end
  if maxlen == 0 then
    return nil, 0
  end
  count[0] = 0
  local next_code = {}
  local code = 0
  for l = 1, maxlen do
    code = lshift(code + count[l - 1], 1)
    next_code[l] = code
  end
  local t = {}
  local size = lshift(1, maxlen)
  for s = 0, n - 1 do
    local l = lengths[s] or 0
    if l > 0 then
      local c = next_code[l]
      next_code[l] = c + 1
      local v = s * 16 + l
      for k = reverse(c, l), size - 1, lshift(1, l) do
        t[k] = v
      end
    end
  end
  return t, maxlen
end

local FIXED_L, FIXED_LMAX, FIXED_D, FIXED_DMAX
do
  local l = {}
  for s = 0, 143 do
    l[s] = 8
  end
  for s = 144, 255 do
    l[s] = 9
  end
  for s = 256, 279 do
    l[s] = 7
  end
  for s = 280, 287 do
    l[s] = 8
  end
  FIXED_L, FIXED_LMAX = build(l, 288)
  local d = {}
  for s = 0, 29 do
    d[s] = 5
  end
  FIXED_D, FIXED_DMAX = build(d, 30)
end

---@class InflateOptions
---@field yield fun()? called between output pieces
---@field offset integer? 0-based start offset of the stream inside `data`

---Decode a raw DEFLATE stream.
---@param data string compressed bytes
---@param sink fun(chunk: string)
---@param opts InflateOptions?
---@return integer bytes_written
function M.inflate(data, sink, opts)
  opts = opts or {}
  local yield = opts.yield
  local pos = (opts.offset or 0) + 1
  local limit = #data + 4 -- reading a few padding bytes is fine; more means truncation
  local bitbuf, bitcnt = 0, 0
  local win = {} -- 32 KB ring buffer of output bytes
  local wp = 0
  local ob, on = {}, 0
  local parts, pn, plen = {}, 0, 0
  local written = 0

  local function flush(final)
    if on > 0 then
      pn = pn + 1
      parts[pn] = char(unpack(ob, 1, on))
      plen = plen + on
      on = 0
    end
    if pn > 0 and (final or plen >= SINK_BYTES) then
      sink(concat(parts, "", 1, pn))
      written = written + plen
      for i = 1, pn do
        parts[i] = nil
      end
      pn, plen = 0, 0
      if yield and not final then
        yield()
      end
    end
  end

  local function need(n)
    while bitcnt < n do
      if pos > limit then
        error("inflate: unexpected end of data", 0)
      end
      bitbuf = bor(bitbuf, lshift(byte(data, pos) or 0, bitcnt))
      pos = pos + 1
      bitcnt = bitcnt + 8
    end
  end

  local function take(n)
    need(n)
    local v = band(bitbuf, lshift(1, n) - 1)
    bitbuf = rshift(bitbuf, n)
    bitcnt = bitcnt - n
    return v
  end

  ---@param t table<integer, integer>
  ---@param maxlen integer
  local function decode(t, maxlen)
    need(maxlen)
    local e = t[band(bitbuf, lshift(1, maxlen) - 1)]
    if not e then
      error("inflate: invalid Huffman code", 0)
    end
    local l = band(e, 15)
    bitbuf = rshift(bitbuf, l)
    bitcnt = bitcnt - l
    return rshift(e, 4)
  end

  local final
  repeat
    final = take(1)
    local btype = take(2)
    if btype == 0 then
      -- Stored: drop the partial byte, give back whole bytes already buffered.
      local drop = bitcnt % 8
      pos = pos - (bitcnt - drop) / 8
      bitbuf, bitcnt = 0, 0
      local a, b, c, d = byte(data, pos, pos + 3)
      if not d then
        error("inflate: unexpected end of data", 0)
      end
      local n = a + b * 256
      if n + c + d * 256 ~= 65535 then
        error("inflate: corrupt stored block", 0)
      end
      pos = pos + 4
      if pos + n - 1 > #data then
        error("inflate: unexpected end of data", 0)
      end
      for i = pos, pos + n - 1 do
        local v = byte(data, i)
        win[wp] = v
        wp = band(wp + 1, 32767)
        on = on + 1
        ob[on] = v
        if on == FLUSH_BYTES then
          flush(false)
        end
      end
      pos = pos + n
    elseif btype == 1 or btype == 2 then
      local lt, lmax, dt, dmax
      if btype == 1 then
        lt, lmax, dt, dmax = FIXED_L, FIXED_LMAX, FIXED_D, FIXED_DMAX
      else
        local hlit = take(5) + 257
        local hdist = take(5) + 1
        local hclen = take(4) + 4
        local cl = {}
        for i = 0, 18 do
          cl[i] = 0
        end
        for i = 1, hclen do
          cl[CL_ORDER[i]] = take(3)
        end
        local ct, cmax = build(cl, 19)
        if not ct then
          error("inflate: empty code length code", 0)
        end
        local lens = {}
        local i, count = 0, hlit + hdist
        while i < count do
          local sym = decode(ct, cmax)
          if sym < 16 then
            lens[i] = sym
            i = i + 1
          else
            local rep, v
            if sym == 16 then
              if i == 0 then
                error("inflate: repeat with no previous length", 0)
              end
              rep, v = 3 + take(2), lens[i - 1]
            elseif sym == 17 then
              rep, v = 3 + take(3), 0
            else
              rep, v = 11 + take(7), 0
            end
            if i + rep > count then
              error("inflate: too many code lengths", 0)
            end
            for _ = 1, rep do
              lens[i] = v
              i = i + 1
            end
          end
        end
        local ll, dl = {}, {}
        for k = 0, hlit - 1 do
          ll[k] = lens[k]
        end
        for k = 0, hdist - 1 do
          dl[k] = lens[hlit + k]
        end
        lt, lmax = build(ll, hlit)
        dt, dmax = build(dl, hdist)
        if not lt then
          error("inflate: empty literal/length code", 0)
        end
      end
      ---@cast lt table<integer, integer>
      while true do
        local sym = decode(lt, lmax)
        if sym < 256 then
          win[wp] = sym
          wp = band(wp + 1, 32767)
          on = on + 1
          ob[on] = sym
          if on == FLUSH_BYTES then
            flush(false)
          end
        elseif sym == 256 then
          break
        else
          sym = sym - 257
          if sym > 28 or not dt then
            error("inflate: invalid length symbol", 0)
          end
          local length = LEN_BASE[sym]
          local ex = LEN_EXTRA[sym]
          if ex > 0 then
            length = length + take(ex)
          end
          local dsym = decode(dt, dmax)
          if dsym > 29 then
            error("inflate: invalid distance symbol", 0)
          end
          local dist = DIST_BASE[dsym]
          local dex = DIST_EXTRA[dsym]
          if dex > 0 then
            dist = dist + take(dex)
          end
          local src = wp - dist
          for _ = 1, length do
            local v = win[band(src, 32767)]
            if v == nil then
              error("inflate: distance too far back", 0)
            end
            src = src + 1
            win[wp] = v
            wp = band(wp + 1, 32767)
            on = on + 1
            ob[on] = v
            if on == FLUSH_BYTES then
              flush(false)
            end
          end
        end
      end
    else
      error("inflate: invalid block type", 0)
    end
  until final == 1
  flush(true)
  return written
end

---Decode a whole stream into a string (tests and small entries).
---@param data string
---@return string
function M.to_string(data)
  local out = {}
  M.inflate(data, function(chunk)
    out[#out + 1] = chunk
  end)
  return concat(out)
end

return M
