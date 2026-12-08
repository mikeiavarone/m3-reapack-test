-- Find M3 scripts that were added by hand before M3 Workflow, and move them to a backup folder.
local M = {}

M.BACKUP_FOLDER = "M3 Old Scripts Backup"

-- Old names that don't match the tool that replaced them. Both sides are M.key() values.
M.RENAMED = {
  ["delete parent midi if children empty"] = "delete parent track midi item if children tracks are empty",
  ["items to marker"] = "move or copy items to markers",
  ["move or copy selected items to selected markers"] = "move or copy items to markers",
  ["moved selected items to fewest tracks"] = "move selected items to fewest tracks",
  ["pack items to fewest tracks"] = "move selected items to fewest tracks",
  ["pack items to fewest tracks (debug)"] = "move selected items to fewest tracks",
  ["bp_sort selected items by starting position across tracks - separate muted items continuous downward"] =
    "sort selected items by starting position across tracks - separate muted items continuous downward",
  ["multi render custom export"] = "multiple preset render",
  ["multi render prototype"] = "multiple preset render",
  ["workflow overview"] = "scripts overview",
}

local GROUPS = { "setup", "edit", "organize", "render", "focus", "midi", "hub" }
local SKIPPED_FOLDERS = { _Lib = true, _Tests = true, node_modules = true }
local MAX_DEPTH = 8

local function basename(path) return path:match("([^/]+)$") or path end
local function folder(path) return path:match("^(.*)/[^/]+$") or "" end

