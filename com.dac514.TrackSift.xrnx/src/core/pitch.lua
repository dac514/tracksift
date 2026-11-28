--[[
  Tracker tuning -> playback rate in Hz. Pure Lua.

  TrackSift writes each sample at the rate where it plays at its "middle C"
  (C-4 in Renoise and FastTracker terms, MIDI note 60), so Sononym, DAWs and
  Renoise all hear the pitch the song used, with no separate transpose.
]]

local M = {}

---The reference rate of Amiga/PC trackers for middle C.
M.BASE_RATE = 8363

---MIDI unity note written to WAV `smpl` chunks.
M.MIDI_MIDDLE_C = 60

---Renoise's base note for C-4.
M.RENOISE_C4 = 48

---@param x number
---@return integer
function M.round(x)
  return math.floor(x + 0.5)
end

---ProTracker finetune (-8..7, in 1/8 semitones).
---@param finetune integer
---@return integer
function M.mod_rate(finetune)
  return M.round(M.BASE_RATE * 2 ^ (finetune / 96))
end

---FastTracker 2: relative note (semitones) and finetune (-128..127, 1/128 semitone).
---@param relative_note integer
---@param finetune integer
---@return integer
function M.xm_rate(relative_note, finetune)
  return M.round(M.BASE_RATE * 2 ^ ((relative_note + finetune / 128) / 12))
end

---Clamp a rate to what WAV players and Renoise accept.
---@param rate number
---@return integer
function M.sane_rate(rate)
  rate = M.round(rate or 0)
  if rate < 1000 then
    return rate <= 0 and M.BASE_RATE or 1000
  end
  if rate > 192000 then
    return 192000
  end
  return rate
end

return M
