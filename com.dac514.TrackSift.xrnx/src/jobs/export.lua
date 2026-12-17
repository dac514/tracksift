--[[
  Export job: every sample of every song under the source folders becomes a
  plain audio file in the library folder. Pure Lua; runs inside a coroutine and
  yields whenever its time slice is used up.

  * Songs are only ever opened "rb" through `env.open`.
  * Every write and delete goes through `env.writer` (a SafeWriter limited to the
    library folder). A dry run passes no writer and writes nothing.
  * Incremental: `.tracksift/manifest.lua` remembers each song's size, mtime and
    output files, so a second run only reads songs that changed.
  * Identical samples are found by content: decoded PCM for tracker samples,
    the audio fingerprint in the header for FLAC files (Renoise stamps its
    encoder version into each file, so the bytes of the same audio differ),
    and the stored bytes for other files.
]]

local crc32 = require "src.core.crc32"
local flac = require "src.core.flac"
local formats = require "src.formats"
local names = require "src.core.names"
local paths = require "src.core.paths"
local serialize = require "src.core.serialize"
local wav = require "src.core.wav"

local M = {}

-- 2: FLAC samples are keyed by their audio fingerprint, not their bytes.
M.LAYOUT_VERSION = 2
M.MANIFEST = ".tracksift/manifest.lua"
M.INDEX = "TrackSift Index.csv"
M.REPORT = "TrackSift Report.txt"
M.CANCELLED = "tracksift: cancelled"
-- Longest full path written (Windows MAX_PATH is 260 including the drive and NUL).
M.PATH_LIMIT = 250
-- Longest "NNN instrument/NNN sample.flac" tail (names are cut to 48 bytes).
M.TAIL_RESERVE = 112

---Four hex digits identifying a name (used when a long name has to be cut).
---@param s string
---@return string
local function short_hash(s)
  return ("%04x"):format(crc32.of(s) % 65536)
end

---@class ExportEnv
---@field dirnames fun(path: string): string[]
---@field filenames fun(path: string): string[]
---@field stat fun(path: string): { size: integer, mtime: integer }|nil
---@field open fun(path: string, mode: string): file*|nil, string?
---@field writer SafeWriter|nil nil for a dry run
---@field clock fun(): number seconds
---@field case_insensitive boolean?

---@class ExportOptions
---@field sources string[]
---@field library string
---@field formats table<string, boolean>? enabled format ids (nil = all)
---@field skip_duplicates boolean?
---@field budget number? seconds per time slice (default 0.03)

---@class ExportIssue
---@field path string
---@field message string

---@class ExportState
---@field phase "listing"|"exporting"|"done"|"cancelled"|"failed"
---@field total integer songs found
---@field done integer songs handled
---@field unchanged integer
---@field read integer songs read this run
---@field failed integer
---@field samples integer samples handled this run
---@field written integer files written
---@field duplicates integer identical samples skipped
---@field bytes integer bytes written
---@field current string
---@field issues ExportIssue[]
---@field cancel boolean set by the UI to stop
---@field error string?

---@return ExportState
function M.new_state()
  return {
    phase = "listing",
    total = 0,
    done = 0,
    unchanged = 0,
    read = 0,
    failed = 0,
    samples = 0,
    written = 0,
    duplicates = 0,
    bytes = 0,
    current = "",
    issues = {},
    cancel = false,
  }
end

---Check a library folder against the sources. Returns an error message or nil.
---@param library string
---@param sources string[]
---@param case_insensitive boolean?
---@return string|nil
function M.validate(library, sources, case_insensitive)
  if not library or library == "" then
    return "Choose a library folder"
  end
  if #sources == 0 then
    return "Add a folder of songs"
  end
  for _, s in ipairs(sources) do
    if paths.overlaps(library, s, case_insensitive) then
      return "The library must be outside your song folders"
    end
  end
  return nil
end

