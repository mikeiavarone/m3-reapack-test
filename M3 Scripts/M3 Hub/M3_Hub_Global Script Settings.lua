-- M3 Global Script Settings: settings that apply to every M3 script window.
-- Each setting is saved in REAPER's ExtState (section M3_UI) by the shared
-- _Lib/M3_UI.lua, which every M3 window reads, so a change takes effect in
-- open windows within half a second.
--   Allow docking script windows (M3_UI/allow_docking, off by default): off,
--   M3 windows can't dock, and a window docked before floats again.
--   Piano Roll's own Dock button works either way.
local r = reaper
local title = "M3 Global Script Settings"
local directory = debug.getinfo(1, "S").source:sub(2):match("^(.*[/\\])")

if not r.ImGui_GetBuiltinPath then
  r.ShowMessageBox("Install ReaImGui 0.10 or newer from ReaPack.", title, 0)
  return
end
package.path = r.ImGui_GetBuiltinPath() .. "/?.lua;" .. package.path
local imgui_ok, ImGui = pcall(function() return require "imgui" "0.10" end)
if not imgui_ok then
  r.ShowMessageBox("Update ReaImGui to version 0.10 or newer in ReaPack.", title, 0)
  return
end
local ui_ok, UI = pcall(dofile, directory .. "../_Lib/M3_UI.lua")
if not ui_ok then
  r.ShowMessageBox("Keep the shared _Lib folder at the M3 Scripts root, one level above this script's folder.", title, 0)
  return
end

local ctx = ImGui.CreateContext(title)
UI.attach(ctx, ImGui)
local update_monitor = UI.update_monitor(debug.getinfo(1, "S").source:sub(2))
local fit_width, fit_height

local function draw()
  UI.section(ctx, "Windows", nil, nil, true)
  local changed, on = UI.checkbox(ctx, "Allow docking script windows", UI.docking_allowed())
  if changed then UI.set_docking_allowed(on) end
  UI.tip(ctx, "Off: M3 windows always float, and any that were docked float again.\n"
    .. "On: M3 windows can be docked like other REAPER windows.\n"
    .. "Piano Roll's own Dock button works either way.")
  UI.text_faint(ctx, "Applies to every M3 script window, including ones already open.")
end

local function loop()
  UI.push_theme(ctx)
  local visible, open = UI.begin_window(ctx, {
    title = "Global Script Settings", id = title, update_monitor = update_monitor, tips = true,
    w = 460, h = 180, min_w = 380, min_h = 120, fixed = true, fit_w = fit_width, fit_h = fit_height,
  })
  if visible then
    ImGui.BeginGroup(ctx)
    draw()
    ImGui.EndGroup(ctx)
    local _, body_height = ImGui.GetItemRectSize(ctx)
    local _, padding_y = ImGui.GetStyleVar(ctx, ImGui.StyleVar_WindowPadding)
    fit_height = math.ceil(UI.size.topbar_h + body_height + 2 * padding_y)
    fit_width = ImGui.GetWindowWidth(ctx)
    UI.end_window(ctx)
  end
  UI.pop_theme(ctx)
  if open then r.defer(loop) end
end

r.defer(loop)
