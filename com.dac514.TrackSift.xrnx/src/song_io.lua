--[[
  Getting a sample into the open song: preview and "Add to song".

  * A sample is first staged as a file in TrackSift's own data folder (WAV for
    tracker PCM, the original FLAC/OGG/WAV bytes for XRNS), then loaded with
    `SampleBuffer:load_from`. Song files on disk are never touched.
  * Preview uses one scratch instrument named `[TrackSift Preview]`, appended at
    the end and removed when the dialog closes.
  * "Add to song" appends a new instrument after the last one (before the
    preview instrument), so instrument numbers used by patterns never shift and
    no existing instrument is changed.
]]

local io_env = require "src.renoise_io"
local paths = require "src.core.paths"
local pitch = require "src.core.pitch"
local wav = require "src.core.wav"

local M = {}

M.PREVIEW_NAME = "[TrackSift Preview]"
M.PREVIEW_TRACK = "[TrackSift Preview]"

local stage_counter = 0

---Write the sample to a temp file and return its path.
---@param sample TrackSiftSample
---@return string path
function M.stage(sample)
  local dir = paths.join(io_env.data_dir(), "staging")
  local writer = io_env.writer { io_env.data_dir() }
  stage_counter = stage_counter % 8 + 1 -- a few rotating names: Renoise may still read the last one
  local ext = sample.kind == "file" and (sample.ext or "wav") or "wav"
  local path = paths.join(dir, ("sample-%d.%s"):format(stage_counter, ext))
  if sample.kind == "pcm" then
    local decode = sample.decode --[[@as fun(yield: fun()?): string]]
    writer:write(
      path,
      wav.encode {
        rate = sample.rate or pitch.BASE_RATE,
        channels = sample.channels or 1,
        pcm = decode(),
        root_note = (sample.base_note or 48) + 12,
        loop = sample.loop,
      }
    )
  else
    local h = writer:open(path)
    local ok, err = pcall(function()
      local copy = sample.copy --[[@as fun(sink: fun(chunk: string), yield: fun()?)]]
      copy(function(chunk)
        h:write(chunk)
      end)
    end)
    h:close()
    if not ok then
      error(err, 0)
    end
  end
  return path
end

---@return integer|nil index of the preview instrument
function M.preview_index()
  local song = renoise.song()
  if not song then
    return nil
  end
  for i = #song.instruments, 1, -1 do
    if song.instruments[i].name == M.PREVIEW_NAME then
      return i
    end
  end
  return nil
end

local playing -- { instrument = i, track = t, note = n }

function M.stop()
  local song = renoise.song()
  if playing and song then
    pcall(function()
      song:trigger_instrument_note_off(playing.instrument, playing.track, playing.note)
    end)
  end
  playing = nil
end

---Remove every preview instrument and preview track (also stale ones).
function M.remove_preview()
  M.stop()
  local song = renoise.song()
  if not song then
    return
  end
  for i = #song.instruments, 1, -1 do
    if song.instruments[i].name == M.PREVIEW_NAME and #song.instruments > 1 then
      song:delete_instrument_at(i)
    end
  end
  for i = song.sequencer_track_count, 1, -1 do
    if song.tracks[i].name == M.PREVIEW_TRACK and song.sequencer_track_count > 1 then
      song:delete_track_at(i)
    end
  end
end

---TrackSift's own preview track: no effects, 0 dB, centred, so the preview
---sounds like the sample itself (whatever the selected track does). It is
---removed with the preview instrument. Master effects still apply; the API has
---no way around them.
---@return integer track index
function M.preview_track()
  local song = assert(renoise.song(), "no song")
  for i = 1, song.sequencer_track_count do
    if song.tracks[i].name == M.PREVIEW_TRACK then
      return i
    end
  end
  local index = song.sequencer_track_count + 1
  song:insert_track_at(index)
  song.tracks[index].name = M.PREVIEW_TRACK
  return index
end

