--[[
  Renoise instrument (.xrni): a zip with Instrument.xml and
  SampleData/SampleNN (name).ext. Like XRNS, sample files are copied byte for
  byte. File NN belongs to the (NN+1)th <Sample> of Instrument.xml.

  Sliced instruments store only the whole sample; the slices are <Sample>
  blocks with no file, so only the whole sample is exported.

  Export only: Renoise loads XRNI itself, so the Sift view does not list it.
]]

local bytes = require "src.core.bytes"
local names = require "src.core.names"
local zip = require "src.core.zip"
local rxml = require "src.formats.renoise_xml"

local M = {
  id = "xrni",
  name = "Renoise (XRNI)",
  extensions = { "xrni" },
  instrument = true,
}

---A zip whose first entry is Instrument.xml, or any zip named .xrni.
function M.detect(head, ext)
  if head:sub(1, 4) ~= "PK\3\4" then
    return false
  end
  if ext == "xrni" then
    return true
  end
  local len = #head >= 28 and bytes.u16(head, 26) or 0
  return head:sub(31, 30 + len) == "Instrument.xml"
end

function M.read(src, ctx)
  local entries, err = zip.entries(src)
  if not entries then
    error(err, 0)
  end
  local props, iname = {}, nil
  local xml_entry = zip.find(entries, "Instrument.xml")
  if xml_entry then
    local ok, xml = pcall(zip.read, src, xml_entry)
    if ok then
      props = rxml.samples(xml)
      iname = rxml.instrument_name(xml)
    else
      ctx.warn("Instrument.xml unreadable: " .. tostring(xml))
    end
  else
    ctx.warn "no Instrument.xml in archive"
  end

  local samples = {}
  for _, e in ipairs(entries) do
    if not e.is_dir and e.name:sub(1, 11) == "SampleData/" then
      local snum, sname, ext = e.name:match "^SampleData/Sample(%d+) %((.*)%)%.([%w]+)$"
      if not snum then
        ctx.warn("unexpected sample path: " .. e.name)
      elseif e.encrypted then
        ctx.warn("encrypted sample skipped: " .. e.name)
      else
        local si = tonumber(snum) + 1
        local entry = e
        samples[#samples + 1] = rxml.file_sample(
          e,
          si,
          sname,
          ext,
          props[si] or {},
          function(sink, yield)
            zip.extract(src, entry, sink, yield)
          end
        )
      end
    end
  end
  table.sort(samples, function(a, b)
    return a.index < b.index
  end)
  local name = names.display(iname)
  local instruments = {}
  if #samples > 0 then
    instruments[1] = { index = 1, name = name ~= "" and name or "Instrument", samples = samples }
  end
  return {
    title = name,
    instruments = instruments,
    single_instrument = true,
  }
end

return M
