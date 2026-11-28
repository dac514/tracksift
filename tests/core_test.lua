--[[
  zip, paths, names, safe_write, serialize, pcm, pitch and wav.
]]

local t = require "tests.helper"
local build = require "tests.fixtures.build"
local bytes = require "src.core.bytes"
local zip = require "src.core.zip"
local paths = require "src.core.paths"
local names = require "src.core.names"
local safe_write = require "src.core.safe_write"
local serialize = require "src.core.serialize"
local pcm = require "src.core.pcm"
local pitch = require "src.core.pitch"
local wav = require "src.core.wav"

local function unhex(h)
  return (h:gsub("%x%x", function(x)
    return string.char(tonumber(x, 16))
  end))
end

-- zip ------------------------------------------------------------------------

local archive = build.zip {
  { name = "Song.xml", data = "<RenoiseSong/>" },
  { name = "SampleData/" },
  {
    name = "SampleData/Instrument00 (kick)/Sample00 (kick).flac",
    deflated = unhex "cb48cdc9c957c840228bf3f3f2f32a7301",
    size = 25,
    crc = 0x48edfc3e,
  },
}
local src = bytes.string_source(archive)
local entries = assert(zip.entries(src))
t.eq(#entries, 3, "zip: entry count")
t.eq(entries[2].is_dir, true, "zip: directory entry flagged")
t.eq(zip.read(src, assert(zip.find(entries, "Song.xml"))), "<RenoiseSong/>", "zip: stored entry")
t.eq(zip.read(src, entries[3]), "hello hello hello sononym", "zip: deflated entry")
t.fails(function()
  zip.read(src, entries[2])
end, "directory", "zip: directory entries are not extractable")

local bad = archive:gsub("<RenoiseSong/>", "<RenoiseSonG/>")
local bad_src = bytes.string_source(bad)
t.fails(function()
  zip.read(bad_src, assert(zip.entries(bad_src))[1])
end, "CRC mismatch", "zip: CRC is verified")
local padded = build.zip { { name = "Song.xml\0\0junk from an old Renoise", data = "<x/>" } }
local padded_entries = assert(zip.entries(bytes.string_source(padded)))
t.eq(padded_entries[1].name, "Song.xml", "zip: names end at the first NUL")
local none, err = zip.entries(bytes.string_source "not a zip file at all, really not")
t.eq(none, nil, "zip: non-zip rejected")
t.check(err and err:find "not a zip", "zip: error message")

-- paths ----------------------------------------------------------------------

t.eq(paths.normalize [[C:\Songs\\Old\]], "C:/Songs/Old", "normalize backslashes and trailing slash")
t.eq(paths.normalize "C:/", "C:/", "normalize keeps drive root")
t.eq(paths.join("C:/Lib", "a", "/b.wav"), "C:/Lib/a/b.wav", "join")
t.eq(paths.is_inside("C:/Songs/x.xm", "C:/Songs"), true, "inside")
t.eq(paths.is_inside("C:/SongsOld/x.xm", "C:/Songs"), false, "prefix is not inside")
t.eq(paths.is_inside("c:/songs/X.xm", "C:/Songs", true), true, "case-insensitive inside")
t.eq(paths.is_inside("c:/songs/X.xm", "C:/Songs", false), false, "case-sensitive inside")
t.eq(paths.overlaps("C:/Songs", "C:/Songs/Library"), true, "overlaps: library inside source")
t.eq(paths.overlaps("C:/Songs/Library", "C:/Songs"), true, "overlaps: either way")
t.eq(paths.overlaps("C:/Songs", "D:/Library"), false, "overlaps: disjoint")
t.eq(paths.relative("C:/Songs/a/b.xm", "C:/Songs"), "a/b.xm", "relative")
t.eq(paths.relative("C:/Other/b.xm", "C:/Songs"), nil, "relative outside")
t.eq(paths.basename "C:/a/b.XM", "b.XM", "basename")
t.eq(paths.dirname "C:/a/b.xm", "C:/a", "dirname")
t.eq(paths.dirname "C:/b.xm", "C:/", "dirname at drive root")
t.eq(paths.extension "C:/a/b.XM", "xm", "extension is lower-cased")
t.eq(paths.stem "song.v2.xrns", "song.v2", "stem")
t.eq(paths.has_parent_ref "C:/Lib/../Songs", true, "parent reference detected")
local h = function(x)
  return ("%04x"):format(#x)
end
t.eq(paths.fit("Top/a/b.wav", 50, h), "Top/a/b.wav", "fit: short paths untouched")
local long = "Top/" .. string.rep("x", 40) .. "/" .. string.rep("y", 30) .. ".flac"
local fitted = paths.fit(long, 60, h)
t.check(#fitted <= 60, "fit: within budget (" .. #fitted .. ")")
t.eq(fitted:sub(1, 4), "Top/", "fit: first component kept")
t.eq(fitted:sub(-5), ".flac", "fit: extension kept")
t.check(fitted:find("~", 1, true) ~= nil, "fit: cut names are tagged")
local other = paths.fit(
  "Top/" .. string.rep("x", 39) .. "z/" .. string.rep("y", 30) .. ".flac",
  60,
  function(x)
    return x:sub(-1) == "z" and "zzzz" or h(x)
  end
)
t.check(other ~= fitted, "fit: different names stay different")

-- names ----------------------------------------------------------------------

t.eq(names.is_utf8 "Café", true, "utf8: valid")
t.eq(names.is_utf8 "\130", false, "utf8: lone high byte")
t.eq(names.to_utf8 "Caf\130", "Café", "cp437 é")
t.eq(names.to_utf8 "\176\177\178", "░▒▓", "cp437 shade blocks")
t.eq(names.display "  kick\0\1 drum  ", "kick drum", "display trims and drops controls")
t.eq(
  names.file_name 'a<b>c:d"e/f\\g|h?i*j',
  "a_b_c_d_e_f_g_h_i_j",
  "file_name replaces reserved chars"
)
t.eq(names.file_name "\176\176 BASS \178\178", "BASS", "file_name drops ASCII-art blocks")
t.eq(names.file_name "...hidden...", "hidden", "file_name trims dots")
t.eq(names.file_name "CON", "_CON", "file_name avoids reserved device names")
t.eq(names.file_name "con.wav", "_con.wav", "file_name avoids reserved names with extension")
t.eq(names.file_name "-----", nil, "file_name: nothing usable")
t.eq(names.file_name "", nil, "file_name: empty")
t.eq(
  names.file_name(string.rep("é", 40), 9),
  "éééé",
  "file_name truncates on character boundary"
)
t.eq(names.pad(3, 99), "03", "pad two digits")
t.eq(names.pad(3, 120), "003", "pad three digits")

-- safe_write -----------------------------------------------------------------

local made, written, removed = {}, {}, {}
local existing = { ["C:/Lib"] = true }
local fake_fs = {
  exists = function(p)
    return existing[p] or made[p] or false
  end,
  mkdir = function(p)
    made[p] = true
    return true
  end,
  open = function(p)
    return {
      write = function(_, d)
        written[p] = (written[p] or "") .. d
      end,
      close = function() end,
    }
  end,
  remove = function(p)
    removed[p] = true
    return true
  end,
}
local w = safe_write.new({ "C:/Lib" }, fake_fs, true)
w:write("C:/Lib/song.xm/01 kick/01 kick.wav", "RIFF")
t.eq(written["C:/Lib/song.xm/01 kick/01 kick.wav"], "RIFF", "safe_write: writes inside the root")
t.eq(made["C:/Lib/song.xm"], true, "safe_write: creates parent folders")
t.eq(made["C:/Lib"], nil, "safe_write: does not recreate an existing root")
t.fails(function()
  w:write("C:/Songs/song.xm", "x")
end, "outside the library", "safe_write: refuses outside the root")
t.fails(function()
  w:write("C:/Lib/../Songs/song.xm", "x")
end, "'%.%.'", "safe_write: refuses '..'")
t.fails(function()
  w:remove "C:/LibOther/a.wav"
end, "outside", "safe_write: refuses deleting a sibling folder")
t.eq(written["C:/Songs/song.xm"], nil, "safe_write: nothing written outside")
existing["C:/Lib/old.wav"] = true
w:remove "C:/lib/OLD.wav"
t.eq(removed["C:/lib/OLD.wav"], nil, "safe_write: remove of a missing path is a no-op")
w:remove "C:/Lib/old.wav"
t.eq(removed["C:/Lib/old.wav"], true, "safe_write: removes inside the root")
t.fails(function()
  safe_write.new({ "C:" }, fake_fs)
end, "short root", "safe_write: refuses a drive-sized root")

-- serialize --------------------------------------------------------------------

local value = {
  version = 1,
  sources = {
    ["C:/Songs/a b.xm"] = { size = 123, mtime = 1700000000, files = { "x.wav", "y\n.wav" } },
  },
  flags = { true, false },
  ratio = 0.5,
}
local text = serialize.encode(value)
local back = assert(serialize.decode(text))
t.eq(back.sources["C:/Songs/a b.xm"].files[2], "y\n.wav", "serialize: round trip")
t.eq(back.ratio, 0.5, "serialize: fractions")
t.eq(serialize.encode(back), text, "serialize: deterministic")
local evil, evil_err = serialize.decode "return os.exit(1)"
t.eq(evil, nil, "serialize: no globals in state files")
t.check(evil_err ~= nil, "serialize: error reported")

-- pcm --------------------------------------------------------------------------

t.eq(pcm.from_s8 "\1\255", "\0\1\0\255", "s8 -> s16le")
t.eq(pcm.from_u8 "\128\0\255", "\0\0\0\128\0\127", "u8 -> s16le")
t.eq(pcm.from_u16le "\0\128\255\127", "\0\0\255\255", "u16le -> s16le")
t.eq(pcm.from_s16be "\1\2", "\2\1", "s16be -> s16le")
t.eq(pcm.undelta8 "\1\1\254", "\1\2\0", "undelta8")
t.eq(pcm.undelta16 "\1\0\1\0\254\255", "\1\0\2\0\0\0", "undelta16")
t.eq(pcm.interleave("\1\0\2\0", "\3\0\4\0"), "\1\0\3\0\2\0\4\0", "interleave")
local long = string.rep("\1", 10000)
t.eq(#pcm.undelta8(long), 10000, "undelta8 across builder chunks")

-- pitch --------------------------------------------------------------------------

t.eq(pitch.mod_rate(0), 8363, "MOD finetune 0")
t.eq(pitch.mod_rate(-8), 7894, "MOD finetune -8 (half a semitone down)")
t.eq(pitch.xm_rate(12, 0), 16726, "XM relative note +12 doubles the rate")
t.eq(pitch.xm_rate(0, 0), 8363, "XM no tuning")
t.eq(pitch.sane_rate(0), 8363, "zero rate falls back")
t.eq(pitch.sane_rate(500000), 192000, "rate is capped")

-- wav ----------------------------------------------------------------------------

local file = wav.encode {
  rate = 8363,
  channels = 1,
  pcm = "\0\1\0\2",
  root_note = 60,
  loop = { mode = "pingpong", start = 0, finish = 2 },
  info = { { "INAM", "kick" }, { "ICMT", "" } },
}
t.eq(file:sub(1, 4), "RIFF", "wav: RIFF")
t.eq(bytes.u32(file, 4), #file - 8, "wav: RIFF size")
t.eq(file:sub(9, 16), "WAVEfmt ", "wav: WAVE + fmt")
t.eq(bytes.u16(file, 20), 1, "wav: PCM")
t.eq(bytes.u32(file, 24), 8363, "wav: rate")
t.eq(bytes.u16(file, 34), 16, "wav: 16 bits")
t.eq(file:sub(37, 40), "data", "wav: data follows fmt")
t.eq(bytes.u32(file, 40), 4, "wav: data size")
local smpl_at = file:find("smpl", 1, true) - 1
t.eq(bytes.u32(file, smpl_at + 8 + 12), 60, "wav: smpl root note")
t.eq(bytes.u32(file, smpl_at + 8 + 28), 1, "wav: one loop")
t.eq(bytes.u32(file, smpl_at + 8 + 36 + 4), 1, "wav: loop type pingpong")
t.eq(bytes.u32(file, smpl_at + 8 + 36 + 12), 1, "wav: loop end is inclusive")
t.check(file:find("INFOINAM", 1, true) ~= nil, "wav: INFO title")
t.check(file:find("ICMT", 1, true) == nil, "wav: empty tags are skipped")
t.eq(#file % 2, 0, "wav: even size")

t.done()
