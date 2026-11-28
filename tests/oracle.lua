--[[
  Dev-only oracle: compare TrackSift's readers with Renoise's own importer.
  Not a unit test (needs Renoise). Load it into the running tool with
    python scripts/renoise.py eval @tests/oracle.lua
  then, for a COPY of a song (never an original):
    ORACLE.load("C:/.../scratch/copy.xm")      -- replaces the open song!
    ORACLE.compare("C:/.../scratch/copy.xm")   -- once the load has finished

  Samples are matched by content (frames + checksum), because importers group
  samples into instruments differently (IT instrument mode, for example).
]]

local formats = require "src.formats"
local crc32 = require "src.core.crc32"

ORACLE = {}

---@param path string
function ORACLE.load(path)
  renoise.app():load_song(path)
  return "loading"
end

---@param path string
---@return boolean
function ORACLE.loaded(path)
  local song = assert(renoise.song())
  return song ~= nil and song.file_name:gsub("\\", "/"):lower() == path:gsub("\\", "/"):lower()
end

---Quantise Renoise's float sample data to s16le like our decoder produces.
---@param buffer renoise.SampleBuffer
---@return string
local function renoise_pcm(buffer)
  local parts = {}
  local chunk = {}
  local frames, channels = buffer.number_of_frames, buffer.number_of_channels
  for f = 1, frames do
    for c = 1, channels do
      local v = math.floor(buffer:sample_data(c, f) * 32768 + 0.5)
      if v > 32767 then
        v = 32767
      elseif v < -32768 then
        v = -32768
      end
      v = v % 65536
      chunk[#chunk + 1] = string.char(v % 256, math.floor(v / 256))
    end
    if #chunk >= 4096 then
      parts[#parts + 1] = table.concat(chunk)
      chunk = {}
    end
  end
  parts[#parts + 1] = table.concat(chunk)
  return table.concat(parts)
end

---Effective playback rate of a Renoise sample at its base note.
local function effective_rate(sample)
  local semis = sample.transpose + sample.fine_tune / 128 + (48 - sample.sample_mapping.base_note)
  return sample.sample_buffer.sample_rate * 2 ^ (semis / 12)
end

---@param path string
---@return table report
function ORACLE.compare(path)
  assert(ORACLE.loaded(path), "song not loaded yet: " .. path)
  local song = assert(renoise.song())
  -- Renoise side, keyed by content.
  local theirs = {}
  local their_count = 0
  for _, inst in ipairs(song.instruments) do
    for _, s in ipairs(inst.samples) do
      local b = s.sample_buffer
      if b.has_sample_data and not s.is_slice_alias then
        local data = renoise_pcm(b)
        local key = ("%d:%08x"):format(b.number_of_frames, crc32.of(data))
        theirs[key] = theirs[key] or {}
        table.insert(theirs[key], {
          name = s.name,
          rate = effective_rate(s),
          loop = s.loop_mode,
          loop_start = s.loop_start,
          loop_end = s.loop_end,
          channels = b.number_of_channels,
        })
        their_count = their_count + 1
      end
    end
  end
  -- Our side.
  local h = assert(io.open(path, "rb"))
  local ours = assert(formats.read(require("src.core.bytes").file_source(h), path))
  local report = { matched = 0, ours = 0, theirs = their_count, mismatches = {} }
  local LOOP = {
    forward = renoise.Sample.LOOP_MODE_FORWARD,
    pingpong = renoise.Sample.LOOP_MODE_PING_PONG,
    backward = renoise.Sample.LOOP_MODE_REVERSE,
  }
  for _, inst in ipairs(ours.instruments) do
    for _, s in ipairs(inst.samples) do
      report.ours = report.ours + 1
      local data = s.decode()
      local key = ("%d:%08x"):format(s.frames, crc32.of(data))
      local list = theirs[key]
      local label = ("%d/%d %s"):format(inst.index, s.index, s.name)
      if not list or #list == 0 then
        table.insert(report.mismatches, label .. ": no Renoise sample with the same audio")
      else
        local t = table.remove(list, 1)
        report.matched = report.matched + 1
        if math.abs(t.rate - s.rate) / s.rate > 0.005 then
          table.insert(
            report.mismatches,
            ("%s: rate ours %d, Renoise %.1f"):format(label, s.rate, t.rate)
          )
        end
        local want_mode = s.loop and LOOP[s.loop.mode] or renoise.Sample.LOOP_MODE_OFF
        if t.loop ~= want_mode then
          table.insert(
            report.mismatches,
            ("%s: loop mode ours %s, Renoise %d"):format(
              label,
              s.loop and s.loop.mode or "off",
              t.loop
            )
          )
        elseif s.loop and (t.loop_start ~= s.loop.start + 1 or t.loop_end ~= s.loop.finish) then
          table.insert(
            report.mismatches,
            ("%s: loop ours %d-%d, Renoise %d-%d"):format(
              label,
              s.loop.start + 1,
              s.loop.finish,
              t.loop_start,
              t.loop_end
            )
          )
        end
      end
    end
  end
  h:close()
  return report
end

return "oracle ready"
