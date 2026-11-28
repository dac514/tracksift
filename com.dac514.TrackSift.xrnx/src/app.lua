--[[
  Application module. Owns everything the tool registers with Renoise (menu
  entries, key bindings, notifiers, timers, dialogs) so that it can be started
  and stopped cleanly. That is what makes the dev bridge's soft reload safe:
  `APP.stop()` on the old module, re-require `src/`, `APP.start()` on the new one.

  Rules:
  * Register only through `App.reg.*` and `App.register_dialog`.
  * No side effects at module level; do them in `App.start()`.
  * `App.start()` can run while Renoise is still starting, when reading
    `renoise.app().theme` raises an error. Register `renoise.app()`
    observables when a dialog first opens instead.
  * Wrap callbacks that Renoise invokes with `App.guard` so errors reach the
    dev log.
  * Inside song list notifiers, read dependents through `App.defer`.
]]

local App = {}

---@class TrackSiftPreferences : renoise.Document.DocumentNode
---@field sources renoise.Document.ObservableStringList
---@field library renoise.Document.ObservableString
---@field formats_off renoise.Document.ObservableStringList
---@field skip_duplicates renoise.Document.ObservableBoolean
---@field preview_on_select renoise.Document.ObservableBoolean
---@field sift_source renoise.Document.ObservableNumber
---@field greeting renoise.Document.ObservableString

App.name = "TrackSift"
App.menu_entry = "Main Menu:Tools:" .. App.name .. "..."
App.keybinding = "Global:Tools:Show " .. App.name

---@class AppDialogEntry
---@field dialog renoise.Dialog
---@field vb renoise.ViewBuilder
---@field root renoise.Views.View

---Registered dialogs by name. Read by the dev bridge's `views` command.
---@type table<string, AppDialogEntry>
App.dialogs = {}

---Log sink. The dev bridge replaces it to capture messages into its ring buffer.
---@type fun(kind: string, text: string)
App.log_sink = function(kind, text)
  print(("[%s] %s"):format(kind, text))
end

---Replace the log sink (used by the dev bridge).
---@param sink fun(kind: string, text: string)
function App.set_log_sink(sink)
  App.log_sink = sink
end

---@param text string
function App.log(text)
  App.log_sink("app", text)
end

---@return TrackSiftPreferences
function App.prefs()
  return renoise.tool().preferences --[[@as TrackSiftPreferences]]
end

---Wrap a callback so that errors are logged before being re-raised.
---@generic F : function
---@param fn F
---@return F
function App.guard(fn)
  return function(...)
    local n = select("#", ...)
    local args = { ... }
    local results = {
      xpcall(function()
        return fn(unpack(args, 1, n))
      end, function(err)
        return debug.traceback(tostring(err), 2)
      end),
    }
    if not results[1] then
      local message = results[2] and tostring(results[2]) or "unknown error"
      App.log_sink("error", message)
      error(message, 0)
    end
    return unpack(results, 2)
  end
end

-- Registration ---------------------------------------------------------------

---Registration helpers. Everything registered here is undone by `App.stop()`.
local reg = {
  ---@type string[]
  menus = {},
  ---@type string[]
  keys = {},
  ---@type { observable: renoise.Document.Observable, fn: function }[]
  notifiers = {},
  ---@type function[]
  timers = {},
}
App.reg = reg

---@param entry ToolMenuEntry
function reg.menu(entry)
  local tool = renoise.tool()
  if tool:has_menu_entry(entry.name) then
    tool:remove_menu_entry(entry.name)
  end
  tool:add_menu_entry(entry)
  table.insert(reg.menus, entry.name)
end

---@param binding ToolKeybindingEntry
function reg.key(binding)
  local tool = renoise.tool()
  if tool:has_keybinding(binding.name) then
    tool:remove_keybinding(binding.name)
  end
  tool:add_keybinding(binding)
  table.insert(reg.keys, binding.name)
end

---@param observable renoise.Document.Observable
---@param fn function
function reg.notifier(observable, fn)
  if observable:has_notifier(fn) then
    return -- already registered and tracked; safe to call again on refresh
  end
  observable:add_notifier(fn)
  table.insert(reg.notifiers, { observable = observable, fn = fn })
end