--- Forward slashes, with "." and ".." worked out.
function M.normalize(path)
  path = path:gsub("\\", "/")
  local parts = {}
  for part in path:gmatch("[^/]+") do
    if part == ".." and #parts > 0 then parts[#parts] = nil
    elseif part ~= "." then parts[#parts + 1] = part end
  end
  return (path:sub(1, 1) == "/" and "/" or "") .. table.concat(parts, "/")
end

--- The part of a file name that stays the same between versions and copies.
function M.key(name)
  local key = name:lower():gsub("%.lua$", ""):gsub("^m3[_ ]", "")
  for _, group in ipairs(GROUPS) do
    local rest = key:match("^" .. group .. "_(.+)$") or group == "midi" and key:match("^midi (.+)$")
    if rest then key = rest break end
  end
  local previous
  repeat
    previous = key
    key = key:gsub("%s+$", ""):gsub("%s*%(%d+%)$", ""):gsub("[%s%-]+copy%s*%d*$", ""):gsub("[%s_]+v%d[%d%.]*$", "")
  until key == previous
  return key
end

function M.is_m3_script(name)
  local lower = name:lower()
  return lower:match("^m3[_ ].+%.lua$") ~= nil and not lower:match("^m3 reacode_")
end

local function read(path)
  local file = io.open(path, "rb")
  if not file then return nil end
  local text = file:read("a")
  file:close()
  return text
end

--- Scripts in REAPER's Action List, from reaper-kb.ini. Relative paths start in the Scripts folder.
function M.registrations(text, scripts)
  local found = {}
  for line in text:gmatch("[^\r\n]+") do
    local section, id, rest = line:match("^SCR%s+%d+%s+(%-?%d+)%s+(%S+)%s+(.+)$")
    local path = rest and (rest:match('^".*"%s+"([^"]+)"%s*$') or rest:match('^".*"%s+(%S+)%s*$'))
    if path then
      if not (path:match("^[/\\]") or path:match("^%a:")) then path = scripts .. "/" .. path end
      found[#found + 1] = { section = tonumber(section), id = "_" .. id, path = M.normalize(path) }
    end
  end
  return found
end

--- Where an action is used besides the Action List: toolbars, menus, mouse modifiers, custom actions.
function M.other_uses(id, kb, menus, mouse)
  local uses, seen = {}, {}
  local function add(text)
    if not seen[text] then seen[text] = true; uses[#uses + 1] = text end
  end
  local function mentions(line) return (line .. " "):find(id .. "%f[^%w_]") ~= nil end
  for line in kb:gmatch("[^\r\n]+") do
    if line:match("^ACT") and mentions(line) then
      add("custom action: " .. (line:match('"Custom: (.-)"') or "unnamed"))
    end
  end
  local heading = "toolbar"
  for line in menus:gmatch("[^\r\n]+") do
    heading = line:match("^%[(.+)%]") or heading
    if mentions(line) then add("toolbar or menu: " .. heading) end
  end
  for line in mouse:gmatch("[^\r\n]+") do
    if mentions(line) then add("mouse modifier") end
  end
  return uses
end

local function shortcuts(r, section, id)
  local keys, list = {}, r.SectionFromUniqueID(section)
  local command = r.NamedCommandLookup(id)
  if not list or command == 0 then return keys end
  for index = 0, r.CountActionShortcuts(list, command) - 1 do
    local ok, key = r.GetActionShortcutDesc(list, command, index)
    if ok and key ~= "" then keys[#keys + 1] = key end
  end
  return keys
end

--- Is this folder inside a Git repo? "/.." follows links, so a link into a repo counts too.
local function git_checker(r, resource)
  local function repo(path, marker)
    for _ = 1, 12 do
      if r.file_exists(path .. "/.git/HEAD") or r.file_exists(path .. "/.git") then
        if not marker or r.file_exists(path .. "/scripts/M3 Scripts Summaries.md") then return true end
      end
      path = path .. "/.."
    end
    return false
  end
  -- If REAPER's own folder is kept in Git, only the M3 development repo is left out.
  local marker = repo(resource .. "/Scripts", false)
  local cache = {}
  return function(path)
    if cache[path] == nil then cache[path] = repo(path, marker) end
    return cache[path]
  end
end

local function managed_by_reapack(r, path)
  if not (r.ReaPack_GetOwner and r.ReaPack_FreeEntry) then return false end
  local entry = r.ReaPack_GetOwner(path)
  if entry then r.ReaPack_FreeEntry(entry) end
  return entry ~= nil
end

--- suite: the M3 Scripts folder this tool belongs to. released: paths inside it.
function M.scan(r, suite, released)
  local resource = M.normalize(r.GetResourcePath())
  local scripts = resource .. "/Scripts"
  suite = M.normalize(suite)
  local kb = read(resource .. "/reaper-kb.ini") or ""
  local menus = read(resource .. "/reaper-menu.ini") or ""
  local mouse = read(resource .. "/reaper-mouse.ini") or ""

  local tools = {}
  for _, relative in ipairs(released) do tools[M.key(basename(relative))] = relative end

  local in_git = git_checker(r, resource)
  local rows, by_path = {}, {}
  local function add(path)
    local name = basename(path)
    if by_path[path] or not M.is_m3_script(name) then return by_path[path] end
    if path:sub(1, #suite + 1) == suite .. "/" or path:find("/_Lib/", 1, true) or path:find("/_Tests/", 1, true)
      or r.file_exists(suite .. "/_Lib/" .. name)
      or in_git(folder(path)) or managed_by_reapack(r, path) then return nil end
    local row = { path = path, name = name, missing = not r.file_exists(path), registered = {}, uses = {}, keys = {} }
    rows[#rows + 1], by_path[path] = row, row
    return row
  end

  local function walk(path, depth)
    r.EnumerateFiles(path, -1)
    local index = 0
    while true do
      local name = r.EnumerateFiles(path, index)
      if not name then break end
      add(path .. "/" .. name)
      index = index + 1
    end
    if depth >= MAX_DEPTH then return end
    r.EnumerateSubdirectories(path, -1)
    index = 0
    while true do
      local name = r.EnumerateSubdirectories(path, index)
      if not name then break end
      if not SKIPPED_FOLDERS[name] and name:sub(1, 1) ~= "." then walk(path .. "/" .. name, depth + 1) end
      index = index + 1
    end
  end
  walk(scripts, 1)

  for _, entry in ipairs(M.registrations(kb, scripts)) do
    local row = add(entry.path)
    if row then
      row.registered[#row.registered + 1] = entry
      for _, key in ipairs(shortcuts(r, entry.section, entry.id)) do
        row.keys[#row.keys + 1] = { key = key, section = entry.section }
        row.uses[#row.uses + 1] = "shortcut: " .. key
      end
      for _, use in ipairs(M.other_uses(entry.id, kb, menus, mouse)) do row.uses[#row.uses + 1] = use end
    end
  end

  for _, row in ipairs(rows) do
    local key = M.key(row.name)
    row.tool = tools[M.RENAMED[key] or key]
    row.installed = row.tool ~= nil and r.file_exists(suite .. "/" .. row.tool)
    row.group = not row.tool and "other" or #row.uses > 0 and "used" or "replaced"
    row.ticked = row.group == "replaced" and row.installed
  end
  table.sort(rows, function(a, b)
    if a.name:lower() ~= b.name:lower() then return a.name:lower() < b.name:lower() end
    return a.path < b.path
  end)
  return rows
end

--- Move a file without ever overwriting one. Copies when the backup is on another drive.
local function move(r, from, to)
  if r.file_exists(to) then return false end
  if os.rename(from, to) then return true end
  local data = read(from)
  local file = data and io.open(to, "wb")
  if not file then return false end
  local written = file:write(data)
  written = file:close() and written
  if written and read(to) == data and os.remove(from) then return true end
  os.remove(to)
  return false
end

--- Back up and unregister each row. Returns the removed rows, the failures, and the backup folder.
function M.remove(r, rows, stamp)
  local resource = M.normalize(r.GetResourcePath())
  local scripts = resource .. "/Scripts/"
  local backup = resource .. "/" .. M.BACKUP_FOLDER .. "/" .. stamp
  local removed, failed, notes = {}, {}, {}

  for _, row in ipairs(rows) do
    local problem, saved
    if not row.missing then
      local inside = row.path:sub(1, #scripts) == scripts
      local relative = inside and row.path:sub(#scripts + 1) or "Other locations/" .. row.name
      saved = backup .. "/" .. relative
      local copy = 2
      while r.file_exists(saved) do
        saved = backup .. "/" .. relative:gsub("%.[lL][uU][aA]$", "") .. " (" .. copy .. ").lua"
        copy = copy + 1
      end
      r.RecursiveCreateDirectory(folder(saved), 0)
      if not move(r, row.path, saved) then problem, saved = "The file could not be moved.", nil end
    end

    if not problem then
      local done = {}
      for _, entry in ipairs(row.registered) do
        if r.AddRemoveReaScript(false, entry.section, row.path, true) == 0 then
          problem = "REAPER could not remove it from the Action List."
          break
        end
        done[#done + 1] = entry
      end
      if problem then
        -- Put everything back. REAPER gives the same file the same action ID.
        if saved and not move(r, saved, row.path) then
          problem = problem .. " Its file is in the backup folder."
        else
          for _, entry in ipairs(done) do r.AddRemoveReaScript(true, entry.section, row.path, true) end
        end
      end
    end

    if problem then
      failed[#failed + 1] = { row = row, problem = problem }
    else
      removed[#removed + 1] = row
      if saved then notes[#notes + 1] = saved:sub(#backup + 2) .. "\n    was at " .. row.path end
    end
  end

  if #notes > 0 then
    local file = io.open(backup .. "/Where these came from.txt", "w")
    if file then
      file:write("To restore a script, move it back and add it again in REAPER's Action List.\n\n",
        table.concat(notes, "\n"), "\n")
      file:close()
    end
  end
  return removed, failed, #notes > 0 and backup or nil
end

--- The command ID of the installed tool that replaced a row, or nil.
function M.replacement(r, row, suite)
  if not row.tool then return nil end
  local resource = M.normalize(r.GetResourcePath())
  local path = M.normalize(suite) .. "/" .. row.tool
  for _, entry in ipairs(M.registrations(read(resource .. "/reaper-kb.ini") or "", resource .. "/Scripts")) do
    if entry.section == 0 and entry.path == path then
      local command = r.NamedCommandLookup(entry.id)
      return command ~= 0 and command or nil
    end
  end
end

if not reaper then return M end

local r = reaper
local title = "M3 Clean Up Old Scripts"
local directory = debug.getinfo(1, "S").source:sub(2):match("^(.*[/\\])")
local suite
-- In the repo this sits in "M3 Scripts In Development", beside "M3 Scripts".
for _, candidate in ipairs({ directory .. "../M3 Scripts", directory .. ".." }) do
  if r.file_exists(candidate .. "/_Lib/M3_UI.lua") then suite = M.normalize(candidate) break end
end
if not suite then
  r.ShowMessageBox("Keep the shared _Lib folder at the M3 Scripts root, one level above this script's folder.", title, 0)
  return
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

local UI = dofile(suite .. "/_Lib/M3_UI.lua")
local released = dofile(suite .. "/_Lib/M3_Released Scripts.lua")
local ctx = ImGui.CreateContext(title)
UI.attach(ctx, ImGui)

local sections = {
  { id = "replaced", label = "Replaced by M3 Workflow", note = "You have the newer version of these." },
  { id = "used", label = "Still in use", note = "Removing these breaks the shortcuts, buttons or actions listed." },
  { id = "other", label = "Other M3 files", note = "No newer version was found. Keep any you still use." },
}
local rows, result = {}, nil
local function scan() rows = M.scan(r, suite, released) end
scan()

local function tool_name(row) return basename(row.tool):gsub("^M3_%a+_", ""):gsub("%.lua$", "") end

local function draw_row(row)
  ImGui.PushID(ctx, row.path)
  ImGui.PushTextWrapPos(ctx, 0)
  local changed, value = UI.checkbox(ctx, "##tick", row.ticked)
  UI.tip(ctx, "Tick to remove this old copy. Its file moves to a backup folder; nothing is deleted.")
  if changed then row.ticked = value end
  -- A checkbox label can't wrap, so the name is separate text that also ticks the row.
  ImGui.SameLine(ctx, 32)
  ImGui.AlignTextToFramePadding(ctx)
  ImGui.Text(ctx, (row.name:gsub("%.lua$", "")))
  if ImGui.IsItemClicked(ctx) then row.ticked = not row.ticked end
  ImGui.Indent(ctx, 32)
  if row.tool then
    UI.text_dim(ctx, (row.installed and "Now: " or "Newer version not installed: ") .. tool_name(row))
  end
  if #row.uses > 0 then
    ImGui.PushStyleColor(ctx, ImGui.Col_Text, UI.tokens.warn)
    ImGui.TextWrapped(ctx, "Used by " .. table.concat(row.uses, ", "))
    ImGui.PopStyleColor(ctx)
  end
  UI.text_faint(ctx, row.missing and "File already gone. Only the action is left." or folder(row.path))
  ImGui.Unindent(ctx, 32)
  ImGui.PopTextWrapPos(ctx)
  ImGui.Spacing(ctx)
  ImGui.PopID(ctx)
end

local function draw_result()
  local action
  UI.text_status(ctx, #result.removed .. (#result.removed == 1 and " script removed." or " scripts removed."), "ok")
  for _, failure in ipairs(result.failed) do
    ImGui.TextWrapped(ctx, failure.row.name .. ": " .. failure.problem)
  end
  if result.backup then
    ImGui.TextWrapped(ctx, "Backup: " .. result.backup)
    if r.CF_ShellExecute and UI.button(ctx, "Open Backup Folder") then
      action = function() r.CF_ShellExecute(result.backup) end
    end
    if r.CF_ShellExecute then UI.tip(ctx, "Open the folder the removed files were moved to.") end
  end
  for index, lost in ipairs(result.lost) do
    ImGui.TextWrapped(ctx, lost.key .. " ran the old version of " .. tool_name(lost.row) .. ".")
    if UI.button(ctx, "Set Shortcut##" .. index) then
      action = function()
        r.DoActionShortcutDialog(r.GetMainHwnd(), r.SectionFromUniqueID(0), lost.command, -1)
      end
    end
    UI.tip(ctx, "Give " .. lost.key .. " to the current version of " .. tool_name(lost.row) .. ".")
  end
  UI.divider(ctx)
  return action
end

local function remove(chosen)
  local message = "Remove " .. #chosen .. (#chosen == 1 and " old script" or " old scripts")
    .. " from REAPER?\n\nTheir files move to a backup folder. Nothing is deleted."
  if r.ShowMessageBox(message, title, 1) ~= 1 then return end
  local removed, failed, backup = M.remove(r, chosen, os.date("%Y-%m-%d %H.%M.%S"))
  result = { removed = removed, failed = failed, backup = backup, lost = {} }
  for _, row in ipairs(removed) do
    local command = #row.keys > 0 and M.replacement(r, row, suite)
    for _, key in ipairs(command and row.keys or {}) do
      if key.section == 0 then result.lost[#result.lost + 1] = { key = key.key, row = row, command = command } end
    end
  end
  scan()
end

local function loop()
  local action
  UI.push_theme(ctx)
  local visible, open = UI.begin_window(ctx, {
    title = "Clean Up Old Scripts", id = title, w = 680, h = 640, min_w = 460, min_h = 320, fixed = true, tips = true,
  })
  if visible then
    local chosen = {}
    for _, row in ipairs(rows) do if row.ticked then chosen[#chosen + 1] = row end end
    if ImGui.BeginChild(ctx, "##old-scripts", 0, -70) then
      if result then action = draw_result() end
      if #rows == 0 then ImGui.TextWrapped(ctx, "No old M3 scripts found. You're all set.") end
      for _, section in ipairs(sections) do
        local shown = false
        for _, row in ipairs(rows) do
          if row.group == section.id then
            if not shown then
              UI.section(ctx, section.label)
              UI.text_dim(ctx, section.note)
              ImGui.Spacing(ctx)
              shown = true
            end
            draw_row(row)
          end
        end
      end
      ImGui.EndChild(ctx)
    end
    if UI.primary_action(ctx, "Remove Selected", #chosen > 0, #chosen .. " of " .. #rows .. " selected") then
      action = function() remove(chosen) end
    end
    UI.end_window(ctx)
  end
  UI.pop_theme(ctx)
  -- Dialogs open after the frame is finished.
  if action then action() end
  if open then r.defer(loop) end
end

r.defer(loop)
