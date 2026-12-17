--[[
  Format readers (synthetic files only) and the export job over an in-memory
  file system.
]]

local t = require "tests.helper"
local build = require "tests.fixtures.build"
local bytes = require "src.core.bytes"
local formats = require "src.formats"
local export = require "src.jobs.export"
local safe_write = require "src.core.safe_write"

-- MOD ------------------------------------------------------------------------

local kick = string.rep("\127\1", 50) -- 100 bytes
local pad = string.rep("\10\246", 100) -- 200 bytes
local mod = build.mod("test tune", {
  { name = "kick", data = kick, volume = 32 },
  nil,
  { name = "pad", data = pad, finetune = -8, loop_start = 20, loop_len = 100 },
})
local song = assert(formats.read(bytes.string_source(mod), "tune.MOD"))
t.eq(song.format, "mod", "mod: detected by signature")
t.eq(song.title, "test tune", "mod: title")
t.eq(#song.instruments, 2, "mod: empty slots skipped")
local s1 = song.instruments[1].samples[1]
t.eq(song.instruments[1].index, 1, "mod: keeps the song's numbering")
t.eq(song.instruments[2].index, 3, "mod: keeps the song's numbering after a gap")
t.eq(s1.name, "kick", "mod: sample name")
t.eq(s1.frames, 100, "mod: frames")
t.eq(s1.rate, 8363, "mod: default rate")
t.eq(s1.volume, 0.5, "mod: volume")
t.eq(s1.loop, nil, "mod: no loop")
local decoded = s1.decode()
t.eq(#decoded, 200, "mod: decoded to 16-bit")
t.eq(decoded:sub(1, 4), "\0\127\0\1", "mod: signed 8-bit becomes high byte")
local s3 = song.instruments[2].samples[1]
t.eq(s3.rate, 7894, "mod: finetune -8")
t.eq(s3.loop and s3.loop.start, 20, "mod: loop start")
t.eq(s3.loop and s3.loop.finish, 120, "mod: loop end")

local mod8 = build.mod("eight", { { name = "x", data = kick } }, "8CHN")
t.eq(
  #assert(formats.read(bytes.string_source(mod8), "x.mod")).instruments,
  1,
  "mod: 8CHN pattern size"
)
local mod10 = build.mod("ten", { { name = "x", data = kick } }, "10CH")
local s10 = assert(formats.read(bytes.string_source(mod10), "x.mod")).instruments[1].samples[1]
t.eq(s10.decode():sub(1, 2), "\0\127", "mod: 10CH pattern size")

local truncated = mod:sub(1, #mod - 150)
local tsong = assert(formats.read(bytes.string_source(truncated), "t.mod"))
t.eq(tsong.instruments[2].samples[1].frames, 50, "mod: truncated sample clipped")
t.eq(#tsong.warnings, 1, "mod: truncation warned")

local nope, err = formats.read(bytes.string_source "hello", "x.txt")
t.eq(nope, nil, "registry: unknown file rejected")
t.check(err ~= nil, "registry: reason given")
t.eq(formats.for_extension(".XRNS").id, "xrns", "registry: extension lookup")

-- XRNS -----------------------------------------------------------------------

local song_xml = [[<?xml version="1.0" encoding="UTF-8"?>
<RenoiseSong doc_version="63">
  <GlobalSongData><SongName>Night &amp; Day</SongName><Artist>Someone</Artist></GlobalSongData>
  <Instruments>
    <Instrument>
      <Name>Kit</Name>
      <Samples>
        <Sample><Name>Kick</Name><BaseNote>48</BaseNote><LoopMode>Off</LoopMode></Sample>
        <Sample><Name>Snare</Name><BaseNote>50</BaseNote><LoopMode>Forward</LoopMode><LoopStart>11</LoopStart><LoopEnd>20</LoopEnd></Sample>
      </Samples>
    </Instrument>
    <Instrument>
      <Name>Pad</Name>
      <Samples><Sample><Name>Pad</Name></Sample></Samples>
    </Instrument>
  </Instruments>
</RenoiseSong>]]
local xrns = build.zip {
  { name = "Song.xml", data = song_xml },
  { name = "SampleData/" },
  { name = "SampleData/Instrument00 (Kit)/Sample00 (Kick).flac", data = "fLaC-kick" },
  { name = "SampleData/Instrument00 (Kit)/Sample01 (Snare).flac", data = "fLaC-snare" },
  { name = "SampleData/Instrument02 (Pad)/Sample00 (Pad).ogg", data = "OggS-pad" },
}
local xs = assert(formats.read(bytes.string_source(xrns), "Song.XRNS"))
t.eq(xs.format, "xrns", "xrns: detected")
t.eq(xs.title, "Night & Day", "xrns: title with entity")
t.eq(xs.artist, "Someone", "xrns: artist")
t.eq(#xs.instruments, 2, "xrns: instruments with samples")
t.eq(xs.instruments[1].index, 1, "xrns: 1-based instrument index")
t.eq(xs.instruments[2].index, 3, "xrns: index from the folder name")
local snare = xs.instruments[1].samples[2]
t.eq(snare.name, "Snare", "xrns: sample name")
t.eq(snare.base_note, 50, "xrns: base note from Song.xml")
t.eq(snare.loop and snare.loop.mode, "forward", "xrns: loop mode")
t.eq(snare.loop and snare.loop.start, 11, "xrns: Song.xml loop start is already 0-based")
t.eq(snare.loop and snare.loop.finish, 20, "xrns: loop end")
t.eq(xs.instruments[2].samples[1].ext, "ogg", "xrns: extension kept")
local got = {}
snare.copy(function(c)
  got[#got + 1] = c
end)
t.eq(table.concat(got), "fLaC-snare", "xrns: verbatim copy")

-- export job -------------------------------------------------------------------

local files = {
  ["C:/Songs/a.mod"] = mod,
  ["C:/Songs/old/b.xrns"] = xrns,
  ["C:/Songs/old/copy.mod"] = mod, -- identical samples to a.mod
  ["C:/Songs/notes.txt"] = "not a song",
}
local mtimes = {}
local written, folders = {}, { ["C:/Lib"] = true }
local function memfile(path)
  local buf = {}
  return {
    write = function(_, d)
      buf[#buf + 1] = d
    end,
    close = function()
      written[path] = table.concat(buf)
    end,
  }
end
local env = {
  case_insensitive = true,
  clock = function()
    return 0
  end,
  dirnames = function(dir)
    local out, seen = {}, {}
    for p in pairs(files) do
      local sub = p:match("^" .. dir:gsub("%p", "%%%0") .. "/([^/]+)/")
      if sub and not seen[sub] then
        seen[sub] = true
        out[#out + 1] = sub
      end
    end
    return out
  end,
  filenames = function(dir)
    local out = {}
    for p in pairs(files) do
      local f = p:match("^" .. dir:gsub("%p", "%%%0") .. "/([^/]+)$")
      if f then
        out[#out + 1] = f
      end
    end
    return out
  end,
  stat = function(p)
    return files[p] and { size = #files[p], mtime = mtimes[p] or 1 } or nil
  end,
  open = function(p, mode)
    if mode == "rb" then
      local data = files[p] or written[p]
      if not data then
        return nil, "missing"
      end
      local pos = 0
      return {
        seek = function(_, whence, off)
          if whence == "end" then
            pos = #data
          else
            pos = off or 0
          end
          return pos
        end,
        read = function(_, n)
          if n == "*a" then
            return data
          end
          local chunk = data:sub(pos + 1, pos + n)
          pos = pos + #chunk
          return chunk
        end,
        close = function() end,
      }
    end
    return memfile(p)
  end,
}
env.writer = safe_write.new({ "C:/Lib" }, {
  open = env.open,
  exists = function(p)
    return folders[p] or written[p] ~= nil
  end,
  mkdir = function(p)
    folders[p] = true
    return true
  end,
  remove = function(p)
    written[p] = nil
    return true
  end,
}, true)

local function run(opts)
  local state = export.new_state()
  local co = coroutine.create(export.run)
  local ok, e = coroutine.resume(co, opts, env, state)
  while ok and coroutine.status(co) ~= "dead" do
    ok, e = coroutine.resume(co)
  end
  assert(ok, e)
  return state
end

local opts = { sources = { "C:/Songs" }, library = "C:/Lib", skip_duplicates = true }
local st = run(opts)
t.eq(st.phase, "done", "export: finished")
t.eq(st.total, 3, "export: three songs found (txt ignored)")
t.eq(st.failed, 0, "export: no failures")
t.eq(st.samples, 7, "export: 2 + 3 + 2 samples")
t.eq(st.duplicates, 2, "export: copy.mod's samples are duplicates")
t.check(written["C:/Lib/Songs/a.mod/01 kick.wav"] ~= nil, "export: single-sample instrument file")
t.check(
  written["C:/Lib/Songs/old/b.xrns/01 Kit/02 Snare.flac"] == "fLaC-snare",
  "export: xrns copy"
)
t.check(written["C:/Lib/Songs/old/b.xrns/03 Pad.ogg"] == "OggS-pad", "export: xrns single sample")
t.check(written["C:/Lib/Songs/old/copy.mod/01 kick.wav"] == nil, "export: duplicate not written")
local wav_file = written["C:/Lib/Songs/a.mod/01 kick.wav"] or ""
t.check(wav_file:find("INAM", 1, true) ~= nil, "export: INFO title")
t.check(wav_file:find("Songs/a.mod", 1, true) ~= nil, "export: provenance comment")
t.check(written["C:/Lib/" .. export.MANIFEST] ~= nil, "export: manifest written")
local index = written["C:/Lib/" .. export.INDEX] or ""
t.check(
  index:find("Songs/old/copy.mod,mod,1,kick,1,kick,Songs/a.mod/01 kick.wav", 1, true) ~= nil,
  "export: index lists duplicates"
)
for p in pairs(written) do
  t.check(p:sub(1, 7) == "C:/Lib/", "export: wrote only inside the library: " .. p)
end

local st2 = run(opts)
t.eq(st2.read, 0, "export: second run reads nothing")
t.eq(st2.unchanged, 3, "export: everything unchanged")

-- Changing a.mod removes its files; copy.mod pointed at them and is redone.
mtimes["C:/Songs/a.mod"] = 2
local st3 = run(opts)
t.eq(st3.read, 2, "export: changed song and its dependent re-read")
t.check(written["C:/Lib/Songs/a.mod/01 kick.wav"] ~= nil, "export: changed song re-exported")

local bad = run { sources = { "C:/Songs" }, library = "C:/Songs/Lib" }
t.eq(bad.phase, "failed", "export: library inside a source is refused")
t.check(bad.error and bad.error:find "outside", "export: clear reason")

local dry_env_writer = env.writer
env.writer = nil
local before = 0
for _ in pairs(written) do
  before = before + 1
end
local dry = run(opts)
local after = 0
for _ in pairs(written) do
  after = after + 1
end
t.eq(dry.read, 3, "dry run: reads everything")
t.eq(after, before, "dry run: writes nothing")
env.writer = dry_env_writer

-- FLAC audio fingerprints ------------------------------------------------------

local flac = require "src.core.flac"
local serialize = require "src.core.serialize"

---A FLAC start: STREAMINFO with the given encoder-dependent sizes, a fixed
---audio format and `md5`, then an encoder vendor string and some frame bytes.
local function flac_file(block_size, vendor, md5)
  local streaminfo = string.char(0, block_size, 0, block_size) -- min/max block size
    .. string.char(0, 0, 14, 0, 1, 2) -- min/max frame size
    .. "\10\196\66\240\0\0\1\0" -- rate, channels, bit depth, length (any values)
    .. md5
  return "fLaC\0\0\0\34" .. streaminfo .. "\132\0\0\24" .. vendor .. "frames"
end
local md5 = "0123456789abcdef"
local a = flac_file(16, "reference libFLAC 1.1.4", md5)
local b = flac_file(32, "reference libFLAC 1.2.1", md5)
t.check(a ~= b, "flac: fixture files differ in bytes")
t.check(flac.fingerprint(a) ~= nil, "flac: fingerprint found")
t.eq(flac.fingerprint(a), flac.fingerprint(b), "flac: same audio, same fingerprint")
t.check(
  flac.fingerprint(flac_file(16, "x", "fedcba9876543210")) ~= flac.fingerprint(a),
  "flac: other audio, other fingerprint"
)
t.eq(
  flac.fingerprint(flac_file(16, "x", string.rep("\0", 16))),
  nil,
  "flac: no MD5, no fingerprint"
)
t.eq(flac.fingerprint("OggS" .. string.rep("\0", 60)), nil, "flac: not FLAC")
t.eq(flac.fingerprint(a:sub(1, 30)), nil, "flac: too short")

local chunks_read = 0
local fake = {
  kind = "file",
  ext = "flac",
  crc = 1,
  size = #a,
  copy = function(sink)
    for i = 1, #a, 10 do
      chunks_read = chunks_read + 1
      sink(a:sub(i, i + 9))
    end
  end,
}
local noop = function() end
t.eq(export.file_key(fake, noop), "a:" .. flac.fingerprint(a), "file key: FLAC by audio")
t.eq(chunks_read, 5, "file key: stops after the header")
fake.ext = "ogg"
t.eq(export.file_key(fake, noop), ("f:%08x:%d"):format(1, #a), "file key: other files by bytes")

-- The same audio saved by two Renoise versions, in a song and an instrument.
files["C:/Songs/old/kit.xrns"] = build.zip {
  { name = "Song.xml", data = "<RenoiseSong/>" },
  { name = "SampleData/Instrument00 (Kit)/Sample00 (Hat).flac", data = a },
}
files["C:/Songs/Hat.xrni"] = build.zip {
  { name = "Instrument.xml", data = "<RenoiseInstrument><Name>Hat</Name></RenoiseInstrument>" },
  { name = "SampleData/Sample00 (Hat).flac", data = b },
}
local st4 = run(opts)
t.eq(st4.read, 2, "flac dedup: the two new files read")
t.eq(st4.duplicates, 1, "flac dedup: same audio found across a song and an instrument")
local hats = 0
for p, d in pairs(written) do
  if p:find "Hat%.flac$" and (d == a or d == b) then
    hats = hats + 1
  end
end
t.eq(hats, 1, "flac dedup: one file written")

-- A library from 1.02 (layout 1): songs with copied files are read again once.
local manifest_path = "C:/Lib/" .. export.MANIFEST
local m = serialize.decode(written[manifest_path])
m.layout = 1
for _, entry in pairs(m.sources) do
  for _, row in ipairs(entry.rows or {}) do
    if row.key:sub(1, 2) == "a:" then
      row.key = "f:00000000:0" -- 1.02 keyed every copied file by its bytes
    end
  end
end
written[manifest_path] = serialize.encode(m)
local st5 = run(opts)
t.eq(st5.phase, "done", "layout 1: accepted")
t.eq(st5.read, 3, "layout 1: the songs and instrument with copied files re-read")
t.eq(st5.unchanged, 2, "layout 1: tracker songs untouched")
local st6 = run(opts)
t.eq(st6.read, 0, "layout 1: migrated once")

t.done()