---@param fn function
---@param interval_ms integer
function reg.timer(fn, interval_ms)
  local tool = renoise.tool()
  if tool:has_timer(fn) then
    tool:remove_timer(fn)
  end
  tool:add_timer(fn, interval_ms)
  table.insert(reg.timers, fn)
end

---@param fn function
function reg.untimer(fn)
  local tool = renoise.tool()
  if tool:has_timer(fn) then
    tool:remove_timer(fn)
  end
  for i, f in ipairs(reg.timers) do
    if f == fn then
      table.remove(reg.timers, i)
      break
    end
  end
end

-- Deferral -------------------------------------------------------------------

---@type fun()[]
local deferred = {}

local function run_deferred()
  renoise.tool().app_idle_observable:remove_notifier(run_deferred)
  local queue = deferred
  deferred = {}
  for _, fn in ipairs(queue) do
    pcall(App.guard(fn)) -- guard logs the error, pcall keeps the queue going
  end
end

---Queue `fn` (once) for the next idle tick, after Renoise has finished the
---current operation. Song list notifiers (`tracks_observable`,
---`instruments_observable`, `sequencer.pattern_sequence_observable`,
---`phrase_mappings_observable`) fire *during* the edit: inside them the list is
---updated but patterns, sequence and selection are not, and the song must not
---be modified. Observe the dependent object when it has an observable;
---otherwise defer the work with this.
---https://forum.renoise.com/t/79511  https://forum.renoise.com/t/33796/11
---@param fn fun()
function App.defer(fn)
  if table.find(deferred, fn) then
    return
  end
  table.insert(deferred, fn)
  local idle = renoise.tool().app_idle_observable
  if not idle:has_notifier(run_deferred) then
    idle:add_notifier(run_deferred)
  end
end

-- Dialogs --------------------------------------------------------------------

---@param name string
---@param dialog renoise.Dialog
---@param vb renoise.ViewBuilder
---@param root renoise.Views.View
function App.register_dialog(name, dialog, vb, root)
  App.dialogs[name] = { dialog = dialog, vb = vb, root = root }
end

function App.close_dialogs()
  if App.ui then
    pcall(App.ui.cleanup)
    App.ui = nil
  end
  for name, entry in pairs(App.dialogs) do
    if entry.dialog.visible then
      entry.dialog:close()
    end
    App.dialogs[name] = nil
  end
end

---Show the main dialog, creating it if needed.
function App.show_dialog()
  local existing = App.dialogs.main
  if existing and existing.dialog.visible then
    existing.dialog:show()
    return
  end
  local song_io = require "src.song_io"
  pcall(song_io.remove_preview) -- a stale one from a crash or a saved song
  local ui = require "src.ui"
  local vb, root, controller = ui.build(App)
  local dialog = renoise.app():show_custom_dialog(App.name, root, App.guard(controller.key_handler))
  App.register_dialog("main", dialog, vb, root)
  App.ui = controller

  -- Renoise has no "dialog closed" event: watch for it to clean up the preview.
  local watch
  watch = App.guard(function()
    if not dialog.visible then
      reg.untimer(watch)
      if App.ui == controller then
        App.ui = nil
      end
      controller.cleanup()
    end
  end)
  reg.timer(watch, 400)
end

---The open dialog's controller (nil when closed).
---@type TrackSiftUi|nil
App.ui = nil

-- Background jobs -------------------------------------------------------------

---@class AppJob
---@field state ExportState
---@field step function the timer callback

---The running background job, if any.
---@type AppJob|nil
App.job = nil

---When the dialog last repainted job progress (os.clock seconds).
---@type number
App.job_painted = 0

---Listeners called with the job state on every step and when it ends.
---@type fun(state: ExportState)[]
App.job_listeners = {}

