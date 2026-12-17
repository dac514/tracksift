--[[
  MMCMP ("ziRCONia") unpacker. Pure Lua.

  MMCMP is Olivier Lapicque's module packer from the ModPlug days: the file is a
  table of blocks, each stored or bit-packed (8- or 16-bit, optionally delta
  coded), whose sub-blocks are written at given positions of the unpacked file.
  Ported from OpenMPT's soundlib/ContainerMMCMP.cpp (BSD licence), with one
  deliberate difference: stored blocks with several sub-blocks read their data
  consecutively, as libmodplug does.
]]

local bytes = require "src.core.bytes"

local u8, u16, u32 = bytes.u8, bytes.u16, bytes.u32
local char, concat = string.char, table.concat
local floor = math.floor

local M = {}

M.MAGIC = "ziRCONia"

-- Unpacked size above which a file is refused (corrupt headers, memory).
M.MAX_SIZE = 256 * 1024 * 1024

local COMP, DELTA, BIT16, ABS16, ENDIAN = 0x0001, 0x0002, 0x0004, 0x0200, 0x0400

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

---@param flags integer
---@param bit integer
---@return boolean
local function has(flags, bit)
  return floor(flags / bit) % 2 == 1
end

---LSB-first bit reader over `data` from `first` (0-based) for `len` bytes.
---Returns nil once the data runs out, which ends the block (as in OpenMPT).
---@param data string
---@param first integer
---@param len integer
---@return fun(n: integer): integer|nil
local function bit_reader(data, first, len)
  local pos, stop = first + 1, math.min(first + len, #data)
  local buf, count = 0, 0
  return function(n)
    while count < n do
      if pos > stop then
        return nil
      end
      buf = buf + data:byte(pos) * 2 ^ count
      pos = pos + 1
      count = count + 8
    end
    local p = 2 ^ n
    local v = buf % p
    buf = floor(buf / p)
    count = count - n
    return v
  end
end

---Byte collector for one sub-block; pads with zeros up to `size`.
---@param size integer
---@return fun(b: integer) put
---@return fun(): string finish
---@return fun(): integer written
local function sink(size)
  local parts, buf, n, total = {}, {}, 0, 0
  local function put(b)
    n = n + 1
    buf[n] = b
    total = total + 1
    if n == 4096 then
      parts[#parts + 1] = char(unpack(buf, 1, n))
      n = 0
    end
  end
  local function finish()
    if n > 0 then
      parts[#parts + 1] = char(unpack(buf, 1, n))
      n = 0
    end
    local s = concat(parts)
    if #s < size then
      s = s .. string.rep("\0", size - #s)
    end
    return s
  end
  local function written()
    return total
  end
  return put, finish, written
end

---Is this the start of an MMCMP file?
---@param head string
---@return boolean
function M.detect(head)
  return head:sub(1, 8) == M.MAGIC and #head >= 24 and u16(head, 8) == 14
end

---Unpack a whole MMCMP file.
---@param data string the packed file
---@return string unpacked module
function M.unpack(data)
  if not M.detect(data) then
    error("not an MMCMP file", 0)
  end
  local nblocks = u16(data, 12)
  local filesize = u32(data, 14)
  local blktable = u32(data, 18)
  if nblocks == 0 or filesize == 0 or filesize > M.MAX_SIZE or blktable < 24 then
    error("MMCMP: bad header", 0)
  end
  if blktable + 4 * nblocks > #data then
    error("MMCMP: block table past the end of the file", 0)
  end

  local pieces = {} -- { pos = integer, data = string }, in write order
  local ptable = {} -- 8-bit value table; kept across blocks like OpenMPT
  for i = 0, 255 do
    ptable[i] = 0
  end

  ---@param p integer
  ---@param size integer
  local function check(p, size)
    if p >= filesize or size == 0 or size > filesize - p then
      error("MMCMP: sub-block outside the unpacked file", 0)
    end
  end

  for b = 0, nblocks - 1 do
    local blk = u32(data, blktable + 4 * b)
    if blk + 20 > #data then
      error("MMCMP: block past the end of the file", 0)
    end
    local pk_size = u32(data, blk + 4)
    local nsub = u16(data, blk + 12)
    local flags = u16(data, blk + 14)
    local tt_entries = u16(data, blk + 16)
    local numbits = u16(data, blk + 18)
    local subs = {}
    for s = 0, nsub - 1 do
      local at = blk + 20 + s * 8
      subs[s + 1] = { pos = u32(data, at), size = u32(data, at + 4) }
    end
    local mem = blk + 20 + nsub * 8
    if mem >= #data or (nsub == 0 and has(flags, COMP)) then
      error("MMCMP: empty or truncated block", 0)
    end

    if not has(flags, COMP) then
      -- Stored.
      for _, sb in ipairs(subs) do
        check(sb.pos, sb.size)
        local chunk = data:sub(mem + 1, mem + sb.size)
        if #chunk < sb.size then
          error("MMCMP: stored block truncated", 0)
        end
        pieces[#pieces + 1] = { pos = sb.pos, data = chunk }
        mem = mem + sb.size
      end
    elseif has(flags, BIT16) then
      if numbits > 15 then
        error("MMCMP: bad bit width", 0)
      end
      local read = bit_reader(data, mem + tt_entries, pk_size - tt_entries)
      local delta, abs16, swap = has(flags, DELTA), has(flags, ABS16), has(flags, ENDIAN)
      local oldval = 0
      local si = 1
      check(subs[si].pos, subs[si].size)
      local size = subs[si].size - subs[si].size % 2
      if size == 0 then
        error("MMCMP: empty sub-block", 0)
      end
      local put, finish, written = sink(subs[si].size)
      while true do
        local newval = 0x10000
        local d = read(numbits + 1)
        if not d then
          break
        end
        local command = CMD16[numbits]
        if d >= command then
          local fetch = FETCH16[numbits]
          local more = read(fetch)
          if not more then
            break
          end
          local newbits = more + (d - command) * 2 ^ fetch
          if newbits ~= numbits then
            numbits = newbits % 16
          else
            d = read(4)
            if not d then
              break
            end
            if d == 0x0F then
              local stop = read(1)
              if stop ~= 0 then
                break
              end
              newval = 0xFFFF
            else
              newval = 0xFFF0 + d
            end
          end
        else
          newval = d
        end
        if newval < 0x10000 then
          if newval % 2 == 1 then
            newval = -floor((newval + 1) / 2)
          else
            newval = floor(newval / 2)
          end
          if delta then
            newval = (newval + oldval) % 0x100000000
            oldval = newval
          elseif not abs16 then
            newval = (newval % 0x10000 + 0x8000) % 0x10000 -- xor 0x8000 on 16 bits
          end
          local lo, hi = newval % 256, floor(newval / 256) % 256
          if swap then
            put(hi)
            put(lo)
          else
            put(lo)
            put(hi)
          end
        end
        if written() >= size then
          pieces[#pieces + 1] = { pos = subs[si].pos, data = finish() }
          si = si + 1
          if si > nsub then
            break
          end
          check(subs[si].pos, subs[si].size)
          size = subs[si].size - subs[si].size % 2
          if size == 0 then
            error("MMCMP: empty sub-block", 0)
          end
          put, finish, written = sink(subs[si].size)
        end
      end
      if si <= nsub then
        pieces[#pieces + 1] = { pos = subs[si].pos, data = finish() }
      end
    else
      if tt_entries > 256 or numbits > 7 or mem + tt_entries > #data then
        error("MMCMP: bad 8-bit block", 0)
      end
      for i = 0, tt_entries - 1 do
        ptable[i] = u8(data, mem + i)
      end
      local read = bit_reader(data, mem + tt_entries, pk_size - tt_entries)
      local delta = has(flags, DELTA)
      local oldval = 0
      local si = 1
      check(subs[si].pos, subs[si].size)
      local size = subs[si].size
      local put, finish, written = sink(size)
      while true do
        local newval = 0x100
        local d = read(numbits + 1)
        if not d then
          break
        end
        local command = CMD8[numbits]
        if d >= command then
          local fetch = FETCH8[numbits]
          local more = read(fetch)
          if not more then
            break
          end
          local newbits = more + (d - command) * 2 ^ fetch
          if newbits ~= numbits then
            numbits = newbits % 8
          else
            d = read(3)
            if not d then
              break
            end
            if d == 7 then
              local stop = read(1)
              if stop ~= 0 then
                break
              end
              newval = 0xFF
            else
              newval = 0xF8 + d
            end
          end
        else
          newval = d
        end
        if newval < 256 then
          local n = ptable[newval]
          if delta then
            n = (n + oldval) % 256
            oldval = n
          end
          put(n)
        end
        if written() >= size then
          pieces[#pieces + 1] = { pos = subs[si].pos, data = finish() }
          si = si + 1
          if si > nsub then
            break
          end
          check(subs[si].pos, subs[si].size)
          size = subs[si].size
          put, finish, written = sink(size)
        end
      end
      if si <= nsub then
        pieces[#pieces + 1] = { pos = subs[si].pos, data = finish() }
      end
    end
  end

  -- Assemble. Sub-blocks normally tile the file in order; overlaps (later
  -- wins) and gaps (zeros) are handled anyway.
  local sorted = {}
  for i, p in ipairs(pieces) do
    sorted[i] = { pos = p.pos, data = p.data, order = i }
  end
  table.sort(sorted, function(a, b)
    if a.pos ~= b.pos then
      return a.pos < b.pos
    end
    return a.order < b.order
  end)
  local out, len = {}, 0
  local overlap = false
  for _, p in ipairs(sorted) do
    if p.pos < len then
      overlap = true
      break
    end
    if p.pos > len then
      out[#out + 1] = string.rep("\0", p.pos - len)
    end
    out[#out + 1] = p.data
    len = p.pos + #p.data
  end
  if not overlap then
    return concat(out)
  end
  local s = ""
  for _, p in ipairs(pieces) do
    if #s < p.pos then
      s = s .. string.rep("\0", p.pos - #s)
    end
    s = s:sub(1, p.pos) .. p.data .. s:sub(p.pos + #p.data + 1)
  end
  return s
end

return M