---Library-relative folder for each source root (its name, made unique).
---@param sources string[]
---@return table<string, string>
function M.source_folders(sources)
  local used, out = {}, {}
  for _, root in ipairs(sources) do
    local base = names.file_name(paths.basename(root), 64) or "Songs"
    local name, n = base, 2
    while used[name:lower()] do
      name = base .. " " .. n
      n = n + 1
    end
    used[name:lower()] = true
    out[root] = name
  end
  return out
end

---Relative output paths for a song's samples, in song order.
---@param song_folder string library-relative folder of the song
---@param song TrackSiftSong
---@return { inst: TrackSiftInstrument, sample: TrackSiftSample, rel: string }[]
function M.plan_song(song_folder, song)
  local out = {}
  local max_inst = 0
  for _, inst in ipairs(song.instruments) do
    max_inst = math.max(max_inst, inst.index)
  end
  for _, inst in ipairs(song.instruments) do
    local iname = names.file_name(inst.name) or "Instrument"
    local iprefix = names.pad(inst.index, max_inst)
    if song.single_instrument then
      -- An instrument file (XRNI, XI): its samples sit right in its folder.
      local max_s = 0
      for _, s in ipairs(inst.samples) do
        max_s = math.max(max_s, s.index)
      end
      for _, s in ipairs(inst.samples) do
        local sname = names.file_name(s.name) or iname
        local ext = s.kind == "file" and s.ext or "wav"
        out[#out + 1] = {
          inst = inst,
          sample = s,
          rel = song_folder .. "/" .. names.pad(s.index, max_s) .. " " .. sname .. "." .. ext,
        }
      end
    elseif #inst.samples == 1 then
      local s = inst.samples[1]
      local label = names.file_name(inst.name) or names.file_name(s.name) or "Sample"
      local ext = s.kind == "file" and s.ext or "wav"
      out[#out + 1] = {
        inst = inst,
        sample = s,
        rel = song_folder .. "/" .. iprefix .. " " .. label .. "." .. ext,
      }
    else
      local max_s = 0
      for _, s in ipairs(inst.samples) do
        max_s = math.max(max_s, s.index)
      end
      for _, s in ipairs(inst.samples) do
        local sname = names.file_name(s.name) or iname
        local ext = s.kind == "file" and s.ext or "wav"
        out[#out + 1] = {
          inst = inst,
          sample = s,
          rel = song_folder
            .. "/"
            .. iprefix
            .. " "
            .. iname
            .. "/"
            .. names.pad(s.index, max_s)
            .. " "
            .. sname
            .. "."
            .. ext,
        }
      end
    end
  end
  return out
end

---@param s string
---@return string
local function csv(s)
  s = tostring(s or "")
  if s:find '[,"\r\n]' then
    return '"' .. s:gsub('"', '""') .. '"'
  end
  return s
end

---Build the human-readable index from the manifest.
---@param manifest table
---@return string
function M.index_csv(manifest)
  local lines = {
    "song,format,instrument,instrument_name,sample,sample_name,file,same_as",
  }
  local keys = {}
  for k in pairs(manifest.sources) do
    keys[#keys + 1] = k
  end
  table.sort(keys)
  for _, k in ipairs(keys) do
    local entry = manifest.sources[k]
    for _, row in ipairs(entry.rows or {}) do
      lines[#lines + 1] = table.concat({
        csv(entry.display or k),
        csv(entry.format),
        csv(row.i),
        csv(row.iname),
        csv(row.s),
        csv(row.sname),
        csv(row.file),
        csv(row.same_as),
      }, ",")
    end
  end
  return table.concat(lines, "\r\n") .. "\r\n"
end

