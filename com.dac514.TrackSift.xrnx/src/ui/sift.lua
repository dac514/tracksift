--[[
  Sift view: pick a song -> pick a sample -> hear it -> add it.

  Left: songs below the chosen source folder. Middle: that song's samples.
  Right: a card with the sample's name, waveform, details and actions.
  Everything is reachable from the keyboard (see src/model/keys.lua).
]]

local formats = require "src.formats"
local io_env = require "src.renoise_io"
local labels = require "src.labels"
local list = require "src.model.list"
local paths = require "src.core.paths"
local peaks = require "src.model.peaks"
local song_io = require "src.song_io"
local w = require "src.ui.widgets"

local M = {}

M.ROWS = 18
M.SONGS_W = 290
M.SAMPLES_W = 250
M.CARD_W = 380
M.WAVE_H = 132
M.NAME_W = 132 -- song name column inside the Songs list; the folder follows, muted

---@class SiftView
---@field view renoise.Views.View
---@field key fun(action: KeyAction): boolean
---@field refresh fun()
---@field cleanup fun()
---@field status fun(): string

---@param app table the application module
---@param vb renoise.ViewBuilder
---@return SiftView
function M.build(app, vb)
  local prefs = app.prefs()
  local songs = list.new(M.ROWS)
  local samples = list.new(M.ROWS)
  local focus = "songs"
  local open ---@type { path: string, rel: string, song: TrackSiftSong, close: fun() }|nil
  local current ---@type { inst: TrackSiftInstrument, sample: TrackSiftSample }|nil
  local wave_peaks ---@type Peaks|nil
  local wave_loop ---@type { start: number, finish: number }|nil
  local preview_for ---@type TrackSiftSample|nil the sample loaded in the preview instrument
  local status_text = ""
  local user_moved = false -- set by the first key or click that changes a selection
  local octave = 0 -- preview transposition; sticky while browsing (old XMs are often played high)
  local error_text ---@type string|nil
  local wave_w = M.CARD_W - 2 * w.INNER
  local syncing = false -- true while code (not the user) sets the source popup

  local song_list, sample_list ---@type ListWidget, ListWidget

  -- helpers -------------------------------------------------------------------

  local pending = {}
  local function debounce(key, ms, fn)
    if pending[key] then
      app.reg.untimer(pending[key])
    end
    local tick
    tick = app.guard(function()
      app.reg.untimer(tick)
      pending[key] = nil
      fn()
    end)
    pending[key] = tick
    app.reg.timer(tick, ms)
  end

  local function set_status(text)
    status_text = text
    local v = vb.views.sift_status --[[@as renoise.Views.Text]]
    if v then
      v.text = text
    end
  end

  local function enabled_extensions()
    local wanted = {}
    -- Instrument files (XRNI, XI) are export-only: Renoise loads them itself.
    for _, ext in ipairs(formats.extensions(app.enabled_formats(), { songs_only = true })) do
      wanted[ext] = true
    end
    return wanted
  end

  local function sources()
    return app.source_list()
  end

  local function current_source()
    local list_ = sources()
    local i = math.max(1, math.min(prefs.sift_source.value, #list_))
    return list_[i], i
  end

  -- rendering -------------------------------------------------------------------

  local function render_filter()
    local songs_q = songs.query ~= "" and ("“" .. songs.query .. "”") or ""
    local samples_q = samples.query ~= "" and ("“" .. samples.query .. "”") or ""
    local st = vb.views.songs_filter --[[@as renoise.Views.Text]]
    st.text = songs_q ~= "" and ("Filter " .. songs_q)
      or (focus == "songs" and labels.TYPE_HINT or "")
    local ss = vb.views.samples_filter --[[@as renoise.Views.Text]]
    ss.text = samples_q ~= "" and ("Filter " .. samples_q)
      or (focus == "samples" and samples:count() > 0 and labels.TYPE_HINT or "")
  end

  local function render_lists()
    local empty_songs = #sources() == 0 and labels.EMPTY_SOURCES
      or (songs.query ~= "" and labels.NO_MATCH or labels.EMPTY_SONGS)
    song_list.render(songs, focus == "songs", empty_songs)
    local empty_samples = not open and labels.EMPTY_SAMPLES
      or (samples.query ~= "" and labels.NO_MATCH or labels.NO_SAMPLES)
    sample_list.render(samples, focus == "samples", empty_samples)
    local count_songs = vb.views.songs_count --[[@as renoise.Views.Text]]
    count_songs.text = songs:count() > 0 and labels.count(songs:count()) or ""
    local count_samples = vb.views.samples_count --[[@as renoise.Views.Text]]
    count_samples.text = samples:count() > 0 and labels.count(samples:count()) or ""
    render_filter()
  end

  local function render_card()
    local name = vb.views.card_name --[[@as renoise.Views.Text]]
    local from = vb.views.card_from --[[@as renoise.Views.Text]]
    local details = vb.views.card_details --[[@as renoise.Views.Text]]
    local add = vb.views.card_add --[[@as renoise.Views.Button]]
    local play = vb.views.card_play --[[@as renoise.Views.Button]]
    local pitch = vb.views.card_pitch --[[@as renoise.Views.Text]]
    if current and open then
      name.text = labels.middle(current.sample.name, 30)
      from.text = labels.middle(
        labels.provenance(paths.basename(open.path), current.inst.name),
        w.chars(wave_w)
      )
      details.text = error_text or labels.sample_details(current.sample)
      details.style = error_text and "strong" or "disabled"
      add.active, play.active = true, true
      pitch.text = labels.pitch(current.sample.base_note or 48, octave)
    else
      name.text = "No sample selected"
      from.text = open and labels.EMPTY_SAMPLES or labels.EMPTY_SAMPLES
      details.text = ""
      add.active, play.active = false, false
      pitch.text = labels.pitch(48, octave)
    end
    local canvas = vb.views.card_wave --[[@as renoise.Views.Canvas]]
    canvas:update()
  end

  -- data ----------------------------------------------------------------------

  local function close_song()
    if open then
      pcall(open.close)
      open = nil
    end
    current, wave_peaks, wave_loop, error_text = nil, nil, nil, nil
  end

  local function buffer_peaks(buffer)
    if not buffer.has_sample_data then
      return nil
    end
    local frames = buffer.number_of_frames
    local p = peaks.from_reader(frames, buffer.number_of_channels, wave_w, function(ch, f)
      return buffer:sample_data(ch, f)
    end)
    return p, frames
  end

  local function load_preview(play)
    if not current then
      return
    end
    local s = current.sample
    local ok, buffer = pcall(song_io.load_preview, s)
    if not ok then
      error_text = "Could not load: " .. tostring(buffer)
      render_card()
      return
    end
    preview_for = s
    if s.kind == "file" then
      local p, frames = buffer_peaks(buffer)
      wave_peaks = p
      if s.loop and frames and frames > 0 then
        wave_loop = { start = s.loop.start / frames, finish = math.min(1, s.loop.finish / frames) }
      end
      render_card()
    end
    if play then
      song_io.play(s, octave)
    end
  end

  local function show_sample()
    local item = samples:selected_item()
    error_text = nil
    if not item then
      current, wave_peaks, wave_loop = nil, nil, nil
      render_card()
      return
    end
    current = { inst = item.inst, sample = item.sample }
    local s = current.sample
    wave_peaks, wave_loop = nil, nil
    if s.kind == "pcm" then
      local ok, data = pcall(s.decode)
      if ok then
        wave_peaks = peaks.from_s16(data, s.channels or 1, wave_w)
        if s.loop and s.frames and s.frames > 0 then
          wave_loop = { start = s.loop.start / s.frames, finish = s.loop.finish / s.frames }
        end
      else
        error_text = "Could not decode: " .. tostring(data)
      end
    end
    render_card()
    -- Only once the user has moved: opening the dialog must not make a sound
    -- (or touch the song) by itself.
    if prefs.preview_on_select.value and user_moved then
      debounce("preview", 60, function()
        load_preview(true)
      end)
    end
  end

  local function open_song()
    close_song()
    local item = songs:selected_item()
    if item then
      local song, close = formats.read_file(item.path, io.open)
      if song then
        ---@cast close fun()
        open = { path = item.path, rel = item.rel, song = song, close = close }
        local items = {}
        for _, inst in ipairs(song.instruments) do
          for _, s in ipairs(inst.samples) do
            items[#items + 1] = {
              text = labels.sample_row(inst, s),
              search = inst.name .. " " .. s.name,
              key = inst.index .. ":" .. s.index,
              inst = inst,
              sample = s,
            }
          end
        end
        samples.query = ""
        samples:set_items(items)
        set_status(("%s  ·  %s"):format(item.rel, labels.plural(#items, "sample")))
      else
        samples:set_items {}
        set_status(("%s: %s"):format(item.rel, tostring(close)))
      end
    else
      samples:set_items {}
    end
    render_lists()
    show_sample()
  end

  local function load_songs()
    local root = current_source()
    close_song()
    songs.query = ""
    if root then
      local files = io_env.list_songs(root, enabled_extensions())
      local items = {}
      for _, f in ipairs(files) do
        local name, dir = labels.song_parts(f.rel)
        items[#items + 1] = {
          text = name,
          detail = dir:match "[^/]+$" or "", -- the nearest folder; the status line has the rest
          search = f.rel,
          key = f.path,
          path = f.path,
          rel = f.rel,
        }
      end
      songs:set_items(items)
      set_status(("%s  ·  %s"):format(labels.middle(root, 60), labels.plural(#items, "song")))
    else
      songs:set_items {}
      set_status(labels.EMPTY_SOURCES)
    end
    samples:set_items {}
    render_lists()
    open_song()
  end

  local function source_items()
    local items = {}
    for _, s in ipairs(sources()) do
      items[#items + 1] = paths.basename(s)
    end
    items[#items + 1] = "Add folder…"
    return items
  end

  -- actions -------------------------------------------------------------------

  local function add_current()
    if not (current and open) then
      return
    end
    local s = current.sample
    local name = s.name ~= "" and s.name or current.inst.name
    local ok, index = pcall(song_io.add, s, name)
    if ok then
      set_status(("Added “%s” as instrument %02X."):format(name, index - 1))
      renoise.app():show_status("TrackSift: added " .. name)
    else
      set_status("Could not add: " .. tostring(index))
    end
  end

  local function preview_current()
    if not current then
      return
    end
    if preview_for == current.sample and song_io.preview_index() then
      song_io.play(current.sample, octave)
    else
      load_preview(true)
    end
  end

  ---Shift the preview by octaves and play it again.
  ---@param delta integer
  local function shift_octave(delta)
    octave = math.max(-4, math.min(4, octave + delta))
    render_card()
    if current then
      preview_current()
    end
  end

  local function selection_changed(which)
    user_moved = true
    if which == "songs" then
      render_lists()
      debounce("song", 120, open_song)
    else
      render_lists()
      debounce("sample", 40, show_sample)
    end
  end

  local function active_list()
    return focus == "songs" and songs or samples
  end

  -- views ---------------------------------------------------------------------

  song_list = w.list(vb, "songs", M.ROWS, M.SONGS_W - 2 * w.INNER, {
    click = function(r, double)
      focus = "songs"
      if songs:select(songs.top + r - 1) then
        selection_changed "songs"
      else
        render_lists()
      end
      if double then
        focus = "samples"
        render_lists()
      end
    end,
    scroll = function(top)
      songs:scroll_to(top)
      render_lists()
    end,
    wheel = function(d)
      songs:scroll_to(songs.top + d)
      render_lists()
    end,
  }, M.NAME_W)
  sample_list = w.list(vb, "samples", M.ROWS, M.SAMPLES_W - 2 * w.INNER, {
    click = function(r, double)
      focus = "samples"
      if samples:select(samples.top + r - 1) then
        selection_changed "samples"
      else
        render_lists()
      end
      if double then
        add_current()
      end
    end,
    scroll = function(top)
      samples:scroll_to(top)
      render_lists()
    end,
    wheel = function(d)
      samples:scroll_to(samples.top + d)
      render_lists()
    end,
  })

  local function header(title, count_id, filter_id, width)
    return vb:column {
      spacing = 2,
      vb:horizontal_aligner {
        mode = "justify",
        width = width,
        vb:text { text = title, font = "bold", style = "strong" },
        vb:text { id = count_id, text = "", style = "disabled", align = "right" },
      },
      vb:text { id = filter_id, text = "", style = "disabled", width = width },
    }
  end

  local inner_songs = M.SONGS_W - 2 * w.INNER
  local inner_samples = M.SAMPLES_W - 2 * w.INNER

  local songs_panel = vb:column {
    background = "group",
    margin = w.INNER,
    spacing = w.SPACING + 2,
    width = M.SONGS_W,
    header("Songs", "songs_count", "songs_filter", inner_songs),
    vb:popup {
      id = "sift_source",
      width = inner_songs,
      height = w.BUTTON_H - 4,
      items = source_items(),
      value = math.max(1, math.min(prefs.sift_source.value, #sources())),
      notifier = app.guard(function(i)
        if syncing then
          return
        end
        local list_ = sources()
        if i > #list_ then
          local folder = renoise.app():prompt_for_path "Choose a folder of songs"
          if folder and folder ~= "" then
            prefs.sources:insert(#prefs.sources + 1, paths.normalize(folder))
            prefs.sift_source.value = #prefs.sources
            M._sync_popup()
            load_songs()
          else
            M._sync_popup()
          end
          return
        end
        prefs.sift_source.value = i
        load_songs()
      end),
    },
    song_list.view,
  }

  local samples_panel = vb:column {
    background = "group",
    margin = w.INNER,
    spacing = w.SPACING + 2,
    width = M.SAMPLES_W,
    header("Samples", "samples_count", "samples_filter", inner_samples),
    vb:space { height = w.BUTTON_H - 4 },
    sample_list.view,
  }

  local card = vb:column {
    background = "group",
    margin = w.INNER,
    spacing = w.SPACING,
    width = M.CARD_W,
    vb:text { id = "card_name", text = "", font = "big", width = wave_w },
    vb:text { id = "card_from", text = "", style = "disabled", width = wave_w },
    vb:space { height = 8 },
    vb:canvas {
      id = "card_wave",
      width = wave_w,
      height = M.WAVE_H,
      mode = "plain",
      render = app.guard(function(ctx)
        w.draw_wave(ctx, wave_w, M.WAVE_H, wave_peaks, wave_loop)
      end),
    },
    vb:space { height = 4 },
    vb:text { id = "card_details", text = "", style = "disabled", width = wave_w },
    vb:space { height = 10 },
    vb:row {
      spacing = 4,
      vb:text { text = "Preview pitch", width = 92, style = "disabled" },
      vb:button {
        text = "-",
        width = 24,
        height = w.BUTTON_H - 6,
        tooltip = "One octave down (Shift+Down)",
        notifier = app.guard(function()
          shift_octave(-1)
        end),
      },
      vb:text { id = "card_pitch", text = "", width = 160, align = "center", font = "bold" },
      vb:button {
        text = "+",
        width = 24,
        height = w.BUTTON_H - 6,
        tooltip = "One octave up (Shift+Up): old modules often play samples higher",
        notifier = app.guard(function()
          shift_octave(1)
        end),
      },
    },
    vb:space { height = 10 },
    vb:row {
      spacing = 8,
      vb:button {
        id = "card_add",
        text = "Add to song",
        width = 150,
        height = w.BUTTON_H,
        color = "selected_button_back",
        tooltip = "Adds the sample as a new instrument after the last one (Enter)",
        notifier = app.guard(add_current),
      },
      vb:button {
        id = "card_play",
        text = "Preview",
        width = 96,
        height = w.BUTTON_H,
        tooltip = "Play it on a track without effects (Space)",
        notifier = app.guard(preview_current),
      },
    },
    vb:space { height = 6 },
    vb:row {
      spacing = 4,
      vb:checkbox { bind = prefs.preview_on_select },
      vb:text { text = "Preview on select" },
    },
    vb:space { height = 16 },
    w.hint(vb, "↑↓  move     ←→  column     type  filter", wave_w),
    w.hint(vb, "Space  hear     Shift ↑↓  octave     Enter  add", wave_w),
  }

  local view = vb:column {
    spacing = w.GAP,
    vb:row { spacing = w.GAP, songs_panel, samples_panel, card },
    vb:text {
      id = "sift_status",
      text = "",
      style = "disabled",
      width = M.SONGS_W + M.SAMPLES_W + M.CARD_W + 2 * w.GAP,
    },
  }

  -- controller ----------------------------------------------------------------

  ---@param action KeyAction
  ---@return boolean handled
  local function key(action)
    local l = active_list()
    local t = action.type
    if t == "move" or t == "page" or t == "edge" then
      local changed
      if t == "move" then
        changed = l:move(action.delta)
      elseif t == "page" then
        changed = l:page(action.delta)
      else
        changed = l:select(action.delta < 0 and 1 or l:count())
      end
      if changed then
        selection_changed(focus)
      end
      return true
    elseif t == "focus" then
      focus = action.delta < 0 and "songs" or "samples"
      render_lists()
      return true
    elseif t == "add" then
      if focus == "songs" then
        focus = "samples"
        render_lists()
      else
        add_current()
      end
      return true
    elseif t == "preview" then
      preview_current()
      return true
    elseif t == "octave" then
      shift_octave(action.delta)
      return true
    elseif t == "type" then
      l:set_query(l.query .. action.char)
      selection_changed(focus)
      return true
    elseif t == "erase" then
      if l.query ~= "" then
        l:set_query(l.query:sub(1, -2))
        selection_changed(focus)
      end
      return true
    elseif t == "escape" then
      if l.query ~= "" then
        l:set_query ""
        selection_changed(focus)
        return true
      end
      song_io.stop()
      return false -- let the shell close the dialog
    end
    return false
  end

  local function sync_popup()
    syncing = true
    local popup = vb.views.sift_source --[[@as renoise.Views.Popup]]
    popup.items = source_items()
    popup.value = math.max(1, math.min(prefs.sift_source.value, #sources() + 1))
    syncing = false
  end
  M._sync_popup = sync_popup

  local function refresh()
    sync_popup()
    load_songs()
  end

  local function cleanup()
    for _, tick in pairs(pending) do
      app.reg.untimer(tick)
    end
    pending = {}
    close_song()
    pcall(song_io.remove_preview)
  end

  return {
    view = view,
    key = key,
    refresh = refresh,
    cleanup = cleanup,
    status = function()
      return status_text
    end,
  }
end

return M
