--[[
  Impulse Tracker (.it). TrackSift lists IT *samples* (the audio), in sample
  order: in instrument mode several instruments can share one sample. A sample
  with no name borrows the name of the first instrument that plays it.
  Data: signed/unsigned, 8/16-bit, stereo (OpenMPT), IT214/IT215 compressed,
  ModPlug ADPCM (cvt 0xFF).

  OpenMPT's .mptm is the same layout with extra chunks after the samples (and,
  in very old files, the magic "tpm."); its external samples (cvt 0x80) and FM
  instruments (cvt 0x40) carry no audio here and are skipped.
]]

local bytes = require "src.core.bytes"
local itcomp = require "src.core.itcomp"
local names = require "src.core.names"
local pcm = require "src.core.pcm"
local pitch = require "src.core.pitch"

local u8, u16, u32 = bytes.u8, bytes.u16, bytes.u32

local M = {
  id = "it",
  name = "Impulse Tracker (IT, MPTM)",
  extensions = { "it", "mptm" },
}

local CVT_OPL, CVT_EXTERNAL, CVT_ADPCM = 0x40, 0x80, 0xFF

function M.detect(head, _)
  local magic = head:sub(1, 4)
  return magic == "IMPM" or magic == "tpm."
end

function M.read(src, ctx)
  local data = bytes.all(src)
  local num_orders = u16(data, 0x20)
  local num_instruments = u16(data, 0x22)
  local num_samples = u16(data, 0x24)
  local flags = u16(data, 0x2C)
  local instrument_mode = flags % 8 >= 4
  local ins_table = 0xC0 + num_orders
  -- MPTM files from OpenMPT 1.17.02.46 - 1.17.02.48 store the order list as a
  -- 16-bit 0, a 32-bit count and 32-bit entries (OpenMPT's Load_it.cpp).
  local cwtv = u16(data, 0x28)
  if cwtv > 0x88A and cwtv <= 0x88D then
    local is_mptm = data:sub(1, 4) == "tpm."
    if not is_mptm and #data >= 4 then
      local tail = u32(data, #data - 4)
      is_mptm = tail >= 0x100 and tail + 3 <= #data and data:sub(tail + 1, tail + 3) == "228"
    end
    if is_mptm then
      if u16(data, 0xC0) ~= 0 then
        error("unknown MPTM order list layout", 0)
      end
      ins_table = 0xC0 + 6 + u32(data, 0xC2) * 4
    end
  end
  local smp_table = ins_table + num_instruments * 4

  -- First instrument name that maps to each sample (instrument mode only).
  local borrowed = {}
  if instrument_mode then
    for i = 1, num_instruments do
      local p = u32(data, ins_table + (i - 1) * 4)
      if p > 0 and p + 0x130 <= #data and data:sub(p + 1, p + 4) == "IMPI" then
        local iname = names.display(bytes.text(data, p + 0x20, 26))
        if iname ~= "" then
          for n = 0, 119 do
            local s = u8(data, p + 0x40 + n * 2 + 1)
            if s > 0 and not borrowed[s] then
              borrowed[s] = iname
            end
          end
        end
      end
    end
  end

  local instruments = {}
  for i = 1, num_samples do
    local p = u32(data, smp_table + (i - 1) * 4)
    if p > 0 and p + 0x50 <= #data and data:sub(p + 1, p + 4) == "IMPS" then
      local sflags = u8(data, p + 0x12)
      local volume = math.min(u8(data, p + 0x13), 64)
      local name = names.display(bytes.text(data, p + 0x14, 26))
      local cvt = u8(data, p + 0x2E)
      local length = u32(data, p + 0x30)
      local loop_begin = u32(data, p + 0x34)
      local loop_end = u32(data, p + 0x38)
      local c5speed = u32(data, p + 0x3C)
      local sus_begin = u32(data, p + 0x40)
      local sus_end = u32(data, p + 0x44)
      local offset = u32(data, p + 0x48)
      local has_data = sflags % 2 == 1
      local is16 = sflags % 4 >= 2
      local stereo = sflags % 8 >= 4
      local compressed = sflags % 16 >= 8
      local signed = cvt % 2 == 1
      local it215 = cvt % 8 >= 4
      local adpcm = cvt == CVT_ADPCM and not is16 and not compressed
      if adpcm then
        stereo = false
      end
      if cvt == CVT_EXTERNAL or cvt == CVT_OPL then
        if length > 0 then
          ctx.warn(
            ("sample %d is %s (skipped)"):format(
              i,
              cvt == CVT_EXTERNAL and "an external file" or "an FM instrument"
            )
          )
        end
      elseif has_data and length > 0 then
        local loop
        if sflags % 32 >= 16 and loop_end > loop_begin and loop_begin < length then
          loop = {
            mode = sflags % 128 >= 64 and "pingpong" or "forward",
            start = loop_begin,
            finish = math.min(loop_end, length),
          }
        elseif sflags % 64 >= 32 and sus_end > sus_begin and sus_begin < length then
          -- Only a sustain loop: keep it as the loop, it is what you hear while held.
          loop = {
            mode = sflags % 256 >= 128 and "pingpong" or "forward",
            start = sus_begin,
            finish = math.min(sus_end, length),
          }
        end
        if not compressed then
          local need = adpcm and (16 + math.ceil(length / 2))
            or length * (is16 and 2 or 1) * (stereo and 2 or 1)
          if offset + need > #data then
            ctx.warn(("sample %d truncated"):format(i))
          end
        end
        if name == "" then
          name = borrowed[i] or names.display(bytes.text(data, p + 4, 12))
        end
        local display = name ~= "" and name or ("Sample " .. i)
        local width = is16 and 2 or 1
        instruments[#instruments + 1] = {
          index = i,
          name = display,
          samples = {
            {
              index = 1,
              name = display,
              kind = "pcm",
              frames = length,
              rate = pitch.sane_rate(c5speed),
              channels = stereo and 2 or 1,
              bits = is16 and 16 or 8,
              loop = loop,
              base_note = pitch.RENOISE_C4,
              volume = volume / 64,
              decode = function(yield)
                if adpcm then
                  local raw = data:sub(offset + 1, offset + 16 + math.ceil(length / 2))
                  return pcm.from_s8(pcm.adpcm4(raw, length))
                end
                local function plain(at)
                  local raw = data:sub(at + 1, at + length * width)
                  -- Truncated data: pad with silence so frames stay consistent.
                  local whole = math.floor(#raw / width)
                  if whole < length then
                    local silence = signed and string.rep("\0", width)
                      or (is16 and "\0\128" or "\128")
                    raw = raw:sub(1, whole * width) .. string.rep(silence, length - whole)
                  end
                  if is16 then
                    return signed and raw or pcm.from_u16le(raw)
                  end
                  return signed and pcm.from_s8(raw) or pcm.from_u8(raw)
                end
                if compressed then
                  local left, next_pos = itcomp.decompress(data, offset, length, is16, it215, yield)
                  if stereo then
                    local right = itcomp.decompress(data, next_pos, length, is16, it215, yield)
                    return pcm.interleave(left, right)
                  end
                  return left
                end
                if stereo then
                  return pcm.interleave(plain(offset), plain(offset + length * width))
                end
                return plain(offset)
              end,
            },
          },
        }
      end
    end
  end
  return {
    title = names.display(bytes.text(data, 4, 26)),
    instruments = instruments,
  }
end

return M