---Copy TrackSift's sample properties onto a Renoise sample.
---@param target renoise.Sample
---@param sample TrackSiftSample
---@param name string
local function apply(target, sample, name)
  target.name = name
  local frames = target.sample_buffer.has_sample_data and target.sample_buffer.number_of_frames or 0
  local loop = sample.loop
  if loop and frames > 0 and loop.finish > loop.start then
    local start = math.max(1, math.min(loop.start + 1, frames))
    local finish = math.max(start, math.min(loop.finish, frames))
    target.loop_mode = ({
      forward = renoise.Sample.LOOP_MODE_FORWARD,
      pingpong = renoise.Sample.LOOP_MODE_PING_PONG,
      backward = renoise.Sample.LOOP_MODE_REVERSE,
    })[loop.mode] or renoise.Sample.LOOP_MODE_FORWARD
    target.loop_start = 1
    target.loop_end = finish
    target.loop_start = start
  else
    target.loop_mode = renoise.Sample.LOOP_MODE_OFF
  end
  target.sample_mapping.base_note = math.max(0, math.min(119, sample.base_note or 48))
  if sample.volume then
    target.volume = math.max(0, math.min(4, sample.volume))
  end
  if sample.panning then
    target.panning = math.max(0, math.min(1, sample.panning))
  end
  if sample.transpose then
    target.transpose = math.max(-120, math.min(120, sample.transpose))
  end
  if sample.finetune then
    target.fine_tune = math.max(-127, math.min(127, sample.finetune))
  end
end

---Load a staged file into the first sample slot of an instrument.
---@param instrument renoise.Instrument
---@param file string
---@param sample TrackSiftSample
---@param name string
local function load_into(instrument, file, sample, name)
  if #instrument.samples == 0 then
    instrument:insert_sample_at(1)
  end
  local target = instrument.samples[1]
  if not target.sample_buffer:load_from(file) then
    error("Renoise could not load the sample", 0)
  end
  apply(target, sample, name)
end

---Load `sample` into the preview instrument (created on demand).
---@param sample TrackSiftSample
---@return renoise.SampleBuffer buffer
function M.load_preview(sample)
  M.stop()
  local song = assert(renoise.song(), "no song")
  local file = M.stage(sample)
  local index = M.preview_index()
  if not index then
    index = #song.instruments + 1
    song:insert_instrument_at(index)
    song.instruments[index].name = M.PREVIEW_NAME
  end
  local instrument = song.instruments[index]
  load_into(instrument, file, sample, sample.name)
  return instrument.samples[1].sample_buffer
end

---Play the preview instrument at the sample's base note, shifted by octaves.
---@param sample TrackSiftSample
---@param octave integer? preview transposition in octaves (0 = as written)
function M.play(sample, octave)
  M.stop()
  local song = renoise.song()
  local index = M.preview_index()
  if not (song and index) then
    return
  end
  local note = math.max(0, math.min(119, (sample.base_note or 48) + 12 * (octave or 0)))
  local track = M.preview_track()
  song:trigger_instrument_note_on(index, track, note, 1.0)
  playing = { instrument = index, track = track, note = note }
end

---Add `sample` as a new instrument after the last one. Returns its index.
---@param sample TrackSiftSample
---@param name string instrument and sample name
---@return integer index
function M.add(sample, name)
  M.stop()
  local song = assert(renoise.song(), "no song")
  local file = M.stage(sample)
  local preview = M.preview_index()
  local index = (preview and preview == #song.instruments) and preview or #song.instruments + 1
  -- An empty song starts with one blank instrument: use it instead of adding.
  local first = song.instruments[1]
  if
    #song.instruments == 1
    and first.name == ""
    and #first.samples == 0
    and not first.plugin_properties.plugin_loaded
  then
    index = 1
  else
    song:insert_instrument_at(index)
  end
  local instrument = song.instruments[index]
  instrument.name = name
  load_into(instrument, file, sample, name)
  song.selected_instrument_index = index
  return index
end

return M
