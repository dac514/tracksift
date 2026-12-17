--[[
  Scream Tracker 3 (.s3m). Each "instrument" is a single sample (AdLib
  instruments have no sample data and are skipped). Samples are unsigned or
  signed (per file), 8- or 16-bit, optionally stereo (left block, then right).
]]

local bytes = require "src.core.bytes"
local names = require "src.core.names"
local pcm = require "src.core.pcm"
local pitch = require "src.core.pitch"

local u8, u16, u32 = bytes.u8, bytes.u16, bytes.u32

local M = {
  id = "s3m",
  name = "Scream Tracker 3 (S3M)",
  extensions = { "s3m" },
}

function M.detect(head, _)
  return head:sub(45, 48) == "SCRM"
end

function M.read(src, ctx)
  local data = bytes.all(src)
  local num_orders = u16(data, 32)
  local num_instruments = u16(data, 34)
  local signed = u16(data, 42) == 1
  local instruments = {}
  for i = 1, num_instruments do
    local p = u16(data, 96 + num_orders + (i - 1) * 2) * 16
    if p > 0 and p + 80 <= #data and u8(data, p) == 1 then
      local offset = (u8(data, p + 13) * 65536 + u16(data, p + 14)) * 16
      local length = u32(data, p + 16)
      local loop_begin = u32(data, p + 20)
      local loop_end = u32(data, p + 24)
      local volume = math.min(u8(data, p + 28), 64)
      local packed = u8(data, p + 30)
      local flags = u8(data, p + 31)
      local c2spd = u32(data, p + 32)
      local name = names.display(bytes.text(data, p + 48, 28))
      if name == "" then
        name = names.display(bytes.text(data, p + 1, 12))
      end
      local is16 = flags % 8 >= 4
      local stereo = flags % 4 >= 2
      local adpcm = packed == 4 and not is16 and not stereo
      if packed ~= 0 and not adpcm then
        ctx.warn(("sample %d uses unknown packing %d (skipped)"):format(i, packed))
      elseif length > 0 then
        local width = (is16 and 2 or 1)
        local need = adpcm and (16 + math.ceil(length / 2)) or length * width * (stereo and 2 or 1)
        local available = math.max(0, math.min(need, #data - offset))
        local frames = length
        if available < need then
          ctx.warn(("sample %d truncated"):format(i))
          frames = adpcm and math.max(0, (available - 16) * 2)
            or math.floor(available / (width * (stereo and 2 or 1)))
        end
        if frames > 0 then
          local loop
          if flags % 2 == 1 and loop_end > loop_begin and loop_begin < frames then
            loop = { mode = "forward", start = loop_begin, finish = math.min(loop_end, frames) }
          end
          local display = name ~= "" and name or ("Sample " .. i)
          instruments[#instruments + 1] = {
            index = i,
            name = display,
            samples = {
              {
                index = 1,
                name = display,
                kind = "pcm",
                frames = frames,
                rate = pitch.sane_rate(c2spd),
                channels = stereo and 2 or 1,
                bits = is16 and 16 or 8,
                loop = loop,
                base_note = pitch.RENOISE_C4,
                volume = volume / 64,
                decode = function()
                  if adpcm then
                    return pcm.from_s8(pcm.adpcm4(data:sub(offset + 1, offset + available), frames))
                  end
                  local function mono(at)
                    local raw = data:sub(at + 1, at + frames * width)
                    if is16 then
                      return signed and raw:sub(1, #raw - #raw % 2) or pcm.from_u16le(raw)
                    end
                    return signed and pcm.from_s8(raw) or pcm.from_u8(raw)
                  end
                  if stereo then
                    return pcm.interleave(mono(offset), mono(offset + length * width))
                  end
                  return mono(offset)
                end,
              },
            },
          }
        end
      end
    end
  end
  return {
    title = names.display(bytes.text(data, 0, 28)),
    instruments = instruments,
  }
end

return M
