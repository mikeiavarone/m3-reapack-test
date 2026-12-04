-- M3 Dev Updates Log: shows what changed in the M3 scripts, newest update first.
-- The log is the Markdown file "M3 Dev Updates Log.md" (in _Lib when installed, beside M3 Scripts in the repo):
-- "## " starts an update (date, and version once released), "### " a tool, "- " a change.
local M = {}
local directory = debug.getinfo(1, "S").source:sub(2):match("^(.*[/\\])")

--- Reads the log's lines into updates: { { title, groups = { { name, changes = { ... } } } } }.
--- Text before the first update is the file's introduction and is skipped. An indented
--- line continues the change above it. Updates and tools without changes are dropped.
function M.parse(lines)
  local updates, update, group, change_index = {}, nil, nil, nil
  for line in lines do
    local update_title = line:match("^##%s+(.-)%s*$")
    local group_name = line:match("^###%s+(.-)%s*$")
    local change = line:match("^%s?%s?[-*]%s+(.-)%s*$")
    local continued = line:match("^%s%s+(%S.-)%s*$")
    if line:match("^###") and update then
      group = { name = group_name, changes = {} }
      update.groups[#update.groups + 1] = group
      change_index = nil
    elseif line:match("^##") and not line:match("^###") then
      update = { title = update_title, groups = {} }
      updates[#updates + 1] = update
      group, change_index = nil, nil
    elseif update and change then
      if not group then
        group = { name = "General", changes = {} }
        update.groups[#update.groups + 1] = group
      end
      group.changes[#group.changes + 1] = change
      change_index = #group.changes
    elseif group and change_index and continued then
      group.changes[change_index] = group.changes[change_index] .. " " .. continued
    elseif not line:match("%S") then
      change_index = nil
    end
  end
  local kept = {}
  for _, u in ipairs(updates) do
    local groups = {}
    for _, g in ipairs(u.groups) do
      if #g.changes > 0 then groups[#groups + 1] = g end
    end
    if #groups > 0 then
      u.groups = groups
      kept[#kept + 1] = u
    end
  end
  return kept
end

--- The updates whose tools or changes contain every word of `query` (case ignored).
--- A tool name that matches keeps all its changes; otherwise only matching changes stay.
function M.filter(updates, query)
  local words = {}
  for word in (query or ""):lower():gmatch("%S+") do words[#words + 1] = word end
  if #words == 0 then return updates end
  local function has_all(text)
    text = text:lower()
    for _, word in ipairs(words) do
      if not text:find(word, 1, true) then return false end
    end
    return true
  end
  local result = {}
  for _, u in ipairs(updates) do
    local groups = {}
    for _, g in ipairs(u.groups) do
      if has_all(g.name) or has_all(u.title .. " " .. g.name) then
        groups[#groups + 1] = g
      else
        local changes = {}
        for _, c in ipairs(g.changes) do
          if has_all(u.title .. " " .. g.name .. " " .. c) then changes[#changes + 1] = c end
        end
        if #changes > 0 then groups[#groups + 1] = { name = g.name, changes = changes } end
      end
    end
    if #groups > 0 then result[#result + 1] = { title = u.title, groups = groups } end
  end
  return result
end

--- The number of changes in a list of updates.
function M.count(updates)
  local n = 0
  for _, u in ipairs(updates) do
    for _, g in ipairs(u.groups) do n = n + #g.changes end
  end
  return n
end

if ... == "test" then return M end

local r = reaper
local title = "M3 Dev Updates Log"
-- A ReaPack install carries the log in _Lib; the repo keeps it beside the M3 Scripts folder.
local log_path = directory .. "../_Lib/M3 Dev Updates Log.md"
do
  local f = io.open(log_path, "r")
  if f then f:close() else log_path = directory .. "../../M3 Dev Updates Log.md" end
end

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
local updates, load_error, query = {}, nil, ""

local function refresh()
  local file = io.open(log_path, "r")
  if not file then
    updates, load_error = {}, "Could not open the M3 Dev Updates Log. Reinstall M3 Workflow in ReaPack."
    return
  end
  updates = M.parse(file:lines())
  file:close()
  load_error = #updates == 0 and "The log has no updates yet." or nil
end
refresh()

local function draw()
  ImGui.SetNextItemWidth(ctx, -90)
  local _, value = ImGui.InputTextWithHint(ctx, "##search", "Search tools or changes", query)
  query = value
  ImGui.SameLine(ctx)
  if ImGui.Button(ctx, "Refresh") then refresh() end

  local shown = M.filter(updates, query)
  if query:match("%S") then
    UI.text_faint(ctx, ("%d matching changes"):format(M.count(shown)))
  end
  if ImGui.BeginChild(ctx, "##log", 0, 0) then
    if load_error then ImGui.TextWrapped(ctx, load_error) end
    if not load_error and #shown == 0 then ImGui.TextDisabled(ctx, "No matching changes.") end
    local searching = query:match("%S") ~= nil
    for index, u in ipairs(shown) do
      -- The newest update starts open; a search opens every update with a match.
      if searching then ImGui.SetNextItemOpen(ctx, true)
      elseif index == 1 then ImGui.SetNextItemOpen(ctx, true, ImGui.Cond_Once) end
      if ImGui.CollapsingHeader(ctx, u.title .. "##" .. u.title) then
        for _, g in ipairs(u.groups) do
          ImGui.Dummy(ctx, 0, 2)
          UI.push_font(ctx, "bold", UI.size.font)
          ImGui.TextWrapped(ctx, g.name)
          UI.pop_font(ctx)
          for _, change in ipairs(g.changes) do
            ImGui.Bullet(ctx)
            ImGui.TextWrapped(ctx, change)
          end
        end
        ImGui.Spacing(ctx)
      end
    end
    ImGui.EndChild(ctx)
  end
end

local function loop()
  UI.push_theme(ctx)
  local visible, open = UI.begin_window(ctx, {
    title = "Dev Updates Log", update_monitor = update_monitor, w = 560, h = 600, min_w = 380, min_h = 260,
  })
  if visible then
    draw()
    UI.end_window(ctx)
  end
  UI.pop_theme(ctx)
  if open then r.defer(loop) end
end

r.defer(loop)
