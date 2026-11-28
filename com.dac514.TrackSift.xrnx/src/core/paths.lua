--[[
  Path helpers. Pure Lua. Paths are normalised to forward slashes, which every
  platform Renoise runs on accepts.
]]

local M = {}

---@param p string
---@return string
function M.normalize(p)
  p = p:gsub("\\", "/")
  local unc = p:sub(1, 2) == "//"
  p = p:gsub("/+", "/")
  if unc then
    p = "/" .. p
  end
  if #p > 1 and p:sub(-1) == "/" and not p:match "^%a:/$" then
    p = p:sub(1, -2)
  end
  return p
end

---@param ... string
---@return string
function M.join(...)
  local parts = { ... }
  local out = {}
  for i, part in ipairs(parts) do
    if part ~= "" then
      if i > 1 then
        part = part:gsub("^[/\\]+", "")
      end
      out[#out + 1] = part
    end
  end
  return M.normalize(table.concat(out, "/"))
end

---@param a string
---@param b string
---@param case_insensitive boolean?
---@return boolean
local function same(a, b, case_insensitive)
  if case_insensitive then
    return a:lower() == b:lower()
  end
  return a == b
end

---True when `child` is `parent` or lies below it.
---@param child string
---@param parent string
---@param case_insensitive boolean? true on Windows
---@return boolean
function M.is_inside(child, parent, case_insensitive)
  child, parent = M.normalize(child), M.normalize(parent)
  if same(child, parent, case_insensitive) then
    return true
  end
  local prefix = parent:sub(-1) == "/" and parent or parent .. "/"
  return same(child:sub(1, #prefix), prefix, case_insensitive)
end

---Two folders overlap when either contains the other.
---@param a string
---@param b string
---@param case_insensitive boolean?
---@return boolean
function M.overlaps(a, b, case_insensitive)
  return M.is_inside(a, b, case_insensitive) or M.is_inside(b, a, case_insensitive)
end

---`child` relative to `parent` ("" when equal); nil when not inside.
---@param child string
---@param parent string
---@param case_insensitive boolean?
---@return string|nil
function M.relative(child, parent, case_insensitive)
  child, parent = M.normalize(child), M.normalize(parent)
  if not M.is_inside(child, parent, case_insensitive) then
    return nil
  end
  if #child == #parent then
    return ""
  end
  local skip = parent:sub(-1) == "/" and #parent or #parent + 1
  return child:sub(skip + 1)
end

---@param p string
---@return string
function M.basename(p)
  p = M.normalize(p)
  return p:match "[^/]+$" or p
end

---@param p string
---@return string
function M.dirname(p)
  p = M.normalize(p)
  local d = p:match "^(.*)/[^/]*$"
  if d == nil then
    return ""
  end
  if d == "" then
    return "/"
  end
  if d:match "^%a:$" then
    return d .. "/"
  end
  return d
end

---Lower-case extension without the dot ("" when none).
---@param p string
---@return string
function M.extension(p)
  local ext = M.basename(p):match "%.([^.]+)$"
  return ext and ext:lower() or ""
end

---File name without its extension.
---@param p string
---@return string
function M.stem(p)
  local base = M.basename(p)
  return base:match "^(.+)%.[^.]+$" or base
end

---Shorten a relative path to at most `budget` bytes (Windows' 260-character
---path limit applies to library + relative path). The longest components are
---cut first; a cut component gets a short hash of its original name so cut
---names stay unique. The first component and file extensions are kept.
---@param rel string
---@param budget integer
---@param hash fun(s: string): string short, stable, filename-safe
---@return string
function M.fit(rel, budget, hash)
  if #rel <= budget then
    return rel
  end
  local parts = {}
  for seg in rel:gmatch "[^/]+" do
    parts[#parts + 1] = seg
  end
  local function total()
    return #table.concat(parts, "/")
  end
  local MIN = 12
  local guard = 0
  while total() > budget and guard < 64 do
    guard = guard + 1
    local longest, at = 0, nil
    for i = 2, #parts do
      if #parts[i] > longest and #parts[i] > MIN then
        longest, at = #parts[i], i
      end
    end
    if not at then
      break
    end
    local seg = parts[at]
    local stem, ext = seg, ""
    if at == #parts then
      stem, ext = seg:match "^(.-)(%.[^.]+)$"
      if not stem then
        stem, ext = seg, ""
      end
    end
    local tag = "~" .. hash(seg)
    local keep = math.max(MIN - #tag, #stem - (total() - budget) - #tag)
    keep = math.min(keep, #stem - 1)
    -- never split a UTF-8 character
    while keep > 0 and (stem:byte(keep + 1) or 0) >= 0x80 and (stem:byte(keep + 1) or 0) < 0xC0 do
      keep = keep - 1
    end
    local cut = stem:sub(1, keep):gsub("[%s%.]+$", "")
    parts[at] = cut .. tag .. ext
  end
  return table.concat(parts, "/")
end

---True when the path contains a ".." segment.
---@param p string
---@return boolean
function M.has_parent_ref(p)
  for seg in M.normalize(p):gmatch "[^/]+" do
    if seg == ".." then
      return true
    end
  end
  return false
end

return M
