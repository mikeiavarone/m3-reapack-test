-- @description M3 ReaPack Testing Script
-- @author M3
-- @version 1.0.1
-- @changelog
--   Update test: this version arrived through Synchronize packages.
-- @about
--   A harmless test package for trying out the M3 ReaPack repository.
--   It opens a window that reports whether the install worked: the version,
--   where the script landed, and whether the shared M3 library and fonts
--   arrived beside it. It never changes the project.
--   Needs ReaImGui 0.10 or newer for the window.

--[[
  M3_TEST_ReaPack Testing Script: checks a ReaPack install of M3 tools.

  Published layout (what ReaPack installs):
    M3 Scripts/M3 Test/M3_TEST_ReaPack Testing Script.lua
    M3 Scripts/_Lib/M3_UI.lua, fonts/
  In this repo it sits in "M3 Scripts In Development" and finds _Lib in M3 Scripts.
--]]
local r = reaper
local VERSION = "1.0.1"
local NOTE = "Update test: this version arrived through Synchronize packages."  -- change with each test version, so an update is visible
local title = "ReaPack Testing Script"

local script = debug.getinfo(1, "S").source:sub(2)
local directory = script:match("^(.*[/\\])") or ""

local function exists(path)
  local f = io.open(path, "rb")
  if f then f:close() return true end
  return false
end

local lib
for _, candidate in ipairs({ directory .. "../_Lib/", directory .. "../M3 Scripts/_Lib/" }) do
  if exists(candidate .. "M3_UI.lua") then lib = candidate break end
end
local fonts = lib and exists(lib .. "fonts/Inter-Regular.ttf") and exists(lib .. "fonts/Inter-SemiBold.ttf")
local imgui_version
if r.ImGui_GetVersion then
  local ok, _, _, v = pcall(r.ImGui_GetVersion)
  if ok then imgui_version = v end
end

-- Ask ReaPack which package owns this file (nil when loaded by hand).
local owner_text = "no (loaded by hand)"
if not r.ReaPack_GetOwner then
  owner_text = "ReaPack not installed"
else
  local entry = r.ReaPack_GetOwner(script, "")
  if entry then
    local ok, repo, category, pkg, _, _, version = r.ReaPack_GetEntryInfo(entry)
    if ok then owner_text = ("yes: %s / %s / %s v%s"):format(repo, category, pkg, version) end
    r.ReaPack_FreeEntry(entry)
  end
end

local checks = {
  { "Version", VERSION, true },
  { "What's new", NOTE, true },
  { "ReaImGui", imgui_version or "not installed", imgui_version ~= nil },
  { "M3 library (_Lib)", lib and "found" or "missing", lib ~= nil },
  { "Inter fonts", fonts and "found" or "missing", fonts },
  { "Installed by ReaPack", owner_text, true },
}

local function report_text()
  local lines = {}
  for _, c in ipairs(checks) do lines[#lines + 1] = c[1] .. ": " .. c[2] end
  lines[#lines + 1] = "Location: " .. script
  return table.concat(lines, "\n")
end

if not lib or not r.ImGui_GetBuiltinPath then
  r.ShowMessageBox(report_text(), title .. (lib and "" or " — install incomplete"), 0)
  return
end

package.path = r.ImGui_GetBuiltinPath() .. "/?.lua;" .. package.path
local imgui_ok, ImGui = pcall(function() return require "imgui" "0.10" end)
if not imgui_ok then
  r.ShowMessageBox("Update ReaImGui to 0.10 or newer.\n\n" .. report_text(), title, 0)
  return
end
local UI = dofile(lib .. "M3_UI.lua")
local T = UI.tokens

local ctx = ImGui.CreateContext("M3 " .. title)
UI.attach(ctx, ImGui)
local all_ok = lib and fonts

local function loop()
  UI.push_theme(ctx)
  local visible, open = UI.begin_window(ctx, { title = title, w = 460, h = 330, min_w = 360, min_h = 260,
    feedback = false })
  if visible then
    UI.push_font(ctx, "bold", 18)
    ImGui.TextColored(ctx, all_ok and T.ok or T.warn, all_ok and "Install looks good" or "Install incomplete")
    UI.pop_font(ctx)
    ImGui.Dummy(ctx, 0, 4)
    for _, c in ipairs(checks) do
      UI.label(ctx, c[1], 170)
      ImGui.TextColored(ctx, c[3] and T.text or T.error, c[2])
    end
    UI.label(ctx, "Location", 170)
    ImGui.TextWrapped(ctx, script)
    ImGui.Dummy(ctx, 0, 6)
    if UI.button(ctx, "Copy report") then ImGui.SetClipboardText(ctx, report_text()) end
    UI.end_window(ctx)
  end
  UI.pop_theme(ctx)
  if open then r.defer(loop) end
end

r.defer(loop)
