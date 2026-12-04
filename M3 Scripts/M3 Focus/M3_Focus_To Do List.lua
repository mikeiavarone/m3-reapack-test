--[[
  M3_To Do List: a checklist in a dockable REAPER window.

  Tasks can be grouped under optional section headers (phases such as
  "Recording", "Edit", "Mix"). Tick a task's checkbox to mark it done: the
  text is crossed out. Each section shows its progress and can be collapsed.

  Two lists: Project (saved inside the .rpp, so it travels with the project)
  and Global (saved in REAPER's ExtState, the same in every project).

  Add:      type in the box at the bottom and press Enter (adds to the end),
            or the + on a section header (adds to that section).
  Edit:     double-click a task or section. Enter keeps it, Esc cancels.
  Reorder:  drag a row. Dragging a section moves its tasks with it.
  More:     right-click a row (rename, move, add, delete).
--]]
local r = reaper

----------------------------------------------------------------------
-- List logic: pure Lua, no REAPER calls (tested by _Tests/M3_Focus_To Do List Tests.lua)
--
-- A list is a flat array of items. A header owns the tasks below it, up to
-- the next header. Tasks above the first header belong to no section.
----------------------------------------------------------------------
local L = {}

function L.task(text, done)
  return { kind = "task", text = text or "", done = done and true or false }
end

function L.header(text, collapsed)
  return { kind = "header", text = text or "", collapsed = collapsed and true or false }
end

function L.index_of(list, item)
  for i, it in ipairs(list) do if it == item then return i end end
end

--- Last index of the block that starts at i: a header and its tasks, or a single task.
function L.block_end(list, i)
  if not list[i] or list[i].kind ~= "header" then return i end
  local j = i
  while list[j + 1] and list[j + 1].kind ~= "header" do j = j + 1 end
  return j
end

--- Index of the header that owns item i (i itself if it's a header), or nil.
function L.section_of(list, i)
  for j = math.min(i, #list), 1, -1 do
    if list[j].kind == "header" then return j end
  end
end

function L.first_header(list)
  for i, it in ipairs(list) do if it.kind == "header" then return i end end
end

--- Done and total task counts between indexes a and b (default: the whole list).
--- A task with no text yet (a new row being typed) doesn't count.
function L.progress(list, a, b)
  local done, total = 0, 0
  for i = a or 1, b or #list do
    local it = list[i]
    if it and it.kind == "task" and it.text ~= "" then
      total = total + 1
      if it.done then done = done + 1 end
    end
  end
  return done, total
end

--- Done and total for the section whose header is at h.
function L.section_progress(list, h)
  return L.progress(list, h + 1, L.block_end(list, h))
end

--- Moves the block starting at `from` so it lands before the item now at `to`
--- (#list + 1 = the end). Returns the block's new first index, or nil when
--- nothing moves.
function L.move(list, from, to)
  if not list[from] then return end
  local last = L.block_end(list, from)
  to = math.max(1, math.min(to, #list + 1))
  if to >= from and to <= last + 1 then return end
  local block = {}
  for k = last, from, -1 do table.insert(block, 1, table.remove(list, k)) end
  if to > last then to = to - #block end
  for k, it in ipairs(block) do table.insert(list, to + k - 1, it) end
  return to
end

--- Where a dragged row lands when dropped on row `onto` (#list + 1 = the empty
--- space under the list). The result is a `to` for L.move.
---  * A task dropped on a task takes its place; on a header it becomes the
---    first task of that section.
---  * A section lands before or after the whole section it's dropped on, so
---    it never splits another section or swallows the tasks above the first header.
function L.drop_target(list, from, onto)
  local n = #list
  if onto > n then return n + 1 end
  local dragged, target = list[from], list[onto]
  if not dragged or not target then return end
  if dragged.kind == "task" then
    if target.kind == "header" then return onto + 1 end
    return onto > from and onto + 1 or onto
  end
  local h = L.section_of(list, onto)
  if not h then return L.first_header(list) or n + 1 end
  if h > from then return L.block_end(list, h) + 1 end
  return h
end

--- Moves an item one step up (dir = -1) or down (dir = 1). A task crosses into
--- the neighboring section; a section swaps with the neighboring section.
--- Returns the new index, or nil when it can't move.
function L.step(list, i, dir)
  local it = list[i]
  if not it then return end
  if it.kind == "task" then
    if dir < 0 then return i > 1 and L.move(list, i, i - 1) or nil end
    return i < #list and L.move(list, i, i + 2) or nil
  end
  if dir < 0 then
    if i == 1 then return end
    local h = L.section_of(list, i - 1)
    return h and L.move(list, i, h) or nil
  end
  local last = L.block_end(list, i)
  if last >= #list then return end
  return L.move(list, i, L.block_end(list, last + 1) + 1)
end

--- Removes item i. For a header, with_tasks also removes its tasks; otherwise
--- they join the section above. Returns the number of items removed.
function L.remove(list, i, with_tasks)
  if not list[i] then return 0 end
  local last = with_tasks and L.block_end(list, i) or i
  for k = last, i, -1 do table.remove(list, k) end
  return last - i + 1
end

--- Removes every done task. Returns how many.
function L.clear_done(list)
  local n = 0
  for i = #list, 1, -1 do
    if list[i].kind == "task" and list[i].done then
      table.remove(list, i)
      n = n + 1
    end
  end
  return n
end

--- Indexes of the rows to draw: tasks inside collapsed sections are hidden,
--- and so are done tasks when hide_done is set.
function L.visible(list, hide_done)
  local rows, collapsed = {}, false
  for i, it in ipairs(list) do
    if it.kind == "header" then
      collapsed = it.collapsed
      rows[#rows + 1] = i
    elseif not collapsed and not (hide_done and it.done) then
      rows[#rows + 1] = i
    end
  end
  return rows
end

-- Stored as one line: "v1;T0|text;T1|text;H0|text;H1|text", where the digit
-- is done (tasks) or collapsed (headers). Text escapes % ; | and control
-- characters as %XX, so the line is safe in ExtState and the .rpp.
local function escape(s)
  return (s:gsub("[%%;|%c]", function(c) return ("%%%02X"):format(c:byte()) end))
end

local function unescape(s)
  return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

function L.serialize(list)
  local parts = { "v1" }
  for _, it in ipairs(list) do
    local flag = it.kind == "header" and (it.collapsed and "1" or "0") or (it.done and "1" or "0")
    parts[#parts + 1] = (it.kind == "header" and "H" or "T") .. flag .. "|" .. escape(it.text)
  end
  return table.concat(parts, ";")
end

function L.deserialize(text)
  local list = {}
  for entry in (text or ""):gmatch("[^;]+") do
    local kind, flag, body = entry:match("^([HT])([01])|(.*)$")
    if kind == "H" then
      list[#list + 1] = L.header(unescape(body), flag == "1")
    elseif kind == "T" then
      list[#list + 1] = L.task(unescape(body), flag == "1")
    end
  end
  return list
end

function L.trim(s)
  return (s or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

if rawget(_G, "M3_TODO_NO_WINDOW") then return L end

----------------------------------------------------------------------
-- REAPER setup
----------------------------------------------------------------------
local title = "To Do List"
local SECTION = "M3_To Do List"
local KEY = "list"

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
local script = debug.getinfo(1, "S").source:sub(2)
local directory = script:match("^(.*[/\\])")
local UI
for _, rel in ipairs({ "../_Lib/M3_UI.lua", "../M3 Scripts/_Lib/M3_UI.lua" }) do
  local ok, lib = pcall(dofile, directory .. rel)
  if ok then UI = lib; break end
end
if not UI then
  r.ShowMessageBox("Keep the shared _Lib folder at the M3 Scripts root, one level above this script's folder.", title, 0)
  return
end
local T = UI.tokens

----------------------------------------------------------------------
-- Storage: Project list in the .rpp (ProjExtState), Global list in ExtState
----------------------------------------------------------------------
local settings = {
  scope = r.GetExtState(SECTION, "scope") == "global" and "global" or "project",
  hide_done = r.GetExtState(SECTION, "hide_done") == "true",
  pinned = r.GetExtState(SECTION, "pinned") == "true",
}

local function save_settings()
  r.SetExtState(SECTION, "scope", settings.scope, true)
  r.SetExtState(SECTION, "hide_done", tostring(settings.hide_done), true)
  r.SetExtState(SECTION, "pinned", tostring(settings.pinned), true)
end

local proj = r.EnumProjects(-1)
local list, stored = {}, ""   -- the list on screen and the text it was loaded from or saved as

local function read_store()
  if settings.scope == "global" then return r.GetExtState(SECTION, "global_" .. KEY) end
  local _, value = r.GetProjExtState(proj, SECTION, KEY)
  return value or ""
end

local function load()
  stored = read_store()
  list = L.deserialize(stored)
end

local function save()
  stored = L.serialize(list)
  if settings.scope == "global" then
    r.SetExtState(SECTION, "global_" .. KEY, stored, true)
  else
    r.SetProjExtState(proj, SECTION, KEY, stored)   -- marks the project as changed
  end
end

local function project_name()
  local name = r.GetProjectName(proj, "")
  if not name or name == "" then return "Unsaved project" end
  return (name:gsub("%.[Rr][Pp][Pp]$", ""))
end

load()

----------------------------------------------------------------------
-- Toolbar toggle: lit while the window is open
----------------------------------------------------------------------
local _, action_file, action_section, action_id = r.get_action_context()
local owns_action = action_id and action_id > 0 and action_file
  and action_file:find("M3_Focus_To Do List.lua", 1, true) ~= nil
local function set_toggle(on)
  if not owns_action then return end
  r.SetToggleCommandState(action_section, action_id, on and 1 or 0)
  r.RefreshToolbar2(action_section, action_id)
end
set_toggle(true)
r.atexit(function() set_toggle(false) end)

----------------------------------------------------------------------
-- Window
----------------------------------------------------------------------
local ctx = ImGui.CreateContext("M3 " .. title)
UI.attach(ctx, ImGui)
local update_monitor = UI.update_monitor(script)

local TOPMOST = ImGui.WindowFlags_TopMost or 0
local PAYLOAD = "M3_TODO_ROW"
local SECTION_INDENT = 14

local edit = nil          -- { item, buf, focus, new } while a row is being edited
local add_buf = ""
local add_focus = false
local queued = {}         -- changes made while drawing, applied after the list
local last_poll = 0
local scroll_to_end = false

local function queue(fn) queued[#queued + 1] = fn end

local function start_edit(item, new)
  edit = { item = item, buf = item.text, focus = true, new = new }
end

--- Ends editing. keep = false restores the old text (a new, empty row is removed).
local function finish_edit(keep, enter)
  local e = edit
  edit = nil
  if not e then return end
  local i = L.index_of(list, e.item)
  if not i then return end
  local text = L.trim(keep and e.buf or e.item.text)
  if text == "" then
    if e.new then L.remove(list, i) end
    save()
    return
  end
  e.item.text = text
  -- Enter on a new row starts the next one, for quick entry.
  if e.new and enter then
    local nxt = L.task("")
    table.insert(list, i + 1, nxt)
    start_edit(nxt, true)
  end
  save()
end

local function delete_item(item)
  local i = L.index_of(list, item)
  if not i then return end
  if item.kind == "header" then
    local _, total = L.section_progress(list, i)
    if total > 0 then
      local answer = r.ShowMessageBox(
        ('Delete "%s" and its %d task%s?\n\nYes: delete the section and its tasks.\nNo: delete only the header and keep its tasks.')
          :format(item.text, total, total == 1 and "" or "s"),
        title, 3)
      if answer == 2 then return end
      L.remove(list, i, answer == 6)
    else
      L.remove(list, i)
    end
  else
    L.remove(list, i)
  end
  if edit and edit.item == item then edit = nil end
  save()
end

local function step_item(item, dir)
  local i = L.index_of(list, item)
  if i and L.step(list, i, dir) then save() end
end

local function add_task_to_section(h_item)
  local h = L.index_of(list, h_item)
  if not h then return end
  h_item.collapsed = false
  local t = L.task("")
  table.insert(list, L.block_end(list, h) + 1, t)
  start_edit(t, true)
end

local function add_section_after(item)
  local i = L.index_of(list, item)
  local at = #list + 1
  if i then
    local h = L.section_of(list, i)
    at = h and L.block_end(list, h) + 1 or (L.first_header(list) or #list + 1)
  end
  local h = L.header("")
  table.insert(list, at, h)
  start_edit(h, true)
end

local function row_menu(item, i)
  if not ImGui.BeginPopupContextItem(ctx, "##menu") then return end
  local is_header = item.kind == "header"
  if ImGui.MenuItem(ctx, "Rename") then queue(function() start_edit(item, false) end) end
  if is_header then
    if ImGui.MenuItem(ctx, item.collapsed and "Expand" or "Collapse") then
      queue(function() item.collapsed = not item.collapsed; save() end)
    end
    if ImGui.MenuItem(ctx, "Add task to section") then
      queue(function() add_task_to_section(item) end)
    end
  else
    if ImGui.MenuItem(ctx, item.done and "Mark not done" or "Mark done") then
      queue(function() item.done = not item.done; save() end)
    end
    if ImGui.MenuItem(ctx, "Add task below") then
      queue(function()
        local at = L.index_of(list, item)
        if not at then return end
        local t = L.task("")
        table.insert(list, at + 1, t)
        start_edit(t, true)
      end)
    end
  end
  if ImGui.MenuItem(ctx, "Add section below") then queue(function() add_section_after(item) end) end
  ImGui.Separator(ctx)
  if ImGui.MenuItem(ctx, "Move up", nil, false, i > 1) then queue(function() step_item(item, -1) end) end
  if ImGui.MenuItem(ctx, "Move down", nil, false, L.block_end(list, i) < #list) then
    queue(function() step_item(item, 1) end)
  end
  ImGui.Separator(ctx)
  if ImGui.MenuItem(ctx, is_header and "Delete section" or "Delete task") then
    queue(function() delete_item(item) end)
  end
  ImGui.EndPopup(ctx)
end

--- Makes the last item a drag source and a drop target for reordering.
local function drag_and_drop(item, i)
  if not edit and ImGui.BeginDragDropSource(ctx) then
    ImGui.SetDragDropPayload(ctx, PAYLOAD, tostring(i))
    local label = item.text ~= "" and item.text or "(untitled)"
    if item.kind == "header" then
      local _, total = L.section_progress(list, i)
      label = ("%s  (%d task%s)"):format(label, total, total == 1 and "" or "s")
    end
    ImGui.Text(ctx, label)
    ImGui.EndDragDropSource(ctx)
  end
  if ImGui.BeginDragDropTarget(ctx) then
    local ok, payload = ImGui.AcceptDragDropPayload(ctx, PAYLOAD)
    if ok then
      local from = tonumber(payload)
      queue(function()
        local to = from and L.drop_target(list, from, i)
        if to and L.move(list, from, to) then save() end
      end)
    end
    ImGui.EndDragDropTarget(ctx)
  end
end

local function draw_edit_field(width)
  ImGui.SetNextItemWidth(ctx, width)
  if edit.focus then
    ImGui.SetKeyboardFocusHere(ctx)
    edit.focus = false
  end
  local enter, buf = ImGui.InputTextWithHint(ctx, "##edit",
    edit.item.kind == "header" and "Section name" or "Task",
    edit.buf, ImGui.InputTextFlags_EnterReturnsTrue | ImGui.InputTextFlags_AutoSelectAll)
  edit.buf = buf
  if enter then
    queue(function() finish_edit(true, true) end)
  elseif ImGui.IsItemDeactivated(ctx) then
    local cancelled = ImGui.IsKeyPressed(ctx, ImGui.Key_Escape, false)
    queue(function() finish_edit(not cancelled, false) end)
  end
end

local function draw_header(item, i, row_h)
  local dl = ImGui.GetWindowDrawList(ctx)
  local x, y = ImGui.GetCursorScreenPos(ctx)
  local w = ImGui.GetContentRegionAvail(ctx)
  local add_w = row_h
  local done, total = L.section_progress(list, i)

  if i > 1 then ImGui.DrawList_AddLine(dl, x, y + 0.5, x + w, y + 0.5, T.divider, 1) end
  if edit and edit.item == item then
    ImGui.SetCursorScreenPos(ctx, x + 22, y + (row_h - ImGui.GetFrameHeight(ctx)) / 2)
    draw_edit_field(w - 22 - 4)
    ImGui.SetCursorScreenPos(ctx, x, y)
    ImGui.Dummy(ctx, w, row_h)
    return
  end

  local clicked = ImGui.InvisibleButton(ctx, "##row", math.max(1, w - add_w), row_h)
  local hovered = ImGui.IsItemHovered(ctx)
  if hovered and ImGui.IsMouseDoubleClicked(ctx, 0) then
    queue(function() start_edit(item, false) end)
  elseif clicked then
    queue(function() item.collapsed = not item.collapsed; save() end)
  end
  drag_and_drop(item, i)
  row_menu(item, i)

  if hovered then
    ImGui.DrawList_AddRectFilled(dl, x, y + 1, x + w, y + row_h, UI.alpha(T.frame_hover, 0.45), 4)
  end
  local cy = y + row_h / 2
  UI.draw_icon(dl, item.collapsed and "chevron_right" or "chevron_down", x + 10, cy, 10, T.text_dim)

  local fs = UI.size.font
  local count = total > 0 and ("%d/%d"):format(done, total) or ""
  local cw = count ~= "" and UI.text_size(ctx, count, "regular", UI.size.small) or 0
  local right = x + w - add_w - 8
  local all_done = total > 0 and done == total
  if count ~= "" then
    local _, ch = UI.text_size(ctx, count, "regular", UI.size.small)
    UI.draw_text(ctx, dl, "regular", UI.size.small, right - cw, cy - ch / 2,
      all_done and T.ok or T.text_faint, count)
  end
  local label = item.text ~= "" and item.text:upper() or "UNTITLED SECTION"
  local _, th = UI.text_size(ctx, label, "bold", fs)
  UI.draw_text(ctx, dl, "bold", fs, x + 22, cy - th / 2,
    all_done and T.text_dim or T.text, label, right - cw - 10)

  ImGui.SetCursorScreenPos(ctx, x + w - add_w, y)
  if UI.icon_button(ctx, "##add", "plus", { size = row_h, tip = "Add a task to this section" }) then
    queue(function() add_task_to_section(item) end)
  end
end

local function draw_task(item, i, row_h, indent)
  local dl = ImGui.GetWindowDrawList(ctx)
  local x0, y = ImGui.GetCursorScreenPos(ctx)
  local x = x0 + indent
  local w = ImGui.GetContentRegionAvail(ctx) - indent
  local fh = ImGui.GetFrameHeight(ctx)
  local box_y = y + (row_h - fh) / 2

  ImGui.SetCursorScreenPos(ctx, x + 2, box_y)
  local changed, v = UI.checkbox(ctx, "##done", item.done)
  if changed then queue(function() item.done = v; save() end) end
  local tx = x + 2 + fh + 8

  if edit and edit.item == item then
    ImGui.SetCursorScreenPos(ctx, tx - 4, box_y)
    draw_edit_field(x + w - tx)
    ImGui.SetCursorScreenPos(ctx, x0, y)
    ImGui.Dummy(ctx, w + indent, row_h)
    return
  end

  ImGui.SetCursorScreenPos(ctx, tx - 4, y)
  local text_w = math.max(1, x + w - tx + 4)
  ImGui.InvisibleButton(ctx, "##row", text_w, row_h)
  local hovered = ImGui.IsItemHovered(ctx)
  if hovered and ImGui.IsMouseDoubleClicked(ctx, 0) then
    queue(function() start_edit(item, false) end)
  end
  drag_and_drop(item, i)
  row_menu(item, i)

  if hovered then
    ImGui.DrawList_AddRectFilled(dl, x, y + 1, x + w, y + row_h - 1, UI.alpha(T.frame_hover, 0.35), 4)
  end
  local fs = UI.size.font
  local tw, th = UI.text_size(ctx, item.text, "regular", fs)
  local clip = x + w - 6
  local ty = y + row_h / 2 - th / 2
  UI.draw_text(ctx, dl, "regular", fs, tx, ty, item.done and T.text_faint or T.text, item.text, clip)
  if item.done then
    local sy = math.floor(y + row_h / 2) + 0.5
    ImGui.DrawList_AddLine(dl, tx - 1, sy, math.min(tx + tw + 1, clip), sy, T.text_faint, 1)
  end
  if hovered and tx + tw > clip then ImGui.SetTooltip(ctx, item.text) end
end

local function draw_list(height)
  local _, avail_h = ImGui.GetContentRegionAvail(ctx)
  if not ImGui.BeginChild(ctx, "##list", 0, height or avail_h) then return end
  local row_h = math.floor(ImGui.GetFrameHeight(ctx) + 7)
  local header_h = row_h + 4

  if #list == 0 then
    UI.empty_state(ctx, "Nothing to do yet",
      "Type a task below and press Enter. Use Add section to group tasks into phases.",
      { icon = "check" })
  else
    local sx = ImGui.GetStyleVar(ctx, ImGui.StyleVar_ItemSpacing)
    ImGui.PushStyleVar(ctx, ImGui.StyleVar_ItemSpacing, sx, 0)
    local any_header = L.first_header(list) ~= nil
    for _, i in ipairs(L.visible(list, settings.hide_done and not edit)) do
      local item = list[i]
      ImGui.PushID(ctx, tostring(item))
      if item.kind == "header" then
        draw_header(item, i, header_h)
      else
        local in_section = any_header and L.section_of(list, i) ~= nil
        draw_task(item, i, row_h, in_section and SECTION_INDENT or 0)
      end
      ImGui.PopID(ctx)
    end
    ImGui.PopStyleVar(ctx)
    if scroll_to_end then ImGui.SetScrollHereY(ctx, 1); scroll_to_end = false end

    -- Empty space under the list: drop here to move a row to the end. It fills
    -- what's left, so a list that fits shows no scrollbar; a list that already
    -- scrolls gets one row of it at the bottom.
    local aw, ah = ImGui.GetContentRegionAvail(ctx)
    ImGui.InvisibleButton(ctx, "##end", math.max(1, aw), ah >= 1 and ah or row_h)
    if ImGui.BeginDragDropTarget(ctx) then
      local ok, payload = ImGui.AcceptDragDropPayload(ctx, PAYLOAD)
      if ok then
        local from = tonumber(payload)
        queue(function()
          if from and L.move(list, from, #list + 1) then save() end
        end)
      end
      ImGui.EndDragDropTarget(ctx)
    end
  end
  ImGui.EndChild(ctx)
end

local function draw_scope_bar()
  local choice = UI.segmented(ctx, "scope", { "Project", "Global" },
    settings.scope == "global" and 2 or 1)
  if choice then
    if edit then finish_edit(true, false) end
    settings.scope = choice == 2 and "global" or "project"
    save_settings()
    load()
  end
  ImGui.SameLine(ctx)
  local done, total = L.progress(list)
  local where = settings.scope == "global" and "Every project" or project_name()
  local status = total > 0 and ("%d of %d done"):format(done, total) or ""
  UI.push_font(ctx, "regular", UI.size.small)
  local avail = ImGui.GetContentRegionAvail(ctx)
  local sw = status ~= "" and ImGui.CalcTextSize(ctx, status) or 0
  ImGui.AlignTextToFramePadding(ctx)
  local x = ImGui.GetCursorScreenPos(ctx)
  local _, y = ImGui.GetCursorScreenPos(ctx)
  local dl = ImGui.GetWindowDrawList(ctx)
  local _, lh = ImGui.CalcTextSize(ctx, "Ag")
  local fh = ImGui.GetFrameHeight(ctx)
  UI.draw_text(ctx, dl, "regular", UI.size.small, x + 4, y + (fh - lh) / 2, T.text_faint, where,
    x + avail - sw - 12)
  if status ~= "" then
    UI.draw_text(ctx, dl, "regular", UI.size.small, x + avail - sw, y + (fh - lh) / 2,
      done == total and T.ok or T.text_dim, status)
  end
  ImGui.Dummy(ctx, avail, fh)
  UI.pop_font(ctx)

  -- Thin progress bar across the full width.
  local bx, by = ImGui.GetCursorScreenPos(ctx)
  local bw = ImGui.GetContentRegionAvail(ctx)
  ImGui.DrawList_AddRectFilled(dl, bx, by + 2, bx + bw, by + 5, T.frame, 2)
  if total > 0 and done > 0 then
    ImGui.DrawList_AddRectFilled(dl, bx, by + 2, bx + bw * done / total, by + 5,
      done == total and T.ok or T.accent, 2)
  end
  ImGui.Dummy(ctx, bw, 8)
end

local function draw_add_bar()
  local avail = ImGui.GetContentRegionAvail(ctx)
  local btn_w = 104
  ImGui.SetNextItemWidth(ctx, avail - btn_w - 8)
  if add_focus then ImGui.SetKeyboardFocusHere(ctx); add_focus = false end
  local enter, buf = ImGui.InputTextWithHint(ctx, "##add", "Add a task and press Enter", add_buf,
    ImGui.InputTextFlags_EnterReturnsTrue)
  add_buf = buf
  if enter then
    local text = L.trim(add_buf)
    if text ~= "" then
      queue(function()
        list[#list + 1] = L.task(text)
        local h = L.section_of(list, #list)
        if h then list[h].collapsed = false end
        save()
      end)
      add_buf = ""
      scroll_to_end = true
    end
    add_focus = true
  end
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Add section", btn_w) then
    queue(function()
      local h = L.header("")
      list[#list + 1] = h
      start_edit(h, true)
    end)
  end
end

local function draw_footer()
  local changed, v = UI.checkbox(ctx, "Hide Completed Tasks", settings.hide_done)
  if changed then settings.hide_done = v; save_settings() end
  local done = L.progress(list)
  local label = "Clear done"
  local w = ImGui.CalcTextSize(ctx, label) + 16
  ImGui.SameLine(ctx, ImGui.GetContentRegionAvail(ctx) + ImGui.GetCursorPosX(ctx) - w)
  ImGui.BeginDisabled(ctx, done == 0)
  if UI.button(ctx, label, w, 0, "ghost") then
    queue(function()
      local ok = r.ShowMessageBox(("Remove %d done task%s from this list?"):format(done,
        done == 1 and "" or "s"), title, 1)
      if ok == 1 then L.clear_done(list); save() end
    end)
  end
  ImGui.EndDisabled(ctx)
end

--- Picks up a project tab change, or a list changed outside this window
--- (project reverted or reloaded, another copy of the script).
local function poll(now)
  if now - last_poll < 0.5 then return end
  last_poll = now
  if edit or ImGui.GetDragDropPayload(ctx) then return end
  local current = r.EnumProjects(-1)
  if current ~= proj then
    proj = current
    if settings.scope == "project" then load() end
    return
  end
  if read_store() ~= stored then load() end
end

local function loop()
  poll(r.time_precise())

  UI.push_theme(ctx)
  local visible, open, clicked = UI.begin_window(ctx, {
    title = title,
    update_monitor = update_monitor, w = 380, h = 520, min_w = 300, min_h = 260,
    flags = settings.pinned and TOPMOST or 0,
    esc_closes = not edit,
    icons = {
      { id = "pin", icon = "pin", tip = settings.pinned and "Unpin" or "Keep on top",
        selected = settings.pinned },
    },
  })
  if clicked == "pin" then settings.pinned = not settings.pinned; save_settings() end
  if visible then
    draw_scope_bar()
    local fh = ImGui.GetFrameHeight(ctx)
    local _, sy = ImGui.GetStyleVar(ctx, ImGui.StyleVar_ItemSpacing)
    local _, avail_h = ImGui.GetContentRegionAvail(ctx)
    draw_list(math.max(60, avail_h - (fh * 2 + sy * 3 + 6)))
    ImGui.Dummy(ctx, 0, 2)
    draw_add_bar()
    draw_footer()
    UI.end_window(ctx)
  end
  UI.pop_theme(ctx)

  local changes = queued
  queued = {}
  for _, fn in ipairs(changes) do fn() end

  if open then
    r.defer(loop)
  elseif edit then
    finish_edit(true, false)
  end
end

r.defer(loop)
