--[[
  Renoise song (.xrns): a zip with Song.xml and SampleData/. Sample files are
  copied byte for byte (FLAC, OGG, WAV...), so nothing is re-encoded. Song.xml
  is read lightly for names, loop and tuning; every field is optional because
  doc versions vary a lot.
]]

local names = require "src.core.names"
local zip = require "src.core.zip"
local rxml = require "src.formats.renoise_xml"

local M = {
  id = "xrns",
  name = "Renoise (XRNS)",
  extensions = { "xrns" },
}

function M.detect(head, _)
  return head:sub(1, 4) == "PK\3\4"
end

local leaf = rxml.leaf

---Per-instrument, per-sample properties from Song.xml (0-based like SampleData).
---@param xml string
---@return { name: string?, samples: RenoiseSampleProps[] }[] instruments, string title, string artist
local function parse_song_xml(xml)
  local global = xml:match "<GlobalSongData>(.-)</GlobalSongData>" or ""
  local title = leaf(global, "SongName") or ""
  local artist = leaf(global, "Artist") or ""
  local section = xml:match "<Instruments>(.*)</Instruments>" or ""
  local instruments = {}
  for i, inst in ipairs(rxml.blocks(section, "Instrument")) do
    instruments[i] = { name = rxml.instrument_name(inst), samples = rxml.samples(inst) }
  end
  return instruments, title, artist
end

function M.read(src, ctx)
  local entries, err = zip.entries(src)
  if not entries then
    error(err, 0)
  end
  local props, title, artist = {}, "", ""
  local song_xml = zip.find(entries, "Song.xml")
  if song_xml then
    local ok, xml = pcall(zip.read, src, song_xml)
    if ok then
      props, title, artist = parse_song_xml(xml)
    else
      ctx.warn("Song.xml unreadable: " .. tostring(xml))
    end
  else
    ctx.warn "no Song.xml in archive"
  end

  ---@type table<integer, TrackSiftInstrument>
  local by_index = {}
  local order = {}
  for _, e in ipairs(entries) do
    if not e.is_dir and e.name:sub(1, 11) == "SampleData/" then
      local inum, iname, snum, sname, ext =
        e.name:match "^SampleData/Instrument(%d+) %((.*)%)/Sample(%d+) %((.*)%)%.([%w]+)$"
      if not inum then
        ctx.warn("unexpected sample path: " .. e.name)
      elseif e.encrypted then
        ctx.warn("encrypted sample skipped: " .. e.name)
      else
        local ii, si = tonumber(inum) + 1, tonumber(snum) + 1
        local p = (props[ii] or { samples = {} })
        local sp = p.samples[si] or {}
        local inst = by_index[ii]
        if not inst then
          inst = { index = ii, name = names.display(p.name or iname), samples = {} }
          by_index[ii] = inst
          order[#order + 1] = ii
        end
        local entry = e
        inst.samples[#inst.samples + 1] = rxml.file_sample(
          e,
          si,
          sname,
          ext,
          sp,
          function(sink, yield)
            zip.extract(src, entry, sink, yield)
          end
        )
      end
    end
  end
  table.sort(order)
  local instruments = {}
  for _, ii in ipairs(order) do
    local inst = by_index[ii]
    table.sort(inst.samples, function(a, b)
      return a.index < b.index
    end)
    instruments[#instruments + 1] = inst
  end
  return {
    title = names.display(title),
    artist = names.display(artist),
    instruments = instruments,
  }
end

M._parse_song_xml = parse_song_xml

return M
