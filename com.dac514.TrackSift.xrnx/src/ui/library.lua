--[[
  Library view: choose song folders and a library folder, then export every
  sample as a plain audio file for Sononym (or any DAW).
]]

local export = require "src.jobs.export"
local formats = require "src.formats"
local io_env = require "src.renoise_io"
local labels = require "src.labels"
local paths = require "src.core.paths"
local w = require "src.ui.widgets"

local M = {}

M.WIDTH = 944 -- same as the Sift view: songs + samples + card + gaps
M.MAX_SOURCES = 6

---@class LibraryView
---@field view renoise.Views.View
---@field refresh fun()
---@field on_job fun(state: ExportState)

---Path to the Sononym app, or nil when it is not found.
---@return string|nil
function M.sononym_path()
  local p = os.platform()
  local candidates = {}
  if p == "WINDOWS" then
    for _, base in ipairs { os.getenv "ProgramFiles", os.getenv "LOCALAPPDATA" } do
      if base then
        candidates[#candidates + 1] = paths.join(base, "Sononym/Sononym.exe")
        candidates[#candidates + 1] = paths.join(base, "Programs/Sononym/Sononym.exe")
      end
    end
  elseif p == "MACINTOSH" then
    candidates = { "/Applications/Sononym.app" }
  else
    candidates = {
      "/usr/bin/sononym",
      "/opt/Sononym/sononym",
      (os.getenv "HOME" or "") .. "/.local/bin/sononym",
    }
  end
  for _, c in ipairs(candidates) do
    if io.exists(c) then
      return c
    end
  end
  return nil
end

---@param app table
---@param vb renoise.ViewBuilder
---@return LibraryView
function M.build(app, vb)
  local prefs = app.prefs()
  local inner = M.WIDTH - 2 * w.INNER
  local path_w = inner - 2 * 86 - 2 * w.SPACING
  local ci = io_env.case_insensitive()
  local last_state ---@type ExportState|nil

  local function library()
    return prefs.library.value
  end

  local function problem()
    return export.validate(library(), app.source_list(), ci)
  end

  -- Song folders: fixed rows, shown or hidden as the list changes.
  local source_rows = vb:column { spacing = w.SPACING }
  for i = 1, M.MAX_SOURCES do
    source_rows:add_view(vb:row {
      id = "src_row" .. i,
      spacing = w.SPACING,
      visible = false,
      vb:row {
        background = "border",
        width = path_w + 86 + 2 * w.SPACING, -- right edge lines up with Choose… / Open
        height = w.BUTTON_H - 4,
        vb:space { width = 6 },
        vb:text { id = "src_text" .. i, text = "", width = path_w + 86 - 2 },
      },
      vb:button {
        text = "Remove",
        width = 86,
        height = w.BUTTON_H - 4,
        notifier = app.guard(function()
          if i <= #prefs.sources then
            prefs.sources:remove(i)
            if prefs.sift_source.value > #prefs.sources then
              prefs.sift_source.value = math.max(1, #prefs.sources)
            end
          end
          M._refresh()
        end),
      },
    })
  end

  local format_row = vb:row { spacing = 16 }
  for _, f in ipairs(formats.list) do
    format_row:add_view(vb:row {
      spacing = 4,
      vb:checkbox {
        id = "fmt_" .. f.id,
        value = true,
        notifier = app.guard(function(on)
          local list = prefs.formats_off
          for i = #list, 1, -1 do
            if list:property(i).value == f.id then
              list:remove(i)
            end
          end
          if not on then
            list:insert(#list + 1, f.id)
          end
        end),
      },
      vb:text { text = f.name },
    })
  end

  local function busy()
    return app.job ~= nil
  end

  local function render_job(state)
    local bar = vb.views.lib_progress --[[@as renoise.Views.MiniSlider]]
    local progress = vb.views.lib_progress_text --[[@as renoise.Views.Text]]
    local current = vb.views.lib_current --[[@as renoise.Views.Text]]
    local go = vb.views.lib_go --[[@as renoise.Views.Button]]
    local done_row = vb.views.lib_done --[[@as renoise.Views.Rack]]
    if state and (state.phase == "listing" or state.phase == "exporting") then
      go.text = "Cancel"
      go.color = { 0, 0, 0 }
      bar.value = labels.fraction(state)
      progress.text = labels.progress(state)
      current.text = labels.middle(state.current or "", w.chars(inner))
      current.visible = true
      done_row.visible = false
    else
      go.text = "Export samples"
      go.color = "selected_button_back"
      if state then
        bar.value = state.phase == "done" and 1 or labels.fraction(state)
        progress.text = labels.export_summary(state)
        current.text = ""
        current.visible = false
        done_row.visible = state.phase == "done" or state.phase == "cancelled"
      else
        bar.value = 0
        progress.text = "Ready when you are."
        current.text = ""
        current.visible = false
        done_row.visible = false
      end
    end
  end

  local function refresh()
    local list = app.source_list()
    for i = 1, M.MAX_SOURCES do
      local row = vb.views["src_row" .. i] --[[@as renoise.Views.Rack]]
      row.visible = list[i] ~= nil
      local t = vb.views["src_text" .. i] --[[@as renoise.Views.Text]]
      t.text = list[i] and labels.middle(list[i], w.chars(path_w + 86)) or ""
    end
    local empty = vb.views.src_empty --[[@as renoise.Views.Text]]
    empty.visible = #list == 0
    local add = vb.views.src_add --[[@as renoise.Views.Button]]
    add.active = #list < M.MAX_SOURCES
    local lib = vb.views.lib_path --[[@as renoise.Views.Text]]
    lib.text = library() ~= "" and labels.middle(library(), w.chars(path_w))
      or "No folder chosen yet"
    lib.style = library() ~= "" and "normal" or "disabled"
    local p = problem()
    local check = vb.views.lib_check --[[@as renoise.Views.Text]]
    if p then
      check.text = p
      check.style = "strong"
    else
      check.text = "Ready: samples go into this folder, your songs are only read."
      check.style = "disabled"
    end
    local enabled = app.enabled_formats()
    for _, f in ipairs(formats.list) do
      local cb = vb.views["fmt_" .. f.id] --[[@as renoise.Views.CheckBox]]
      if cb.value ~= enabled[f.id] then
        cb.value = enabled[f.id]
      end
    end
    local go = vb.views.lib_go --[[@as renoise.Views.Button]]
    go.active = busy() or p == nil
    local sononym = vb.views.lib_sononym --[[@as renoise.Views.Button]]
    sononym.active = M.sononym_path() ~= nil
    render_job(app.job and app.job.state or last_state)
  end
  M._refresh = refresh

  local function choose_library()
    local folder = renoise.app():prompt_for_path "Choose where TrackSift puts the samples"
    if folder and folder ~= "" then
      prefs.library.value = paths.normalize(folder)
    end
    refresh()
  end

  local function add_source()
    local folder = renoise.app():prompt_for_path "Choose a folder of songs"
    if folder and folder ~= "" then
      prefs.sources:insert(#prefs.sources + 1, paths.normalize(folder))
    end
    refresh()
  end

  local function go()
    if busy() then
      app.cancel_job()
      return
    end
    if problem() then
      refresh()
      return
    end
    last_state = app.export()
    refresh()
  end

  local function open_file(rel)
    local p = paths.join(library(), rel)
    if io.exists(p) then
      renoise.app():open_path(p)
    end
  end

  local view = vb:column {
    spacing = w.GAP,
    width = M.WIDTH,
    w.section(vb, "Song folders", M.WIDTH, {
      w.hint(
        vb,
        "TrackSift only reads these. Every song inside, in every sub-folder, is sifted.",
        inner
      ),
      vb:space { height = 2 },
      vb:text { id = "src_empty", text = labels.EMPTY_SOURCES, style = "disabled" },
      source_rows,
      vb:button {
        id = "src_add",
        text = "Add folder…",
        width = 120,
        height = w.BUTTON_H - 4,
        notifier = app.guard(add_source),
      },
    }),
    w.section(vb, "Library folder", M.WIDTH, {
      vb:row {
        spacing = w.SPACING,
        vb:row {
          background = "border",
          width = path_w,
          height = w.BUTTON_H - 4,
          vb:space { width = 6 },
          vb:text { id = "lib_path", text = "", width = path_w - 6 },
        },
        vb:button {
          text = "Choose…",
          width = 86,
          height = w.BUTTON_H - 4,
          notifier = app.guard(choose_library),
        },
        vb:button {
          text = "Open",
          width = 86,
          height = w.BUTTON_H - 4,
          notifier = app.guard(function()
            if library() ~= "" and io.exists(library()) then
              renoise.app():open_path(library())
            end
          end),
        },
      },
      vb:text { id = "lib_check", text = "", style = "disabled", width = inner },
    }),
    w.section(vb, "Include", M.WIDTH, {
      format_row,
      vb:space { height = 2 },
      vb:row {
        spacing = 4,
        vb:checkbox { bind = prefs.skip_duplicates },
        vb:text { text = "Skip identical samples (the index still lists every song they appear in)" },
      },
    }),
    w.section(vb, "Export", M.WIDTH, {
      vb:row {
        spacing = 16,
        vb:button {
          id = "lib_go",
          text = "Export samples",
          width = 180,
          height = 32,
          color = "selected_button_back",
          notifier = app.guard(go),
        },
        vb:column {
          spacing = 4,
          vb:minislider {
            id = "lib_progress",
            width = inner - 180 - 16,
            height = 12,
            min = 0,
            max = 1,
            value = 0,
            active = false,
          },
          vb:text { id = "lib_progress_text", text = "", width = inner - 180 - 16 },
        },
      },
      vb:text { id = "lib_current", text = "", style = "disabled", width = inner },
      vb:row {
        id = "lib_done",
        spacing = w.SPACING,
        visible = false,
        vb:button {
          text = "Show report",
          width = 120,
          height = w.BUTTON_H - 4,
          notifier = app.guard(function()
            open_file(export.REPORT)
          end),
        },
        vb:button {
          text = "Open index",
          width = 120,
          height = w.BUTTON_H - 4,
          notifier = app.guard(function()
            open_file(export.INDEX)
          end),
        },
      },
    }),
    vb:row {
      spacing = w.SPACING,
      vb:button {
        id = "lib_sononym",
        text = "Open Sononym",
        width = 140,
        height = w.BUTTON_H - 4,
        tooltip = "Starts (or brings up) Sononym",
        notifier = app.guard(function()
          local exe = M.sononym_path()
          if exe then
            renoise.app():open_path(exe)
          end
        end),
      },
      vb:space { width = 8 },
      w.hint(vb, labels.SONONYM_HINT, inner - 160),
    },
  }

  return {
    view = view,
    refresh = refresh,
    on_job = function(state)
      last_state = state
      render_job(state)
      if state.phase ~= "listing" and state.phase ~= "exporting" then
        refresh()
      end
    end,
  }
end

return M
