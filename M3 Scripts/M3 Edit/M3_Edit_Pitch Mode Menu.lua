-- A small window to set the pitch algorithm, its options, and "Preserve pitch" on the
-- selected items: algorithms on the left, the chosen one's options on the right.
-- It follows the item selection while open. Run it again or press Esc to close it.
local M = {}

local PRESERVE, DEFAULT = "preserve", -1
M.PRESERVE = PRESERVE

-- The take's I_PITCHMODE value: -1 for project default, otherwise mode in the high 16 bits.
function M.encode(mode, submode)
  if mode < 0 then return DEFAULT end
  return (mode << 16) | (submode or 0)
end

function M.decode(value)
  value = math.floor(value or DEFAULT)
  if value < 0 then return DEFAULT, 0 end
  return value >> 16, value & 0xFFFF
end

-- Rrreeeaaa's first option ends with a hint meant for REAPER's own dialog.
function M.clean(name)
  return (tostring(name):gsub("%s*Click for more info%.%.%.$", ""))
end

-- The algorithms in this REAPER, skipping hidden ones (empty names).
function M.modes(api)
  local list, mode = {}, 0
  while true do
    local ok, name = api.EnumPitchShiftModes(mode)
    if not ok then break end
    if name and name ~= "" then list[#list + 1] = { mode = mode, name = name } end
    mode = mode + 1
  end
  return list
end

-- Every option of one algorithm. Some have thousands (every combination of a few settings).
function M.options(api, mode)
  local list = {}
  if mode < 0 then return list end
  while true do
    local name = api.EnumPitchShiftSubModes(mode, #list)
    if not name then break end
    list[#list + 1] = { submode = #list, name = M.clean(name) }
  end
  return list
end

-- Options whose name has every word of the search, ignoring case.
function M.filter(options, text)
  local words = {}
  for word in tostring(text or ""):lower():gmatch("%S+") do words[#words + 1] = word end
  if #words == 0 then return options end
  local found = {}
  for _, option in ipairs(options) do
    local name, ok = option.name:lower(), true
    for _, word in ipairs(words) do
      if not name:find(word, 1, true) then ok = false break end
    end
    if ok then found[#found + 1] = option end
  end
  return found
end

-- Active takes of the selected items, without empty items and MIDI.
function M.selected_takes(api)
  local takes = {}
  for index = 0, api.CountSelectedMediaItems(0) - 1 do
    local take = api.GetActiveTake(api.GetSelectedMediaItem(0, index))
    if take and not api.TakeIsMIDI(take) then takes[#takes + 1] = take end
  end
  return takes
end

-- What the first take uses, and whether the others differ from it.
function M.state(api, takes)
  local value = api.GetMediaItemTakeInfo_Value(takes[1], "I_PITCHMODE")
  local preserve = api.GetMediaItemTakeInfo_Value(takes[1], "B_PPITCH")
  local mixed = false
  for index = 2, #takes do
    if api.GetMediaItemTakeInfo_Value(takes[index], "I_PITCHMODE") ~= value
      or api.GetMediaItemTakeInfo_Value(takes[index], "B_PPITCH") ~= preserve then
      mixed = true
      break
    end
  end
  return value, preserve ~= 0, mixed
end

-- Applies a choice to the takes and returns the undo name, or nil if there's nothing to do.
--   PRESERVE: toggles "Preserve pitch"; the first take decides on or off.
--   { value = n, name = s }: sets this exact I_PITCHMODE value.
--   { mode = n, name = s }: picks an algorithm; a take already on it keeps its option.
function M.apply(api, takes, choice)
  if not choice or #takes == 0 then return nil end
  if choice == PRESERVE then
    local on = api.GetMediaItemTakeInfo_Value(takes[1], "B_PPITCH") == 0
    for _, take in ipairs(takes) do api.SetMediaItemTakeInfo_Value(take, "B_PPITCH", on and 1 or 0) end
    return "Preserve pitch: " .. (on and "on" or "off")
  end
  for _, take in ipairs(takes) do
    local value = choice.value
    if not value then
      local mode = M.decode(api.GetMediaItemTakeInfo_Value(take, "I_PITCHMODE"))
      value = mode ~= choice.mode and M.encode(choice.mode, 0)
    end
    if value then api.SetMediaItemTakeInfo_Value(take, "I_PITCHMODE", value) end
  end
  return "Set pitch mode: " .. choice.name
end

if not reaper then return M end

----------------------------------------------------------------------
-- Window
----------------------------------------------------------------------
local api = reaper
local title = "M3 Pitch Mode"
if not api.ImGui_GetBuiltinPath then
  api.ShowMessageBox("Install ReaImGui 0.10 or newer from ReaPack to open " .. title .. ".", title, 0)
  return
end
package.path = api.ImGui_GetBuiltinPath() .. "/?.lua;" .. package.path
local loaded, ImGui = pcall(function() return require "imgui" "0.10" end)
if not loaded then
  api.ShowMessageBox("Update ReaImGui to version 0.10 or newer in ReaPack.", title, 0)
  return
end

local directory = debug.getinfo(1, "S").source:match("^@(.+[/\\])")
local lib_dir
-- In the repo this sits in "M3 Scripts In Development", beside "M3 Scripts".
for _, candidate in ipairs({ directory .. "../_Lib/", directory .. "../M3 Scripts/_Lib/" }) do
  local file = io.open(candidate .. "M3_UI.lua", "rb")
  if file then file:close(); lib_dir = candidate; break end
end
if not lib_dir then
  api.ShowMessageBox(title .. " can't find the shared _Lib folder. Reinstall M3 Workflow.", title, 0)
  return
end
local UI = dofile(lib_dir .. "M3_UI.lua")
local T = UI.tokens
local ctx = ImGui.CreateContext(title)
UI.attach(ctx, ImGui)

local modes = M.modes(api)
local option_cache = {}        -- mode -> every option
local search, list_key, shown = "", nil, {}
local scroll_to = true         -- bring the current option into view on the next draw
local last_take
local LEFT_W = 210

local function options_for(mode)
  option_cache[mode] = option_cache[mode] or M.options(api, mode)
  return option_cache[mode]
end

local function edit(takes, choice)
  api.Undo_BeginBlock()
  local undo_name = M.apply(api, takes, choice)
  api.UpdateArrange()
  api.Undo_EndBlock(undo_name or "Set pitch mode", -1)
end

local function mode_name(mode)
  for _, entry in ipairs(modes) do
    if entry.mode == mode then return entry.name end
  end
  return "Unknown algorithm"
end

local function algorithm_column(takes, mode)
  UI.section(ctx, "Algorithm")
  if UI.nav_item(ctx, "##default", "Project default", mode == DEFAULT) and mode ~= DEFAULT then
    edit(takes, { value = DEFAULT, name = "Project default" })
  end
  UI.tip(ctx, "Use the pitch mode set in File > Project Settings.")
  for _, entry in ipairs(modes) do
    if UI.nav_item(ctx, "##mode" .. entry.mode, entry.name, mode == entry.mode) and mode ~= entry.mode then
      edit(takes, { mode = entry.mode, name = entry.name })
      search, scroll_to = "", true
    end
  end
end

local function options_column(takes, mode, submode)
  if mode == DEFAULT then
    UI.section(ctx, "Options")
    UI.text_dim(ctx, "These items follow the project's pitch mode,")
    UI.text_dim(ctx, "set in File > Project Settings.")
    return
  end
  local all = options_for(mode)
  UI.section(ctx, "Options", #all > 0 and (#all .. " for " .. mode_name(mode)) or nil)
  if #all == 0 then
    UI.text_dim(ctx, "This algorithm has no options.")
    return
  end
  if #all > 12 then
    ImGui.SetNextItemWidth(ctx, -1)
    local changed, text = ImGui.InputTextWithHint(ctx, "##search", "Search options", search)
    UI.tip(ctx, "Type words from an option's name, in any order.")
    if changed then search, scroll_to = text, true end
  end
  local key = mode .. "\0" .. search
  if key ~= list_key then list_key, shown = key, M.filter(all, search) end
  if #shown == 0 then
    UI.text_dim(ctx, "No options match.")
    return
  end
  if ImGui.BeginChild(ctx, "##options_list", 0, 0) then
    local row_h = UI.size.row_h
    if scroll_to then
      local target = 0
      for index, option in ipairs(shown) do
        if option.submode == submode then
          target = math.max(0, (index - 1) * row_h - ImGui.GetWindowHeight(ctx) / 3)
          break
        end
      end
      ImGui.SetScrollY(ctx, target)
      scroll_to = false
    end
    UI.virtual_list(ctx, #shown, row_h, function(index)
      local option = shown[index]
      local current = option.submode == submode
      if UI.list_row(ctx, "##option" .. option.submode, { text = option.name, selected = current }) and not current then
        edit(takes, { value = M.encode(mode, option.submode), name = mode_name(mode) .. " / " .. option.name })
      end
    end)
    ImGui.EndChild(ctx)
  end
end

local function body()
  local takes = M.selected_takes(api)
  if takes[1] ~= last_take then last_take, scroll_to, search = takes[1], true, "" end
  if #takes == 0 then
    UI.empty_state(ctx, "No audio items selected", "Select one or more audio items to set their pitch mode.")
    return
  end
  local value, preserve, mixed = M.state(api, takes)
  local mode, submode = M.decode(value)

  if UI.checkbox(ctx, "Preserve pitch when changing rate", preserve) then edit(takes, PRESERVE) end
  UI.tip(ctx, "Keep the pitch the same when an item's playback rate changes.\nThe algorithm below does the stretching.")
  local note = #takes .. (#takes == 1 and " item" or " items") .. (mixed and ", settings differ (showing the first)" or "")
  ImGui.SameLine(ctx)
  local x = ImGui.GetCursorPosX(ctx)
  ImGui.SetCursorPosX(ctx, math.max(x, x + ImGui.GetContentRegionAvail(ctx) - ImGui.CalcTextSize(ctx, note)))
  ImGui.TextColored(ctx, mixed and T.warn or T.text_faint, note)

  local _, height = ImGui.GetContentRegionAvail(ctx)
  if UI.begin_panel(ctx, "##algorithms", LEFT_W, height) then
    algorithm_column(takes, mode)
    UI.end_panel(ctx)
  end
  ImGui.SameLine(ctx)
  if UI.begin_panel(ctx, "##options", 0, height) then
    options_column(takes, mode, submode)
    UI.end_panel(ctx)
  end
end

local function frame()
  UI.push_theme(ctx)
  UI.push_font(ctx, "regular", UI.size.font)
  local visible, open = UI.begin_window(ctx, {
    id = title, title = "Pitch Mode", w = 640, h = 460, min_w = 480, min_h = 300, tips = true,
  })
  if visible then
    body()
    UI.end_window(ctx)
  end
  UI.pop_font(ctx)
  UI.pop_theme(ctx)
  if open then api.defer(frame) end
end

if api.set_action_options then
  api.set_action_options(1 | 4)
  api.atexit(function() api.set_action_options(8) end)
end
api.defer(frame)
