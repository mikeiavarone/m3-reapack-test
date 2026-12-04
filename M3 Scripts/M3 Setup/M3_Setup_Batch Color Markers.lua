--[[
  M3_Batch Color Markers v2.3
  Batch change marker colors based on name content matching.
  ReaImGui GUI with live preview, color picker, and persistent settings.
  Regions are never touched.

  v2.3: the M3 Tools look (shared library _Lib/M3_UI.lua: our top bar, Inter
  font, aqua accent). Single/Presets is a switch at the top, presets are tabs
  ("+" adds one), the preview shows each marker's current -> new color.
  Esc or the X closes. v2.2 is in _Archive/.

  Two modes:
    Single  — one mode, one color (below).
    Presets — named lists of rules (mode + color), applied in one go as one
              undo step. The first rule that matches a marker colors it.
              Ships with "M3 Session": headers cayenne, demo fern,
              primary white, variation aqua, blank (spacers) black.
              Presets save as you edit them (ExtState M3_BatchColorMarkers/presets).

  Match modes:
    (blank)   — markers with empty/blank names (spacers)
    starts    — name starts with the given text
    ends      — name ends with the given text
    contains  — name contains the given text
    exact     — name is exactly the given text
    primary   — asset markers ending in _01 OR with no _NN suffix
    variation — asset markers ending in _02, _03, etc.
    headers   — names starting with a dash: --- NAME ---, ----- NAME -----, - NAME -
    demo      — names starting with _DEMO_ (any case), e.g. _DEMO_Skill 01

  The last four ignore the match text. "primary" and "variation" skip blanks,
  headers and demo markers. Headers and demo names follow
  M3_Markers Generator with Headers and Spacers.

  Colors:
    Workflow: header, primary, variation, spacer, demo
              (aliases: cayenne = header, aqua = variation, fern = demo)
    Named:    white, black, red, gold, yellow, green, blue, purple, pink,
              grey/gray, brown, orange
    Hex:      #0F80FF or 0F80FF
    RGB:      15;128;255

  Tests: "_Tests/M3_Setup_Batch Color Markers Tests.lua" (plain Lua 5.4). Run them
  after any change to this file. With the global M3_BATCH_COLOR_MARKERS_CORE
  set, the file returns its core (no reaper.* calls) and opens no window.

  Requires ReaImGui extension (install via ReaPack).
--]]

local M = {}

----------------------------------------------------------------------
-- 1. Core: pure Lua, no reaper.* calls (tested offline)
----------------------------------------------------------------------
M.COLOR_PRESETS = {
  -- Workflow shortcuts (M3 marker palette)
  primary   = {255, 255, 255}, -- #FFFFFF  white — primary asset markers
  spacer    = {0, 0, 0},       -- #000000  black — blank spacer markers
  header    = {129, 0, 12},    -- #81000C  cayenne — section headers (---)
  demo      = {64, 128, 2},    -- #408002  fern — demo markers (_DEMO_)
  variation = {15, 128, 255},  -- #0F80FF  aqua — variation markers (_02, _03)
  cayenne   = {129, 0, 12},
  fern      = {64, 128, 2},
  aqua      = {15, 128, 255},

  -- General named colors (REAPER palette values)
  white   = {255, 255, 255},   -- #FFFFFF
  black   = {0, 0, 0},         -- #000000
  red     = {129, 0, 12},      -- #81000C
  gold    = {254, 204, 102},   -- #FECC66
  yellow  = {255, 255, 102},   -- #FFFF66
  green   = {64, 128, 2},      -- #408002
  blue    = {15, 128, 255},    -- #0F80FF
  purple  = {129, 13, 128},    -- #810D80
  pink    = {252, 102, 255},   -- #FC66FF
  grey    = {179, 179, 179},   -- #B3B3B3
  gray    = {179, 179, 179},   -- #B3B3B3  alias for grey
  brown   = {128, 64, 3},      -- #804003
  orange  = {253, 128, 8},     -- #FD8008
}

-- The Mode dropdown, alphabetical.
M.MATCH_MODES = {
  "(blank)", "contains", "demo", "ends", "exact", "headers", "primary",
  "starts", "variation",
}

-- v2.0 saved the mode as its index in this (old) order; v2.1 saves its name.
local V2_MODE_ORDER = {
  "(blank)", "starts", "ends", "contains", "exact", "primary", "variation",
}

M.MATCH_MODE_LABELS = {
  ["(blank)"]   = "(blank) — empty marker names",
  ["starts"]    = "starts — name begins with text",
  ["ends"]      = "ends — name ends with text",
  ["contains"]  = "contains — name includes text",
  ["exact"]     = "exact — name matches exactly",
  ["primary"]   = "primary — assets _01 or no suffix",
  ["variation"] = "variation — assets _02, _03, etc.",
  ["headers"]   = "headers — names starting with -",
  ["demo"]      = "demo — names starting with _DEMO_",
}

local TEXT_MODES = { starts = true, ends = true, contains = true, exact = true }

function M.trim(s)
  return s:match("^%s*(.-)%s*$")
end

--- Does this mode use the match text?
function M.mode_needs_text(mode)
  return TEXT_MODES[mode] == true
end

--- Normalize mode string (handles "blank" alias for ExtState backward compat)
function M.normalize_mode(mode_str)
  mode_str = M.trim(mode_str):lower()
  if mode_str == "blank" then mode_str = "(blank)" end
  if mode_str == "header" then mode_str = "headers" end
  return mode_str
end

