--[[
  Instrument files (XRNI, XI), their flat export layout, and ModPlug ADPCM
  samples in every format that can hold them. Synthetic files only.
]]

local t = require "tests.helper"
local build = require "tests.fixtures.build"
local bytes = require "src.core.bytes"
local formats = require "src.formats"
local export = require "src.jobs.export"
local pcm = require "src.core.pcm"

local function read(data, name)
  local song, err = formats.read(bytes.string_source(data), name)
  t.check(song ~= nil, name .. ": read (" .. tostring(err) .. ")")
  return song or { instruments = {}, warnings = {} }
end

local function copy(sample)
  local got = {}
  sample.copy(function(chunk)
    got[#got + 1] = chunk
  end)
  return table.concat(got)
end

-- XRNI ------------------------------------------------------------------------

local instrument_xml = [[<?xml version="1.0" encoding="UTF-8"?>
<RenoiseInstrument doc_version="12">
  <Name>Kit &amp; Co</Name>
  <SampleGenerator>
    <Samples>
      <Sample type="Sample">
        <Name>Break</Name>
        <BaseNote>48</BaseNote>
        <SliceMarkers><SliceMarker><SamplePosition>100</SamplePosition></SliceMarker></SliceMarkers>
      </Sample>
      <Sample type="Sample">
        <Name>Break slice</Name>
      </Sample>
      <Sample type="Sample">
        <Name>Snare &#x2192; 2</Name>
        <Volume>0.5</Volume>
        <LoopMode>Forward</LoopMode>
        <LoopStart>2</LoopStart>
        <LoopEnd>10</LoopEnd>
      </Sample>
    </Samples>
  </SampleGenerator>
</RenoiseInstrument>]]

local xrni = build.zip {
  { name = "Instrument.xml", data = instrument_xml },
  { name = "SampleData/Sample00 (Break).flac", data = "fLaC-break" },
  { name = "SampleData/Sample02 (Snare).wav", data = "RIFF-snare" },
}

local xi_song = read(xrni, "Kit.XRNI")
t.eq(xi_song.format, "xrni", "xrni: detected")
t.eq(xi_song.single_instrument, true, "xrni: single instrument")
t.eq(xi_song.title, "Kit & Co", "xrni: title is the instrument name")
t.eq(#xi_song.instruments, 1, "xrni: one instrument")
local kit = xi_song.instruments[1]
t.eq(kit.name, "Kit & Co", "xrni: instrument name")
t.eq(#kit.samples, 2, "xrni: slice without a file is skipped")
t.eq(kit.samples[1].name, "Break", "xrni: sample name")
t.eq(kit.samples[1].ext, "flac", "xrni: extension")
t.eq(kit.samples[1].base_note, 48, "xrni: base note")
t.eq(copy(kit.samples[1]), "fLaC-break", "xrni: verbatim copy")
local snare = kit.samples[2]
t.eq(snare.index, 3, "xrni: file 02 is the third <Sample>")
t.eq(snare.name, "Snare \226\134\146 2", "xrni: name from Instrument.xml, entity decoded")
t.eq(snare.volume, 0.5, "xrni: volume")
t.eq(snare.loop and snare.loop.start, 2, "xrni: loop start")
t.eq(snare.loop and snare.loop.finish, 10, "xrni: loop end")
t.eq(copy(snare), "RIFF-snare", "xrni: second file")

t.eq(read(xrni, "kit.zip").format, "xrni", "xrni: misnamed file found by its first entry")
local song_zip = build.zip { { name = "Song.xml", data = "<RenoiseSong/>" } }
t.eq(read(song_zip, "song.zip").format, "xrns", "xrni: a song zip is still XRNS")

local planned = export.plan_song("Inst/Kit.xrni", xi_song)
t.eq(#planned, 2, "plan: one file per stored sample")
t.eq(planned[1].rel, "Inst/Kit.xrni/01 Break.flac", "plan: instrument file is flat")
t.check(planned[2].rel:find "^Inst/Kit%.xrni/03 Snare" ~= nil, "plan: index then sample name")

-- XI --------------------------------------------------------------------------

local low = string.rep("\10\246\0\127", 8) -- signed 8-bit
local high = string.rep("\0\128\255\127\1\0", 6) -- s16le
local xi_samples = {
  { name = "low", pcm = low, loop = 1, loop_start = 4, loop_len = 8 },
  { name = "", pcm = high, bits = 16, relnote = 12 },
}
local xi = build.xi("Piano", xi_samples)
local xis = read(xi, "piano.xi")
t.eq(xis.format, "xi", "xi: detected")
t.eq(xis.single_instrument, true, "xi: single instrument")
t.eq(#xis.instruments, 1, "xi: one instrument")
t.eq(xis.instruments[1].name, "Piano", "xi: instrument name")
t.eq(#xis.instruments[1].samples, 2, "xi: both samples")
local xm = read(build.xm("song", { { name = "Piano", samples = xi_samples } }), "s.xm")
for k = 1, 2 do
  local a, b = xis.instruments[1].samples[k], xm.instruments[1].samples[k]
  t.eq(a.decode(), b.decode(), "xi: sample " .. k .. " decodes like XM")
  t.eq(a.rate, b.rate, "xi: sample " .. k .. " rate like XM")
  t.eq(a.frames, b.frames, "xi: sample " .. k .. " frames like XM")
end
t.eq(xis.instruments[1].samples[2].name, "Piano", "xi: unnamed sample borrows the instrument name")
t.eq(xis.instruments[1].samples[1].loop.finish, 12, "xi: loop")

-- Registry: instrument files are export-only -----------------------------------

local function has(list, ext)
  for _, e in ipairs(list) do
    if e == ext then
      return true
    end
  end
  return false
end
local all = formats.extensions()
local songs = formats.extensions(nil, { songs_only = true })
t.check(has(all, "xrni") and has(all, "xi"), "registry: export lists instrument files")
t.check(not has(songs, "xrni") and not has(songs, "xi"), "registry: Sift lists no instrument files")
t.check(has(songs, "xrns") and has(songs, "mptm") and has(songs, "umx"), "registry: songs listed")

-- ModPlug ADPCM ---------------------------------------------------------------

-- Delta table 0..7, -8..-1; indices 1 1 15 8 3 0 -> 1 2 1 -7 -4 -4.
local tbl = {}
for i = 0, 15 do
  tbl[#tbl + 1] = string.char((i < 8 and i or i - 16) % 256)
end
local adpcm = table.concat(tbl) .. "\17\143\3"
local want5 = "\0\1\0\2\0\1\0\249\0\252"
local want6 = want5 .. "\0\252"
t.eq(pcm.from_s8(pcm.adpcm4(adpcm, 6)), want6, "adpcm: decoder")

local s3m = read(build.s3m("adpcm", { { name = "a", pcm = adpcm, pack = 4, length = 5 } }), "a.s3m")
t.eq(#s3m.warnings, 0, "adpcm: s3m pack 4 is not skipped")
t.eq(s3m.instruments[1].samples[1].frames, 5, "adpcm: s3m frames")
t.eq(s3m.instruments[1].samples[1].decode(), want5, "adpcm: s3m")
local s3m_odd =
  read(build.s3m("odd", { { name = "a", pcm = adpcm, pack = 1, length = 5 } }), "o.s3m")
t.eq(#s3m_odd.instruments, 0, "adpcm: other s3m packing still skipped")
t.eq(#s3m_odd.warnings, 1, "adpcm: and warned")

local kick = string.rep("\127\1", 4)
local modfile = read(
  build.mod("adpcm", {
    { name = "a", data = "ADPCM" .. adpcm, length = 6 },
    { name = "after", data = kick },
  }),
  "a.mod"
)
t.eq(modfile.instruments[1].samples[1].decode(), want6, "adpcm: mod")
t.eq(modfile.instruments[2].samples[1].decode(), pcm.from_s8(kick), "adpcm: mod next sample found")

local xmfile = read(
  build.xm("adpcm", {
    { name = "i", samples = { { name = "a", raw = adpcm, length = 5, packing = 0xAD } } },
  }),
  "a.xm"
)
t.eq(xmfile.instruments[1].samples[1].decode(), want5, "adpcm: xm")

local itfile = read(
  build.it("adpcm", { { name = "a", values = {}, raw = adpcm, length = 5, cvt = 0xFF } }),
  "a.it"
)
t.eq(itfile.instruments[1].samples[1].decode(), want5, "adpcm: it")

local external =
  read(build.it("ext", { { name = "a", values = { 1, 2, 3 }, cvt = 0x80 } }), "song.MPTM")
t.eq(external.format, "it", "mptm: read by the IT reader")
t.eq(#external.instruments, 0, "mptm: external sample skipped")
t.eq(#external.warnings, 1, "mptm: and warned")

-- Old MPTM (OpenMPT 1.17.02.46-48): 32-bit order list before the tables.
local old_orders = bytes.le16(0) .. bytes.le32(2) .. bytes.le32(0) .. bytes.le32(0xFFFF)
local old = read(
  build.it("old", { { name = "x", values = { 5, 6, 7 } } }, {
    magic = "tpm.",
    cwtv = 0x88C,
    orders = old_orders,
  }),
  "old.mptm"
)
t.eq(old.format, "it", "mptm: legacy magic")
t.eq(#old.instruments, 1, "mptm: tables found after a 32-bit order list")
t.eq(old.instruments[1].samples[1].frames, 3, "mptm: legacy sample read")

t.done()
