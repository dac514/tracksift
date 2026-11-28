--[[
  The Renoise side of file access: builds the environment the pure jobs run in
  (directory listing, stat, read-only open, a SafeWriter limited to the library)
  and knows where TrackSift keeps its own cache.
]]

local paths = require "src.core.paths"
local safe_write = require "src.core.safe_write"

local M = {}

---True where file names are case-insensitive (Windows, and macOS by default).
---@return boolean
function M.case_insensitive()
  local p = os.platform()
  return p == "WINDOWS" or p == "MACINTOSH"
end

---TrackSift's own data folder (temp files for preview and add-to-song).
---@return string
function M.data_dir()
  local p = os.platform()
  local base
  if p == "WINDOWS" then
    base = os.getenv "APPDATA" or os.getenv "USERPROFILE" or os.currentdir()
  elseif p == "MACINTOSH" then
    base = (os.getenv "HOME" or "") .. "/Library/Application Support"
  else
    base = os.getenv "XDG_CONFIG_HOME" or ((os.getenv "HOME" or "") .. "/.config")
  end
  return paths.join(base, "TrackSift")
end

---@return SafeFs
local function fs()
  return {
    open = io.open,
    mkdir = os.mkdir,
    exists = io.exists,
    remove = os.remove,
  }
end

---A writer that can only touch `roots`.
---@param roots string[]
---@return SafeWriter
function M.writer(roots)
  return safe_write.new(roots, fs(), M.case_insensitive())
end

---@class SongFile
---@field path string
---@field rel string relative to the source folder

---Every song file below `root` whose extension is in `wanted`, sorted by path.
---@param root string
---@param wanted table<string, boolean> lower-case extensions
---@param limit integer? stop after this many (default 50000)
---@return SongFile[]
function M.list_songs(root, wanted, limit)
  limit = limit or 50000
  local out = {}
  local stack = { paths.normalize(root) }
  local ci = M.case_insensitive()
  while #stack > 0 and #out < limit do
    local dir = table.remove(stack)
    local ok, dirs = pcall(os.dirnames, dir)
    if ok then
      for _, d in ipairs(dirs) do
        stack[#stack + 1] = paths.join(dir, d)
      end
    end
    local fok, files = pcall(os.filenames, dir)
    if fok then
      for _, f in ipairs(files) do
        if wanted[paths.extension(f)] then
          local p = paths.join(dir, f)
          out[#out + 1] = { path = p, rel = paths.relative(p, root, ci) or f }
        end
      end
    end
  end
  table.sort(out, function(a, b)
    return a.rel:lower() < b.rel:lower()
  end)
  return out
end

---Environment for the export job. `library` nil = dry run (nothing written).
---@param library string|nil
---@return ExportEnv
function M.export_env(library)
  return {
    case_insensitive = M.case_insensitive(),
    clock = os.clock,
    dirnames = os.dirnames,
    filenames = function(dir)
      return os.filenames(dir)
    end,
    stat = function(path)
      local st = io.stat(path)
      if not st then
        return nil
      end
      return { size = st.size, mtime = st.mtime }
    end,
    open = function(path, mode)
      -- Songs are read-only to TrackSift: only the writer may open for writing.
      assert(mode == "rb", "renoise_io: reads must use 'rb'")
      return io.open(path, mode)
    end,
    writer = library and M.writer { library } or nil,
  }
end

return M