--- Index of a mode in MATCH_MODES from a saved value: a v2.0 index ("6",
--- in V2_MODE_ORDER) or a mode name ("headers"). nil if it's neither.
function M.mode_index(saved)
  local name
  local n = tonumber(saved)
  if n then
    name = V2_MODE_ORDER[math.floor(n)]
    if not name then return nil end
  else
    name = M.normalize_mode(saved)
  end
  for idx, m in ipairs(M.MATCH_MODES) do
    if m == name then return idx end
  end
  return nil
end

function M.is_blank(name)
  return name:match("^%s*$") ~= nil
end

--- A header from the Markers Generator: "--- NAME ---", "----- NAME -----",
--- "- NAME -". Any name whose first non-space character is a dash.
function M.is_header(name)
  return name:match("^%s*%-") ~= nil
end

--- A demo marker from the Markers Generator: "_DEMO_Skill 01" (any case).
function M.is_demo(name)
  return M.trim(name):sub(1, 6):lower() == "_demo_"
end

--- Whether a marker name matches the mode. `text` is only used by the text
--- modes; with case_insensitive, both sides are compared lowercased.
function M.name_matches(name, mode, text, case_insensitive)
  if mode == "(blank)" then return M.is_blank(name) end
  if mode == "headers" then return M.is_header(name) end
  if mode == "demo"    then return M.is_demo(name) end

  if mode == "primary" or mode == "variation" then
    if M.is_blank(name) or M.is_header(name) or M.is_demo(name) then return false end
    local suffix = M.trim(name):match("_(%d%d)$")
    if mode == "primary" then return suffix == nil or suffix == "01" end
    return suffix ~= nil and suffix ~= "01"
  end

  if not TEXT_MODES[mode] or text == "" then return false end
  local n, t = name, text
  if case_insensitive then n, t = n:lower(), t:lower() end
  if mode == "starts"   then return n:sub(1, #t) == t end
  if mode == "ends"     then return #n >= #t and n:sub(-#t) == t end
  if mode == "contains" then return n:find(t, 1, true) ~= nil end
  return n == t   -- exact
end

--- Markers from `markers` ({ number=, name=, ... }) that match, outside the
--- excluded number range. Returns the matching entries (same tables).
function M.filter(markers, mode, text, case_insensitive, excl_start, excl_end)
  local out = {}
  for _, m in ipairs(markers) do
    local excluded = excl_start and m.number >= excl_start and m.number <= excl_end
    if not excluded and M.name_matches(m.name, mode, text, case_insensitive) then
      out[#out + 1] = m
    end
  end
  return out
end

--- "header", "#0F80FF", "0F80FF" or "15;128;255" -> r, g, b (0-255), or nil.
function M.parse_color(str)
  str = M.trim(str)
  if str == "" then return nil end

  local preset = M.COLOR_PRESETS[str:lower()]
  if preset then return preset[1], preset[2], preset[3] end

  local hex = str:match("^#?(%x%x%x%x%x%x)$")
  if hex then
    return tonumber(hex:sub(1, 2), 16),
           tonumber(hex:sub(3, 4), 16),
           tonumber(hex:sub(5, 6), 16)
  end

  local r, g, b = str:match("^(%d+)%s*;%s*(%d+)%s*;%s*(%d+)$")
  if r then
    r, g, b = tonumber(r), tonumber(g), tonumber(b)
    if r <= 255 and g <= 255 and b <= 255 then return r, g, b end
  end

  return nil
end

--- "50-100", "50 – 100", "100-50" or "7" -> lo, hi. Blank -> nil, nil.
--- Anything else -> nil, nil, true (invalid).
function M.parse_exclude(str)
  str = M.trim(str)
  if str == "" then return nil, nil end

  local a, b = str:match("^(%d+)%s*%-%s*(%d+)$")
  if not a then a, b = str:match("^(%d+)%s*\u{2013}%s*(%d+)$") end  -- en dash
  if a then
    a, b = tonumber(a), tonumber(b)
    if a > b then a, b = b, a end
    return a, b
  end

  local n = str:match("^%d+$") and tonumber(str)
  if n then return n, n end

  return nil, nil, true
end

--- Pack RGB (0-255) into 0xRRGGBB for ImGui_ColorEdit3
function M.rgb_to_imgui(r, g, b)
  return math.floor(r) * 65536 + math.floor(g) * 256 + math.floor(b)
end

--- Unpack 0xRRGGBB from ImGui_ColorEdit3 to RGB (0-255)
function M.imgui_to_rgb(col)
  local r = math.floor(col / 65536) % 256
  local g = math.floor(col / 256) % 256
  local b = col % 256
  return r, g, b
end

--- Settings <-> ExtState string: match_text|mode|color_str|exclude|ci(0/1).
--- v2.0 saved the mode as an index; v2.1 saves its name. Both load.
--- A "|" inside a field can't round-trip, so it's dropped when saving.
function M.serialize_settings(s)
  local function clean(v) return (tostring(v):gsub("|", "")) end
  return table.concat({
    clean(s.match_text), clean(s.mode), clean(s.color_str),
    clean(s.exclude_str), s.case_insensitive and "1" or "0",
  }, "|")
end

--- Parses a saved string; nil if it isn't one.
function M.parse_settings(str)
  if not str or str == "" then return nil end
  local parts = {}
  for part in (str .. "|"):gmatch("(.-)|") do parts[#parts + 1] = part end
  if #parts < 5 then return nil end
  local idx = M.mode_index(parts[2]) or 1
  return {
    match_text       = parts[1],
    mode             = M.MATCH_MODES[idx],
    mode_index       = idx,
    color_str        = parts[3],
    exclude_str      = parts[4],
    case_insensitive = parts[5] == "1",
  }
end

----------------------------------------------------------------------
-- Presets: named lists of rules (mode + color), applied in one go
----------------------------------------------------------------------
-- A preset: { name=, case_insensitive=bool, exclude_str=, rules = { rule, ... } }
-- A rule:   { on=bool, mode=<MATCH_MODES entry>, text=<match text>, color=<color string> }
-- Rules are checked top to bottom and the first one that matches a marker
-- colors it. Markers no rule matches are left alone.

M.DEFAULT_PRESET_NAME = "M3 Session"
local DEFAULT_RULES = {
  { mode = "headers",   color = "header" },
  { mode = "demo",      color = "demo" },
  { mode = "primary",   color = "primary" },
  { mode = "variation", color = "variation" },
  { mode = "(blank)",   color = "spacer" },
}

function M.new_rule(mode, color, text)
  return { on = true, mode = mode or "contains", text = text or "", color = color or "white" }
end

--- The M3 Session preset: headers cayenne, demo fern, primary white,
--- variation aqua, blank (spacers) black.
function M.default_preset(name)
  local p = { name = name or M.DEFAULT_PRESET_NAME, case_insensitive = true,
              exclude_str = "", rules = {} }
  for i, r in ipairs(DEFAULT_RULES) do p.rules[i] = M.new_rule(r.mode, r.color) end
  return p
end

function M.default_presets()
  return { M.default_preset() }
end

function M.copy_preset(p, name)
  local c = { name = name or p.name, case_insensitive = p.case_insensitive,
              exclude_str = p.exclude_str, rules = {} }
  for i, r in ipairs(p.rules) do
    c.rules[i] = { on = r.on, mode = r.mode, text = r.text, color = r.color }
  end
  return c
end

function M.find_preset(presets, name)
  for i, p in ipairs(presets) do
    if p.name == name then return i end
  end
  return nil
end

--- `base`, or `base 2`, `base 3`, ... so that no other preset has the name.
--- `except` is the index of a preset to ignore (the one being renamed).
function M.unique_name(presets, base, except)
  base = M.trim(base)
  if base == "" then base = "Preset" end
  local function taken(n)
    for i, p in ipairs(presets) do
      if i ~= except and p.name == n then return true end
    end
    return false
  end
  if not taken(base) then return base end
  local k = 2
  while taken(base .. " " .. k) do k = k + 1 end
  return base .. " " .. k
end

--- Why a rule can't be used, or nil if it can.
function M.rule_problem(rule)
  if not M.MATCH_MODE_LABELS[rule.mode] then return "unknown mode" end
  if M.mode_needs_text(rule.mode) and M.trim(rule.text) == "" then return "needs match text" end
  if not M.parse_color(rule.color) then return "unknown color" end
  return nil
end

--- Which markers a preset colors, and with what. Rules that are off or have a
--- problem are skipped; the first rule that matches a marker wins.
--- Returns { { marker=, rule=<rule index>, r=, g=, b= }, ... }, and a note
--- when nothing can be applied at all (bad exclude range, no usable rule).
function M.resolve(markers, preset)
  local excl_s, excl_e, bad = M.parse_exclude(preset.exclude_str or "")
  if bad then return {}, "Exclude range isn't a number or a range like 50-100." end

  local usable = {}
  for i, rule in ipairs(preset.rules) do
    if rule.on and not M.rule_problem(rule) then
      local r, g, b = M.parse_color(rule.color)
      usable[#usable + 1] = { index = i, rule = rule, r = r, g = g, b = b }
    end
  end
  if #usable == 0 then
    return {}, "No rules to apply: add one, turn one on, or fix the ones marked in red."
  end

  local out = {}
  for _, m in ipairs(markers) do
    if not (excl_s and m.number >= excl_s and m.number <= excl_e) then
      for _, u in ipairs(usable) do
        if M.name_matches(m.name, u.rule.mode, u.rule.text, preset.case_insensitive) then
          out[#out + 1] = { marker = m, rule = u.index, r = u.r, g = u.g, b = u.b }
          break
        end
      end
    end
  end
  return out, nil
end

-- Presets <-> one ExtState string (single line, so it fits reaper-extstate.ini):
--   v1#<preset>#<preset>...   preset = name|ci|exclude|rule;rule;...
--   rule = on,mode,text,color
-- Every field is escaped, so names and match text can hold any character.
local ESCAPED = "[%%#|;,\r\n]"
local function esc(s)
  return (tostring(s):gsub(ESCAPED, function(c) return ("%%%02X"):format(c:byte()) end))
end
local function unesc(s)
  return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end
local function split(s, sep)
  local out = {}
  for part in (s .. sep):gmatch("(.-)" .. sep:gsub("%p", "%%%0")) do out[#out + 1] = part end
  return out
end

function M.serialize_presets(presets)
  local parts = { "v1" }
  for _, p in ipairs(presets) do
    local rules = {}
    for _, r in ipairs(p.rules) do
      rules[#rules + 1] = table.concat(
        { r.on and "1" or "0", esc(r.mode), esc(r.text), esc(r.color) }, ",")
    end
    parts[#parts + 1] = table.concat({
      esc(p.name), p.case_insensitive and "1" or "0", esc(p.exclude_str),
      table.concat(rules, ";"),
    }, "|")
  end
  return table.concat(parts, "#")
end

--- Parses a saved string; nil if it isn't one. Skips presets with a blank or
--- repeated name.
function M.parse_presets(str)
  if not str or str == "" then return nil end
  local parts = split(str, "#")
  if parts[1] ~= "v1" then return nil end
  local presets = {}
  for i = 2, #parts do
    local f = split(parts[i], "|")
    if #f >= 4 then
      local p = { name = unesc(f[1]), case_insensitive = f[2] == "1",
                  exclude_str = unesc(f[3]), rules = {} }
      if f[4] ~= "" then
        for _, rs in ipairs(split(f[4], ";")) do
          local rf = split(rs, ",")
          if #rf >= 4 then
            p.rules[#p.rules + 1] = {
              on = rf[1] == "1", mode = M.normalize_mode(unesc(rf[2])),
              text = unesc(rf[3]), color = unesc(rf[4]),
            }
          end
        end
      end
      if M.trim(p.name) ~= "" and not M.find_preset(presets, p.name) then
        presets[#presets + 1] = p
      end
    end
  end
  return presets
end

if rawget(_G, "M3_BATCH_COLOR_MARKERS_CORE") then return M end

----------------------------------------------------------------------
-- 2. REAPER: read and recolor markers
----------------------------------------------------------------------

--- Every marker (not region) in the active project, with its native color.
local function collect_markers()
  local list = {}
  local _, num_markers, num_regions = reaper.CountProjectMarkers(0)
  for i = 0, num_markers + num_regions - 1 do
    local retval, is_region, pos, rgnend, name, number, color = reaper.EnumProjectMarkers3(0, i)
    if retval and not is_region then
      list[#list + 1] = {
        enum_index = i, number = number, name = name,
        pos = pos, rgnend = rgnend, color = color,
      }
    end
  end
  return list
end

----------------------------------------------------------------------
-- 3. Window (ReaImGui + the shared M3 look, _Lib/M3_UI.lua)
----------------------------------------------------------------------
if not reaper.ImGui_GetBuiltinPath then
  reaper.ShowMessageBox(
    "M3_Batch Color Markers requires the ReaImGui extension (0.10 or newer).\n\n"
    .. "Install via ReaPack:\n"
    .. "  Extensions > ReaPack > Browse packages > search 'ReaImGui'\n\n"
    .. "Or visit: https://github.com/cfillion/reaimgui",
    "Missing ReaImGui", 0)
  return
end
package.path = reaper.ImGui_GetBuiltinPath() .. "/?.lua"
local ImGui = require "imgui" "0.10"

local SCRIPT_DIR = debug.getinfo(1, "S").source:match("@(.+[/\\])")
package.path = SCRIPT_DIR .. "../_Lib/?.lua;" .. SCRIPT_DIR .. "_Lib/?.lua;" .. package.path
local UI = require "M3_UI"

local WORKFLOW_PRESETS = {"header", "primary", "variation", "spacer", "demo"}
local GENERAL_ROW1    = {"red", "blue", "green", "black", "orange", "gold"}
local GENERAL_ROW2    = {"yellow", "purple", "pink", "grey", "brown"}

local EXT_SECTION = "M3_BatchColorMarkers"
local EXT_KEY     = "last_inputs"      -- Single settings
local EXT_PRESETS = "presets"          -- all presets (M.serialize_presets)
local EXT_PRESET  = "preset_selected"  -- name of the selected preset
local EXT_TAB     = "tab"              -- "Single" or "Presets"

local MODES = { "Single", "Presets" }

local ctx = nil

-- Single
local input_match_text       = ""
local input_mode_index       = 1
local input_color_str        = "blue"
local input_color_int        = nil -- packed ImGui color, initialized in main()
local input_exclude_str      = ""
local input_case_insensitive = true

local preview_matches = {}
local preview_total   = 0
local preview_dirty   = true
local preview_note    = nil   -- why the preview is empty, when it's not "no match"

-- Presets
local presets         = nil   -- list of presets, loaded in main()
local preset_sel      = 1
local preset_name_buf = ""
local preset_name_problem = nil
local preset_preview  = {}
local preset_total    = 0
local preset_note     = nil
local preset_dirty    = true
local delete_armed    = false

-- Both
local seen_project, seen_change_count = nil, nil
local current_tab   = "Single"
local last_result_msg      = ""
local last_result_is_error = false

----------------------------------------------------------------------
-- Settings
----------------------------------------------------------------------
local function current_settings()
  return {
    match_text = input_match_text, mode = M.MATCH_MODES[input_mode_index],
    color_str = input_color_str, exclude_str = input_exclude_str,
    case_insensitive = input_case_insensitive,
  }
end

local function save_last_inputs()
  reaper.SetExtState(EXT_SECTION, EXT_KEY, M.serialize_settings(current_settings()), true)
end

local function load_last_inputs()
  local s = M.parse_settings(reaper.GetExtState(EXT_SECTION, EXT_KEY))
  if not s then return end
  input_match_text       = s.match_text
  input_mode_index       = s.mode_index
  input_color_str        = s.color_str
  input_exclude_str      = s.exclude_str
  input_case_insensitive = s.case_insensitive
  local r, g, b = M.parse_color(input_color_str)
  if r then input_color_int = M.rgb_to_imgui(r, g, b) end
end

--- Presets save on every edit: there's no separate Save step.
local function save_presets()
  reaper.SetExtState(EXT_SECTION, EXT_PRESETS, M.serialize_presets(presets), true)
  reaper.SetExtState(EXT_SECTION, EXT_PRESET, presets[preset_sel].name, true)
  preset_dirty = true
end

local function select_preset(idx)
  preset_sel = idx
  preset_name_buf = presets[idx].name
  preset_name_problem = nil
  delete_armed = false
  preset_dirty = true
  reaper.SetExtState(EXT_SECTION, EXT_PRESET, presets[idx].name, true)
end

local function load_presets()
  presets = M.parse_presets(reaper.GetExtState(EXT_SECTION, EXT_PRESETS))
  if not presets or #presets == 0 then presets = M.default_presets() end
  select_preset(M.find_preset(presets, reaper.GetExtState(EXT_SECTION, EXT_PRESET)) or 1)
  local tab = reaper.GetExtState(EXT_SECTION, EXT_TAB)
  if tab == "Presets" or tab == "Single" then current_tab = tab end
end

----------------------------------------------------------------------
-- Single: match, preview, apply
----------------------------------------------------------------------

--- The markers the current settings select, plus the total marker count and,
--- when the settings can't select anything yet, a note saying why.
local function find_matches()
  local mode = M.MATCH_MODES[input_mode_index]
  local markers = collect_markers()
  if M.mode_needs_text(mode) and M.trim(input_match_text) == "" then
    return {}, #markers, "Type match text for '" .. mode .. "' mode."
  end
  local excl_s, excl_e, excl_bad = M.parse_exclude(input_exclude_str)
  if excl_bad then
    return {}, #markers, "Exclude range isn't a number or a range like 50-100."
  end
  return M.filter(markers, mode, input_match_text, input_case_insensitive, excl_s, excl_e),
         #markers, nil
end

--- Recolors `entries` ({ marker=, native= }) in one undo step, skipping the
--- ones already in their color. Returns changed, already.
local function recolor(entries, undo_label)
  local to_change = {}
  for _, e in ipairs(entries) do
    if e.marker.color ~= e.native then to_change[#to_change + 1] = e end
  end
  if #to_change > 0 then
    reaper.Undo_BeginBlock()
    for _, e in ipairs(to_change) do
      local m = e.marker
      reaper.SetProjectMarkerByIndex(0, m.enum_index, false, m.pos, m.rgnend, m.number, m.name, e.native)
    end
    reaper.Undo_EndBlock(undo_label:format(#to_change), -1)
    reaper.UpdateArrange()
  end
  return #to_change, #entries - #to_change
end

local function set_result(msg, is_error)
  last_result_msg, last_result_is_error = msg, is_error
end

local function apply_color_changes()
  local matches, total, note = find_matches()
  if note then return set_result(note, true) end
  if #matches == 0 then
    return set_result(string.format("No markers matched. Scanned %d markers.", total), true)
  end

  local r, g, b = M.imgui_to_rgb(input_color_int)
  local native = reaper.ColorToNative(r, g, b) | 0x1000000
  local hex = string.format("#%02X%02X%02X", r, g, b)
  local entries = {}
  for i, m in ipairs(matches) do entries[i] = { marker = m, native = native } end

  local changed, already = recolor(entries, "M3: Batch color %d markers -> " .. hex)
  local msg = string.format("Done! Changed %d marker(s) to %s", changed, hex)
  if already > 0 then msg = msg .. string.format(" (%d already were)", already) end
  set_result(msg, false)

  save_last_inputs()
  preview_dirty = true
end

----------------------------------------------------------------------
-- Presets: resolve, apply
----------------------------------------------------------------------
local function refresh_preset_preview()
  local markers = collect_markers()
  preset_preview, preset_note = M.resolve(markers, presets[preset_sel])
  preset_total = #markers
end

local function apply_preset()
  local p = presets[preset_sel]
  local resolved, note = M.resolve(collect_markers(), p)
  if note then return set_result(note, true) end
  if #resolved == 0 then return set_result("No markers matched any rule.", true) end

  local entries = {}
  for i, e in ipairs(resolved) do
    entries[i] = { marker = e.marker, native = reaper.ColorToNative(e.r, e.g, e.b) | 0x1000000 }
  end
  local label = ("M3: Apply color preset \"%s\" (%%d markers)"):format(p.name:gsub("%%", "%%%%"))
  local changed, already = recolor(entries, label)
  local msg = string.format("Done! \"%s\" colored %d marker(s)", p.name, changed)
  if already > 0 then msg = msg .. string.format(" (%d already were)", already) end
  set_result(msg, false)
  preset_dirty = true
  preview_dirty = true
end

--- Refresh both previews when the project changes under the window (markers
--- added, renamed or recolored, undo, another tab), not just on input.
local function check_project_changed()
  local proj = reaper.EnumProjects(-1)
  local count = reaper.GetProjectStateChangeCount(proj)
  if proj ~= seen_project or count ~= seen_change_count then
    seen_project, seen_change_count = proj, count
    preview_dirty = true
    preset_dirty = true
  end
end

----------------------------------------------------------------------
-- Drawing helpers
----------------------------------------------------------------------
local LABEL_W = 120   -- form labels' column (from the window's left)

local function rgba(r, g, b)
  return ((r * 65536 + g * 256 + b) * 256) | 0xFF
end

--- Native marker color -> ImGui 0xRRGGBBAA, or nil for REAPER's default color.
local function marker_swatch(native)
  if not native or native & 0x1000000 == 0 then return nil end
  local r, g, b = reaper.ColorFromNative(native & 0xFFFFFF)
  return rgba(r, g, b)
end

local function preset_rgba(name)
  local rgb = M.COLOR_PRESETS[name]
  return rgb and rgba(rgb[1], rgb[2], rgb[3]) or nil
end

--- A button with a small color swatch before its name.
local function color_chip(name)
  local x, y = ImGui.GetCursorScreenPos(ctx)
  local h = ImGui.GetFrameHeight(ctx)
  local clicked = ImGui.Button(ctx, "     " .. name)
  UI.draw_swatch(ImGui.GetWindowDrawList(ctx), x + 8, y + (h - 10) / 2, 10, preset_rgba(name))
  return clicked
end

local function draw_chip_row(names)
  for i, name in ipairs(names) do
    if i > 1 then ImGui.SameLine(ctx, nil, 4) end
    if color_chip(name) then
      input_color_str = name
      local rgb = M.COLOR_PRESETS[name]
      input_color_int = M.rgb_to_imgui(rgb[1], rgb[2], rgb[3])
    end
  end
end

--- Height the footer needs (Apply button, summary, result line).
local function footer_height()
  local h = 40 + 6 + 16 + 10
  if last_result_msg ~= "" then h = h + 22 end
  return h
end

--- The preview list: fills the space above the footer. rows(i) draws row i.
local function draw_preview_list(id, count, empty_title, empty_text, draw_row)
  local _, avail_h = ImGui.GetContentRegionAvail(ctx)
  local h = math.max(avail_h - footer_height(), 90)
  if UI.begin_panel(ctx, id, 0, h, { padding = false }) then
    if count == 0 then
      UI.empty_state(ctx, empty_title, empty_text)
    else
      UI.virtual_list(ctx, count, UI.size.row_h, draw_row)
    end
    UI.end_panel(ctx)
  end
end

--- The Apply button with its summary, and the result of the last apply.
local function draw_footer(label, enabled, summary, on_apply)
  ImGui.Dummy(ctx, 0, 4)
  if UI.primary_action(ctx, label, enabled, summary) then on_apply() end
  if last_result_msg ~= "" then
    UI.text_status(ctx, last_result_msg, last_result_is_error and "error" or "ok")
  end
end

local function display_name(m)
  return (m.name ~= "" and m.name) or "(blank)"
end

local function mode_combo(id, mode, width, long_labels)
  local changed_to = nil
  ImGui.SetNextItemWidth(ctx, width)
  local shown = M.MATCH_MODE_LABELS[mode] and (long_labels and M.MATCH_MODE_LABELS[mode] or mode)
    or (mode .. "?")
  if ImGui.BeginCombo(ctx, id, shown) then
    for _, m in ipairs(M.MATCH_MODES) do
      local is_selected = m == mode
      if ImGui.Selectable(ctx, M.MATCH_MODE_LABELS[m], is_selected) then changed_to = m end
      if is_selected then ImGui.SetItemDefaultFocus(ctx) end
    end
    ImGui.EndCombo(ctx)
  end
  return changed_to
end

----------------------------------------------------------------------
-- Single
----------------------------------------------------------------------
local function draw_single()
  local current_mode = M.MATCH_MODES[input_mode_index]

  UI.section(ctx, "Match")
  UI.label(ctx, "Mode", LABEL_W)
  local new_mode = mode_combo("##mode", current_mode, -1, true)
  if new_mode then
    for idx, m in ipairs(M.MATCH_MODES) do
      if m == new_mode then input_mode_index = idx end
    end
    current_mode = new_mode
    preview_dirty = true
  end

  -- Match text and case only apply to the text modes.
  local uses_text = M.mode_needs_text(current_mode)
  ImGui.BeginDisabled(ctx, not uses_text)
  UI.label(ctx, "Match text", LABEL_W)
  ImGui.SetNextItemWidth(ctx, -1)
  local changed_text, new_text = ImGui.InputTextWithHint(ctx, "##match_text",
    uses_text and "" or "(not used in this mode)", uses_text and input_match_text or "")
  if changed_text and uses_text then
    input_match_text = new_text
    preview_dirty = true
  end
  ImGui.SetCursorPosX(ctx, LABEL_W)
  local changed_case, case_sensitive = UI.checkbox(ctx, "Case-Sensitive", not input_case_insensitive)
  if changed_case then
    input_case_insensitive = not case_sensitive
    preview_dirty = true
  end
  ImGui.EndDisabled(ctx)

  UI.section(ctx, "Color")
  UI.label(ctx, "Color", LABEL_W)
  ImGui.SetNextItemWidth(ctx, 200)
  local changed_cstr, new_cstr = ImGui.InputText(ctx, "##color_str", input_color_str)
  if changed_cstr then
    input_color_str = new_cstr
    local r, g, b = M.parse_color(new_cstr)
    if r then input_color_int = M.rgb_to_imgui(r, g, b) end
  end
  ImGui.SameLine(ctx)
  local changed_picker, new_picker = ImGui.ColorEdit3(ctx, "##color_picker", input_color_int,
    ImGui.ColorEditFlags_NoInputs)
  if changed_picker then
    input_color_int = new_picker
    local r, g, b = M.imgui_to_rgb(new_picker)
    input_color_str = string.format("#%02X%02X%02X", r, g, b)
  end
  if M.trim(input_color_str) ~= "" and not M.parse_color(input_color_str) then
    ImGui.SameLine(ctx)
    ImGui.AlignTextToFramePadding(ctx)
    UI.text_status(ctx, "unknown color; using the swatch", "error")
  end

  UI.label(ctx, "Workflow", LABEL_W)
  draw_chip_row(WORKFLOW_PRESETS)
  UI.label(ctx, "Colors", LABEL_W)
  draw_chip_row(GENERAL_ROW1)
  ImGui.SetCursorPosX(ctx, LABEL_W)
  draw_chip_row(GENERAL_ROW2)

  UI.section(ctx, "Exclude")
  UI.label(ctx, "Exclude range", LABEL_W)
  ImGui.SetNextItemWidth(ctx, 150)
  local changed_excl, new_excl = ImGui.InputText(ctx, "##exclude", input_exclude_str)
  if changed_excl then
    input_exclude_str = new_excl
    preview_dirty = true
  end
  ImGui.SameLine(ctx)
  ImGui.AlignTextToFramePadding(ctx)
  UI.text_faint(ctx, "marker numbers, e.g. 50-100")

  if preview_dirty then
    preview_matches, preview_total, preview_note = find_matches()
    preview_dirty = false
  end

  UI.section(ctx, "Preview",
    string.format("%d of %d markers", #preview_matches, preview_total))
  local new_col = rgba(M.imgui_to_rgb(input_color_int or 0))
  draw_preview_list("##preview_list", #preview_matches,
    preview_total == 0 and "No markers in this project" or "No markers match",
    preview_note or "Change the mode or the match text to pick markers.",
    function(i)
      local m = preview_matches[i]
      UI.list_row(ctx, "##pv" .. i, {
        swatches = { marker_swatch(m.color), new_col }, swatch_count = 2, arrow = true,
        prefix = "#" .. m.number, prefix_w = 36, text = display_name(m),
      })
    end)

  local r, g, b = M.imgui_to_rgb(input_color_int or 0)
  draw_footer("Apply Color", #preview_matches > 0,
    UI.summary_line({
      string.format("%d marker%s", #preview_matches, #preview_matches == 1 and "" or "s"),
      string.format("#%02X%02X%02X", r, g, b),
    }),
    apply_color_changes)
end

----------------------------------------------------------------------
-- Presets
----------------------------------------------------------------------

--- One rule row: number, on, mode, match text, color, swatch, move, delete.
--- Returns "up", "down", "delete" or nil, and whether the rule changed.
local function draw_rule_row(i, rule, n)
  local action, changed = nil, false
  ImGui.PushID(ctx, "rule" .. i)

  ImGui.AlignTextToFramePadding(ctx)
  UI.text_faint(ctx, string.format("%d", i))
  ImGui.SameLine(ctx, 30)
  local c_on, v_on = UI.checkbox(ctx, "##on", rule.on)
  if c_on then rule.on, changed = v_on, true end

  ImGui.SameLine(ctx)
  local new_mode = mode_combo("##mode", rule.mode, 110, false)
  if new_mode then rule.mode, changed = new_mode, true end

  ImGui.SameLine(ctx)
  local uses_text = M.mode_needs_text(rule.mode)
  ImGui.BeginDisabled(ctx, not uses_text)
  ImGui.SetNextItemWidth(ctx, 130)
  local c_t, v_t = ImGui.InputTextWithHint(ctx, "##text",
    uses_text and "match text" or "(no text)", uses_text and rule.text or "")
  if c_t and uses_text then rule.text, changed = v_t, true end
  ImGui.EndDisabled(ctx)

  ImGui.SameLine(ctx)
  ImGui.SetNextItemWidth(ctx, 90)
  local c_c, v_c = ImGui.InputText(ctx, "##color", rule.color)
  if c_c then rule.color, changed = v_c, true end

  ImGui.SameLine(ctx)
  local r, g, b = M.parse_color(rule.color)
  local c_p, v_p = ImGui.ColorEdit3(ctx, "##pick", r and M.rgb_to_imgui(r, g, b) or 0,
    ImGui.ColorEditFlags_NoInputs)
  if c_p then
    local pr, pg, pb = M.imgui_to_rgb(v_p)
    rule.color, changed = string.format("#%02X%02X%02X", pr, pg, pb), true
  end

  ImGui.SameLine(ctx, nil, 4)
  if UI.icon_button(ctx, "##up", "chevron_up", { disabled = i == 1, tip = "Move up" }) then
    action = "up"
  end
  ImGui.SameLine(ctx, nil, 0)
  if UI.icon_button(ctx, "##down", "chevron_down", { disabled = i == n, tip = "Move down" }) then
    action = "down"
  end
  ImGui.SameLine(ctx, nil, 0)
  if UI.icon_button(ctx, "##delete", "close", { tip = "Delete rule" }) then action = "delete" end

  local problem = M.rule_problem(rule)
  if problem and rule.on then
    ImGui.SameLine(ctx)
    ImGui.AlignTextToFramePadding(ctx)
    UI.text_status(ctx, problem, "error")
  end

  ImGui.PopID(ctx)
  return action, changed
end

local function draw_presets()
  local edited = false

  local names = {}
  for i, q in ipairs(presets) do names[i] = q.name end
  local ev = UI.preset_tabs(ctx, "presets", names, preset_sel)
  if ev and (ev.select or ev.context) then
    select_preset(ev.select or ev.context)
  elseif ev and ev.add then
    -- Starts from the M3 Session rules, which are the usual starting point.
    presets[#presets + 1] = M.default_preset(M.unique_name(presets, "New Preset"))
    select_preset(#presets)
    save_presets()
  end
  local p = presets[preset_sel]

  UI.label(ctx, "Name", LABEL_W)
  ImGui.SetNextItemWidth(ctx, 220)
  local c_n, v_n = ImGui.InputText(ctx, "##preset_name", preset_name_buf)
  if c_n then
    preset_name_buf = v_n
    local name = M.trim(v_n)
    if name == "" then
      preset_name_problem = "A preset needs a name."
    elseif M.unique_name(presets, name, preset_sel) ~= name then
      preset_name_problem = "Another preset has that name."
    else
      preset_name_problem = nil
      if p.name ~= name then p.name, edited = name, true end
    end
  end

  ImGui.SameLine(ctx)
  if UI.icon_button(ctx, "##duplicate", "copy", { tip = "Duplicate preset" }) then
    presets[#presets + 1] = M.copy_preset(p, M.unique_name(presets, p.name .. " copy"))
    select_preset(#presets)
    save_presets()
    return
  end
  ImGui.SameLine(ctx, nil, 2)
  local do_delete = false
  if not delete_armed then
    -- Always keep one preset.
    if UI.icon_button(ctx, "##delete", "trash",
        { disabled = #presets <= 1, tip = #presets <= 1 and "The last preset can't be deleted"
          or "Delete preset" }) then
      delete_armed = true
    end
  else
    if UI.button(ctx, "Really delete?", nil, nil, "danger") then do_delete = true end
    ImGui.SameLine(ctx)
    if UI.button(ctx, "Keep", nil, nil, "ghost") then delete_armed = false end
  end
  if do_delete then
    table.remove(presets, preset_sel)
    select_preset(math.min(preset_sel, #presets))
    save_presets()
    return
  end
  if preset_name_problem then
    ImGui.SameLine(ctx)
    ImGui.AlignTextToFramePadding(ctx)
    UI.text_status(ctx, preset_name_problem, "error")
  end

  UI.section(ctx, "Rules", "the first rule that matches a marker colors it")
  local action, action_i = nil, nil
  for i, rule in ipairs(p.rules) do
    local a, changed = draw_rule_row(i, rule, #p.rules)
    if changed then edited = true end
    if a then action, action_i = a, i end
  end
  if action == "up" then
    p.rules[action_i], p.rules[action_i - 1] = p.rules[action_i - 1], p.rules[action_i]
    edited = true
  elseif action == "down" then
    p.rules[action_i], p.rules[action_i + 1] = p.rules[action_i + 1], p.rules[action_i]
    edited = true
  elseif action == "delete" then
    table.remove(p.rules, action_i)
    edited = true
  end
  if #p.rules == 0 then
    UI.text_faint(ctx, "No rules yet.")
  end
  if UI.button(ctx, "+  Add rule", nil, nil, "ghost") then
    p.rules[#p.rules + 1] = M.new_rule()
    edited = true
  end

  ImGui.Dummy(ctx, 0, 2)
  local changed_case, case_sensitive = UI.checkbox(ctx, "Case-Sensitive", not p.case_insensitive)
  if changed_case then p.case_insensitive, edited = not case_sensitive, true end
  ImGui.SameLine(ctx, 280)
  UI.label(ctx, "Exclude range")
  ImGui.SameLine(ctx)
  ImGui.SetNextItemWidth(ctx, 100)
  local c_x, v_x = ImGui.InputText(ctx, "##preset_exclude", p.exclude_str)
  if c_x then p.exclude_str, edited = v_x, true end
  ImGui.SameLine(ctx)
  ImGui.AlignTextToFramePadding(ctx)
  UI.text_faint(ctx, "e.g. 50-100")

  if edited then save_presets() end

  if preset_dirty then
    refresh_preset_preview()
    preset_dirty = false
  end

  UI.section(ctx, "Preview",
    string.format("%d of %d markers get a color", #preset_preview, preset_total))
  draw_preview_list("##preset_preview", #preset_preview,
    preset_total == 0 and "No markers in this project" or "No markers match",
    preset_note or "No rule matches a marker yet. Turn a rule on or change its mode.",
    function(i)
      local e = preset_preview[i]
      local m = e.marker
      local rule = p.rules[e.rule]
      UI.list_row(ctx, "##pp" .. i, {
        swatches = { marker_swatch(m.color), rgba(e.r, e.g, e.b) }, swatch_count = 2, arrow = true,
        prefix = "#" .. m.number, prefix_w = 36, text = display_name(m),
        right = "rule " .. e.rule, tag = rule and rule.mode or "?",
      })
    end)

  local rules_on = 0
  for _, rule in ipairs(p.rules) do if rule.on then rules_on = rules_on + 1 end end
  draw_footer("Apply Preset", #preset_preview > 0,
    UI.summary_line({
      string.format("%d marker%s", #preset_preview, #preset_preview == 1 and "" or "s"),
      string.format("%d rule%s on", rules_on, rules_on == 1 and "" or "s"),
    }),
    apply_preset)
end

----------------------------------------------------------------------
-- Window
----------------------------------------------------------------------
local function cleanup()
  save_last_inputs()
  if presets then save_presets() end
  reaper.SetExtState(EXT_SECTION, EXT_TAB, current_tab, true)
  ctx = nil
end

local function project_label()
  local name = reaper.GetProjectName(reaper.EnumProjects(-1))
  if not name or name == "" then return "Unsaved project" end
  return (name:gsub("%.[Rr][Pp][Pp]$", ""))
end

local function draw_gui()
  UI.push_theme(ctx)
  local visible, open = UI.begin_window(ctx, {
    title = "Batch Color Markers", id = "M3 Batch Color Markers", context = project_label(),
    w = 720, h = 700, min_w = 560, min_h = 520,
  })

  if visible then
    check_project_changed()
    local sel = current_tab == "Presets" and 2 or 1
    local picked = UI.segmented(ctx, "mode", MODES, sel)
    if picked then
      current_tab = MODES[picked]
      last_result_msg = ""   -- a result belongs to the mode that made it
    end
    if current_tab == "Single" then draw_single() else draw_presets() end
    UI.end_window(ctx)
  end
  UI.pop_theme(ctx)

  if open then
    reaper.defer(draw_gui)
  end
  -- Closing ends the defer loop; reaper.atexit runs cleanup (saves settings).
end

local function main()
  load_last_inputs()
  load_presets()

  if not input_color_int then
    local r, g, b = M.parse_color(input_color_str)
    input_color_int = r and M.rgb_to_imgui(r, g, b) or M.rgb_to_imgui(15, 128, 255)
  end

  ctx = ImGui.CreateContext("M3 Batch Color Markers")
  UI.attach(ctx, ImGui)
  reaper.atexit(cleanup)
  reaper.defer(draw_gui)
end

main()