---@param state ExportState
---@return string
function M.report(state)
  local lines = {
    "TrackSift export report",
    "",
    ("Songs found: %d (read %d, unchanged %d, failed %d)"):format(
      state.total,
      state.read,
      state.unchanged,
      state.failed
    ),
    ("Samples: %d (written %d, identical skipped %d)"):format(
      state.samples,
      state.written,
      state.duplicates
    ),
    "",
  }
  if #state.issues == 0 then
    lines[#lines + 1] = "No issues."
  else
    lines[#lines + 1] = "Issues:"
    for _, issue in ipairs(state.issues) do
      lines[#lines + 1] = "  " .. issue.path .. ": " .. issue.message
    end
  end
  return table.concat(lines, "\r\n") .. "\r\n"
end

---@param env ExportEnv
---@param path string
---@return table|nil
local function load_manifest(env, path)
  local h = env.open(path, "rb")
  if not h then
    return nil
  end
  local text = h:read "*a"
  h:close()
  local value = serialize.decode(text or "")
  if type(value) ~= "table" or type(value.sources) ~= "table" then
    return nil
  end
  if value.layout == 1 then
    -- Same paths, but copied files now get a new duplicate key: read those
    -- songs once more. Re-reading removes their old files first, so files
    -- that are now duplicates do not stay behind.
    for _, entry in pairs(value.sources) do
      for _, row in ipairs(entry.rows or {}) do
        if type(row.key) == "string" and row.key:sub(1, 2) == "f:" then
          entry.mtime = -1
          break
        end
      end
    end
    value.layout = M.LAYOUT_VERSION
  end
  if value.layout ~= M.LAYOUT_VERSION then
    return nil
  end
  return value
end

local STOP = "tracksift: enough"

---The first `n` bytes of a stored file, without copying the rest.
---@param sample TrackSiftSample
---@param n integer
---@param tick fun()
---@return string
local function file_head(sample, n, tick)
  local got, len = {}, 0
  local copy = sample.copy --[[@as fun(sink: fun(chunk: string), yield: fun()?)]]
  local ok, err = pcall(copy, function(chunk)
    got[#got + 1] = chunk
    len = len + #chunk
    if len >= n then
      error(STOP, 0)
    end
  end, tick)
  if not ok and err ~= STOP then
    error(err, 0)
  end
  return table.concat(got):sub(1, n)
end

---Duplicate key of a stored file: its audio fingerprint for FLAC, else its bytes.
---@param sample TrackSiftSample
---@param tick fun()
---@return string
function M.file_key(sample, tick)
  if sample.ext == "flac" then
    local fp = flac.fingerprint(file_head(sample, flac.HEAD_BYTES, tick))
    if fp then
      return "a:" .. fp
    end
  end
  return ("f:%08x:%d"):format(sample.crc or 0, sample.size or 0)
end

---Run the export. Call inside a coroutine. Progress is reported through `state`.
---@param opts ExportOptions
---@param env ExportEnv
---@param state ExportState
---@return ExportState
function M.run(opts, env, state)
  local ci = env.case_insensitive
  local library = paths.normalize(opts.library)
  local sources = {}
  for _, s in ipairs(opts.sources) do
    sources[#sources + 1] = paths.normalize(s)
  end
  local problem = M.validate(library, sources, ci)
  if problem then
    state.phase, state.error = "failed", problem
    return state
  end
  local writer = env.writer
  local budget = opts.budget or 0.03
  local t0 = env.clock()
  local function tick()
    if state.cancel then
      error(M.CANCELLED, 0)
    end
    if env.clock() - t0 >= budget then
      coroutine.yield()
      t0 = env.clock()
      if state.cancel then
        error(M.CANCELLED, 0)
      end
    end
  end

  local manifest_path = paths.join(library, M.MANIFEST)
  local manifest = load_manifest(env, manifest_path) or { layout = M.LAYOUT_VERSION, sources = {} }
  local function save_manifest()
    if writer then
      writer:write(manifest_path, serialize.encode(manifest))
    end
  end

  -- 1. List the songs.
  local wanted = {}
  for _, ext in ipairs(formats.extensions(opts.formats)) do
    wanted[ext] = true
  end
  local folders = M.source_folders(sources)
  local songs = {}
  local ok, err = pcall(function()
    for _, root in ipairs(sources) do
      local stack = { root }
      while #stack > 0 do
        local dir = table.remove(stack)
        state.current = dir
        local dok, dirs = pcall(env.dirnames, dir)
        if dok then
          table.sort(dirs)
          for i = #dirs, 1, -1 do
            stack[#stack + 1] = paths.join(dir, dirs[i])
          end
        else
          state.issues[#state.issues + 1] = { path = dir, message = "cannot list folder" }
        end
        local fok, files = pcall(env.filenames, dir)
        if fok then
          table.sort(files)
          for _, f in ipairs(files) do
            if wanted[paths.extension(f)] then
              songs[#songs + 1] = { root = root, path = paths.join(dir, f) }
            end
          end
        end
        tick()
      end
    end
  end)
  if not ok then
    state.phase = err == M.CANCELLED and "cancelled" or "failed"
    state.error = err ~= M.CANCELLED and tostring(err) or nil
    return state
  end
  state.total = #songs
  state.phase = "exporting"

  -- Files already in the library, by content key (for skipping duplicates).
  local by_key = {}
  for _, entry in pairs(manifest.sources) do
    for _, row in ipairs(entry.rows or {}) do
      if row.key and not row.same_as then
        by_key[row.key] = row.file
      end
    end
  end

  ---Remove a song's previous output and forget its content keys.
  local function forget(entry)
    for _, row in ipairs(entry.rows or {}) do
      if not row.same_as then
        if writer then
          writer:remove(paths.join(library, row.file))
        end
        if row.key and by_key[row.key] == row.file then
          by_key[row.key] = nil
        end
      end
    end
  end

  local queue = {}
  for i, s in ipairs(songs) do
    queue[i] = s
  end
  local since_save = 0
  local processed = {}

  local function export_song(item)
    local key = item.path
    local rel_song = paths.relative(item.path, item.root, ci) or paths.basename(item.path)
    local display = folders[item.root] .. "/" .. rel_song
    state.current = display
    local st = env.stat(item.path)
    local old = manifest.sources[key]
    if
      writer
      and old
      and st
      and old.size == st.size
      and old.mtime == st.mtime
      and not old.error
    then
      state.unchanged = state.unchanged + 1
      return
    end
    if old then
      forget(old)
      -- Songs that pointed at those files must be redone too.
      local removed = {}
      for _, row in ipairs(old.rows or {}) do
        if not row.same_as then
          removed[row.file] = true
        end
      end
      for other_key, other in pairs(manifest.sources) do
        if other_key ~= key then
          for _, row in ipairs(other.rows or {}) do
            if row.same_as and removed[row.same_as] then
              other.mtime = -1
              if processed[other_key] then
                processed[other_key] = nil
                queue[#queue + 1] = { root = other.root, path = other_key }
              end
              break
            end
          end
        end
      end
      manifest.sources[key] = nil
    end
    state.read = state.read + 1
    local entry = {
      root = item.root,
      display = display,
      size = st and st.size or -1,
      mtime = st and st.mtime or -1,
      rows = {},
    }
    local song, close = formats.read_file(item.path, env.open)
    if not song then
      entry.error = tostring(close)
      manifest.sources[key] = entry
      state.failed = state.failed + 1
      state.issues[#state.issues + 1] = { path = display, message = entry.error }
      return
    end
    ---@cast close fun()
    entry.format = song.format
    for _, w in ipairs(song.warnings) do
      state.issues[#state.issues + 1] = { path = display, message = w }
    end
    -- Fit the song folder once (leaving room for the longest instrument/sample
    -- tail) so all of a song's files share one folder, however long its path.
    local song_folder = paths.fit(
      folders[item.root] .. "/" .. rel_song,
      M.PATH_LIMIT - #library - 1 - M.TAIL_RESERVE,
      short_hash
    )
    local title = song.title ~= "" and song.title or paths.stem(item.path)
    local sok, serr = pcall(function()
      for _, p in ipairs(M.plan_song(song_folder, song)) do
        p.rel = paths.fit(p.rel, M.PATH_LIMIT - #library - 1, short_hash)
        local s = p.sample
        local row =
          { i = p.inst.index, iname = p.inst.name, s = s.index, sname = s.name, file = p.rel }
        local data, ckey
        local xok, xerr = pcall(function()
          if s.kind == "pcm" then
            local decode = s.decode --[[@as fun(yield: fun()?): string]]
            local pcm_data = decode(tick)
            ckey = ("p:%08x:%d:%d:%d"):format(
              crc32.of(pcm_data),
              #pcm_data,
              s.rate or 0,
              s.channels or 1
            )
            data = pcm_data
          else
            ckey = M.file_key(s, tick)
          end
        end)
        tick()
        if not xok then
          if xerr == M.CANCELLED then
            error(xerr, 0)
          end
          state.issues[#state.issues + 1] = {
            path = display,
            message = ("instrument %d sample %d: %s"):format(p.inst.index, s.index, tostring(xerr)),
          }
        else
          row.key = ckey
          state.samples = state.samples + 1
          local same = opts.skip_duplicates and by_key[ckey]
          if same then
            row.same_as = same
            row.file = same
            state.duplicates = state.duplicates + 1
          else
            if s.kind == "pcm" then
              local file = wav.encode {
                rate = s.rate,
                channels = s.channels or 1,
                pcm = data,
                root_note = (s.base_note or 48) + 12,
                loop = s.loop,
                info = {
                  { "INAM", s.name ~= "" and s.name or p.inst.name },
                  { "IPRD", title },
                  { "IART", song.artist or "" },
                  {
                    "ICMT",
                    ("TrackSift: %s, instrument %d, sample %d"):format(
                      display,
                      p.inst.index,
                      s.index
                    ),
                  },
                  { "ISFT", "TrackSift" },
                },
              }
              if writer then
                writer:write(paths.join(library, p.rel), file)
              end
              state.bytes = state.bytes + #file
            else
              local h = writer and writer:open(paths.join(library, p.rel))
              local wok, werr = pcall(function()
                local copy = s.copy --[[@as fun(sink: fun(chunk: string), yield: fun()?)]]
                copy(function(chunk)
                  if h then
                    h:write(chunk)
                  end
                  state.bytes = state.bytes + #chunk
                end, tick)
              end)
              if h then
                h:close()
              end
              if not wok then
                if writer then
                  writer:remove(paths.join(library, p.rel))
                end
                error(werr, 0)
              end
            end
            by_key[ckey] = p.rel
            state.written = state.written + 1
          end
          entry.rows[#entry.rows + 1] = row
        end
      end
    end)
    close()
    manifest.sources[key] = entry
    if not sok then
      if serr == M.CANCELLED then
        entry.mtime = -1 -- incomplete: redo next time
        error(serr, 0)
      end
      entry.error = tostring(serr)
      state.failed = state.failed + 1
      state.issues[#state.issues + 1] = { path = display, message = entry.error }
    end
  end

  local run_ok, run_err = pcall(function()
    local i = 1
    while i <= #queue do
      local item = queue[i]
      processed[item.path] = true
      local item_ok, item_err = pcall(export_song, item)
      if not item_ok then
        if item_err == M.CANCELLED then
          error(item_err, 0)
        end
        state.failed = state.failed + 1
        state.issues[#state.issues + 1] = { path = item.path, message = tostring(item_err) }
      end
      if i <= #songs then
        state.done = state.done + 1
      end
      since_save = since_save + 1
      if since_save >= 25 then
        save_manifest()
        since_save = 0
      end
      tick()
      i = i + 1
    end
  end)

  -- Songs that disappeared since the last run keep their files (pruning is
  -- a separate, explicit action) but are marked as missing.
  local present = {}
  for _, s in ipairs(songs) do
    present[s.path] = true
  end
  for k, entry in pairs(manifest.sources) do
    entry.missing = (not present[k]) or nil
  end

  if writer then
    save_manifest()
    writer:write(paths.join(library, M.INDEX), M.index_csv(manifest))
    writer:write(paths.join(library, M.REPORT), M.report(state))
  end
  if run_ok then
    state.phase = "done"
  elseif run_err == M.CANCELLED then
    state.phase = "cancelled"
  else
    state.phase, state.error = "failed", tostring(run_err)
  end
  state.current = ""
  return state
end

return M
