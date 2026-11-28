--[[
  Every user-visible string TrackSift builds from data. Pure Lua, unit-tested
  in tests/labels_test.lua. Static copy lives here too, so the tone stays the
  same across views.
]]

local M = {}

M.EMPTY_SOURCES = "Add a folder of songs to start sifting."
M.EMPTY_SONGS = "No songs here yet."
M.EMPTY_SAMPLES = "Pick a song to see its samples."
M.NO_SAMPLES = "This song has no samples."
M.NO_MATCH = "Nothing matches."
M.SONONYM_HINT =
  "First time: add the library folder in Sononym. After each export: right-click it, Refresh."
M.PREVIEW_HINT = "Space to hear it"
M.TYPE_HINT = "Type to filter"

---Thousands separators: 12345 -> "12,345".
---@param n number
---@return string
function M.count(n)
  local s = tostring(math.floor(n or 0))
  local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
  return (out:gsub("^,", ""))
end

---@param n number
---@param one string
---@param many string?
---@return string
function M.plural(n, one, many)
  return M.count(n) .. " " .. (n == 1 and one or (many or one .. "s"))
end

local NOTES = { "C-", "C#", "D-", "D#", "E-", "F-", "F#", "G-", "G#", "A-", "A#", "B-" }

---Renoise note value -> "C-4".
---@param note integer
---@return string
function M.note(note)
  note = math.max(0, math.min(119, note or 48))
  return NOTES[note % 12 + 1] .. math.floor(note / 12)
end

---@param bytes number
---@return string
function M.size(bytes)
  if bytes >= 1048576 then
    return ("%.1f MB"):format(bytes / 1048576)
  elseif bytes >= 1024 then
    return ("%d KB"):format(math.floor(bytes / 1024 + 0.5))
  end
  return ("%d bytes"):format(bytes)
end

---@param seconds number
---@return string
function M.duration(seconds)
  if seconds < 10 then
    return ("%.2f s"):format(seconds)
  elseif seconds < 60 then
    return ("%.1f s"):format(seconds)
  end
  return ("%d:%02d"):format(math.floor(seconds / 60), math.floor(seconds % 60))
end

local LOOP_NAMES = { forward = "loop", pingpong = "ping-pong loop", backward = "reverse loop" }

---One quiet line describing a sample.
---@param s TrackSiftSample
---@return string
function M.sample_details(s)
  local parts = {}
  if s.kind == "file" then
    parts[#parts + 1] = (s.ext or "?"):upper()
    if s.size then
      parts[#parts + 1] = M.size(s.size)
    end
  else
    parts[#parts + 1] = M.count(s.rate or 0) .. " Hz"
    parts[#parts + 1] = (s.bits or 16) .. "-bit"
    parts[#parts + 1] = (s.channels or 1) == 2 and "stereo" or "mono"
    if s.frames and s.rate and s.rate > 0 then
      parts[#parts + 1] = M.duration(s.frames / s.rate)
    end
  end
  if s.loop then
    parts[#parts + 1] = LOOP_NAMES[s.loop.mode] or "loop"
  end
  parts[#parts + 1] = M.note(s.base_note or 48)
  return table.concat(parts, "  ·  ")
end

---Preview pitch: "C-6  ·  2 octaves up" / "C-4  ·  as written".
---@param base_note integer
---@param octave integer
---@return string
function M.pitch(base_note, octave)
  local note = math.max(0, math.min(119, (base_note or 48) + 12 * octave))
  local how
  if octave == 0 then
    how = "as written"
  else
    how = ("%s %s"):format(M.plural(math.abs(octave), "octave"), octave > 0 and "up" or "down")
  end
  return M.note(note) .. "  ·  " .. how
end

---"song › instrument" provenance line.
---@param song_name string
---@param instrument_name string
---@return string
function M.provenance(song_name, instrument_name)
  if instrument_name == nil or instrument_name == "" then
    return song_name
  end
  return song_name .. "  ›  " .. instrument_name
end

---A sample row: "03 · 909kick" (instrument and sample number when it matters).
---@param inst TrackSiftInstrument
---@param s TrackSiftSample
---@return string
function M.sample_row(inst, s)
  if #inst.samples > 1 then
    return ("%02d.%02d  %s"):format(inst.index, s.index, s.name)
  end
  return ("%02d  %s"):format(inst.index, s.name)
end

---Split a relative song path into its file name and folder ("" at the top).
---@param rel string
---@return string name, string folder
function M.song_parts(rel)
  local dir, file = rel:match "^(.*)/([^/]+)$"
  if not dir then
    return rel, ""
  end
  return file, dir
end

---A song row: file name, then its folder (dimmer context after the name).
---@param rel string path relative to the source folder
---@return string
function M.song_row(rel)
  local dir, file = rel:match "^(.*)/([^/]+)$"
  if not dir then
    return rel
  end
  return file .. "   " .. dir
end

---Export progress, e.g. "1,234 / 2,174 songs  ·  18,005 samples  ·  3 issues".
---@param state ExportState
---@return string
function M.progress(state)
  if state.phase == "listing" then
    return "Looking for songs…"
  end
  local parts = {
    M.count(state.done) .. " / " .. M.plural(state.total, "song"),
    M.plural(state.samples, "sample"),
  }
  if #state.issues > 0 then
    parts[#parts + 1] = M.plural(#state.issues, "issue")
  end
  return table.concat(parts, "  ·  ")
end

---Summary line when an export ends.
---@param state ExportState
---@return string
function M.export_summary(state)
  if state.phase == "failed" then
    return "Stopped: " .. tostring(state.error or "unknown error")
  elseif state.phase == "cancelled" then
    return "Cancelled. Run it again to pick up where it stopped."
  end
  if state.written == 0 and state.read == state.failed then
    local s = "Already up to date: " .. M.plural(state.unchanged, "song") .. " unchanged."
    if state.failed > 0 then
      s = s .. (" %s could not be read (see the report)."):format(M.plural(state.failed, "song"))
    end
    return s
  end
  local s = ("Done. %s written from %s"):format(
    M.plural(state.written, "sample"),
    M.plural(state.read, "song")
  )
  if state.duplicates > 0 then
    s = s .. (", %s identical skipped"):format(M.count(state.duplicates))
  end
  if #state.issues > 0 then
    s = s .. (", %s"):format(M.plural(#state.issues, "issue"))
  end
  return s .. "."
end

---Progress fraction 0..1.
---@param state ExportState
---@return number
function M.fraction(state)
  if state.total == 0 then
    return 0
  end
  return math.min(1, state.done / state.total)
end

---Shorten long text in the middle: "C:/Users/…/My Songs".
---@param s string
---@param max integer characters
---@return string
function M.middle(s, max)
  if #s <= max then
    return s
  end
  local keep = max - 1
  local head = math.floor(keep / 3)
  local tail = #s - (keep - head) + 1
  -- never split a UTF-8 character
  while head > 0 and (s:byte(head + 1) or 0) >= 0x80 and (s:byte(head + 1) or 0) < 0xC0 do
    head = head - 1
  end
  while tail <= #s and s:byte(tail) >= 0x80 and s:byte(tail) < 0xC0 do
    tail = tail + 1
  end
  return s:sub(1, head) .. "…" .. s:sub(tail)
end

return M
