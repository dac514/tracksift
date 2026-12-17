--[[
  FLAC header facts. Pure Lua.

  Every FLAC file starts with "fLaC" and a STREAMINFO block, which holds the
  rate, channels, bit depth, length and an MD5 of the decoded audio. Two files
  with the same STREAMINFO audio fields hold the same audio, even when the
  encoder (and so the bytes) differ: Renoise stamps its libFLAC version into
  every file it saves.
]]

local M = {}

-- "fLaC" (4) + block header (4) + STREAMINFO (34).
M.HEAD_BYTES = 42

---Audio fingerprint from the start of a FLAC file: rate, channels, bit depth,
---length and audio MD5 as hex. Nil when this is not a FLAC file or the encoder
---left the MD5 empty.
---@param head string at least the first `M.HEAD_BYTES` bytes of the file
---@return string|nil
function M.fingerprint(head)
  if #head < M.HEAD_BYTES or head:sub(1, 4) ~= "fLaC" or head:byte(5) % 128 ~= 0 then
    return nil
  end
  -- STREAMINFO starts at byte 9: block sizes (4) and frame sizes (6) depend on
  -- the encoder, so skip them; keep the 8 bytes of audio format and the MD5.
  local audio = head:sub(19, 42)
  if audio:sub(9) == string.rep("\0", 16) then
    return nil
  end
  return (audio:gsub(".", function(c)
    return ("%02x"):format(c:byte())
  end))
end

return M
