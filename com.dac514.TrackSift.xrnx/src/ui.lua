--[[
  TrackSift's dialog: a header (mark, name, Sift | Library switch) over the two
  views. Returns the builder (so the dev bridge can map ids to views), the root
  view, and a controller for keys and clean-up.
]]

local keys = require "src.model.keys"
local library = require "src.ui.library"
local sift = require "src.ui.sift"
local w = require "src.ui.widgets"

local M = {}

---@class TrackSiftUi
---@field key_handler fun(dialog: renoise.Dialog, key: KeyEvent): KeyEvent?
---@field cleanup fun()
---@field on_job fun(state: ExportState)
---@field show fun(name: "sift"|"library")

---@param app table The application module (`src/app.lua`).
---@return renoise.ViewBuilder vb, renoise.Views.View root, TrackSiftUi ui
function M.build(app)
  local vb = renoise.ViewBuilder()
  local sift_view = sift.build(app, vb)
  local library_view = library.build(app, vb)
  local width = sift.SONGS_W + sift.SAMPLES_W + sift.CARD_W + 2 * w.GAP

  local current = "sift"
  local function show(name)
    current = name
    local sv = vb.views.view_sift --[[@as renoise.Views.Rack]]
    local lv = vb.views.view_library --[[@as renoise.Views.Rack]]
    sv.visible = name == "sift"
    lv.visible = name == "library"
    local switch = vb.views.view_switch --[[@as renoise.Views.Switch]]
    local want = name == "sift" and 1 or 2
    if switch.value ~= want then
      switch.value = want
    end
    if name == "library" then
      library_view.refresh()
    else
      sift_view.refresh()
    end
  end

  local header = vb:horizontal_aligner {
    mode = "justify",
    width = width,
    vb:row {
      spacing = 8,
      vb:canvas {
        width = 30,
        height = 24,
        mode = "transparent",
        render = function(ctx)
          w.draw_logo(ctx, 30, 24)
        end,
      },
      vb:column {
        spacing = 0,
        vb:text { text = "TrackSift", font = "big", style = "strong" },
        w.hint(vb, "samples from your tracker songs"),
      },
    },
    vb:switch {
      id = "view_switch",
      width = 220,
      height = w.BUTTON_H,
      items = { "Sift", "Library" },
      value = 1,
      notifier = app.guard(function(i)
        local name = i == 1 and "sift" or "library"
        if name ~= current then
          show(name)
        end
      end),
    },
  }

  local root = vb:column {
    id = "root",
    margin = w.MARGIN,
    spacing = w.GAP,
    header,
    vb:column { id = "view_sift", sift_view.view },
    vb:column { id = "view_library", visible = false, library_view.view },
  }

  local function key_handler(dialog, key)
    local action = keys.action(key)
    if action and action.type == "focus" and key.name == "tab" then
      -- Tab also switches column in Sift; Library has no lists.
      if current ~= "sift" then
        return key
      end
    end
    if current == "sift" and action then
      if sift_view.key(action) then
        return nil
      end
    end
    if key.name == "esc" and (key.modifiers or "") == "" then
      dialog:close()
      return nil
    end
    return key
  end

  local ui = {
    key_handler = key_handler,
    cleanup = function()
      sift_view.cleanup()
    end,
    on_job = library_view.on_job,
    show = show,
  }
  show "sift"
  return vb, root, ui
end

return M
