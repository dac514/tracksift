--[[
  Renoise song (.xrns): a zip with Song.xml and SampleData/. Sample files are
  copied byte for byte (FLAC, OGG, WAV...), so nothing is re-encoded. Song.xml
  is read lightly for names, loop and tuning; every field is optional because
  doc versions vary a lot.
]]

local zip = require "src.core.zip"
local names = require "src.core.names"

local M = {
  id = "xrns",
  name = "Renoise (XRNS)",
  extensions = { "xrns" },
}

function M.detect(head, _)
  return head:sub(1, 4) == "PK\3\4"
end

local ENTITIES = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'" }

---@param s string
---@return string
local function unescape(s)
  return (
    s:gsub("&(#?x?)(%w+);", function(kind, body)
      if kind == "" then
        return ENTITIES[body] or ("&" .. body .. ";")
      end
      local code = tonumber(body, kind == "#x" and 16 or 10)
      if not code or code > 0x10FFFF then
        return ""
      end
      if code < 0x80 then
        return string.char(code)
      elseif code < 0x800 then
        return string.char(0xC0 + math.floor(code / 64), 0x80 + code % 64)
      elseif code < 0x10000 then
        return string.char(
          0xE0 + math.floor(code / 4096),
          0x80 + math.floor(code / 64) % 64,
          0x80 + code % 64
        )
      end
      return string.char(
        0xF0 + math.floor(code / 262144),
        0x80 + math.floor(code / 4096) % 64,
        0x80 + math.floor(code / 64) % 64,
        0x80 + code % 64
      )
    end)
  )
end

---Text of the first direct `<tag>` in `xml` (no nesting awareness needed for leaves).
---@param xml string
---@param tag string
---@return string|nil
local function leaf(xml, tag)
  local v = xml:match("<" .. tag .. ">([^<]*)</" .. tag .. ">")
  return v and unescape(v)
end

---Split `xml` into the bodies of consecutive top-level `<tag>...</tag>` blocks.
---Nested elements with the same name are skipped by counting depth.
---@param xml string
---@param tag string
---@return string[]
local function blocks(xml, tag)
  local out = {}
  local open_pat, close_tok = "<" .. tag .. "[%s>]", "</" .. tag .. ">"
  local pos = 1
  while true do
    local s = xml:find(open_pat, pos)
    if not s then
      break
    end
    local body_start = xml:find(">", s, true) + 1
    local depth, scan = 1, body_start
    local finish
    while depth > 0 do
      local o = xml:find(open_pat, scan)
      local c = xml:find(close_tok, scan, true)
      if not c then
        return out
      end
      if o and o < c then
        depth = depth + 1
        scan = o + 1
      else
        depth = depth - 1
        scan = c + #close_tok
        finish = c
      end
    end
    out[#out + 1] = xml:sub(body_start, finish - 1)
    pos = scan
  end
  return out
end

local LOOP_MODES = { Forward = "forward", PingPong = "pingpong", Backward = "backward" }

---Per-instrument, per-sample properties from Song.xml (0-based like SampleData).
---@param xml string
---@return { name: string?, samples: table[] }[] instruments, string title, string artist
local function parse_song_xml(xml)
  local global = xml:match "<GlobalSongData>(.-)</GlobalSongData>" or ""
  local title = leaf(global, "SongName") or ""
  local artist = leaf(global, "Artist") or ""
  local section = xml:match "<Instruments>(.*)</Instruments>" or ""
  local instruments = {}
  for i, inst in ipairs(blocks(section, "Instrument")) do
    local samples = {}
    local samples_xml = inst:match "<Samples>(.*)</Samples>" or ""
    for j, s in ipairs(blocks(samples_xml, "Sample")) do
      samples[j] = {
        name = leaf(s, "Name"),
        volume = tonumber(leaf(s, "Volume") or ""),
        panning = tonumber(leaf(s, "Panning") or ""),
        base_note = tonumber(leaf(s, "BaseNote") or ""),
        transpose = tonumber(leaf(s, "Transpose") or ""),
        finetune = tonumber(leaf(s, "Finetune") or ""),
        loop_mode = LOOP_MODES[leaf(s, "LoopMode") or ""],
        loop_start = tonumber(leaf(s, "LoopStart") or ""),
        loop_end = tonumber(leaf(s, "LoopEnd") or ""),
      }
    end
    -- The instrument's own <Name> comes before its <Samples> block.
    local head = inst:match "^(.-)<Samples>" or inst
    instruments[i] = { name = leaf(head, "Name"), samples = samples }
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
        local loop
        if sp.loop_mode and sp.loop_start and sp.loop_end and sp.loop_end > sp.loop_start then
          -- Song.xml stores the start 0-based and the end exclusive (Renoise
          -- shows LoopStart 0 / LoopEnd 674 as loop 1-674): checked against
          -- Renoise's own loading of the same file.
          loop = { mode = sp.loop_mode, start = sp.loop_start, finish = sp.loop_end }
        end
        local entry = e
        inst.samples[#inst.samples + 1] = {
          index = si,
          name = names.display(sp.name or sname),
          kind = "file",
          ext = ext:lower(),
          size = e.size,
          crc = e.crc,
          loop = loop,
          base_note = sp.base_note,
          volume = sp.volume,
          panning = sp.panning,
          transpose = sp.transpose,
          finetune = sp.finetune,
          copy = function(sink, yield)
            zip.extract(src, entry, sink, yield)
          end,
        }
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