---Run `fn(state)` as a coroutine, resumed from a timer until it returns.
---@param fn fun(state: ExportState)
---@param state ExportState
function App.run_job(fn, state)
  if App.job then
    error("TrackSift is already busy", 0)
  end
  local co = coroutine.create(fn)
  local first = true
  local step
  step = App.guard(function()
    local ok, err
    if first then
      first = false
      ok, err = coroutine.resume(co, state)
    else
      ok, err = coroutine.resume(co)
    end
    if not ok then
      state.phase, state.error = "failed", tostring(err)
      App.log_sink("error", tostring(err))
    end
    local finished = coroutine.status(co) == "dead"
    if finished then
      reg.untimer(step)
      App.job = nil
    end
    for _, listener in ipairs(App.job_listeners) do
      pcall(listener, state)
    end
    -- Repaint the dialog at most ten times a second, and always at the end.
    local now = os.clock()
    if App.ui and (finished or now - (App.job_painted or 0) > 0.1) then
      App.job_painted = now
      pcall(App.ui.on_job, state)
    end
  end)
  App.job = { state = state, step = step }
  reg.timer(step, 10)
end

---Ask the running job to stop at its next checkpoint.
function App.cancel_job()
  if App.job then
    App.job.state.cancel = true
  end
end

---@return table<string, boolean>
function App.enabled_formats()
  local formats = require "src.formats"
  local off = {}
  local list = App.prefs().formats_off
  for i = 1, #list do
    off[list:property(i).value] = true
  end
  local on = {}
  for _, f in ipairs(formats.list) do
    on[f.id] = not off[f.id]
  end
  return on
end

---@return string[]
function App.source_list()
  local out = {}
  local list = App.prefs().sources
  for i = 1, #list do
    out[#out + 1] = list:property(i).value
  end
  return out
end

---@class AppExportOptions
---@field sources string[]?
---@field library string?
---@field dry_run boolean?

---Start an export (or, with `dry_run`, a read-and-decode check that writes nothing).
---Options default to the preferences.
---@param opts AppExportOptions?
---@return ExportState
function App.export(opts)
  opts = opts or {}
  local export = require "src.jobs.export"
  local io_env = require "src.renoise_io"
  local prefs = App.prefs()
  local library = opts.library or prefs.library.value
  local job_opts = {
    sources = opts.sources or App.source_list(),
    library = library,
    formats = App.enabled_formats(),
    skip_duplicates = prefs.skip_duplicates.value,
    budget = 0.02,
  }
  local env = io_env.export_env((not opts.dry_run) and library or nil)
  local state = export.new_state()
  App.run_job(function(s)
    export.run(job_opts, env, s)
  end, state)
  return state
end

-- Lifecycle ------------------------------------------------------------------

function App.start()
  reg.menu {
    name = App.menu_entry,
    invoke = App.guard(App.show_dialog),
  }
  reg.key {
    name = App.keybinding,
    invoke = App.guard(App.show_dialog),
  }
  -- Close dialogs when the song changes so no view keeps stale song references.
  reg.notifier(renoise.tool().app_new_document_observable, App.close_dialogs)
  -- The preview instrument is scratch: never let it be saved into a song, and
  -- take it away when the tool unloads (reloads skip the dialog clean-up).
  local function drop_preview()
    pcall(function()
      require("src.song_io").remove_preview()
    end)
  end
  reg.notifier(renoise.tool().app_will_save_document_observable, drop_preview)
  reg.notifier(renoise.tool().tool_will_unload_observable, drop_preview)
  -- A stale one from a crash or an earlier reload. No song yet at Renoise start-up.
  drop_preview()
  App.log "started"
end

function App.stop()
  if App.job then
    App.job.state.cancel = true
    App.job = nil
  end
  App.close_dialogs()
  local tool = renoise.tool()
  for _, name in ipairs(reg.menus) do
    if tool:has_menu_entry(name) then
      tool:remove_menu_entry(name)
    end
  end
  for _, name in ipairs(reg.keys) do
    if tool:has_keybinding(name) then
      tool:remove_keybinding(name)
    end
  end
  for _, n in ipairs(reg.notifiers) do
    -- The observable may belong to a song that no longer exists.
    pcall(function()
      if n.observable:has_notifier(n.fn) then
        n.observable:remove_notifier(n.fn)
      end
    end)
  end
  for _, fn in ipairs(reg.timers) do
    if tool:has_timer(fn) then
      tool:remove_timer(fn)
    end
  end
  deferred = {}
  if tool.app_idle_observable:has_notifier(run_deferred) then
    tool.app_idle_observable:remove_notifier(run_deferred)
  end
  reg.menus, reg.keys, reg.notifiers, reg.timers = {}, {}, {}, {}
  App.log "stopped"
end

return App
