--[[
  labels (user-visible text) and the pure UI models: list, peaks, keys.
]]

---@diagnostic disable: missing-fields, assign-type-mismatch
local t = require "tests.helper"
local labels = require "src.labels"
local list = require "src.model.list"
local peaks = require "src.model.peaks"
local keys = require "src.model.keys"

-- labels -----------------------------------------------------------------------

t.eq(labels.count(0), "0", "count zero")
t.eq(labels.count(1234567), "1,234,567", "count separators")
t.eq(labels.count(999), "999", "count small")
t.eq(labels.plural(1, "song"), "1 song", "plural one")
t.eq(labels.plural(2048, "sample"), "2,048 samples", "plural many")
t.eq(labels.note(48), "C-4", "note C-4")
t.eq(labels.note(61), "C#5", "note C#5")
t.eq(labels.size(2048), "2 KB", "size KB")
t.eq(labels.size(3 * 1048576), "3.0 MB", "size MB")
t.eq(labels.duration(0.8412), "0.84 s", "short duration")
t.eq(labels.duration(75), "1:15", "long duration")
t.eq(
  labels.sample_details {
    kind = "pcm",
    rate = 22050,
    bits = 8,
    channels = 1,
    frames = 18522,
    loop = { mode = "forward", start = 0, finish = 10 },
    base_note = 48,
  },
  "22,050 Hz  ·  8-bit  ·  mono  ·  0.84 s  ·  loop  ·  C-4",
  "pcm details"
)
t.eq(
  labels.sample_details { kind = "file", ext = "flac", size = 2097152, base_note = 50 },
  "FLAC  ·  2.0 MB  ·  D-4",
  "file details"
)
t.eq(labels.provenance("tune.rns", "Drums"), "tune.rns  ›  Drums", "provenance")
t.eq(labels.provenance("tune.rns", ""), "tune.rns", "provenance without instrument")
t.eq(
  labels.sample_row({ index = 3, samples = { {} } }, { index = 1, name = "909kick" }),
  "03  909kick",
  "row single"
)
t.eq(
  labels.sample_row({ index = 3, samples = { {}, {} } }, { index = 2, name = "snare" }),
  "03.02  snare",
  "row multi"
)
t.eq(labels.song_row "Album/Side A/tune.rns", "tune.rns   Album/Side A", "song row with folder")
t.eq(labels.song_row "groove.xrns", "groove.xrns", "song row at top")
local sn, sd = labels.song_parts "Album/Side A/tune.rns"
t.eq(sn .. "|" .. sd, "tune.rns|Album/Side A", "song parts")
local tn, td = labels.song_parts "top.xm"
t.eq(tn .. "|" .. td, "top.xm|", "song parts at top")
local state =
  { phase = "exporting", done = 1234, total = 2174, samples = 18005, issues = { 1, 2, 3 } }
t.eq(labels.progress(state), "1,234 / 2,174 songs  ·  18,005 samples  ·  3 issues", "progress")
t.eq(labels.fraction(state), 1234 / 2174, "fraction")
t.eq(
  labels.export_summary {
    phase = "done",
    read = 0,
    failed = 0,
    written = 0,
    unchanged = 5,
    issues = {},
  },
  "Already up to date: 5 songs unchanged.",
  "summary unchanged"
)
t.eq(
  labels.export_summary {
    phase = "done",
    read = 1,
    failed = 1,
    written = 0,
    unchanged = 5,
    issues = { 1 },
  },
  "Already up to date: 5 songs unchanged. 1 song could not be read (see the report).",
  "summary unchanged with an unreadable song"
)
t.eq(
  labels.export_summary {
    phase = "done",
    read = 2,
    failed = 0,
    written = 30,
    duplicates = 4,
    issues = { 1 },
  },
  "Done. 30 samples written from 2 songs, 4 identical skipped, 1 issue.",
  "summary done"
)
t.eq(labels.middle("abcdefghij", 20), "abcdefghij", "middle short")
t.eq(#labels.middle(string.rep("a", 50), 20) <= 22, true, "middle shortened")
local m = labels.middle(string.rep("é", 30), 12)
t.check(m:find "…" ~= nil, "middle has ellipsis")
t.check(require("src.core.names").is_utf8(m), "middle keeps valid UTF-8")

-- list -------------------------------------------------------------------------

local l = list.new(3)
local items = {}
for i, name in ipairs { "kick.xm", "snare.it", "Kick Deep.mod", "pad.xrns", "hat.s3m" } do
  items[i] = { text = name, key = name }
end
l:set_items(items)
t.eq(l:count(), 5, "list: all items")
t.eq(l.selected, 1, "list: first selected")
t.eq(#l:visible(), 3, "list: visible rows")
l:move(3)
t.eq(l.selected, 4, "list: move")
t.eq(l.top, 2, "list: scrolls to reveal")
l:move(10)
t.eq(l.selected, 5, "list: clamped at end")
l:set_query "KICK"
t.eq(l:count(), 2, "list: case-insensitive filter")
t.eq(l:selected_item().text, "kick.xm", "list: selection falls back to first match")
l:select(2)
l:set_query "kick d"
t.eq(l:count(), 1, "list: all words must match")
t.eq(l:selected_item().text, "Kick Deep.mod", "list: selection kept when still visible")
l:set_query "zzz"
t.eq(l:count(), 0, "list: no match")
t.eq(l:selected_item(), nil, "list: nothing selected")
t.eq(l:move(1), false, "list: moving an empty list does nothing")
l:set_query ""
l:scroll_to(99)
t.eq(l.top, 3, "list: scroll clamped")
l:select(5)
t.eq(l:page(-1), true, "list: page up")
t.eq(l.selected, 3, "list: page moves by rows - 1")

-- peaks ------------------------------------------------------------------------

local pcm = ("\0\128"):rep(4) .. ("\255\127"):rep(4) -- 4 x -1.0 then 4 x ~+1.0
local p = peaks.from_s16(pcm, 1, 2)
t.eq(p.columns, 2, "peaks: columns")
t.eq(p.min[1], -1, "peaks: negative column")
t.check(p.max[2] > 0.99, "peaks: positive column")
local empty = peaks.from_s16("", 1, 4)
t.eq(empty.min[1], 0, "peaks: empty sample is flat")

-- keys ---------------------------------------------------------------------------

t.eq(keys.action({ name = "down" }).delta, 1, "keys: down")
t.eq(keys.action({ name = "return" }).type, "add", "keys: return adds")
t.eq(keys.action({ name = "space" }).type, "preview", "keys: space previews")
t.eq(keys.action({ name = "a", character = "a" }).char, "a", "keys: typing")
t.eq(
  keys.action { name = "a", modifiers = "control", character = "a" },
  nil,
  "keys: ctrl passes through"
)
t.eq(keys.action { name = "f1" }, nil, "keys: unknown passes through")
t.eq(keys.action({ name = "tab", modifiers = "shift" }).delta, -1, "keys: shift-tab")
t.eq(
  keys.action({ name = "up", modifiers = "shift" }).type,
  "octave",
  "keys: shift-up shifts the octave"
)
t.eq(keys.action({ name = "down", modifiers = "shift" }).delta, -1, "keys: shift-down")
t.eq(labels.pitch(48, 0), "C-4  ·  as written", "pitch as written")
t.eq(labels.pitch(48, 2), "C-6  ·  2 octaves up", "pitch up")
t.eq(labels.pitch(60, -1), "C-4  ·  1 octave down", "pitch down")

t.done()
