--[[
  Format registry. Pure Lua.

  A format is one module returning a `TrackSiftFormat`; adding one means
  writing that file and adding one line to `M.list` below. The UI's format
  toggles and file filters are generated from this list.

  Containers: a format with `unwrap` (UMX) hands back the module inside it,
  which is read again through this registry. MMCMP-packed files ("ziRCONia")
  have no extension of their own: they are unpacked first, whatever their name.

  Readers parse headers only. Sample data is decoded lazily through
  `sample.decode()` (PCM) or `sample.copy()` (files stored verbatim, as in XRNS).
]]

local bytes = require "src.core.bytes"
local mmcmp = require "src.core.mmcmp"
local paths = require "src.core.paths"

---@class TrackSiftLoop
---@field mode "forward"|"pingpong"|"backward"
---@field start integer first frame, 0-based
---@field finish integer one past the last looped frame

---@class TrackSiftSample
---@field index integer 1-based position in its instrument (as the song numbers it)
---@field name string display name (UTF-8)
---@field kind "pcm"|"file"
---@field frames integer? known for PCM
---@field rate integer? playback rate in Hz (tuning already applied)
---@field channels integer? 1 or 2
---@field bits integer? source bit depth (8 or 16)
---@field loop TrackSiftLoop?
---@field base_note integer? Renoise note (48 = C-4)
---@field volume number? linear, 1 = unity
---@field panning number? 0..1, 0.5 = centre
---@field transpose integer? semitones (XRNS only; PCM bakes tuning into the rate)
---@field finetune integer? -127..127 (XRNS only)
---@field ext string? file extension for kind "file" ("flac", "ogg", "wav")
---@field size integer? stored size in bytes for kind "file"
---@field crc integer? CRC-32 of the stored file for kind "file"
---@field decode (fun(yield: fun()?): string)? kind "pcm": s16le, interleaved
---@field copy (fun(sink: fun(chunk: string), yield: fun()?))? kind "file"

---@class TrackSiftInstrument
---@field index integer 1-based, as the song numbers it
---@field name string
---@field samples TrackSiftSample[]

---@class TrackSiftSong
---@field format string format id
---@field title string
---@field artist string?
---@field instruments TrackSiftInstrument[]
---@field warnings string[]
---@field single_instrument boolean? an instrument file (XRNI, XI): exported without an instrument folder
---@field container string? "mmcmp" or "umx" when the module was unwrapped from one

---@class TrackSiftReadContext
---@field warn fun(message: string)

---@class TrackSiftFormat
---@field id string
---@field name string shown in the UI
---@field extensions string[] lower case, without the dot
---@field detect fun(head: string, ext: string): boolean head is the first 2 KB
---@field read fun(src: ByteSource, ctx: TrackSiftReadContext): TrackSiftSong
---@field unwrap (fun(src: ByteSource): ByteSource, string)? containers: the inner module and its name
---@field instrument boolean? instrument files: exported, but not listed in the Sift view

local M = {}

---@type TrackSiftFormat[]
M.list = {
  require "src.formats.xrni", -- before xrns: both are zips
  require "src.formats.xrns",
  require "src.formats.xm",
  require "src.formats.xi",
  require "src.formats.it",
  require "src.formats.s3m",
  require "src.formats.rns",
  require "src.formats.umx",
  require "src.formats.mod", -- last: 15-sample MODs have no magic bytes
}

M.HEAD_BYTES = 2048

---@param id string
---@return TrackSiftFormat|nil
function M.by_id(id)
  for _, f in ipairs(M.list) do
    if f.id == id then
      return f
    end
  end
  return nil
end

---@param ext string with or without a leading dot, any case
---@return TrackSiftFormat|nil
function M.for_extension(ext)
  ext = ext:lower():gsub("^%.", "")
  for _, f in ipairs(M.list) do
    for _, e in ipairs(f.extensions) do
      if e == ext then
        return f
      end
    end
  end
  return nil
end

---Every extension of the given formats (all when `enabled` is nil).
---@param enabled table<string, boolean>|nil format id -> enabled
---@param opts { songs_only: boolean? }? songs_only leaves out instrument files
---@return string[]
function M.extensions(enabled, opts)
  local songs_only = opts and opts.songs_only
  local out = {}
  for _, f in ipairs(M.list) do
    if (not enabled or enabled[f.id]) and not (songs_only and f.instrument) then
      for _, e in ipairs(f.extensions) do
        out[#out + 1] = e
      end
    end
  end
  return out
end

---Read a song. The format is chosen by extension and confirmed by its magic
---bytes; when that fails, every format's detector gets a try (misnamed files).
---MMCMP-packed files are unpacked first; containers (UMX) are opened and the
---module inside is read the same way.
---@param src ByteSource
---@param name string file name or path (for the extension)
---@param depth integer? internal: container nesting
---@return TrackSiftSong|nil song, string? error
function M.read(src, name, depth)
  depth = depth or 0
  local ext = paths.extension(name)
  local head = src:read(0, M.HEAD_BYTES)
  local container
  if mmcmp.detect(head) then
    local ok, unpacked = pcall(mmcmp.unpack, bytes.all(src))
    if not ok then
      return nil, tostring(unpacked)
    end
    src = bytes.string_source(unpacked)
    head = src:read(0, M.HEAD_BYTES)
    container = "mmcmp"
  end
  local format = M.for_extension(ext)
  if not (format and format.detect(head, ext)) then
    format = nil
    for _, f in ipairs(M.list) do
      if f.detect(head, ext) then
        format = f
        break
      end
    end
  end
  if not format then
    return nil, "not a supported song file"
  end
  if format.unwrap then
    if depth >= 2 then
      return nil, "containers nested too deep"
    end
    local ok, inner, inner_name = pcall(format.unwrap, src)
    if not ok then
      return nil, tostring(inner)
    end
    local song, err = M.read(inner, inner_name or "", depth + 1)
    if song then
      song.container = format.id
    end
    return song, err
  end
  local warnings = {}
  local ctx = {
    warn = function(message)
      warnings[#warnings + 1] = message
    end,
  }
  local ok, song = pcall(format.read, src, ctx)
  if not ok then
    return nil, tostring(song)
  end
  song.format = format.id
  song.warnings = warnings
  song.container = container
  return song
end

---Read a song from a path with a given `open` (io.open in Renoise and tests).
---The handle stays open while samples may still be decoded; call the returned
---`close` when done.
---@param path string
---@param open fun(path: string, mode: string): file*|nil, string?
---@return TrackSiftSong|nil song, string|fun()|nil close_or_error
function M.read_file(path, open)
  local handle, err = open(path, "rb")
  if not handle then
    return nil, "cannot open: " .. tostring(err)
  end
  local song, read_err = M.read(bytes.file_source(handle), path)
  if not song then
    handle:close()
    return nil, read_err
  end
  return song, function()
    handle:close()
  end
end

---Number of samples in a song.
---@param song TrackSiftSong
---@return integer
function M.sample_count(song)
  local n = 0
  for _, inst in ipairs(song.instruments) do
    n = n + #inst.samples
  end
  return n
end

return M
