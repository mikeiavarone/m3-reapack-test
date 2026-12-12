-- Dockable MIDI writing editor for one selected REAPER item.
local api = reaper
local title = "M3 Piano Roll"
if not api.ImGui_GetBuiltinPath then
  api.ShowMessageBox("Install ReaImGui 0.10 or newer from ReaPack to open M3 Piano Roll.", title, 0)
  return
end
package.path = api.ImGui_GetBuiltinPath() .. "/?.lua;" .. package.path
local ok, ImGui = pcall(function() return require "imgui" "0.10" end)
if not ok then
  api.ShowMessageBox("Update ReaImGui to version 0.10 or newer in ReaPack.", title, 0)
  return
end

local directory = debug.getinfo(1, "S").source:match("^@(.+[/\\])")
local UI = dofile(directory .. "../_Lib/M3_UI.lua")
local Core = dofile(directory .. "../_Lib/M3_Piano Roll Core.lua")
local Preview = dofile(directory .. "../_Lib/M3_Piano Roll Preview.lua")
local NativeToolbar = dofile(directory .. "../_Lib/M3_MIDI Toolbar.lua")
local ctx = ImGui.CreateContext(title)
UI.attach(ctx, ImGui)

-- The editor lives in _Lib/M3_Piano Roll <Part>.lua. The parts share this table.
-- Values that get replaced while the editor runs belong in app.state.
local app = {
  api = api, title = title, ImGui = ImGui, UI = UI, Core = Core, Preview = Preview,
  NativeToolbar = NativeToolbar, ctx = ctx, state = { selection = {}, range = {} },
}
-- Load order matters: a part can use an earlier part's tables while it loads.
local parts = { "Session", "Scales", "Commands", "Lanes", "Canvas", "Gestures", "Panels" }
for _, part in ipairs(parts) do app[part:lower()] = {} end
for _, part in ipairs(parts) do dofile(directory .. "../_Lib/M3_Piano Roll " .. part .. ".lua")(app) end
local state = app.state
local Session, Canvas, Panels = app.session, app.canvas, app.panels
local colors = Session.colors

local toolbar_visible = api.GetExtState(title, "ShowReaperToolbar") == "1"

-- Start floating even if ReaImGui saved this window in a docker last time.
local dock_request = 0
local function request_dock(docked)
  if docked then
    dock_request = 0
    return
  end
  for index = 0, 15 do
    if api.DockGetPosition(index) == 0 then
      dock_request = ~index
      return
    end
  end
  state.status = "Set a REAPER docker to the bottom first."
end

local function frame()
  Session.refresh(false)
  if dock_request then
    ImGui.SetNextWindowDockID(ctx, dock_request)
    dock_request = nil
  end

  UI.push_theme(ctx)
  UI.push_font(ctx, "regular", UI.size.font)
  local visible, open, _, docked = UI.begin_window(ctx, {
    id = title, title = "Piano Roll", w = 1000, h = 540,
    min_w = 540, min_h = 235, fixed = true, esc_closes = false, report_docked = true, allow_dock = true,
  })
  if visible then
    if state.target.item then
      Panels.toolbar()
      ImGui.SameLine(ctx)
      if ImGui.GetContentRegionAvail(ctx) < 190 then ImGui.NewLine(ctx) end
      if UI.button(ctx, docked and "Undock" or "Dock", 58) then request_dock(docked) end
      ImGui.SameLine(ctx)
      if UI.button(ctx, "REAPER Toolbar", nil, nil, toolbar_visible and "primary" or nil) then
        toolbar_visible = not toolbar_visible
        api.SetExtState(title, "ShowReaperToolbar", toolbar_visible and "1" or "0", true)
      end
      ImGui.SameLine(ctx)
      local clip_name = (state.target.name or ""):gsub("[\r\n]", " ")
      if ImGui.CalcTextSize(ctx, clip_name) <= ImGui.GetContentRegionAvail(ctx) then UI.text_dim(ctx, clip_name)
      else ImGui.Dummy(ctx, 1, 1) end
      if toolbar_visible then Panels.mirrored_toolbar() end
      Canvas.show()
    else
      if UI.button(ctx, docked and "Undock" or "Dock", 58) then request_dock(docked) end
      ImGui.SameLine(ctx)
      UI.text_dim(ctx, "Select one MIDI item in the arrange view.")
      if state.status then ImGui.TextColored(ctx, colors.invalid, state.status) end
    end
    UI.end_window(ctx)
  else
    state.gesture = nil
    Session.stop_preview()
  end
  UI.pop_font(ctx)
  UI.pop_theme(ctx)
  if open then api.defer(frame) end
end

if api.set_action_options then api.set_action_options(1 | 4) end
api.defer(frame)
