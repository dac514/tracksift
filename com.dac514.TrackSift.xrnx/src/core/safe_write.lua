--[[
  The only module in TrackSift that writes, creates folders or deletes.

  Every operation is checked against a fixed list of allowed roots (the sample
  library and TrackSift's cache folder). Anything outside them, or any path with
  a ".." segment, raises an error before the file system is touched. This is
  what keeps the songs being read safe, whatever a bug elsewhere does.

  The file system is injected so the module stays pure and testable:
    fs.open(path, mode) -> handle | nil, err      (io.open)
    fs.mkdir(path)      -> true | nil, err        (os.mkdir inside Renoise)
    fs.exists(path)     -> boolean                (io.exists inside Renoise)
    fs.remove(path)     -> true | nil, err        (os.remove)
]]

local paths = require "src.core.paths"

local M = {}

---@class SafeFs
---@field open fun(path: string, mode: string): file*|nil, string?
---@field mkdir fun(path: string): boolean|nil, string?
---@field exists fun(path: string): boolean
---@field remove fun(path: string): boolean|nil, string?

---@class SafeWriter
---@field roots string[]
---@field fs SafeFs
---@field ci boolean?
local Writer = {}
Writer.__index = Writer

---@param roots string[] allowed root folders (absolute)
---@param fs SafeFs
---@param case_insensitive boolean? true on Windows
---@return SafeWriter
function M.new(roots, fs, case_insensitive)
  local normalized = {}
  for _, r in ipairs(roots) do
    assert(type(r) == "string" and #r > 3, "safe_write: refusing a missing or very short root")
    normalized[#normalized + 1] = paths.normalize(r)
  end
  return setmetatable({ roots = normalized, fs = fs, ci = case_insensitive }, Writer)
end

---Raise unless `path` is one of the roots or lies below one.
---@param path string
---@return string normalized path
function Writer:check(path)
  local p = paths.normalize(path)
  if paths.has_parent_ref(p) then
    error("safe_write: refusing path with '..': " .. p, 0)
  end
  for _, root in ipairs(self.roots) do
    if paths.is_inside(p, root, self.ci) then
      return p
    end
  end
  error("safe_write: refusing to touch a path outside the library: " .. p, 0)
end

---Create `dir` and its parents (only the parts inside a root).
---@param dir string
function Writer:mkdirs(dir)
  local p = self:check(dir)
  if self.fs.exists(p) then
    return
  end
  local parent = paths.dirname(p)
  if parent ~= p and parent ~= "" then
    local inside = false
    for _, root in ipairs(self.roots) do
      if paths.is_inside(parent, root, self.ci) then
        inside = true
      end
    end
    if inside then
      self:mkdirs(parent)
    end
  end
  if not self.fs.exists(p) then
    local ok, err = self.fs.mkdir(p)
    if not ok and not self.fs.exists(p) then
      error("cannot create folder " .. p .. ": " .. tostring(err), 0)
    end
  end
end

---Open a file for writing ("wb"), creating its folder.
---@param path string
---@return file*
function Writer:open(path)
  local p = self:check(path)
  self:mkdirs(paths.dirname(p))
  local handle, err = self.fs.open(p, "wb")
  if not handle then
    error("cannot write " .. p .. ": " .. tostring(err), 0)
  end
  return handle
end

---Write a whole file.
---@param path string
---@param data string
function Writer:write(path, data)
  local h = self:open(path)
  h:write(data)
  h:close()
end

---Delete a file inside a root (missing files are fine).
---@param path string
function Writer:remove(path)
  local p = self:check(path)
  if self.fs.exists(p) then
    local ok, err = self.fs.remove(p)
    if not ok then
      error("cannot delete " .. p .. ": " .. tostring(err), 0)
    end
  end
end

return M
