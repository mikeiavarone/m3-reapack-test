-- M3 Script Window Themes: build and try alternative looks for the M3 script windows (Beta).
-- It styles only the M3 Workflow windows, not REAPER's own theme.
--
-- Pick a theme on the left to preview it in this window only; Edit changes its
-- colors, sizes, rounding and font. "Use for all M3 windows" makes it the look
-- of every M3 window on this computer (open windows switch within a second).
-- Built-in themes live in _Lib/M3_Themes.lua; your own are saved in ExtState
-- M3_UI/custom_themes. The theme engine is in _Lib/M3_UI.lua.
local directory = debug.getinfo(1, "S").source:sub(2):match("^(.*[/\\])")
local lib = directory .. "../_Lib/"
local title = "M3 Script Window Themes"

local ui_ok, UI = pcall(dofile, lib .. "M3_UI.lua")
local themes_ok, BUILTIN = pcall(dofile, lib .. "M3_Themes.lua")

----------------------------------------------------------------------
-- 1. Pure part (tests: _Tests/M3_Hub_Script Window Themes Tests.lua)
----------------------------------------------------------------------
local M = { UI = ui_ok and UI or nil, BUILTIN = themes_ok and BUILTIN or {} }
M.CUSTOM_KEY = "custom_themes"

--- Saved custom themes: serialized themes joined by "|". Bad entries are skipped.
function M.parse_customs(raw)
  local list = {}
  for part in ((raw or "") .. "|"):gmatch("([^|]*)|") do
    local theme = UI.parse_theme(part)
    if theme and theme.name ~= "" then
      theme.id = "custom:" .. theme.name
      list[#list + 1] = theme
    end
  end
  return list
end

function M.serialize_customs(list)
  local parts = {}
  for i, theme in ipairs(list) do parts[i] = UI.serialize_theme(theme) end
  return table.concat(parts, "|")
end

--- The left-hand list: M3 Default, the built-ins, then the custom themes.
--- Each entry: { theme, builtin = bool, custom = index in customs or nil }.
function M.entries(builtins, customs)
  local out = { { theme = UI.DEFAULT_THEME, builtin = true } }
  for _, theme in ipairs(builtins or {}) do out[#out + 1] = { theme = theme, builtin = true } end
  for i, theme in ipairs(customs or {}) do out[#out + 1] = { theme = theme, builtin = false, custom = i } end
  return out
end

--- Which entry is the suite theme: raw is ExtState M3_UI/theme ("" = M3 Default).
--- nil when the suite theme isn't in the list (for example unsaved edits).
function M.in_use(entries, raw)
  if not raw or raw == "" then return 1 end
  for i, e in ipairs(entries) do
    if UI.serialize_theme(e.theme) == raw then return i end
  end
  return nil
end

--- Why a name can't be used, or nil. except: the entry being renamed.
function M.name_problem(name, entries, except)
  local clean = UI.clean_theme_name(name)
  if clean == "" then return "Give the theme a name." end
  for i, e in ipairs(entries) do
    if i ~= except and e.theme.name:lower() == clean:lower() then
      return ('There is already a theme called "%s".'):format(e.theme.name)
    end
  end
end

--- "Name copy", "Name copy 2", ... (the first not taken).
function M.copy_name(base, entries)
  base = UI.clean_theme_name(base):gsub(" %(edited%)$", "")
  local name, n = base .. " copy", 1
  while M.name_problem(name, entries) do
    n = n + 1
    name = ("%s copy %d"):format(base, n)
  end
  return name
end

--- An id for Copy as Lua: "Warm Night 2" -> "warm_night_2".
function M.slug(name)
  local s = UI.clean_theme_name(name):lower():gsub("[^%w]+", "_"):gsub("^_+", ""):gsub("_+$", "")
  return s ~= "" and s or "custom"
end

--- Shape controls in the editor: { var, label, min, max, two_values }.
M.SHAPE = {
  { "FrameRounding", "Control rounding", 0, 16 },
  { "ChildRounding", "Panel rounding", 0, 20 },
  { "WindowRounding", "Window rounding", 0, 20 },
  { "PopupRounding", "Popup rounding", 0, 20 },
  { "GrabRounding", "Slider handle rounding", 0, 16 },
  { "GrabMinSize", "Slider handle size", 6, 24 },
  { "ScrollbarSize", "Scrollbar width", 4, 16 },
  { "FramePadding", "Control padding", 0, 20, true },
  { "ItemSpacing", "Space between items", 0, 20, true },
  { "WindowPadding", "Window padding", 0, 24, true },
}

if ... == "test" then return M end

----------------------------------------------------------------------
-- 2. Window
----------------------------------------------------------------------
local r = reaper
if not ui_ok or not themes_ok then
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
local preview_ok, Preview = pcall(dofile, lib .. "M3_UI Preview.lua")

-- This window shows the theme being previewed, not the suite theme.
UI.follow_suite_theme = false
local ctx = ImGui.CreateContext(title)
UI.attach(ctx, ImGui)
local T = UI.tokens
local update_monitor = UI.update_monitor(debug.getinfo(1, "S").source:sub(2))
local preview = preview_ok and Preview.new(UI, ImGui) or nil

local S = {
  customs = M.parse_customs(r.GetExtState(UI.THEME_SECTION, M.CUSTOM_KEY)),
  sel = 1, work = nil, dirty = false, view = 1, message = nil,
  name = "", name_error = nil, popup = nil, pending = nil,
}
S.entries = M.entries(BUILTIN, S.customs)

local function suite_raw() return r.GetExtState(UI.THEME_SECTION, UI.THEME_KEY) end
local function save_customs()
  r.SetExtState(UI.THEME_SECTION, M.CUSTOM_KEY, M.serialize_customs(S.customs), true)
  S.entries = M.entries(BUILTIN, S.customs)
end
local function apply() UI.set_theme(S.work) end
local function load_entry(i)
  S.sel = math.max(1, math.min(i, #S.entries))
  S.work = UI.copy_theme(S.entries[S.sel].theme)
  S.dirty = false
  apply()
end
local function changed() S.dirty = true; apply() end

-- Start on the theme every window uses.
load_entry(M.in_use(S.entries, suite_raw()) or 1)

local actions = {}
function actions.select(i)
  if i == S.sel then return end
  if S.dirty then S.pending, S.popup = i, "discard" else load_entry(i) end
end
function actions.use_for_all()
  UI.set_suite_theme(S.work)
  S.message = ('Every M3 window now uses "%s".'):format(S.work.name)
end
function actions.use_default()
  UI.set_suite_theme(nil)
  S.message = "Every M3 window is back to M3 Default."
end
function actions.save()
  local e = S.entries[S.sel]
  if e.builtin then actions.open_name("save_as") return end
  local was_in_use = M.in_use(S.entries, suite_raw()) == S.sel
  S.work.id = "custom:" .. S.work.name
  S.customs[e.custom] = UI.copy_theme(S.work)
  save_customs()
  if was_in_use then UI.set_suite_theme(S.work) end
  S.dirty = false
  S.message = ('Saved "%s".'):format(S.work.name)
end
function actions.open_name(kind)
  S.popup = kind
  S.name = kind == "rename" and S.work.name or M.copy_name(S.work.name, S.entries)
  S.name_error = nil
end
-- Save As and Rename. Returns true when done.
function actions.confirm_name(name)
  local kind = S.popup
  local except = kind == "rename" and S.sel or nil
  S.name_error = M.name_problem(name, S.entries, except)
  if S.name_error then return false end
  local clean = UI.clean_theme_name(name)
  if kind == "save_as" then
    local theme = UI.copy_theme(S.work)
    theme.name, theme.id = clean, "custom:" .. clean
    S.customs[#S.customs + 1] = theme
    save_customs()
    load_entry(#S.entries)
    S.message = ('Saved "%s" to My themes.'):format(clean)
  else
    local e = S.entries[S.sel]
    local was_in_use = M.in_use(S.entries, suite_raw()) == S.sel
    S.customs[e.custom].name, S.customs[e.custom].id = clean, "custom:" .. clean
    S.work.name = clean
    save_customs()
    if was_in_use then UI.set_suite_theme(S.customs[e.custom]) end
    S.message = ('Renamed to "%s".'):format(clean)
  end
  S.popup = nil
  return true
end
function actions.delete()
  local e = S.entries[S.sel]
  if e.builtin then return end
  local was_in_use = M.in_use(S.entries, suite_raw()) == S.sel
  table.remove(S.customs, e.custom)
  save_customs()
  if was_in_use then UI.set_suite_theme(nil) end
  S.message = ('Deleted "%s".'):format(e.theme.name)
    .. (was_in_use and " Every M3 window is back to M3 Default." or "")
  load_entry(1)
end
function actions.copy_lua()
  ImGui.SetClipboardText(ctx, UI.theme_lua(S.work, M.slug(S.work.name)))
  S.message = "Copied. Paste it into the list in _Lib/M3_Themes.lua to make it a built-in theme."
end

-- Test hook for Bridge runs: gives a harness the state and the actions.
if rawget(_G, "M3_THEMES_HOOK") then M3_THEMES_HOOK(S, actions, UI) end

----------------------------------------------------------------------
-- Drawing
----------------------------------------------------------------------
local function draw_list()
  local in_use = M.in_use(S.entries, suite_raw())
  local function row(i)
    local e = S.entries[i]
    local name = e.theme.name .. ((i == S.sel and S.dirty) and " (edited)" or "")
    if UI.list_row(ctx, "##theme" .. i, { text = name, selected = i == S.sel,
        tag = i == in_use and "In use" or nil, tag_col = T.ok }) then
      actions.select(i)
    end
  end
  UI.section(ctx, "Built-in")
  for i, e in ipairs(S.entries) do if e.builtin then row(i) end end
  UI.section(ctx, "My themes")
  if #S.customs == 0 then UI.text_faint(ctx, "Save As keeps your own here.") end
  for i, e in ipairs(S.entries) do if not e.builtin then row(i) end end
  ImGui.Dummy(ctx, 0, 6)
  if not in_use then
    UI.text_dim(ctx, "In use: a theme with unsaved edits.")
  end
  if UI.footer_link(ctx, "Back to M3 Default for all windows") then actions.use_default() end
end

local function color_edit(key, label, value, auto)
  local flags = ImGui.ColorEditFlags_NoInputs | ImGui.ColorEditFlags_AlphaBar
    | ImGui.ColorEditFlags_AlphaPreviewHalf
  local c, v = ImGui.ColorEdit4(ctx, "##c_" .. key, value, flags)
  ImGui.SameLine(ctx)
  ImGui.Text(ctx, label)
  if auto ~= nil then
    ImGui.SameLine(ctx)
    if auto then UI.text_faint(ctx, "(auto)")
    elseif UI.button(ctx, "Auto##a_" .. key, nil, nil, "ghost") then
      S.work.colors[key] = nil
      changed()
    end
  end
  if c then
    S.work.colors[key] = UI.color_string(v)
    changed()
  end
end

local function draw_edit()
  UI.section(ctx, "Font")
  local f = UI.segmented(ctx, "##font", { "Inter", "System" }, S.work.font == "system" and 2 or 1, nil,
    { "Inter, the M3 font", "Your computer's interface font (San Francisco on a Mac)" })
  if f then S.work.font = f == 2 and "system" or "inter"; changed() end

  local group
  if ImGui.BeginTable(ctx, "##colors", 2) then
    for _, b in ipairs(UI.THEME_BASE_COLORS) do
      if b[3] ~= group then
        group = b[3]
        ImGui.TableNextRow(ctx)
        ImGui.TableNextColumn(ctx)
        UI.section(ctx, group)
        ImGui.TableNextRow(ctx)
      end
      ImGui.TableNextColumn(ctx)
      color_edit(b[1], b[2], T[b[1]])
    end
    ImGui.EndTable(ctx)
  end

  ImGui.Dummy(ctx, 0, 4)
  if ImGui.CollapsingHeader(ctx, "Fine-tuning colors") then
    UI.text_faint(ctx, "Worked out from the colors above unless you set them.")
    if ImGui.BeginTable(ctx, "##derived", 2) then
      for _, d in ipairs(UI.THEME_DERIVED_COLORS) do
        ImGui.TableNextColumn(ctx)
        color_edit(d[1], d[2], T[d[1]], S.work.colors[d[1]] == nil)
      end
      ImGui.EndTable(ctx)
    end
  end

  UI.section(ctx, "Sizes")
  for _, s in ipairs(UI.THEME_SIZES) do
    local c, v = UI.slider_int(ctx, s[2] .. "##s_" .. s[1], UI.size[s[1]], s[3], s[4])
    if c then S.work.sizes[s[1]] = v; changed() end
  end

  UI.section(ctx, "Shape")
  local def = UI.DEFAULT_THEME.vars
  for _, s in ipairs(M.SHAPE) do
    local cur = S.work.vars[s[1]] or def[s[1]]
    if s[5] then
      local c1, x = UI.slider_int(ctx, s[2] .. " (across)##vx_" .. s[1], math.floor(cur[1]), s[3], s[4])
      local c2, y = UI.slider_int(ctx, s[2] .. " (down)##vy_" .. s[1], math.floor(cur[2]), s[3], s[4])
      if c1 or c2 then
        S.work.vars[s[1]] = { c1 and x or cur[1], c2 and y or cur[2] }
        changed()
      end
    else
      local c, v = UI.slider_int(ctx, s[2] .. "##v_" .. s[1], math.floor(cur), s[3], s[4])
      if c then S.work.vars[s[1]] = v; changed() end
    end
  end
  for _, b in ipairs({ { "FrameBorderSize", "Borders on controls" }, { "ChildBorderSize", "Borders on panels" } }) do
    local on = (S.work.vars[b[1]] or def[b[1]]) > 0
    local c, v = UI.checkbox(ctx, b[2] .. "##b_" .. b[1], on)
    if c then S.work.vars[b[1]] = v and 1 or 0; changed() end
  end
end

local function draw_toolbar()
  local e = S.entries[S.sel]
  UI.push_font(ctx, "bold", UI.size.font + 3)
  ImGui.Text(ctx, S.work.name .. (S.dirty and " (edited)" or ""))
  UI.pop_font(ctx)
  ImGui.SameLine(ctx)
  UI.text_faint(ctx, e.builtin and "built-in" or "my theme")

  local v = UI.segmented(ctx, "##view", { "Preview", "Edit" }, S.view)
  if v then S.view = v end
  ImGui.SameLine(ctx, nil, 16)
  if UI.button(ctx, "Use for all M3 windows", nil, nil, "primary") then actions.use_for_all() end
  UI.tip(ctx, "Every M3 window on this computer switches to this look.")
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Save") then actions.save() end
  UI.tip(ctx, e.builtin and "Built-in themes can't change: saves a copy in My themes." or "Save your changes.")
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Save As…") then actions.open_name("save_as") end
  if not e.builtin then
    ImGui.SameLine(ctx)
    if UI.button(ctx, "Rename…") then actions.open_name("rename") end
    ImGui.SameLine(ctx)
    if UI.button(ctx, "Delete", nil, nil, "danger") then S.popup = "delete" end
  end
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Copy as Lua", nil, nil, "ghost") then actions.copy_lua() end
  UI.tip(ctx, "Copies this theme as code, to add it to the built-in themes.")
  if S.message then UI.text_status(ctx, S.message, "ok") end
end

local function draw_popups()
  if S.popup == "save_as" or S.popup == "rename" then
    local id = S.popup == "rename" and "Rename theme" or "Save theme as"
    if not ImGui.IsPopupOpen(ctx, id) then ImGui.OpenPopup(ctx, id) end
    if ImGui.BeginPopupModal(ctx, id, nil, ImGui.WindowFlags_AlwaysAutoResize) then
      ImGui.Text(ctx, "Name")
      if ImGui.IsWindowAppearing(ctx) then ImGui.SetKeyboardFocusHere(ctx) end
      ImGui.SetNextItemWidth(ctx, 280)
      local enter
      _, S.name = ImGui.InputText(ctx, "##name", S.name)
      enter = ImGui.IsItemDeactivatedAfterEdit(ctx) and ImGui.IsKeyPressed(ctx, ImGui.Key_Enter)
      if S.name_error then UI.text_status(ctx, S.name_error, "error") end
      if UI.button(ctx, "Save", 120, nil, "primary") or enter then
        if actions.confirm_name(S.name) then ImGui.CloseCurrentPopup(ctx) end
      end
      ImGui.SameLine(ctx)
      if UI.button(ctx, "Cancel", 120) then S.popup = nil; ImGui.CloseCurrentPopup(ctx) end
      ImGui.EndPopup(ctx)
    else
      S.popup = nil
    end
  elseif S.popup == "delete" or S.popup == "discard" then
    local id = S.popup == "delete" and "Delete theme?" or "Discard changes?"
    if not ImGui.IsPopupOpen(ctx, id) then ImGui.OpenPopup(ctx, id) end
    if ImGui.BeginPopupModal(ctx, id, nil, ImGui.WindowFlags_AlwaysAutoResize) then
      if S.popup == "delete" then
        ImGui.Text(ctx, ('Delete "%s"? This can\'t be undone.'):format(S.work.name))
        if UI.button(ctx, "Delete", 120, nil, "danger") then
          S.popup = nil; actions.delete(); ImGui.CloseCurrentPopup(ctx)
        end
      else
        ImGui.Text(ctx, ('"%s" has changes that aren\'t saved.'):format(S.work.name))
        if UI.button(ctx, "Discard", 120, nil, "danger") then
          S.popup = nil; load_entry(S.pending); ImGui.CloseCurrentPopup(ctx)
        end
      end
      ImGui.SameLine(ctx)
      if UI.button(ctx, "Cancel", 120) then S.popup = nil; ImGui.CloseCurrentPopup(ctx) end
      ImGui.EndPopup(ctx)
    else
      S.popup = nil
    end
  end
end

local function draw()
  if UI.begin_panel(ctx, "##list", 220, 0) then
    draw_list()
    UI.end_panel(ctx)
  end
  ImGui.SameLine(ctx)
  if ImGui.BeginChild(ctx, "##main", 0, 0) then
    draw_toolbar()
    UI.divider(ctx)
    if ImGui.BeginChild(ctx, "##content", 0, 0) then
      if S.view == 2 then draw_edit()
      elseif preview then preview.draw(ctx)
      else UI.text_status(ctx, "The preview needs _Lib/M3_UI Preview.lua.", "error") end
      ImGui.EndChild(ctx)
    end
    ImGui.EndChild(ctx)
  end
  draw_popups()
end

local function loop()
  UI.push_theme(ctx)
  local visible, open = UI.begin_window(ctx, {
    title = "Script Window Themes", context = S.work.name, update_monitor = update_monitor,
    w = 980, h = 760, min_w = 720, min_h = 480,
  })
  if visible then
    draw()
    UI.end_window(ctx)
  end
  UI.pop_theme(ctx)
  if open then r.defer(loop) end
end

r.defer(loop)
