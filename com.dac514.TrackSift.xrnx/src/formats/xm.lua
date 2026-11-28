--[[
  FastTracker 2 (.xm). Instruments hold up to 16 samples; sample data is
  delta-coded 8- or 16-bit (or ModPlug ADPCM), optionally stereo (OpenMPT).
  Tuning (relative note + finetune) is baked into the playback rate.
]]

local bytes = require "src.core.bytes"
local names = require "src.core.names"
local pcm = require "src.core.pcm"
local pitch = require "src.core.pitch"

local u8, s8, u16, u32 = bytes.u8, bytes.s8, bytes.u16, bytes.u32

local M = {
  id = "xm",
  name = "FastTracker 2 (XM)",
  extensions = { "xm" },
}

function M.detect(head, _)
  return head:sub(1, 17) == "Extended Module: "
end

local LOOP = { [1] = "forward", [2] = "pingpong", [3] = "forward" }

---ModPlug ADPCM: 16 signed deltas, then two 4-bit indices per byte (low first).
---@param s string
---@param frames integer
---@return string signed 8-bit
local function unpack_adpcm(s, frames)
  local deltas = {}
  for i = 0, 15 do
    deltas[i] = s8(s, i)
  end
  local put, finish = pcm.builder()
  local acc = 0
  for i = 0, frames - 1 do
    local b = u8(s, 16 + math.floor(i / 2))
    local nibble = (i % 2 == 0) and (b % 16) or math.floor(b / 16)
    acc = (acc + deltas[nibble]) % 256
    put(acc)
  end
  return finish()
end

function M.read(src, ctx)
  local data = bytes.all(src)
  local header_size = u32(data, 60)
  local num_patterns = u16(data, 70)
  local num_instruments = u16(data, 72)
  local pos = 60 + header_size

  for _ = 1, num_patterns do
    local plen = u32(data, pos)
    local packed = u16(data, pos + 7)
    pos = pos + plen + packed
  end

  local instruments = {}
  for i = 1, num_instruments do
    if pos + 29 > #data then
      ctx.warn(("file ends before instrument %d"):format(i))
      break
    end
    local ihsize = u32(data, pos)
    local iname = names.display(bytes.text(data, pos + 4, 22))
    local nsamples = u16(data, pos + 27)
    if ihsize < 29 then
      ihsize = 29
    end
    if nsamples == 0 then
      pos = pos + ihsize
    else
      local shsize = u32(data, pos + 29)
      if shsize < 40 then
        shsize = 40
      end
      local keymap = {}
      for n = 0, 95 do
        keymap[n] = u8(data, pos + 33 + n) + 1
      end
      pos = pos + ihsize
      local headers = {}
      for k = 1, nsamples do
        local h = pos + (k - 1) * shsize
        headers[k] = {
          length = u32(data, h),
          loop_start = u32(data, h + 4),
          loop_len = u32(data, h + 8),
          volume = math.min(u8(data, h + 12), 64),
          finetune = s8(data, h + 13),
          type = u8(data, h + 14),
          panning = u8(data, h + 15),
          relnote = s8(data, h + 16),
          packing = u8(data, h + 17),
          name = names.display(bytes.text(data, h + 18, 22)),
        }
      end
      pos = pos + nsamples * shsize
      local samples = {}
      for k, h in ipairs(headers) do
        local is16 = h.type % 32 >= 16
        local stereo = h.type % 64 >= 32
        local adpcm = h.packing == 0xAD and not is16
        local stored = adpcm and (16 + math.ceil(h.length / 2)) or h.length
        local offset = pos
        pos = pos + stored
        local width = (is16 and 2 or 1) * (stereo and 2 or 1)
        local frames = math.floor(h.length / width)
        local available = math.max(0, math.min(stored, #data - offset))
        if available < stored then
          ctx.warn(("instrument %d sample %d truncated"):format(i, k))
          frames = adpcm and math.max(0, (available - 16) * 2) or math.floor(available / width)
        end
        if frames > 0 then
          local loop
          local mode = LOOP[h.type % 4]
          local bw = is16 and 2 or 1
          local ls, ll = math.floor(h.loop_start / bw), math.floor(h.loop_len / bw)
          if mode and ll > 0 and ls < frames then
            loop = { mode = mode, start = ls, finish = math.min(ls + ll, frames) }
          end
          local sname = h.name ~= "" and h.name or iname
          samples[#samples + 1] = {
            index = k,
            name = sname ~= "" and sname or ("Sample " .. k),
            kind = "pcm",
            frames = frames,
            rate = pitch.sane_rate(pitch.xm_rate(h.relnote, h.finetune)),
            channels = stereo and 2 or 1,
            bits = is16 and 16 or 8,
            loop = loop,
            base_note = pitch.RENOISE_C4,
            volume = h.volume / 64,
            panning = h.panning / 255,
            decode = function()
              local raw = data:sub(offset + 1, offset + available)
              local function mono(chunk)
                if adpcm then
                  return pcm.from_s8(unpack_adpcm(chunk, frames))
                elseif is16 then
                  return pcm.undelta16(chunk)
                end
                return pcm.from_s8(pcm.undelta8(chunk))
              end
              if stereo then
                local half = frames * (is16 and 2 or 1)
                return pcm.interleave(mono(raw:sub(1, half)), mono(raw:sub(half + 1, 2 * half)))
              end
              return mono(raw)
            end,
          }
        end
      end
      if #samples > 0 then
        instruments[#instruments + 1] = {
          index = i,
          name = iname ~= "" and iname or ("Instrument " .. i),
          samples = samples,
          keymap = keymap,
        }
      end
    end
  end
  return {
    title = names.display(bytes.text(data, 17, 20)),
    instruments = instruments,
  }
end

return M
