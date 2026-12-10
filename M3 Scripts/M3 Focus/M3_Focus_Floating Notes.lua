--[[
  M3_Floating Notes: a thought inbox and scratchpad in a dockable REAPER window.

  Inbox:      write a thought and press Cmd+Enter (Ctrl+Enter on Windows) or
              click Capture. Thoughts are timestamped, newest first, and can
              have a category and tags. Click a thought to edit it.
  Archive:    archived thoughts, with Restore. Delete asks first.
  Scratchpad: one freeform text that keeps whatever you type.
  Search:     matches text, category and tags. The category menu narrows the list.
  Export:     Markdown, for one thought, the current list, the scratchpad, or everything.

  Two notebooks: Project (saved inside the .rpp, so it travels with the
  project) and Global (saved in REAPER's ExtState, the same in every project).
  Typing saves itself after a short pause.
--]]
local r = reaper

----------------------------------------------------------------------
-- Notebook logic: pure Lua, no REAPER calls
-- (tested by _Tests/M3_Focus_Floating Notes Tests.lua)
--
-- A notebook is { thoughts = { ... }, scratch = "", next_id = n }.
-- A thought is { id, created (os.time), text, category, tags = { ... }, archived }.
----------------------------------------------------------------------
local N = {}

function N.new() return { thoughts = {}, scratch = "", next_id = 1 } end

function N.trim(s) return ((s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

--- "mix, #Vocal, mix , " -> { "mix", "Vocal" }: trimmed, no "#", each once (ignoring case).
function N.parse_tags(s)
  local tags, seen = {}, {}
  for part in (s or ""):gmatch("[^,]+") do
    local tag = N.trim(N.trim(part):gsub("^#+", ""))
    if tag ~= "" and not seen[tag:lower()] then
      seen[tag:lower()] = true
      tags[#tags + 1] = tag
    end
  end
  return tags
end

function N.tags_text(tags) return table.concat(tags or {}, ", ") end

--- Adds a thought to the inbox. Returns it, or nil when the text is empty.
function N.capture(nb, text, category, tags_text, now)
  text = N.trim(text)
  if text == "" then return nil end
  local t = { id = nb.next_id, created = now or os.time(), text = text,
    category = N.trim(category), tags = N.parse_tags(tags_text), archived = false }
  nb.next_id = nb.next_id + 1
  nb.thoughts[#nb.thoughts + 1] = t
  return t
end

function N.find(nb, id)
  for i, t in ipairs(nb.thoughts) do if t.id == id then return t, i end end
end

function N.set_archived(nb, id, on)
  local t = N.find(nb, id)
  if t then t.archived = on and true or false end
  return t ~= nil
end

function N.remove(nb, id)
  local _, i = N.find(nb, id)
  if i then table.remove(nb.thoughts, i) end
  return i ~= nil
end

--- Every word of the query must appear in the text, category or tags (ignoring case).
function N.matches(t, query)
  local hay = (t.text .. "\n" .. (t.category or "") .. "\n" .. table.concat(t.tags or {}, " ")):lower()
  for word in (query or ""):lower():gmatch("%S+") do
    word = word:gsub("^#+", "")
    if word ~= "" and not hay:find(word, 1, true) then return false end
  end
  return true
end

--- Thoughts in the Inbox (archived false) or Archive (true), newest first,
--- filtered by the search query and a category ("" or nil = all).
function N.view(nb, archived, query, category)
  local out = {}
  local cat = category and category ~= "" and category:lower() or nil
  for _, t in ipairs(nb.thoughts) do
    if (t.archived or false) == (archived or false)
      and (not cat or (t.category or ""):lower() == cat)
      and N.matches(t, query) then
      out[#out + 1] = t
    end
  end
  table.sort(out, function(a, b)
    if a.created ~= b.created then return a.created > b.created end
    return a.id > b.id
  end)
  return out
end

--- Categories in use, each once (ignoring case), sorted.
function N.categories(nb)
  local out, seen = {}, {}
  for _, t in ipairs(nb.thoughts) do
    local c = t.category or ""
    if c ~= "" and not seen[c:lower()] then
      seen[c:lower()] = true
      out[#out + 1] = c
    end
  end
  table.sort(out, function(a, b) return a:lower() < b:lower() end)
  return out
end

function N.counts(nb)
  local inbox, archived = 0, 0
  for _, t in ipairs(nb.thoughts) do
    if t.archived then archived = archived + 1 else inbox = inbox + 1 end
  end
  return inbox, archived
end

-- Stored as one line: "v1;S|scratch;N|id|created|archived|text|category|tag,tag".
-- Text escapes % ; | , and control characters as %XX, so the line is safe in
-- ExtState and the .rpp.
local function escape(s)
  return (tostring(s or ""):gsub("[%%;|,%c]", function(c) return ("%%%02X"):format(c:byte()) end))
end

local function unescape(s)
  return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

function N.serialize(nb)
  local parts = { "v1", "S|" .. escape(nb.scratch) }
  for _, t in ipairs(nb.thoughts) do
    local tags = {}
    for i, tag in ipairs(t.tags or {}) do tags[i] = escape(tag) end
    parts[#parts + 1] = table.concat({ "N", t.id, t.created, t.archived and "1" or "0",
      escape(t.text), escape(t.category), table.concat(tags, ",") }, "|")
  end
  return table.concat(parts, ";")
end

function N.deserialize(text)
  local nb = N.new()
  for entry in (text or ""):gmatch("[^;]+") do
    local scratch = entry:match("^S|(.*)$")
    if scratch then nb.scratch = unescape(scratch) end
    local id, created, archived, body, category, tags =
      entry:match("^N|(%d+)|(%d+)|([01])|([^|]*)|([^|]*)|([^|]*)$")
    if id then
      local t = { id = tonumber(id), created = tonumber(created), archived = archived == "1",
        text = unescape(body), category = unescape(category), tags = {} }
      for tag in tags:gmatch("[^,]+") do t.tags[#t.tags + 1] = unescape(tag) end
      nb.thoughts[#nb.thoughts + 1] = t
      nb.next_id = math.max(nb.next_id, t.id + 1)
    end
  end
  return nb
end

--- "Dec 9, 14:05", with the year when it isn't this year's.
function N.format_time(t, now)
  local this_year = os.date("%Y", now or os.time())
  local d = os.date("*t", t)
  local month = os.date("%b", t)
  if tostring(d.year) == this_year then
    return ("%s %d, %02d:%02d"):format(month, d.day, d.hour, d.min)
  end
  return ("%s %d %d, %02d:%02d"):format(month, d.day, d.year, d.hour, d.min)
end

local function thought_markdown(t, now)
  local head = { os.date("%Y-%m-%d %H:%M", t.created) }
  if (t.category or "") ~= "" then head[#head + 1] = t.category end
  if #(t.tags or {}) > 0 then
    local tags = {}
    for i, tag in ipairs(t.tags) do tags[i] = "#" .. tag:gsub("%s+", "-") end
    head[#head + 1] = table.concat(tags, " ")
  end
  return "### " .. table.concat(head, " · ") .. "\n\n" .. t.text .. "\n"
end

--- Markdown document. o: title, thoughts (list of thoughts), archived (list),
--- scratch (text, or nil to leave out), now.
function N.markdown(o)
  local out = { "# " .. o.title, "", "Exported " .. os.date("%Y-%m-%d %H:%M", o.now or os.time()), "" }
  local function section(name, list)
    if not list or #list == 0 then return end
    out[#out + 1] = "## " .. name
    out[#out + 1] = ""
    for _, t in ipairs(list) do out[#out + 1] = thought_markdown(t, o.now) end
  end
  section(o.archived and "Inbox" or "Thoughts", o.thoughts)
  section("Archive", o.archived)
  if o.scratch and N.trim(o.scratch) ~= "" then
    out[#out + 1] = "## Scratchpad"
    out[#out + 1] = ""
    out[#out + 1] = o.scratch
    out[#out + 1] = ""
  end
  return table.concat(out, "\n")
end

--- A file name safe on Mac and Windows: "Floating Notes - My Song - 2026-12-09 1405.md".
function N.export_name(where, what, now)
  local name = ("Floating Notes - %s - %s - %s.md"):format(where, what, os.date("%Y-%m-%d %H%M", now or os.time()))
  return (name:gsub('[\\/:*?"<>|]', "-"))
end

if not reaper then return N end

----------------------------------------------------------------------
-- REAPER setup
----------------------------------------------------------------------
local title = "Floating Notes"
local SECTION = "M3_Floating Notes"
local KEY = "notes"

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
-- Storage: Project notebook in the .rpp (ProjExtState), Global in ExtState
----------------------------------------------------------------------
local VIEWS = { "inbox", "archive", "scratch" }
local settings = {
  scope = r.GetExtState(SECTION, "scope") == "global" and "global" or "project",
  view = r.GetExtState(SECTION, "view"),
  pinned = r.GetExtState(SECTION, "pinned") == "true",
}
if settings.view ~= "archive" and settings.view ~= "scratch" then settings.view = "inbox" end

local function save_settings()
  r.SetExtState(SECTION, "scope", settings.scope, true)
  r.SetExtState(SECTION, "view", settings.view, true)
  r.SetExtState(SECTION, "pinned", tostring(settings.pinned), true)
end

local proj = r.EnumProjects(-1)
local nb, stored = N.new(), ""   -- the notebook on screen and the text it was loaded from or saved as
local dirty_at = nil             -- time of the first unsaved edit

local function read_store()
  if settings.scope == "global" then return r.GetExtState(SECTION, "global_" .. KEY) end
  local _, value = r.GetProjExtState(proj, SECTION, KEY)
  return value or ""
end

local function load()
  stored = read_store()
  nb = N.deserialize(stored)
  dirty_at = nil
end

local function save()
  dirty_at = nil
  local text = N.serialize(nb)
  if text == stored then return end
  stored = text
  if settings.scope == "global" then
    r.SetExtState(SECTION, "global_" .. KEY, stored, true)
  elseif r.ValidatePtr2(0, proj, "ReaProject*") then
    r.SetProjExtState(proj, SECTION, KEY, stored)   -- marks the project as changed
  end
end

--- An edit while typing: saved after a short pause.
local function touch() dirty_at = dirty_at or r.time_precise() end

local function project_name()
  local name = r.GetProjectName(proj, "")
  if not name or name == "" then return "Unsaved project" end
  return (name:gsub("%.[Rr][Pp][Pp]$", ""))
end

local function where_name()
  return settings.scope == "global" and "Global" or project_name()
end

load()

----------------------------------------------------------------------
-- Toolbar toggle: lit while the window is open
----------------------------------------------------------------------
local _, action_file, action_section, action_id = r.get_action_context()
local owns_action = action_id and action_id > 0 and action_file
  and action_file:find("M3_Focus_Floating Notes.lua", 1, true) ~= nil
local function set_toggle(on)
  if not owns_action then return end
  r.SetToggleCommandState(action_section, action_id, on and 1 or 0)
  r.RefreshToolbar2(action_section, action_id)
end
set_toggle(true)
r.atexit(function()
  if dirty_at then save() end
  set_toggle(false)
end)

----------------------------------------------------------------------
-- Export
----------------------------------------------------------------------
local status = nil   -- { text, file, until }

local function export_folder()
  if settings.scope == "project" then
    local _, file = r.EnumProjects(-1)
    local dir = file and file:match("^(.*)[/\\]")
    if dir and dir ~= "" then return dir end
  end
  return r.GetResourcePath() .. "/Data/M3 Floating Notes"
end

local function export(what, o)
  local now = os.time()
  o.title = "Floating Notes: " .. where_name()
  o.now = now
  local text = N.markdown(o)
  local dir = export_folder()
  local name = N.export_name(where_name(), what, now)
  local path
  if r.JS_Dialog_BrowseForSaveFile then
    local rv, chosen = r.JS_Dialog_BrowseForSaveFile("Export notes", dir, name, "Markdown (*.md)\0*.md\0\0")
    if rv ~= 1 or not chosen or chosen == "" then return end
    path = chosen:match("%.[Mm][Dd]$") and chosen or chosen .. ".md"
  else
    r.RecursiveCreateDirectory(dir, 0)
    path = dir .. "/" .. name
  end
  local f = io.open(path, "w")
  if not f then
    status = { text = "Couldn't write " .. path, error = true, ["until"] = r.time_precise() + 8 }
    return
  end
  f:write(text)
  f:close()
  status = { text = "Exported " .. path:match("[^/\\]+$"), file = path, ["until"] = r.time_precise() + 8 }
end

----------------------------------------------------------------------
-- Window
----------------------------------------------------------------------
local ctx = ImGui.CreateContext("M3 " .. title)
UI.attach(ctx, ImGui)
local update_monitor = UI.update_monitor(script)

local TOPMOST = ImGui.WindowFlags_TopMost or 0
local MOD = (r.GetOS():find("^OSX") or r.GetOS():find("^macOS")) and "Cmd" or "Ctrl"

local draft = { text = "", category = "", tags = "" }
local focus_capture = settings.view == "inbox"
local search, filter_cat = "", ""
local selected = nil     -- id of the thought being edited
local sel_tags = ""      -- tags field of the selected thought, as typed
local queued = {}        -- changes made while drawing, applied after the frame
local last_poll = 0

local function queue(fn) queued[#queued + 1] = fn end

local function select(t)
  selected = t and t.id or nil
  sel_tags = t and N.tags_text(t.tags) or ""
end

local function flush_then(fn)
  return function()
    if dirty_at then save() end
    fn()
  end
end

local function capture()
  local t = N.capture(nb, draft.text, draft.category, draft.tags)
  if not t then return end
  save()
  draft.text, draft.tags = "", ""   -- keep the category for the next thought
  focus_capture = true
end

local function delete(t)
  queue(function()
    local preview = t.text:gsub("%s+", " ")
    if #preview > 60 then preview = preview:sub(1, 57) .. "..." end
    if r.ShowMessageBox("Delete this thought? This can't be undone.\n\n" .. preview, title, 1) == 1 then
      N.remove(nb, t.id)
      if selected == t.id then select(nil) end
      save()
    end
  end)
end

local function set_archived(t, on)
  queue(function()
    N.set_archived(nb, t.id, on)
    if selected == t.id then select(nil) end
    save()
  end)
end

local function small_text(dl, x, y, col, text, clip_x)
  UI.draw_text(ctx, dl, "regular", UI.size.small, x, y, col, text, clip_x)
  return UI.text_size(ctx, text, "regular", UI.size.small)
end

--- Date, category pill and tags above a thought.
local function draw_meta(t, w)
  local dl = ImGui.GetWindowDrawList(ctx)
  local x, y = ImGui.GetCursorScreenPos(ctx)
  local _, lh = UI.text_size(ctx, "Ag", "regular", UI.size.small)
  local h = lh + 6
  local cx = x + small_text(dl, x, y + 3, T.text_faint, N.format_time(t.created)) + 8
  if (t.category or "") ~= "" then
    cx = cx + UI.draw_tag(ctx, dl, cx, y + h / 2, t.category, T.accent) + 8
  end
  if #(t.tags or {}) > 0 then
    local tags = {}
    for i, tag in ipairs(t.tags) do tags[i] = "#" .. tag end
    small_text(dl, cx, y + 3, T.text_dim, table.concat(tags, "  "), x + w)
  end
  ImGui.Dummy(ctx, w, h)
end

local function text_height(text, w)
  local _, lh = ImGui.CalcTextSize(ctx, "Ag")
  local lines = 1
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    local lw = ImGui.CalcTextSize(ctx, line)
    lines = lines + math.max(1, math.ceil(lw / math.max(w - 16, 40)))
  end
  lines = math.max(3, math.min(lines, 14))
  return lines * lh + 10
end

local function draw_editor(t, w)
  ImGui.SetNextItemWidth(ctx, w)
  local changed, text = ImGui.InputTextMultiline(ctx, "##text", t.text, w, text_height(t.text, w))
  if changed then t.text = text; touch() end

  local cat_w = math.floor(w * 0.4)
  ImGui.SetNextItemWidth(ctx, cat_w)
  local c1, cat = ImGui.InputTextWithHint(ctx, "##cat", "Category", t.category or "")
  if c1 then t.category = cat; touch() end
  if ImGui.IsItemDeactivated(ctx) then t.category = N.trim(t.category) end
  ImGui.SameLine(ctx)
  ImGui.SetNextItemWidth(ctx, w - cat_w - 8)
  local c2, tags = ImGui.InputTextWithHint(ctx, "##tags", "Tags, comma separated", sel_tags)
  if c2 then sel_tags = tags; t.tags = N.parse_tags(tags); touch() end
  if ImGui.IsItemDeactivated(ctx) then sel_tags = N.tags_text(t.tags) end

  if t.archived then
    if UI.button(ctx, "Restore") then set_archived(t, false) end
    UI.tip(ctx, "Move this thought back to the Inbox.")
  else
    if UI.button(ctx, "Archive") then set_archived(t, true) end
    UI.tip(ctx, "Move this thought to the Archive. Restore brings it back.")
  end
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Copy") then ImGui.SetClipboardText(ctx, t.text) end
  UI.tip(ctx, "Copy the text to the clipboard.")
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Delete", nil, nil, "ghost") then delete(t) end
  UI.tip(ctx, "Delete this thought for good. Asks first.")
  local done_w = 64
  ImGui.SameLine(ctx, ImGui.GetCursorPosX(ctx) + ImGui.GetContentRegionAvail(ctx) - done_w)
  if UI.button(ctx, "Done", done_w) then
    queue(function()
      t.text = N.trim(t.text)
      select(nil)
      save()
    end)
  end
  UI.tip(ctx, "Stop editing. Changes are already saved.")
end

local function row_menu(t)
  if not ImGui.BeginPopup(ctx, "##menu") then return end
  if ImGui.MenuItem(ctx, "Edit") then select(t) end
  if ImGui.MenuItem(ctx, "Copy text") then ImGui.SetClipboardText(ctx, t.text) end
  if t.archived then
    if ImGui.MenuItem(ctx, "Restore to Inbox") then set_archived(t, false) end
  else
    if ImGui.MenuItem(ctx, "Archive") then set_archived(t, true) end
  end
  if ImGui.MenuItem(ctx, "Export...") then
    queue(flush_then(function() export("Thought", { thoughts = { t } }) end))
  end
  ImGui.Separator(ctx)
  if ImGui.MenuItem(ctx, "Delete...") then delete(t) end
  ImGui.EndPopup(ctx)
end

local function draw_thought(t)
  local w = ImGui.GetContentRegionAvail(ctx)
  local x, y = ImGui.GetCursorScreenPos(ctx)
  local is_sel = selected == t.id
  local pad = 10
  ImGui.PushID(ctx, t.id)
  ImGui.SetCursorScreenPos(ctx, x + pad, y + 6)
  ImGui.BeginGroup(ctx)
  draw_meta(t, w - pad * 2)
  if is_sel then
    draw_editor(t, w - pad * 2)
  else
    ImGui.PushTextWrapPos(ctx, ImGui.GetCursorPosX(ctx) + w - pad * 2)
    ImGui.Text(ctx, t.text)
    ImGui.PopTextWrapPos(ctx)
  end
  ImGui.EndGroup(ctx)
  local _, y2 = ImGui.GetItemRectMax(ctx)
  y2 = y2 + 6
  ImGui.SetCursorScreenPos(ctx, x, y2)
  ImGui.Dummy(ctx, w, 1)

  local dl = ImGui.GetWindowDrawList(ctx)
  local hovered = ImGui.IsWindowHovered(ctx) and ImGui.IsMouseHoveringRect(ctx, x, y, x + w, y2)
  if is_sel then
    ImGui.DrawList_AddRect(dl, x, y, x + w, y2, T.accent_soft, 4, 0, 1)
    ImGui.DrawList_AddRectFilled(dl, x, y + 4, x + 3, y2 - 4, T.accent, 2)
  else
    if hovered then ImGui.DrawList_AddRect(dl, x, y, x + w, y2, T.border, 4, 0, 1) end
    ImGui.DrawList_AddLine(dl, x + pad, y2, x + w - pad, y2, T.divider, 1)
    if hovered and ImGui.IsMouseClicked(ctx, 0) then queue(function() select(t) end) end
  end
  if hovered and ImGui.IsMouseClicked(ctx, 1) then ImGui.OpenPopup(ctx, "##menu") end
  row_menu(t)
  ImGui.PopID(ctx)
end

local function draw_capture()
  local w = ImGui.GetContentRegionAvail(ctx)
  local _, lh = ImGui.CalcTextSize(ctx, "Ag")
  if focus_capture then ImGui.SetKeyboardFocusHere(ctx); focus_capture = false end
  -- Not EnterReturnsTrue: with it the box keeps the typing to itself until
  -- Enter, so the Capture button saw an empty draft. Cmd/Ctrl+Enter ends the
  -- edit in a multiline box (Mod_Ctrl is Cmd on macOS), so check the keys here.
  local _, text = ImGui.InputTextMultiline(ctx, "##capture", draft.text, w, lh * 3 + 10)
  draft.text = text
  local enter = (ImGui.IsItemActive(ctx) or ImGui.IsItemDeactivated(ctx))
    and ImGui.IsKeyDown(ctx, ImGui.Mod_Ctrl)
    and (ImGui.IsKeyPressed(ctx, ImGui.Key_Enter, false) or ImGui.IsKeyPressed(ctx, ImGui.Key_KeypadEnter, false))
  if draft.text == "" and not ImGui.IsItemActive(ctx) then
    local x1, y1 = ImGui.GetItemRectMin(ctx)
    UI.draw_text(ctx, ImGui.GetWindowDrawList(ctx), "regular", UI.size.font, x1 + 8, y1 + 5, T.text_faint,
      "Write a thought. " .. MOD .. "+Enter captures it.")
  end
  if enter then queue(capture) end

  local btn_w = 84
  local cat_w = math.floor((w - btn_w - 16) * 0.45)
  ImGui.SetNextItemWidth(ctx, cat_w)
  local _, cat = ImGui.InputTextWithHint(ctx, "##newcat", "Category", draft.category)
  draft.category = cat
  UI.tip(ctx, "Optional. A group for this thought, such as Mix notes or Client.")
  ImGui.SameLine(ctx)
  ImGui.SetNextItemWidth(ctx, w - cat_w - btn_w - 16)
  local _, tags = ImGui.InputTextWithHint(ctx, "##newtags", "Tags, comma separated", draft.tags)
  draft.tags = tags
  UI.tip(ctx, "Optional. Words to search by, separated by commas.")
  ImGui.SameLine(ctx)
  ImGui.BeginDisabled(ctx, N.trim(draft.text) == "")
  if UI.button(ctx, "Capture", btn_w, 0, "primary") then queue(capture) end
  ImGui.EndDisabled(ctx)
  UI.tip(ctx, "Add the thought to the Inbox, with the time.")
  ImGui.Dummy(ctx, 0, 2)
end

local function draw_filters()
  local w = ImGui.GetContentRegionAvail(ctx)
  local cats = N.categories(nb)
  local combo_w = #cats > 0 and math.min(160, math.floor(w * 0.38)) or 0
  ImGui.SetNextItemWidth(ctx, w - (combo_w > 0 and combo_w + 8 or 0))
  local _, q = ImGui.InputTextWithHint(ctx, "##search", "Search", search)
  search = q
  UI.tip(ctx, "Find thoughts by their text, category or tags.")
  if combo_w > 0 then
    ImGui.SameLine(ctx)
    ImGui.SetNextItemWidth(ctx, combo_w)
    if ImGui.BeginCombo(ctx, "##cat", filter_cat == "" and "All categories" or filter_cat) then
      if ImGui.Selectable(ctx, "All categories", filter_cat == "") then filter_cat = "" end
      for _, c in ipairs(cats) do
        if ImGui.Selectable(ctx, c, filter_cat:lower() == c:lower()) then filter_cat = c end
      end
      ImGui.EndCombo(ctx)
    end
    UI.tip(ctx, "Show one category only.")
  elseif filter_cat ~= "" then
    filter_cat = ""
  end
end

local function draw_list(list, height)
  if not ImGui.BeginChild(ctx, "##list", 0, height) then return end
  if #list == 0 then
    local archive = settings.view == "archive"
    if search ~= "" or filter_cat ~= "" then
      UI.empty_state(ctx, "No matches", "No thoughts match the search or category.", { icon = "info" })
    elseif archive then
      UI.empty_state(ctx, "Archive is empty", "Archived thoughts wait here until you restore or delete them.")
    else
      UI.empty_state(ctx, "Inbox is empty", "Write a thought above. It's saved with the time it was captured.",
        { icon = "pencil" })
    end
  else
    for _, t in ipairs(list) do draw_thought(t) end
    -- Click empty space under the list to stop editing.
    local aw, ah = ImGui.GetContentRegionAvail(ctx)
    if ImGui.InvisibleButton(ctx, "##end", math.max(1, aw), math.max(1, ah)) and selected then
      queue(function() select(nil); save() end)
    end
  end
  ImGui.EndChild(ctx)
end

local function draw_scratch(height)
  local w = ImGui.GetContentRegionAvail(ctx)
  local changed, text = ImGui.InputTextMultiline(ctx, "##scratch", nb.scratch, w, height)
  if changed then nb.scratch = text; touch() end
  if nb.scratch == "" and not ImGui.IsItemActive(ctx) then
    local x1, y1 = ImGui.GetItemRectMin(ctx)
    UI.draw_text(ctx, ImGui.GetWindowDrawList(ctx), "regular", UI.size.font, x1 + 8, y1 + 5, T.text_faint,
      "Anything goes here. It's kept as you type.")
  end
end

local function draw_scope_bar()
  local choice = UI.segmented(ctx, "scope", { "Project", "Global" },
    settings.scope == "global" and 2 or 1, nil,
    { "Notes saved in this project. They travel with the .rpp.",
      "Notes shared by every project." })
  if choice then
    queue(flush_then(function()
      settings.scope = choice == 2 and "global" or "project"
      save_settings()
      select(nil)
      filter_cat = ""
      load()
    end))
  end
  ImGui.SameLine(ctx)
  local where = settings.scope == "global" and "Every project" or project_name()
  local avail = ImGui.GetContentRegionAvail(ctx)
  local x, y = ImGui.GetCursorScreenPos(ctx)
  local fh = ImGui.GetFrameHeight(ctx)
  local _, lh = UI.text_size(ctx, "Ag", "regular", UI.size.small)
  UI.draw_text(ctx, ImGui.GetWindowDrawList(ctx), "regular", UI.size.small, x + 4, y + (fh - lh) / 2,
    T.text_faint, where, x + avail)
  ImGui.Dummy(ctx, avail, fh)

  local inbox, archived = N.counts(nb)
  local current = settings.view == "archive" and 2 or settings.view == "scratch" and 3 or 1
  local v = UI.segmented(ctx, "view", {
    inbox > 0 and ("Inbox  " .. inbox) or "Inbox",
    archived > 0 and ("Archive  " .. archived) or "Archive",
    "Scratchpad" }, current, ImGui.GetContentRegionAvail(ctx),
    { "Thoughts you've captured, newest first.", "Thoughts you've archived.",
      "One freeform page of text." })
  if v then
    queue(function()
      settings.view = VIEWS[v]
      save_settings()
      select(nil)
      if settings.view == "inbox" then focus_capture = true end
    end)
  end
  ImGui.Dummy(ctx, 0, 2)
end

local function draw_footer(list)
  local now = r.time_precise()
  if status and now > status["until"] then status = nil end
  local label = "Export"
  local w = ImGui.CalcTextSize(ctx, label) + 24
  local fh = ImGui.GetFrameHeight(ctx)
  local x, y = ImGui.GetCursorScreenPos(ctx)
  local avail = ImGui.GetContentRegionAvail(ctx)
  local _, lh = UI.text_size(ctx, "Ag", "regular", UI.size.small)
  local dl = ImGui.GetWindowDrawList(ctx)
  if status then
    UI.draw_text(ctx, dl, "regular", UI.size.small, x, y + (fh - lh) / 2,
      status.error and T.error or T.ok, status.text, x + avail - w - 12)
    if status.file and r.CF_LocateInExplorer then
      ImGui.InvisibleButton(ctx, "##status", math.max(1, avail - w - 12), fh)
      UI.tip(ctx, "Show the file.")
      if ImGui.IsItemClicked(ctx) then r.CF_LocateInExplorer(status.file) end
      ImGui.SameLine(ctx)
    end
  elseif list then
    local text = (#list == 1 and "1 thought" or (#list .. " thoughts"))
    UI.draw_text(ctx, dl, "regular", UI.size.small, x, y + (fh - lh) / 2, T.text_faint, text)
  end
  ImGui.SetCursorScreenPos(ctx, x + avail - w, y)
  if UI.button(ctx, label, w, 0, "ghost") then ImGui.OpenPopup(ctx, "##export") end
  UI.tip(ctx, "Save notes as a Markdown file.")
  if ImGui.BeginPopup(ctx, "##export") then
    local sel = selected and N.find(nb, selected)
    if sel and ImGui.MenuItem(ctx, "Selected thought") then
      queue(flush_then(function() export("Thought", { thoughts = { sel } }) end))
    end
    if list and ImGui.MenuItem(ctx, ("This list (%d)"):format(#list), nil, false, #list > 0) then
      local what = settings.view == "archive" and "Archive" or "Inbox"
      queue(flush_then(function() export(what, { thoughts = list }) end))
    end
    if ImGui.MenuItem(ctx, "Scratchpad", nil, false, N.trim(nb.scratch) ~= "") then
      queue(flush_then(function() export("Scratchpad", { scratch = nb.scratch }) end))
    end
    if ImGui.MenuItem(ctx, "Everything") then
      queue(flush_then(function()
        export("Everything", { thoughts = N.view(nb, false), archived = N.view(nb, true),
          scratch = nb.scratch })
      end))
    end
    ImGui.EndPopup(ctx)
  end
end

--- Picks up a project tab change, or notes changed outside this window
--- (project reverted or reloaded, another copy of the script).
local function poll(now)
  if dirty_at and now - dirty_at > 0.35 and not ImGui.IsAnyItemActive(ctx) then save() end
  if dirty_at and now - dirty_at > 2 then save() end   -- long typing: save anyway
  if now - last_poll < 0.5 then return end
  last_poll = now
  local current = r.EnumProjects(-1)
  if current ~= proj then
    if dirty_at then save() end
    proj = current
    if settings.scope == "project" then select(nil); filter_cat = ""; load() end
    return
  end
  if not dirty_at and not ImGui.IsAnyItemActive(ctx) and read_store() ~= stored then
    load()
    if selected and not N.find(nb, selected) then select(nil) end
  end
end

local function loop()
  poll(r.time_precise())

  UI.push_theme(ctx)
  local visible, open, clicked = UI.begin_window(ctx, {
    title = title, tips = true,
    update_monitor = update_monitor, w = 400, h = 560, min_w = 320, min_h = 300,
    flags = settings.pinned and TOPMOST or 0,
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
    local list
    if settings.view == "scratch" then
      local _, avail_h = ImGui.GetContentRegionAvail(ctx)
      draw_scratch(math.max(60, avail_h - fh - sy))
    else
      if settings.view == "inbox" then draw_capture() end
      draw_filters()
      list = N.view(nb, settings.view == "archive", search, filter_cat)
      local _, avail_h = ImGui.GetContentRegionAvail(ctx)
      draw_list(list, math.max(60, avail_h - fh - sy))
    end
    draw_footer(list)
    UI.end_window(ctx)
  end
  UI.pop_theme(ctx)

  local changes = queued
  queued = {}
  for _, fn in ipairs(changes) do fn() end

  if open then
    r.defer(loop)
  elseif dirty_at then
    save()
  end
end

r.defer(loop)
