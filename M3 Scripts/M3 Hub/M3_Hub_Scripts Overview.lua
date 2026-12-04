-- Browse M3 tools and launch their registered REAPER actions.
local M = {}
local directory = debug.getinfo(1, "S").source:sub(2):match("^(.*[/\\])")
-- Catalog sections that list launchable tools. Each matches a folder and the
-- group in its file names: M3 <Group>/M3_<Group>_<Script Name>.lua.
local categories = {
  Setup = "Setup", Edit = "Edit", Organize = "Organize", Render = "Render", Focus = "Focus",
  MIDI = "MIDI", Hub = "Hub",
}

--- Tools still being built carry "- **Status:** Beta" in the catalog; they show as "Name (Beta)".
M.BETA_SUFFIX = " (Beta)"

function M.catalog(lines)
  local entries, category, entry = {}, nil, nil
  for line in lines do
    local heading = line:match("^### (.+)")
    local name = line:match("^#### M3_(.+)")
    local description = line:match("^%- %*%*What it does:%*%* (.+)")
    local status = line:match("^%- %*%*Status:%*%* (.+)")
    if line:match("^## ") then
      category, entry = nil, nil
    elseif heading then
      category, entry = categories[heading], nil
    elseif name then
      entry = nil
      local group, short = name:match("^(%a+)_(.+)$")
      if category and name ~= "Hub_Scripts Overview" then
        -- Show the name without its group; the group is already the category.
        local display = group == category and short or name
        entry = { name = display, category = category, action = "Script: M3_" .. name .. ".lua" }
      end
    elseif entry and description then
      entry.description = description:gsub("[`*]", "")
      if not entry.listed then
        entries[#entries + 1] = entry
        entry.listed = true
      end
    elseif entry and status and status:match("^[Bb]eta") and not entry.beta then
      entry.beta = true
      entry.name = entry.name .. M.BETA_SUFFIX
    end
  end
  for _, e in ipairs(entries) do e.listed = nil end
  return entries
end

function M.actions(api, section)
  local actions, index = {}, 0
  while true do
    local id, name = api.kbd_enumerateActions(section, index)
    if not id or id == 0 then break end
    if name and name:match("^Script: M3_") then
      actions[name] = actions[name] == nil and id or false
    end
    index = index + 1
  end
  return actions
end

function M.shortcuts(api, section, id)
  local descriptions = {}
  for index = 0, api.CountActionShortcuts(section, id) - 1 do
    local ok, description = api.GetActionShortcutDesc(section, id, index)
    if ok and description ~= "" then descriptions[#descriptions + 1] = description end
  end
  return descriptions
end

function M.matches(entry, query)
  local searchable = table.concat({ entry.name, entry.description, entry.bindings }, " "):lower()
  for word in query:lower():gmatch("%S+") do
    if not searchable:find(word, 1, true) then return false end
  end
  return true
end

function M.run(api, section, entry)
  local id = M.actions(api, section)[entry.action]
  if id and id == entry.id then
    api.Main_OnCommand(id, 0)
    return true
  end
  return false
end

if not reaper then return M end

local title = "M3 Scripts Overview"
-- A ReaPack install carries a trimmed catalog in _Lib; the repo has the full one
-- beside the M3 Scripts folder, two levels above M3 Hub.
local function first_existing(paths)
  for _, p in ipairs(paths) do
    local f = io.open(p, "r")
    if f then f:close() return p end
  end
  return paths[#paths]
end
local index_path = first_existing({
  directory .. "../_Lib/M3 Scripts Catalog.md",
  directory .. "../../M3 Scripts Summaries.md",
})
local entries, index_error
local section = reaper.SectionFromUniqueID(0)

local function refresh()
  local file = io.open(index_path, "r")
  if not file then
    entries, index_error = {}, "Could not open the M3 scripts catalog. Reinstall M3 Workflow in ReaPack."
    return
  end
  entries = M.catalog(file:lines())
  file:close()
  index_error = #entries == 0 and "No tools were found in the M3 scripts catalog." or nil
  local actions = M.actions(reaper, section)
  for _, entry in ipairs(entries) do
    entry.id = actions[entry.action]
    local shortcuts = entry.id and M.shortcuts(reaper, section, entry.id) or {}
    entry.bindings = table.concat(shortcuts, ", ")
  end
end

if not reaper.ImGui_GetBuiltinPath then
  reaper.ShowMessageBox("Install ReaImGui 0.10 or newer from ReaPack to open the overview.", title, 0)
  return
end
package.path = reaper.ImGui_GetBuiltinPath() .. "/?.lua;" .. package.path
local imgui_ok, ImGui = pcall(function() return require "imgui" "0.10" end)
if not imgui_ok then
  reaper.ShowMessageBox("Update ReaImGui to version 0.10 or newer in ReaPack.", title, 0)
  return
end
local library = directory .. "../_Lib/M3_UI.lua"
local ui_ok, UI = pcall(dofile, library)
if not ui_ok then
  reaper.ShowMessageBox("Keep the shared _Lib folder at the M3 Scripts root, one level above this script's folder.", title, 0)
  return
end

local ctx = ImGui.CreateContext(title)
UI.attach(ctx, ImGui)
local update_monitor = UI.update_monitor(debug.getinfo(1, "S").source:sub(2))
local query, status, workflow = "", nil, "All workflows"
local workflows = { "All workflows", categories.Setup, categories.Edit, categories.Organize,
  categories.Render, categories.Focus, categories.MIDI, categories.Hub }
refresh()

local function draw_catalog()
  local _, value = ImGui.InputTextWithHint(ctx, "##search", "Search tools or shortcuts", query)
  query = value
  ImGui.SameLine(ctx)
  if ImGui.Button(ctx, "Refresh") then
    refresh()
    status = nil
  end
  ImGui.SetNextItemWidth(ctx, 210)
  if ImGui.BeginCombo(ctx, "##workflow", workflow) then
    for _, option in ipairs(workflows) do
      if ImGui.Selectable(ctx, option, option == workflow) then workflow = option end
    end
    ImGui.EndCombo(ctx)
  end
  if status then ImGui.TextWrapped(ctx, status) end
  local selected
  if ImGui.BeginChild(ctx, "##catalog", 0, 0) then
    local found = false
    if index_error then ImGui.TextWrapped(ctx, index_error) end
    for _, group in ipairs(workflows) do
      if group ~= "All workflows" and (workflow == "All workflows" or workflow == group) then
        local heading_shown = false
        for _, entry in ipairs(entries) do
          if entry.category == group and M.matches(entry, query) then
            if not heading_shown then
              ImGui.SeparatorText(ctx, group)
              heading_shown, found = true, true
            end
            ImGui.TextWrapped(ctx, entry.name)
            ImGui.TextWrapped(ctx, entry.description)
            local binding = entry.bindings
            if binding == "" then
              if entry.id then binding = "No shortcut assigned"
              elseif entry.id == false then binding = "Multiple matching actions"
              else binding = "Not registered" end
            end
            ImGui.TextDisabled(ctx, binding)
            if entry.id then
              ImGui.SameLine(ctx)
              if ImGui.Button(ctx, "Run##" .. entry.action) then selected = entry end
            end
            ImGui.Spacing(ctx)
          end
        end
      end
    end
    if not found and not index_error then ImGui.TextDisabled(ctx, "No matching tools.") end
    ImGui.EndChild(ctx)
  end
  return selected
end

local function loop()
  UI.push_theme(ctx)
  local visible, open = UI.begin_window(ctx, {
    update_monitor = update_monitor,
    title = "Scripts Overview", id = "Workflow Overview", w = 750, h = 650, min_w = 480, min_h = 320,
  })
  local selected
  if visible then
    selected = draw_catalog()
    UI.end_window(ctx)
  end
  UI.pop_theme(ctx)
  if selected and not M.run(reaper, section, selected) then
    refresh()
    status = "The action registration changed. Check the Action List and try again."
  end
  if open then reaper.defer(loop) end
end

reaper.defer(loop)
