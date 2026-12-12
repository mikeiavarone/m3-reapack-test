--[[
  M3_UI.lua v1.0: the M3 Tools look for ReaImGui windows (shared library, not an action)

  One theme and a small widget kit, so every M3 script looks like part of one
  suite: dark flat panels, M3 aqua accent, Inter font, our own top bar.
  Design notes: "docs/research/M3 UI Kit.md".

  Load it from a script in "scripts/M3 Scripts/":
    package.path = reaper.ImGui_GetBuiltinPath() .. "/?.lua"
    local ImGui = require "imgui" "0.10"
    local dir = debug.getinfo(1, "S").source:match("@(.+[/\\])")
    package.path = dir .. "_Lib/?.lua;" .. package.path
    local UI = require "M3_UI"

    local ctx = ImGui.CreateContext("M3 Something")
    UI.attach(ctx, ImGui)                       -- once: fonts + the ImGui module
    local function loop()
      UI.push_theme(ctx)
      local visible, open = UI.begin_window(ctx, { title = "Something", context = "Project" })
      if visible then
        UI.section(ctx, "Settings")
        ...
        UI.end_window(ctx)
      end
      UI.pop_theme(ctx)
      if open then reaper.defer(loop) end
    end
    reaper.defer(loop)

  Everything in part 1 is pure Lua (tested offline by "_Tests/M3_UI Tests.lua").
  Changes here affect every script that loads this file.

  Font: Inter (SIL Open Font License 1.1, fonts/OFL.txt), from github.com/rsms/inter.
--]]

local UI = { VERSION = "1.0" }

----------------------------------------------------------------------
-- 1. Pure helpers: colors are ImGui's 0xRRGGBBAA integers
----------------------------------------------------------------------
local floor = math.floor

local function clamp(x, lo, hi)
  if x < lo then return lo elseif x > hi then return hi end
  return x
end

--- "#0F80FF" or "0F80FF" (+ optional alpha 0..1) -> 0xRRGGBBAA, or nil.
function UI.hex(s, alpha)
  s = tostring(s or ""):gsub("^#", "")
  if not s:match("^%x%x%x%x%x%x$") then return nil end
  local a = floor(clamp(alpha or 1, 0, 1) * 255 + 0.5)
  return (tonumber(s, 16) << 8) | a
end

function UI.rgba(r, g, b, a)
  return ((r & 255) << 24) | ((g & 255) << 16) | ((b & 255) << 8) | ((a or 255) & 255)
end

function UI.parts(c)
  return (c >> 24) & 255, (c >> 16) & 255, (c >> 8) & 255, c & 255
end

--- Blend c1 toward c2 by t (0..1), alpha included.
function UI.mix(c1, c2, t)
  t = clamp(t, 0, 1)
  local r1, g1, b1, a1 = UI.parts(c1)
  local r2, g2, b2, a2 = UI.parts(c2)
  local function m(x, y) return floor(x + (y - x) * t + 0.5) end
  return UI.rgba(m(r1, r2), m(g1, g2), m(b1, b2), m(a1, a2))
end

function UI.lighten(c, t) return UI.mix(c, 0xFFFFFF00 | (c & 255), t) end
function UI.darken(c, t)  return UI.mix(c, c & 255, t) end

--- Same color, new alpha (0..1).
function UI.alpha(c, a)
  return (c & 0xFFFFFF00) | floor(clamp(a, 0, 1) * 255 + 0.5)
end

--- {"12 markers", nil, "", "3 rules"} -> "12 markers · 3 rules"
function UI.summary_line(parts)
  local out, last = {}, 0
  for k in pairs(parts or {}) do   -- parts may have nil holes
    if math.type(k) == "integer" and k > last then last = k end
  end
  for i = 1, last do
    local p = parts[i]
    if p ~= nil and tostring(p) ~= "" then out[#out + 1] = tostring(p) end
  end
  return table.concat(out, " · ")
end

--- Word-wraps text into lines no wider than max_w. measure(s) -> width.
--- Explicit "\n" always breaks. A single word wider than max_w gets its own line.
function UI.wrap_words(text, max_w, measure)
  local lines = {}
  for para in (tostring(text or "") .. "\n"):gmatch("(.-)\n") do
    local line = ""
    for word in para:gmatch("%S+") do
      local try = line == "" and word or (line .. " " .. word)
      if line ~= "" and measure(try) > max_w then
        lines[#lines + 1] = line
        line = word
      else
        line = try
      end
    end
    lines[#lines + 1] = line
  end
  return lines
end

--- Rows first..last (1-based, inclusive) of a fixed-height list that are on
--- screen, with one spare row each side. last < first when count is 0.
function UI.visible_range(count, row_h, scroll, view_h)
  if count <= 0 then return 1, 0 end
  local first = math.max(1, floor(scroll / row_h))          -- one spare above
  local last = math.min(count, floor((scroll + view_h) / row_h) + 2)
  return first, last
end

----------------------------------------------------------------------
-- 2. Themes: the palette and sizes (M3 Default plus any theme)
----------------------------------------------------------------------
-- A theme is plain data (see UI.DEFAULT_THEME): colors as "RRGGBB" or
-- "RRGGBBAA" strings, sizes, ImGui style vars, and font "inter" or "system".
-- UI.theme_tokens turns it into the token table T. Colors a theme leaves out
-- come from M3 Default (base colors) or are worked out from its own base colors
-- (hover, active and soft variants). Every widget reads T and UI.size when it
-- draws, so UI.set_theme restyles a window from the next frame.

--- Base colors, in editor order: { key, label, group }.
UI.THEME_BASE_COLORS = {
  { "bg", "Window", "Surfaces" },          { "topbar", "Top bar", "Surfaces" },
  { "panel", "Panels and lists", "Surfaces" }, { "frame", "Controls", "Surfaces" },
  { "raised", "Selected segment", "Surfaces" }, { "border", "Borders", "Surfaces" },
  { "divider", "Row lines", "Surfaces" },
  { "text", "Text", "Text" },              { "text_dim", "Dim text", "Text" },
  { "text_faint", "Faint text", "Text" },
  { "accent", "Accent", "Accent and status" }, { "on_accent", "Text on accent", "Accent and status" },
  { "danger", "Danger", "Accent and status" }, { "ok", "Success", "Accent and status" },
  { "on_ok", "Text on success", "Accent and status" }, { "warn", "Warning", "Accent and status" },
  { "error", "Error", "Accent and status" },
}

--- Fine-tuning colors: worked out from the base colors unless a theme sets them.
--- { key, label, derive(T) }.
UI.THEME_DERIVED_COLORS = {
  { "frame_hover", "Controls (hover)", function(t) return UI.mix(t.frame, t.text, 0.06) end },
  { "frame_active", "Controls (pressed)", function(t) return UI.mix(t.frame, t.text, 0.12) end },
  { "accent_hover", "Accent (hover)", function(t) return UI.lighten(t.accent, 0.15) end },
  { "accent_active", "Accent (pressed)", function(t) return UI.darken(t.accent, 0.15) end },
  { "accent_soft", "Accent (soft)", function(t) return UI.alpha(t.accent, 0.22) end },
  { "danger_hover", "Danger (hover)", function(t) return UI.lighten(t.danger, 0.12) end },
  { "danger_active", "Danger (pressed)", function(t) return UI.darken(t.danger, 0.12) end },
  { "ok_hover", "Success (hover)", function(t) return UI.lighten(t.ok, 0.15) end },
  { "ok_active", "Success (pressed)", function(t) return UI.darken(t.ok, 0.15) end },
  { "track", "Segmented control track", function(t) return t.frame end },
  { "popup", "Popups and menus", function(t) return t.panel end },
  { "scroll", "Scrollbar", function(t) return UI.mix(t.bg, t.text, 0.15) end },
  { "scroll_hover", "Scrollbar (hover)", function(t) return UI.mix(t.bg, t.text, 0.22) end },
  { "scroll_active", "Scrollbar (dragged)", function(t) return UI.mix(t.bg, t.text, 0.3) end },
  { "selection", "Text selection", function(t) return UI.alpha(t.accent, 0.35) end },
  { "row_alt", "Alternate table rows", function(t) return UI.alpha(t.text, 0.02) end },
  { "swatch_edge", "Swatch outline", function(t) return UI.alpha(t.text, 0.14) end },
  { "modal_dim", "Behind popups", function() return UI.hex("000000", 0.55) end },
}

--- Sizes a theme can set: { key, label, min, max }.
UI.THEME_SIZES = {
  { "font", "Text size", 10, 18 },  { "small", "Small text", 8, 15 },
  { "tiny", "Tag text", 8, 13 },    { "title", "Title size", 11, 20 },
  { "topbar_h", "Top bar height", 28, 56 }, { "row_h", "List row height", 20, 40 },
  { "rounding", "Drawn-shape rounding", 0, 16 },
}

--- M3 Default: the original M3 Tools look. Every other theme starts from it.
UI.DEFAULT_THEME = {
  id = "m3", name = "M3 Default", font = "inter",
  colors = {
    bg = "1B1C1F", topbar = "161719", panel = "222327", frame = "2B2C31",
    raised = "45474F", border = "303136", divider = "2A2B30",
    text = "E4E5E8", text_dim = "9A9CA3", text_faint = "62646B",
    accent = "0F80FF", on_accent = "FFFFFF", danger = "B3323F",
    ok = "4CC38A", on_ok = "10241A", warn = "E8A33D", error = "FF6B6B",
    frame_hover = "34363C", frame_active = "3D3F46", popup = "232428",
    scroll = "3A3C42", scroll_hover = "4A4C53", scroll_active = "575A62",
    row_alt = "FFFFFF05", swatch_edge = "FFFFFF24", modal_dim = "0000008C",
  },
  sizes = { font = 13, small = 11, tiny = 10, title = 14, topbar_h = 38, row_h = 28, rounding = 4 },
  vars = {
    WindowPadding = { 12, 10 }, FramePadding = { 8, 5 }, ItemSpacing = { 8, 6 },
    ItemInnerSpacing = { 6, 4 }, CellPadding = { 6, 4 }, IndentSpacing = 14,
    WindowRounding = 6, ChildRounding = 6, FrameRounding = 4, PopupRounding = 6,
    GrabRounding = 3, TabRounding = 4, ScrollbarRounding = 4, ScrollbarSize = 8,
    GrabMinSize = 10, WindowBorderSize = 0, ChildBorderSize = 0, FrameBorderSize = 0,
    PopupBorderSize = 1, TabBorderSize = 0, TabBarBorderSize = 0,
    TabBarOverlineSize = 2, SeparatorTextBorderSize = 1,
  },
}

--- Style vars in push order: { name, two_values }.
UI.THEME_VAR_ORDER = {
  { "WindowPadding", true }, { "FramePadding", true }, { "ItemSpacing", true },
  { "ItemInnerSpacing", true }, { "CellPadding", true }, { "IndentSpacing" },
  { "WindowRounding" }, { "ChildRounding" }, { "FrameRounding" }, { "PopupRounding" },
  { "GrabRounding" }, { "TabRounding" }, { "ScrollbarRounding" }, { "ScrollbarSize" },
  { "GrabMinSize" }, { "WindowBorderSize" }, { "ChildBorderSize" }, { "FrameBorderSize" },
  { "PopupBorderSize" }, { "TabBorderSize" }, { "TabBarBorderSize" },
  { "TabBarOverlineSize" }, { "SeparatorTextBorderSize" },
}

--- "RRGGBB" or "RRGGBBAA" -> 0xRRGGBBAA, or nil.
function UI.parse_color(s)
  s = tostring(s or ""):gsub("^#", "")
  if s:match("^%x%x%x%x%x%x$") then return UI.hex(s) end
  if s:match("^%x%x%x%x%x%x%x%x$") then return tonumber(s, 16) end
end

--- 0xRRGGBBAA -> "RRGGBB" (opaque) or "RRGGBBAA".
function UI.color_string(c)
  if c & 255 == 255 then return ("%06X"):format(c >> 8) end
  return ("%08X"):format(c)
end

--- The full token table for a theme.
function UI.theme_tokens(theme)
  local colors = (theme and theme.colors) or {}
  local base = UI.DEFAULT_THEME.colors
  local t = {}
  for _, b in ipairs(UI.THEME_BASE_COLORS) do
    t[b[1]] = UI.parse_color(colors[b[1]]) or UI.parse_color(base[b[1]])
  end
  for _, d in ipairs(UI.THEME_DERIVED_COLORS) do
    t[d[1]] = UI.parse_color(colors[d[1]]) or d[3](t)
  end
  return t
end

--- Sizes for a theme, whole numbers within each size's range.
function UI.theme_sizes(theme)
  local out = {}
  for _, s in ipairs(UI.THEME_SIZES) do
    local v = tonumber(theme and theme.sizes and theme.sizes[s[1]])
    if v then v = clamp(floor(v + 0.5), s[3], s[4]) end
    out[s[1]] = v or UI.DEFAULT_THEME.sizes[s[1]]
  end
  return out
end

--- Every color the theme sets: { Col name without the prefix, color }.
function UI.build_theme_colors(t)
  return {
    { "WindowBg", t.bg },            { "ChildBg", 0 },
    { "PopupBg", t.popup },          { "Border", t.border },
    { "BorderShadow", 0 },
    { "Text", t.text },              { "TextDisabled", t.text_faint },
    { "FrameBg", t.frame },          { "FrameBgHovered", t.frame_hover },
    { "FrameBgActive", t.frame_active },
    { "Button", t.frame },           { "ButtonHovered", t.frame_hover },
    { "ButtonActive", t.frame_active },
    { "Header", t.frame },           { "HeaderHovered", t.frame_hover },
    { "HeaderActive", t.frame_active },
    { "CheckMark", t.on_accent },
    { "SliderGrab", t.accent },      { "SliderGrabActive", t.accent_hover },
    { "Separator", t.divider },      { "SeparatorHovered", t.accent_soft },
    { "SeparatorActive", t.accent },
    { "ScrollbarBg", 0 },            { "ScrollbarGrab", t.scroll },
    { "ScrollbarGrabHovered", t.scroll_hover },
    { "ScrollbarGrabActive", t.scroll_active },
    { "ResizeGrip", 0 },             { "ResizeGripHovered", t.accent_soft },
    { "ResizeGripActive", t.accent },
    { "Tab", 0 },                    { "TabHovered", t.frame_hover },
    { "TabSelected", t.frame },      { "TabSelectedOverline", t.accent },
    { "TabDimmed", 0 },              { "TabDimmedSelected", t.frame },
    { "TabDimmedSelectedOverline", t.accent },
    { "TitleBg", t.topbar },         { "TitleBgActive", t.topbar },
    { "TitleBgCollapsed", t.topbar },
    { "TextSelectedBg", t.selection },
    { "NavCursor", t.accent },       { "DragDropTarget", t.accent },
    { "ModalWindowDimBg", t.modal_dim },
    { "TableHeaderBg", t.panel },    { "TableBorderLight", t.divider },
    { "TableBorderStrong", t.border },
    { "TableRowBg", 0 },             { "TableRowBgAlt", t.row_alt },
    { "PlotHistogram", t.accent },   { "TextLink", t.accent_hover },
    { "InputTextCursor", t.accent_hover },
  }
end

--- Every style var the theme sets: { name, x [, y] }. Bad values fall back.
function UI.build_theme_vars(theme)
  local vars, def = (theme and theme.vars) or {}, UI.DEFAULT_THEME.vars
  local out = {}
  for _, o in ipairs(UI.THEME_VAR_ORDER) do
    local name, two = o[1], o[2]
    local v, d = vars[name], def[name]
    if two then
      local x = type(v) == "table" and tonumber(v[1])
      local y = type(v) == "table" and tonumber(v[2])
      if x and y then out[#out + 1] = { name, clamp(x, 0, 40), clamp(y, 0, 40) }
      else out[#out + 1] = { name, d[1], d[2] } end
    else
      local x = tonumber(v)
      out[#out + 1] = { name, x and clamp(x, 0, 40) or d }
    end
  end
  return out
end

--- A copy of a theme (colors, sizes and vars copied too).
function UI.copy_theme(theme)
  local c = { id = theme.id, name = theme.name, font = theme.font, colors = {}, sizes = {}, vars = {} }
  for k, v in pairs(theme.colors or {}) do c.colors[k] = v end
  for k, v in pairs(theme.sizes or {}) do c.sizes[k] = v end
  for k, v in pairs(theme.vars or {}) do
    c.vars[k] = type(v) == "table" and { v[1], v[2] } or v
  end
  return c
end

local function clean_name(name)
  return (tostring(name or ""):gsub("[;|=\r\n]", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end
UI.clean_theme_name = clean_name

--- One line: "name=..;font=..;c.bg=1B1C1F;s.font=13;v.FramePadding=8,5".
--- Names lose ; | = and line breaks. Keys are sorted so the text is stable.
function UI.serialize_theme(theme)
  local parts = { "name=" .. clean_name(theme.name), "font=" .. (theme.font == "system" and "system" or "inter") }
  local function add(prefix, tbl, fmt)
    local keys = {}
    for k in pairs(tbl or {}) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do
      local v = fmt(tbl[k])
      if v then parts[#parts + 1] = prefix .. k .. "=" .. v end
    end
  end
  add("c.", theme.colors, function(v) local c = UI.parse_color(v) return c and UI.color_string(c) end)
  add("s.", theme.sizes, function(v) return tonumber(v) and tostring(floor(tonumber(v) + 0.5)) end)
  add("v.", theme.vars, function(v)
    if type(v) == "table" then
      if tonumber(v[1]) and tonumber(v[2]) then return ("%g,%g"):format(v[1], v[2]) end
    elseif tonumber(v) then return ("%g"):format(v) end
  end)
  return table.concat(parts, ";")
end

--- The reverse of UI.serialize_theme. Unknown keys and bad values are dropped.
--- Returns nil for text that isn't a theme.
function UI.parse_theme(text)
  if type(text) ~= "string" or not text:match("^name=") then return nil end
  local known, two = {}, {}
  for _, b in ipairs(UI.THEME_BASE_COLORS) do known["c." .. b[1]] = true end
  for _, d in ipairs(UI.THEME_DERIVED_COLORS) do known["c." .. d[1]] = true end
  for _, s in ipairs(UI.THEME_SIZES) do known["s." .. s[1]] = true end
  for _, o in ipairs(UI.THEME_VAR_ORDER) do known["v." .. o[1]] = true; two[o[1]] = o[2] end
  local theme = { name = "", font = "inter", colors = {}, sizes = {}, vars = {} }
  for part in (text .. ";"):gmatch("([^;]*);") do
    local k, v = part:match("^([^=]+)=(.*)$")
    if k == "name" then theme.name = clean_name(v)
    elseif k == "font" then theme.font = (v == "system") and "system" or "inter"
    elseif k and known[k] then
      local kind, key = k:sub(1, 1), k:sub(3)
      if kind == "c" and UI.parse_color(v) then theme.colors[key] = UI.color_string(UI.parse_color(v))
      elseif kind == "s" and tonumber(v) then theme.sizes[key] = tonumber(v)
      elseif kind == "v" then
        if two[key] then
          local x, y = v:match("^([%d.]+),([%d.]+)$")
          if x then theme.vars[key] = { tonumber(x), tonumber(y) } end
        elseif tonumber(v) then theme.vars[key] = tonumber(v) end
      end
    end
  end
  return theme
end

--- Lua source for a theme, ready to paste into _Lib/M3_Themes.lua.
function UI.theme_lua(theme, id)
  local lines = { "{", ('  id = %q, name = %q, font = %q,'):format(id or theme.id or "custom",
    clean_name(theme.name), theme.font == "system" and "system" or "inter") }
  local function block(label, tbl, fmt)
    local keys = {}
    for k in pairs(tbl or {}) do keys[#keys + 1] = k end
    table.sort(keys)
    lines[#lines + 1] = "  " .. label .. " = {"
    for _, k in ipairs(keys) do
      local v = fmt(tbl[k])
      if v then lines[#lines + 1] = ("    %s = %s,"):format(k, v) end
    end
    lines[#lines + 1] = "  },"
  end
  block("colors", theme.colors, function(v) local c = UI.parse_color(v) return c and ('"%s"'):format(UI.color_string(c)) end)
  block("sizes", theme.sizes, function(v) return tonumber(v) and tostring(floor(tonumber(v) + 0.5)) end)
  block("vars", theme.vars, function(v)
    if type(v) == "table" then return ("{ %g, %g }"):format(v[1], v[2]) end
    return tonumber(v) and ("%g"):format(v)
  end)
  lines[#lines + 1] = "},"
  return table.concat(lines, "\n")
end

local T = {}
UI.tokens = T
UI.size = {}
UI.current_theme = UI.DEFAULT_THEME

--- Applies a theme to this script's windows from the next frame: fills T and
--- UI.size in place (scripts keep their references) and rebuilds the lists.
--- Fonts switch too (see UI.attach).
function UI.set_theme(theme)
  theme = theme or UI.DEFAULT_THEME
  local t = UI.theme_tokens(theme)
  for k in pairs(T) do T[k] = nil end
  for k, v in pairs(t) do T[k] = v end
  for k, v in pairs(UI.theme_sizes(theme)) do UI.size[k] = v end
  UI.THEME_COLORS = UI.build_theme_colors(T)
  UI.THEME_VARS = UI.build_theme_vars(theme)
  UI.current_theme = theme
  if UI.use_font_set then UI.use_font_set(theme.font) end
end

UI.set_theme(UI.DEFAULT_THEME)

----------------------------------------------------------------------
-- 3. Setup: fonts and theme
----------------------------------------------------------------------
local ImGui            -- set by UI.attach
UI.fonts = {}

local LIB_DIR = (debug.getinfo(1, "S").source:match("@(.+[/\\])") or "")
UI.FONT_DIR = LIB_DIR .. "fonts/"
UI.FONT_FILES = { regular = "Inter-Regular.ttf", bold = "Inter-SemiBold.ttf" }

local function file_exists(path)
  local f = io.open(path, "rb")
  if f then f:close() return true end
  return false
end

local function find_feedback_script()
  local directory = LIB_DIR:gsub("M3 Scripts In Development[/\\]%.%.[/\\]", "")
  local tools = directory:match("^(.*[/\\])_Lib[/\\]$")
  if not tools then return end
  local path = tools .. "M3 Hub/M3_Hub_Send Feedback.lua"
  if file_exists(path) then return path end
end

local feedback_script = find_feedback_script()

local function open_feedback(source)
  local command = reaper.AddRemoveReaScript(true, 0, feedback_script, true)
  if command > 0 then
    local section = "M3_Send Feedback"
    reaper.SetExtState(section, "pending", source, false)
    if not reaper.HasExtState(section, "running") then reaper.Main_OnCommand(command, 0) end
  end
end

-- Font sets: "inter" (bundled) and "system" (the OS interface font, loaded
-- the first time a theme asks for it). UI.fonts always holds the active set.
local font_sets, attached_ctxs = {}, {}

local function load_system_fonts()
  local set = {}
  for _, kind in ipairs({ "regular", "bold" }) do
    local ok, f = pcall(ImGui.CreateFont, "sans-serif", kind == "bold" and ImGui.FontFlags_Bold or nil)
    if ok and f then
      for _, c in ipairs(attached_ctxs) do ImGui.Attach(c, f) end
      set[kind] = f
    end
  end
  return set
end

--- Switches UI.fonts to a font set ("inter" or "system"). Needs UI.attach first;
--- before that it only remembers the choice.
function UI.use_font_set(kind)
  UI.font_kind = kind == "system" and "system" or "inter"
  if not ImGui or not font_sets.inter then return end
  if UI.font_kind == "system" and not font_sets.system then font_sets.system = load_system_fonts() end
  local set = font_sets[UI.font_kind] or font_sets.inter
  UI.fonts.regular = set.regular or font_sets.inter.regular
  UI.fonts.bold = set.bold or font_sets.inter.bold
end

--- Once per context, right after CreateContext: remembers the ImGui module,
--- loads Inter (falls back to the system sans-serif when a file is missing),
--- and applies the suite theme chosen in M3 Hub > Script Window Themes.
function UI.attach(ctx, imgui_module)
  if imgui_module ~= ImGui then attached_ctxs = {} end
  ImGui = imgui_module
  UI.ImGui = imgui_module
  local known = false
  for _, c in ipairs(attached_ctxs) do if c == ctx then known = true end end
  if not known then attached_ctxs[#attached_ctxs + 1] = ctx end
  font_sets.system = nil
  for kind, file in pairs(UI.FONT_FILES) do
    local path = UI.FONT_DIR .. file
    local font
    if file_exists(path) then
      local ok, f = pcall(ImGui.CreateFontFromFile, path)
      if ok then font = f end
    end
    if not font then
      local ok, f = pcall(ImGui.CreateFont, "sans-serif",
        kind == "bold" and ImGui.FontFlags_Bold or nil)
      if ok then font = f end
    end
    if font then
      ImGui.Attach(ctx, font)
      UI.fonts[kind] = font
    end
  end
  font_sets.inter = { regular = UI.fonts.regular, bold = UI.fonts.bold }
  UI.sync_suite_theme(true)
  if UI.font_kind == "system" then UI.use_font_set("system") end
end

----------------------------------------------------------------------
-- The suite theme: one theme for every M3 window on this computer, set in
-- M3 Hub > Script Window Themes. ExtState M3_UI/theme holds it serialized (empty = M3
-- Default). Each window checks it twice a second, so a change shows live.
----------------------------------------------------------------------
UI.THEME_SECTION, UI.THEME_KEY = "M3_UI", "theme"
UI.follow_suite_theme = true   -- Script Window Themes turns this off to preview
local suite_raw, suite_checked = nil, -math.huge

function UI.sync_suite_theme(force)
  if not UI.follow_suite_theme or type(reaper) ~= "table" or not reaper.GetExtState then return end
  local now = reaper.time_precise and reaper.time_precise() or os.clock()
  if not force and now - suite_checked < 0.5 then return end
  suite_checked = now
  local raw = reaper.GetExtState(UI.THEME_SECTION, UI.THEME_KEY) or ""
  if raw == suite_raw then return end
  suite_raw = raw
  UI.set_theme(UI.parse_theme(raw) or UI.DEFAULT_THEME)
end

--- The suite theme (a theme table), or nil for M3 Default.
function UI.suite_theme()
  if type(reaper) ~= "table" or not reaper.GetExtState then return nil end
  return UI.parse_theme(reaper.GetExtState(UI.THEME_SECTION, UI.THEME_KEY))
end

--- Makes a theme the suite theme (saved on this computer). nil = M3 Default.
function UI.set_suite_theme(theme)
  if theme then
    reaper.SetExtState(UI.THEME_SECTION, UI.THEME_KEY, UI.serialize_theme(theme), true)
  else
    reaper.DeleteExtState(UI.THEME_SECTION, UI.THEME_KEY, true)
  end
end

local pushed_colors, pushed_vars = 0, 0

--- Call at the start of each frame, before UI.begin_window.
function UI.push_theme(ctx)
  UI.sync_suite_theme()
  pushed_colors, pushed_vars = 0, 0
  for _, c in ipairs(UI.THEME_COLORS) do
    local idx = ImGui["Col_" .. c[1]]
    if idx then
      ImGui.PushStyleColor(ctx, idx, c[2])
      pushed_colors = pushed_colors + 1
    end
  end
  for _, v in ipairs(UI.THEME_VARS) do
    local idx = ImGui["StyleVar_" .. v[1]]
    if idx then
      ImGui.PushStyleVar(ctx, idx, v[2], v[3])
      pushed_vars = pushed_vars + 1
    end
  end
  ImGui.PushFont(ctx, UI.fonts.regular, UI.size.font)
end

--- Call at the end of each frame, after UI.end_window.
function UI.pop_theme(ctx)
  ImGui.PopFont(ctx)
  if pushed_vars > 0 then ImGui.PopStyleVar(ctx, pushed_vars) end
  if pushed_colors > 0 then ImGui.PopStyleColor(ctx, pushed_colors) end
  pushed_colors, pushed_vars = 0, 0
end

--- Font kind ("regular" or "bold") at a size, until UI.pop_font.
function UI.push_font(ctx, kind, size)
  ImGui.PushFont(ctx, UI.fonts[kind or "regular"] or UI.fonts.regular, size or UI.size.font)
end

function UI.pop_font(ctx) ImGui.PopFont(ctx) end

--- Width and height of text in a font kind and size.
function UI.text_size(ctx, text, kind, size)
  UI.push_font(ctx, kind, size)
  local w, h = ImGui.CalcTextSize(ctx, text)
  UI.pop_font(ctx)
  return w, h
end

--- Draws text on a draw list in a font kind and size, optionally clipped at clip_x.
local function draw_text(ctx, dl, kind, size, x, y, col, text, clip_x)
  local font = UI.fonts[kind or "regular"] or UI.fonts.regular or ImGui.GetFont(ctx)
  if clip_x then
    ImGui.DrawList_AddTextEx(dl, font, size, x, y, col, text, 0, x, y - 2, clip_x, y + size + 4)
  else
    ImGui.DrawList_AddTextEx(dl, font, size, x, y, col, text)
  end
end
UI.draw_text = draw_text

----------------------------------------------------------------------
-- 4. Icons: drawn with lines (no icon font). (dl, cx, cy, s, col)
----------------------------------------------------------------------
local ICONS = {}

ICONS.close = function(dl, cx, cy, s, col)
  local d = s * 0.38
  ImGui.DrawList_AddLine(dl, cx - d, cy - d, cx + d, cy + d, col, 1.6)
  ImGui.DrawList_AddLine(dl, cx - d, cy + d, cx + d, cy - d, col, 1.6)
end

ICONS.plus = function(dl, cx, cy, s, col)
  local d = s * 0.42
  ImGui.DrawList_AddLine(dl, cx - d, cy, cx + d, cy, col, 1.6)
  ImGui.DrawList_AddLine(dl, cx, cy - d, cx, cy + d, col, 1.6)
end

ICONS.minus = function(dl, cx, cy, s, col)
  local d = s * 0.42
  ImGui.DrawList_AddLine(dl, cx - d, cy, cx + d, cy, col, 1.6)
end

ICONS.gear = function(dl, cx, cy, s, col)
  ImGui.DrawList_AddCircle(dl, cx, cy, s * 0.26, col, 0, 1.6)
  for i = 0, 7 do
    local a = i * math.pi / 4
    local c, sn = math.cos(a), math.sin(a)
    ImGui.DrawList_AddLine(dl, cx + c * s * 0.36, cy + sn * s * 0.36,
      cx + c * s * 0.5, cy + sn * s * 0.5, col, 2.2)
  end
end

local function chevron(dl, cx, cy, s, col, dx, dy)
  -- dx, dy: the direction it points
  local d = s * 0.3
  local px, py = -dy, dx             -- perpendicular
  local tipx, tipy = cx + dx * d * 0.5, cy + dy * d * 0.5
  ImGui.DrawList_AddLine(dl, tipx - dx * d + px * d, tipy - dy * d + py * d, tipx, tipy, col, 1.6)
  ImGui.DrawList_AddLine(dl, tipx - dx * d - px * d, tipy - dy * d - py * d, tipx, tipy, col, 1.6)
end
ICONS.chevron_down  = function(dl, cx, cy, s, col) chevron(dl, cx, cy, s, col, 0, 1) end
ICONS.chevron_up    = function(dl, cx, cy, s, col) chevron(dl, cx, cy, s, col, 0, -1) end
ICONS.chevron_right = function(dl, cx, cy, s, col) chevron(dl, cx, cy, s, col, 1, 0) end
ICONS.chevron_left  = function(dl, cx, cy, s, col) chevron(dl, cx, cy, s, col, -1, 0) end

ICONS.info = function(dl, cx, cy, s, col)
  ImGui.DrawList_AddCircle(dl, cx, cy, s * 0.48, col, 0, 1.4)
  ImGui.DrawList_AddCircleFilled(dl, cx, cy - s * 0.22, s * 0.07 + 0.6, col)
  ImGui.DrawList_AddLine(dl, cx, cy - s * 0.06, cx, cy + s * 0.26, col, 1.6)
end

ICONS.check = function(dl, cx, cy, s, col)
  ImGui.DrawList_AddLine(dl, cx - s * 0.36, cy, cx - s * 0.1, cy + s * 0.26, col, 1.8)
  ImGui.DrawList_AddLine(dl, cx - s * 0.1, cy + s * 0.26, cx + s * 0.4, cy - s * 0.28, col, 1.8)
end

ICONS.dots = function(dl, cx, cy, s, col)   -- vertical "more" dots
  for i = -1, 1 do
    ImGui.DrawList_AddCircleFilled(dl, cx, cy + i * s * 0.32, s * 0.08 + 0.6, col)
  end
end

ICONS.dot = function(dl, cx, cy, s, col)
  ImGui.DrawList_AddCircleFilled(dl, cx, cy, s * 0.22, col)
end

ICONS.copy = function(dl, cx, cy, s, col)
  local d = s * 0.3
  ImGui.DrawList_AddRect(dl, cx - d, cy - d + 2, cx + d - 2, cy + d, col, 2, 0, 1.4)
  ImGui.DrawList_AddRect(dl, cx - d + 3, cy - d - 1, cx + d + 1, cy + d - 3, col, 2, 0, 1.4)
end

ICONS.trash = function(dl, cx, cy, s, col)
  local d = s * 0.3
  ImGui.DrawList_AddLine(dl, cx - d - 2, cy - d, cx + d + 2, cy - d, col, 1.5)
  ImGui.DrawList_AddRect(dl, cx - d + 1, cy - d, cx + d - 1, cy + d + 2, col, 2, 0, 1.4)
end

ICONS.pencil = function(dl, cx, cy, s, col)
  local d = s * 0.34
  ImGui.DrawList_AddLine(dl, cx - d, cy + d, cx + d, cy - d, col, 2.4)
  ImGui.DrawList_AddLine(dl, cx - d - 1, cy + d + 1, cx - d + 2, cy + d + 1, col, 1.4)
end

ICONS.refresh = function(dl, cx, cy, s, col)
  local r = s * 0.36
  ImGui.DrawList_PathClear(dl)
  ImGui.DrawList_PathArcTo(dl, cx, cy, r, -math.pi * 0.25, math.pi * 1.35, 16)
  ImGui.DrawList_PathStroke(dl, col, 0, 1.6)
  local ax, ay = cx + r * math.cos(-math.pi * 0.25), cy + r * math.sin(-math.pi * 0.25)
  ImGui.DrawList_AddTriangleFilled(dl, ax + s * 0.16, ay - s * 0.02, ax - s * 0.06, ay - s * 0.16,
    ax - s * 0.02, ay + s * 0.12, col)
end

ICONS.folder = function(dl, cx, cy, s, col)
  local w, h = s * 0.42, s * 0.3
  ImGui.DrawList_AddRect(dl, cx - w, cy - h + 2, cx + w, cy + h, col, 2, 0, 1.4)
  ImGui.DrawList_AddLine(dl, cx - w, cy - h + 2, cx - w + s * 0.3, cy - h + 2, col, 2.6)
end

ICONS.feedback = function(dl, cx, cy, s, col)
  local left, right = cx - s * 0.44, cx + s * 0.44
  local top, bottom = cy - s * 0.36, cy + s * 0.20
  ImGui.DrawList_PathClear(dl)
  ImGui.DrawList_PathLineTo(dl, left, top)
  ImGui.DrawList_PathLineTo(dl, right, top)
  ImGui.DrawList_PathLineTo(dl, right, bottom)
  ImGui.DrawList_PathLineTo(dl, cx, bottom)
  ImGui.DrawList_PathLineTo(dl, left + s * 0.13, cy + s * 0.42)
  ImGui.DrawList_PathLineTo(dl, left + s * 0.13, bottom)
  ImGui.DrawList_PathLineTo(dl, left, bottom)
  ImGui.DrawList_PathStroke(dl, col, ImGui.DrawFlags_Closed, 1.4)
end

ICONS.pin = function(dl, cx, cy, s, col)   -- push pin: "keep on top"
  local top, base = cy - s * 0.42, cy + s * 0.02
  ImGui.DrawList_AddLine(dl, cx - s * 0.2, top, cx + s * 0.2, top, col, 1.6)
  ImGui.DrawList_AddRect(dl, cx - s * 0.12, top, cx + s * 0.12, base, col, 1, 0, 1.4)
  ImGui.DrawList_AddLine(dl, cx - s * 0.3, base, cx + s * 0.3, base, col, 1.6)
  ImGui.DrawList_AddLine(dl, cx, base, cx, cy + s * 0.46, col, 1.4)
end

UI.icons = ICONS

function UI.draw_icon(dl, name, cx, cy, s, col)
  local f = ICONS[name]
  if f then f(dl, cx, cy, s, col) end
end

----------------------------------------------------------------------
-- 5. Widgets
----------------------------------------------------------------------

--- A square icon button. opts: tip, kind ("danger" fills red), disabled, size.
function UI.icon_button(ctx, id, icon, opts)
  opts = opts or {}
  local size = opts.size or ImGui.GetFrameHeight(ctx)
  local x, y = ImGui.GetCursorScreenPos(ctx)
  if opts.disabled then ImGui.BeginDisabled(ctx) end
  local clicked = ImGui.InvisibleButton(ctx, id, size, size)
  local hovered, active = ImGui.IsItemHovered(ctx), ImGui.IsItemActive(ctx)
  if opts.disabled then ImGui.EndDisabled(ctx) end
  local dl = ImGui.GetWindowDrawList(ctx)
  local col = T.text_dim
  if opts.disabled then
    col = T.text_faint
  elseif opts.kind == "danger" then
    local bg = active and T.danger_active or hovered and T.danger_hover or T.danger
    ImGui.DrawList_AddRectFilled(dl, x, y, x + size, y + size, bg, size * 0.5)
    col = T.on_accent
  else
    if hovered or opts.selected then
      ImGui.DrawList_AddRectFilled(dl, x, y, x + size, y + size,
        active and T.frame_active or T.frame_hover, UI.size.rounding)
    end
    if hovered or opts.selected then col = T.text end
  end
  UI.draw_icon(dl, icon, x + size / 2, y + size / 2, opts.icon_size or size * 0.55, col)
  if opts.tip and ImGui.IsItemHovered(ctx, ImGui.HoveredFlags_ForTooltip) then
    ImGui.SetTooltip(ctx, opts.tip)
  end
  return clicked and not opts.disabled
end

--- Hover tooltips that explain a control. One switch for every M3 window:
--- ExtState M3_UI/tooltips ("0" = off; on by default), read once a frame by
--- the top bar, so switching it in one window changes them all. A window opened
--- with tips = true (or that has called UI.tip) gets the switch, an "i" icon,
--- in its top bar.
local TIP_SECTION, TIP_KEY = "M3_UI", "tooltips"
local tips_on = true
local has_tips = setmetatable({}, { __mode = "k" })

function UI.tooltips_on()
  return reaper.GetExtState(TIP_SECTION, TIP_KEY) ~= "0"
end

function UI.set_tooltips(on)
  reaper.SetExtState(TIP_SECTION, TIP_KEY, on and "1" or "0", true)
  tips_on = on
end

--- Docking: one switch for every M3 window (Global Script Settings in M3 Hub).
--- ExtState M3_UI/allow_docking ("1" = windows may dock; off by default),
--- re-read at most every half second. A window opened with allow_dock = true
--- (Piano Roll, which has its own Dock button) can always dock.
local DOCK_KEY = "allow_docking"
local dock_allowed, dock_checked = false, -1

function UI.docking_allowed()
  local now = reaper.time_precise()
  if now - dock_checked >= 0.5 then
    dock_checked = now
    dock_allowed = reaper.GetExtState(TIP_SECTION, DOCK_KEY) == "1"
  end
  return dock_allowed
end

function UI.set_docking_allowed(on)
  reaper.SetExtState(TIP_SECTION, DOCK_KEY, on and "1" or "0", true)
  dock_allowed, dock_checked = on, reaper.time_precise()
end

--- Call right after a control: shows text while it's hovered, if tooltips are on.
function UI.tip(ctx, text)
  has_tips[ctx] = true
  if tips_on and text and ImGui.IsItemHovered(ctx, ImGui.HoveredFlags_ForTooltip) then
    ImGui.SetTooltip(ctx, text)
  end
end

function UI.update_monitor(path)
  local directory = debug.getinfo(1, "S").source:match("@(.+[/\\])")
  local ok, updates = pcall(dofile, directory .. "M3_Updates.lua")
  if ok then return updates.monitor(reaper, path) end
end

local function draw_topbar(ctx, o)
  local x, y = ImGui.GetCursorScreenPos(ctx)
  local w = ImGui.GetWindowWidth(ctx)
  local h = UI.size.topbar_h
  local dl = ImGui.GetWindowDrawList(ctx)
  ImGui.DrawList_AddRectFilled(dl, x, y, x + w, y + h, T.topbar)

  -- Icon buttons, right to left: close first.
  local open, clicked_icon = true, nil
  local bsize = 24
  local bx = x + w - 8 - bsize
  local by = y + (h - bsize) / 2
  ImGui.SetCursorScreenPos(ctx, bx, by)
  if UI.icon_button(ctx, "##m3_close", "close", { size = bsize, tip = "Close (Esc)" }) then
    open = false
  end
  if feedback_script and o.feedback ~= false then
    bx = bx - bsize - 4
    ImGui.SetCursorScreenPos(ctx, bx, by)
    if UI.icon_button(ctx, "##m3_feedback", "feedback", { size = bsize, tip = "Send Feedback" }) then
      local source = o.title or "General / Other"
      reaper.defer(function() open_feedback(source) end)
    end
  end
  tips_on = UI.tooltips_on()
  if o.tips or has_tips[ctx] then
    bx = bx - bsize - 4
    ImGui.SetCursorScreenPos(ctx, bx, by)
    if UI.icon_button(ctx, "##m3_tooltips", "info", { size = bsize, selected = tips_on,
        tip = tips_on and "Tooltips on: click to turn them off" or "Tooltips off: click to turn them on" }) then
      UI.set_tooltips(not tips_on)
    end
  end
  for i = #(o.icons or {}), 1, -1 do
    local ic = o.icons[i]
    bx = bx - bsize - 4
    ImGui.SetCursorScreenPos(ctx, bx, by)
    if UI.icon_button(ctx, "##m3_top_" .. ic.id, ic.icon,
        { size = bsize, tip = ic.tip, selected = ic.selected }) then
      clicked_icon = ic.id
    end
  end

  local updater = o.update_monitor and o.update_monitor()
  if updater then
    -- Green and bold so it stands out in the dark top bar.
    local label = "Update available"
    UI.push_font(ctx, "bold", UI.size.font)
    local width = ImGui.CalcTextSize(ctx, label) + 20
    bx = bx - width - 4
    ImGui.SetCursorScreenPos(ctx, bx, by)
    ImGui.PushStyleVar(ctx, ImGui.StyleVar_FrameRounding, bsize / 2)
    local clicked = UI.button(ctx, label, width, bsize, "success")
    ImGui.PopStyleVar(ctx)
    UI.pop_font(ctx)
    if clicked then
      reaper.defer(function()
        local action = loadfile(updater)
        if action then action("from_indicator") end
      end)
    end
  end

  -- Brand mark, "M3 Workflow | Title - context"
  local brand = "M3 Workflow"
  local s = UI.size
  local mx, ms = x + 12, 20
  local my = y + (h - ms) / 2
  ImGui.DrawList_AddRectFilled(dl, mx, my, mx + ms, my + ms, T.accent, 5)
  local mw, mh = UI.text_size(ctx, "M3", "bold", 11)
  draw_text(ctx, dl, "bold", 11, mx + (ms - mw) / 2, my + (ms - mh) / 2, T.on_accent, "M3")

  local tx = mx + ms + 8
  local brand_width, th = UI.text_size(ctx, brand, "bold", s.title)
  local ty = y + (h - th) / 2
  local clip = bx - 8
  draw_text(ctx, dl, "bold", s.title, tx, ty, T.text, brand, clip)
  tx = tx + brand_width + 10
  ImGui.DrawList_AddLine(dl, tx, y + h * 0.3, tx, y + h * 0.7, T.text_faint, 1)
  tx = tx + 10
  local title = o.title or ""
  draw_text(ctx, dl, "regular", s.title, tx, ty, T.text, title, clip)
  if o.context and o.context ~= "" then
    tx = tx + UI.text_size(ctx, title, "regular", s.title)
    draw_text(ctx, dl, "regular", s.title, tx, ty, T.text_dim, " \u{2014} " .. o.context, clip)
  end

  ImGui.SetCursorScreenPos(ctx, x, y)
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_ItemSpacing, 0, 0)
  ImGui.Dummy(ctx, 0, h)
  ImGui.PopStyleVar(ctx)
  return open, clicked_icon
end

--- A window with no REAPER title bar and the M3 top bar.
--- o: title, context (dim text after the title), id (stable window id;
---    defaults to title), w, h (first-use size), min_w, min_h,
---    fit_w, fit_h (optional measured size to apply),
---    icons = { {id=, icon=, tip=, selected=}, ... } (left of the close button),
---    fixed (true: the body never scrolls; the script sizes its own scrolling
---    panel to fit, so the footer always shows).
---    update_monitor = the optional callback from UI.update_monitor.
---    feedback = false hides the Send Feedback icon in the feedback window itself.
---    tips = true shows the tooltips switch (for windows that use UI.tip).
---    flags = extra ImGui window flags, e.g. ImGui.WindowFlags_TopMost to pin.
---    allow_dock = true: may dock even when Global Script Settings has docking off.
--- Returns visible, open, clicked_icon_id. Call UI.end_window only when visible.
--- Dragging empty space moves the window; Esc closes it.
---
--- popup_was_open[ctx]: whether a popup was open when the window last ended.
--- ImGui closes a popup on Esc before begin_window runs, so the same Esc
--- would close the window too; this remembers the popup it just closed.
local popup_was_open = setmetatable({}, { __mode = "k" })
local undock_next = {}   -- [tostring(ctx) .. window id] = true: float it again next frame
local function any_popup_open(ctx)
  return ImGui.IsPopupOpen(ctx, "", ImGui.PopupFlags_AnyPopupId | ImGui.PopupFlags_AnyPopupLevel)
end

function UI.begin_window(ctx, o)
  if o.fit_h then
    ImGui.SetNextWindowSize(ctx, o.fit_w, o.fit_h)
  else
    ImGui.SetNextWindowSize(ctx, o.w or 640, o.h or 560, ImGui.Cond_FirstUseEver)
  end
  ImGui.SetNextWindowSizeConstraints(ctx, o.min_w or 360, o.min_h or 240, 100000, 100000)
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_WindowPadding, 0, 0)
  local flags = ImGui.WindowFlags_NoTitleBar | ImGui.WindowFlags_NoCollapse
    | ImGui.WindowFlags_NoScrollbar | ImGui.WindowFlags_NoScrollWithMouse
    | (o.flags or 0)
  local wid = o.id or o.title or "M3"
  local dock_key = tostring(ctx) .. wid
  local no_dock = not o.allow_dock and not UI.docking_allowed()
  if no_dock then
    flags = flags | ImGui.WindowFlags_NoDocking
    if undock_next[dock_key] then
      ImGui.SetNextWindowDockID(ctx, 0)   -- docked last session: float it again
      undock_next[dock_key] = nil
    end
  end
  local visible, open = ImGui.Begin(ctx, (o.title or "M3") .. "###" .. wid, true, flags)
  ImGui.PopStyleVar(ctx)
  if not visible then return false, open end
  if no_dock and ImGui.IsWindowDocked(ctx) then undock_next[dock_key] = true end

  local docked = o.report_docked and ImGui.IsWindowDocked(ctx)
  local bar_open, clicked_icon = draw_topbar(ctx, o)
  open = open and bar_open

  if o.esc_closes ~= false
    and ImGui.IsWindowFocused(ctx, ImGui.FocusedFlags_RootAndChildWindows)
    and not ImGui.IsAnyItemActive(ctx)
    and not popup_was_open[ctx]
    and not any_popup_open(ctx)
    and ImGui.IsKeyPressed(ctx, ImGui.Key_Escape, false) then
    open = false
  end

  local body_flags = o.fixed and (ImGui.WindowFlags_NoScrollbar | ImGui.WindowFlags_NoScrollWithMouse) or 0
  if not ImGui.BeginChild(ctx, "##m3_body", 0, 0, ImGui.ChildFlags_AlwaysUseWindowPadding, body_flags) then
    ImGui.End(ctx)
    return false, open, clicked_icon
  end
  return true, open, clicked_icon, docked
end

function UI.end_window(ctx)
  popup_was_open[ctx] = any_popup_open(ctx)
  ImGui.EndChild(ctx)
  ImGui.End(ctx)
end

--- Small dim capitals, like "FORMAT". right: optional text on the right, in
--- right_col (default faint), e.g. T.error for a problem count.
--- prominent uses a larger bold heading.
function UI.section(ctx, label, right, right_col, prominent)
  ImGui.Dummy(ctx, 0, 4)
  UI.push_font(ctx, prominent and "bold" or "regular", prominent and UI.size.title or UI.size.small)
  local x0 = ImGui.GetCursorPosX(ctx)
  local avail = ImGui.GetContentRegionAvail(ctx)
  ImGui.TextColored(ctx, T.text_dim, tostring(label):upper())
  UI.pop_font(ctx)
  if right and right ~= "" then
    UI.push_font(ctx, "regular", UI.size.small)
    local rw = ImGui.CalcTextSize(ctx, right)
    ImGui.SameLine(ctx)
    ImGui.SetCursorPosX(ctx, math.max(ImGui.GetCursorPosX(ctx), x0 + avail - rw))
    ImGui.TextColored(ctx, right_col or T.text_faint, right)
    UI.pop_font(ctx)
  end
end

--- A row of stat tiles across the full width: { {label, value}, ... }.
function UI.stats(ctx, items)
  local n = #items
  if n == 0 then return end
  local avail = ImGui.GetContentRegionAvail(ctx)
  local gap, h = 8, 50
  local w = (avail - gap * (n - 1)) / n
  local dl = ImGui.GetWindowDrawList(ctx)
  for i, it in ipairs(items) do
    if i > 1 then ImGui.SameLine(ctx, nil, gap) end
    local x, y = ImGui.GetCursorScreenPos(ctx)
    ImGui.DrawList_AddRectFilled(dl, x, y, x + w, y + h, T.panel, UI.size.rounding + 2)
    draw_text(ctx, dl, "bold", UI.size.font + 4, x + 12, y + 7, T.text, tostring(it[2]), x + w - 6)
    draw_text(ctx, dl, "regular", UI.size.small, x + 12, y + 31, T.text_dim,
      tostring(it[1]):upper(), x + w - 6)
    ImGui.Dummy(ctx, w, h)
  end
end

--- Starts a table in the M3 look: row dividers, no fill, dim header text.
--- Same arguments as ImGui.BeginTable minus the flags (ScrollY is on when
--- h > 0). Call UI.end_table only when it returns true.
function UI.begin_table(ctx, id, columns, h, extra_flags)
  local flags = ImGui.TableFlags_BordersInnerH | ImGui.TableFlags_PadOuterX
    | (extra_flags or 0)
  if h and h > 0 then flags = flags | ImGui.TableFlags_ScrollY end
  return ImGui.BeginTable(ctx, id, columns, flags, 0, h or 0)
end

--- The header row of a UI.begin_table, in dim text on the panel color.
function UI.table_headers(ctx)
  ImGui.PushStyleColor(ctx, ImGui.Col_TableHeaderBg, T.panel)
  ImGui.PushStyleColor(ctx, ImGui.Col_Text, T.text_dim)
  ImGui.TableHeadersRow(ctx)
  ImGui.PopStyleColor(ctx, 2)
end

function UI.end_table(ctx) ImGui.EndTable(ctx) end

--- A dim form label, then the cursor moves to `col_x` (from the window's left).
function UI.label(ctx, text, col_x)
  ImGui.AlignTextToFramePadding(ctx)
  ImGui.TextColored(ctx, T.text_dim, text)
  if col_x then ImGui.SameLine(ctx, col_x) end
end

function UI.text_dim(ctx, text) ImGui.TextColored(ctx, T.text_dim, text) end
function UI.text_faint(ctx, text) ImGui.TextColored(ctx, T.text_faint, text) end

--- Status text: kind "ok", "error" or "warn".
function UI.text_status(ctx, text, kind)
  local col = kind == "ok" and T.ok or kind == "warn" and T.warn or T.error
  ImGui.TextColored(ctx, col, text)
end

--- A full-width line in the divider color.
function UI.divider(ctx, pad)
  pad = pad or 4
  ImGui.Dummy(ctx, 0, pad - 2)
  local x, y = ImGui.GetCursorScreenPos(ctx)
  local w = ImGui.GetContentRegionAvail(ctx)
  ImGui.DrawList_AddLine(ImGui.GetWindowDrawList(ctx), x, y, x + w, y, T.divider, 1)
  ImGui.Dummy(ctx, 0, pad - 2)
end

--- Button. kind: nil (frame), "primary" (accent), "danger" (red), "success"
--- (green, for good news such as an update), "ghost" (no fill), "accent_hover"
--- (frame, turning accent while the mouse is over it).
function UI.button(ctx, label, w, h, kind)
  local n = 0
  local function c(idx, col) ImGui.PushStyleColor(ctx, idx, col); n = n + 1 end
  if kind == "primary" then
    c(ImGui.Col_Button, T.accent); c(ImGui.Col_ButtonHovered, T.accent_hover)
    c(ImGui.Col_ButtonActive, T.accent_active); c(ImGui.Col_Text, T.on_accent)
  elseif kind == "danger" then
    c(ImGui.Col_Button, T.danger); c(ImGui.Col_ButtonHovered, T.danger_hover)
    c(ImGui.Col_ButtonActive, T.danger_active); c(ImGui.Col_Text, T.on_accent)
  elseif kind == "success" then
    c(ImGui.Col_Button, T.ok); c(ImGui.Col_ButtonHovered, T.ok_hover)
    c(ImGui.Col_ButtonActive, T.ok_active); c(ImGui.Col_Text, T.on_ok)
  elseif kind == "accent_hover" then
    c(ImGui.Col_ButtonHovered, T.accent); c(ImGui.Col_ButtonActive, T.accent_active)
  elseif kind == "ghost" then
    c(ImGui.Col_Button, 0); c(ImGui.Col_ButtonHovered, T.frame_hover)
    c(ImGui.Col_ButtonActive, T.frame_active); c(ImGui.Col_Text, T.text_dim)
  end
  local clicked = ImGui.Button(ctx, label, w or 0, h or 0)
  if n > 0 then ImGui.PopStyleColor(ctx, n) end
  return clicked
end

--- The big main-action button, full width unless o.w, with a dim summary line
--- centered under it. Returns true when clicked.
function UI.primary_action(ctx, label, enabled, summary, o)
  o = o or {}
  local avail = ImGui.GetContentRegionAvail(ctx)
  local w, h = o.w or avail, o.h or 40
  local x = ImGui.GetCursorScreenPos(ctx)
  ImGui.BeginDisabled(ctx, not enabled)
  UI.push_font(ctx, "bold", UI.size.font + 1)
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_FrameRounding, 6)
  local clicked = UI.button(ctx, label, w, h, "primary")
  ImGui.PopStyleVar(ctx)
  UI.pop_font(ctx)
  ImGui.EndDisabled(ctx)
  if summary and summary ~= "" then
    UI.push_font(ctx, "regular", UI.size.small)
    local tw = ImGui.CalcTextSize(ctx, summary)
    local _, y = ImGui.GetCursorScreenPos(ctx)
    ImGui.SetCursorScreenPos(ctx, x + math.max(0, (w - tw) / 2), y)
    ImGui.TextColored(ctx, T.text_dim, summary)
    UI.pop_font(ctx)
  end
  return clicked and enabled
end

--- Checkbox whose box fills with the accent when checked.
--- A checkbox drawn smaller than ImGui's (which is a full frame height
--- square): the box is UI.CHECKBOX_SCALE of the frame height, centered in a
--- full-height row, so it lines up with buttons and text on the same line.
--- Same use as ImGui.Checkbox: returns changed, value. "##" in the label
--- hides the rest, as in ImGui.
UI.CHECKBOX_SCALE = 0.7
function UI.checkbox(ctx, label, value)
  local h = ImGui.GetFrameHeight(ctx)
  local box = math.max(10, floor(h * UI.CHECKBOX_SCALE + 0.5))
  local text = tostring(label):gsub("##.*$", "")
  local fs = UI.size.font
  local tw, th = 0, 0
  if text ~= "" then tw, th = UI.text_size(ctx, text, "regular", fs) end
  local gap = ImGui.GetStyleVar(ctx, ImGui.StyleVar_ItemInnerSpacing)
  local x, y = ImGui.GetCursorScreenPos(ctx)
  local w = box + (text ~= "" and gap + tw or 0)
  local clicked = ImGui.InvisibleButton(ctx, label, math.max(w, 1), h)
  local hovered, held = ImGui.IsItemHovered(ctx), ImGui.IsItemActive(ctx)
  if clicked then value = not value end

  local a = ImGui.GetStyleVar(ctx, ImGui.StyleVar_Alpha)   -- lowered inside BeginDisabled
  local function c(col) return a < 1 and UI.alpha(col, ((col & 255) / 255) * a) or col end
  local dl = ImGui.GetWindowDrawList(ctx)
  local bx, by = x, y + floor((h - box) / 2)
  local fill
  if value then fill = held and T.accent_active or hovered and T.accent_hover or T.accent
  else fill = held and T.frame_active or hovered and T.frame_hover or T.frame end
  local rounding = math.min(ImGui.GetStyleVar(ctx, ImGui.StyleVar_FrameRounding), box / 3)
  ImGui.DrawList_AddRectFilled(dl, bx, by, bx + box, by + box, c(fill), rounding)
  if ImGui.GetStyleVar(ctx, ImGui.StyleVar_FrameBorderSize) > 0 then
    ImGui.DrawList_AddRect(dl, bx, by, bx + box, by + box, c(T.border), rounding)
  end
  if value then
    -- ImGui's check mark shape, sized to the smaller box
    local pad = math.max(1, floor(box / 6))
    local sz = box - pad * 2
    local thick = math.max(sz / 5, 1)
    sz = sz - thick * 0.5
    local px, py = bx + pad + thick * 0.25, by + pad + thick * 0.25
    local third = sz / 3
    local mx, my = px + third, py + sz - third * 0.5
    ImGui.DrawList_PathLineTo(dl, mx - third, my - third)
    ImGui.DrawList_PathLineTo(dl, mx, my)
    ImGui.DrawList_PathLineTo(dl, mx + third * 2, my - third * 2)
    ImGui.DrawList_PathStroke(dl, c(T.on_accent), 0, thick)
  end
  if text ~= "" then
    draw_text(ctx, dl, "regular", fs, bx + box + gap, y + (h - th) / 2, c(T.text), text)
  end
  return clicked, value
end

--- Sliders: value centered in a dark field, accent pill handle, label on the
--- right (ImGui's own layout, styled by the theme). w: field width.
function UI.slider_int(ctx, label, v, v_min, v_max, fmt, w)
  ImGui.SetNextItemWidth(ctx, w or 160)
  return ImGui.SliderInt(ctx, label, v, v_min, v_max, fmt or "%d")
end

function UI.slider_float(ctx, label, v, v_min, v_max, fmt, w)
  ImGui.SetNextItemWidth(ctx, w or 160)
  return ImGui.SliderDouble(ctx, label, v, v_min, v_max, fmt or "%.2f")
end

--- Draws an outlined pill with small capitals. Returns its width.
local function draw_tag(ctx, dl, x, cy, text, col)
  local s = UI.size.tiny
  text = tostring(text):upper()
  local tw, th = UI.text_size(ctx, text, "regular", s)
  local pw, ph = tw + 12, th + 5
  local y = cy - ph / 2
  ImGui.DrawList_AddRect(dl, x, y, x + pw, y + ph, col or T.text_faint, 3, 0, 1)
  draw_text(ctx, dl, "regular", s, x + 6, y + (ph - th) / 2, col or T.text_dim, text)
  return pw
end
UI.draw_tag = draw_tag

--- An outlined pill in the layout (e.g. next to a label).
function UI.tag(ctx, text, col)
  local x, y = ImGui.GetCursorScreenPos(ctx)
  local h = ImGui.GetFrameHeight(ctx)
  local w = draw_tag(ctx, ImGui.GetWindowDrawList(ctx), x, y + h / 2, text, col)
  ImGui.Dummy(ctx, w, h)
end

--- A small color swatch. col nil = REAPER's default color (outlined, slashed).
local function draw_swatch(dl, x, y, s, col)
  if col then
    ImGui.DrawList_AddRectFilled(dl, x, y, x + s, y + s, col, 3)
    ImGui.DrawList_AddRect(dl, x, y, x + s, y + s, T.swatch_edge, 3, 0, 1)
  else
    ImGui.DrawList_AddRect(dl, x, y, x + s, y + s, T.text_faint, 3, 0, 1)
    ImGui.DrawList_AddLine(dl, x + 2, y + s - 2, x + s - 2, y + 2, T.text_faint, 1)
  end
end
UI.draw_swatch = draw_swatch

--- A full-width list row with a divider under it.
--- o: text, prefix (dim, e.g. "#12"), prefix_w (column width for prefix),
---    swatches = {c1, c2} (nil entries draw "default"), arrow (between swatches),
---    right (dim text on the right), tag, tag_col, selected, height, text_col.
--- Returns clicked, hovered.
function UI.list_row(ctx, id, o)
  local w = ImGui.GetContentRegionAvail(ctx)
  local h = o.height or UI.size.row_h
  local x, y = ImGui.GetCursorScreenPos(ctx)
  local clicked = ImGui.InvisibleButton(ctx, id, math.max(w, 1), h)
  local hovered = ImGui.IsItemHovered(ctx)
  local dl = ImGui.GetWindowDrawList(ctx)

  if o.selected then
    ImGui.DrawList_AddRectFilled(dl, x, y, x + w, y + h, T.frame)
    ImGui.DrawList_AddRectFilled(dl, x, y, x + 3, y + h, T.accent)
  elseif hovered then
    ImGui.DrawList_AddRectFilled(dl, x, y, x + w, y + h, UI.alpha(T.frame_hover, 0.55))
  end
  ImGui.DrawList_AddLine(dl, x, y + h - 0.5, x + w, y + h - 0.5, T.divider, 1)

  local cy = y + h / 2
  local cx = x + 12
  if o.swatches then
    local n = o.swatch_count or #o.swatches
    for i = 1, n do
      draw_swatch(dl, cx, cy - 6, 12, o.swatches[i])
      cx = cx + 12
      if i < n then
        if o.arrow then
          UI.draw_icon(dl, "chevron_right", cx + 8, cy, 12, T.text_faint)
          cx = cx + 16
        else
          cx = cx + 4
        end
      end
    end
    cx = cx + 12
  end

  local fs = UI.size.font
  local _, th = UI.text_size(ctx, "Ag", "regular", fs)
  local ty = cy - th / 2

  local rx = x + w - 10
  if o.tag then
    local tw = UI.text_size(ctx, tostring(o.tag):upper(), "regular", UI.size.tiny) + 12
    rx = rx - tw
    draw_tag(ctx, dl, rx, cy, o.tag, o.tag_col)
    rx = rx - 10
  end
  if o.right and o.right ~= "" then
    local tw = UI.text_size(ctx, o.right, "regular", fs)
    rx = rx - tw
    draw_text(ctx, dl, "regular", fs, rx, ty, T.text_dim, o.right)
    rx = rx - 12
  end

  if o.prefix then
    draw_text(ctx, dl, "regular", fs, cx, ty, T.text_faint, o.prefix, rx)
    local pw = UI.text_size(ctx, o.prefix, "regular", fs)
    cx = cx + math.max(o.prefix_w or 0, pw) + 8
  end
  draw_text(ctx, dl, "regular", fs, cx, ty, o.text_col or T.text, o.text or "", rx)
  return clicked, hovered
end

--- Draws only the on-screen rows of a long fixed-height list (call inside a
--- scrolling child). draw_row(i) must draw exactly one row of height row_h.
function UI.virtual_list(ctx, count, row_h, draw_row)
  local sx = ImGui.GetStyleVar(ctx, ImGui.StyleVar_ItemSpacing)
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_ItemSpacing, sx, 0)
  local first, last = UI.visible_range(count, row_h,
    ImGui.GetScrollY(ctx), ImGui.GetWindowHeight(ctx))
  if first > 1 then ImGui.Dummy(ctx, 1, (first - 1) * row_h) end
  for i = first, last do draw_row(i) end
  if last >= first and last < count then ImGui.Dummy(ctx, 1, (count - last) * row_h) end
  ImGui.PopStyleVar(ctx)
end

--- A rounded panel (child window) in the panel color. Returns BeginChild's
--- result; call UI.end_panel only when it's true. o: padding (default true),
--- bg (default panel), flags (window flags), auto_height (grows to fit its
--- contents; pass h = 0), measure_offscreen (also resize a clipped auto-height panel).
function UI.begin_panel(ctx, id, w, h, o)
  o = o or {}
  ImGui.PushStyleColor(ctx, ImGui.Col_ChildBg, o.bg or T.panel)
  local child_flags = (o.padding == false) and ImGui.ChildFlags_None
    or ImGui.ChildFlags_AlwaysUseWindowPadding
  if o.auto_height then child_flags = child_flags | ImGui.ChildFlags_AutoResizeY end
  if o.measure_offscreen then child_flags = child_flags | ImGui.ChildFlags_AlwaysAutoResize end
  if o.padding == false then ImGui.PushStyleVar(ctx, ImGui.StyleVar_WindowPadding, 0, 0) end
  local ok = ImGui.BeginChild(ctx, id, w or 0, h or 0, child_flags, o.flags or 0)
  if o.padding == false then ImGui.PopStyleVar(ctx) end
  ImGui.PopStyleColor(ctx)
  return ok
end

function UI.end_panel(ctx) ImGui.EndChild(ctx) end

--- Preset tabs: "Default  MLBB  +" with an accent line under the selected one.
--- Wraps onto more lines when they don't fit. Returns an event table or nil:
---   { select = i }, { add = true }, { context = i } (right-click on a tab).
function UI.preset_tabs(ctx, id, names, selected)
  ImGui.PushID(ctx, id)
  local avail = ImGui.GetContentRegionAvail(ctx)
  local x0, y0 = ImGui.GetCursorScreenPos(ctx)
  local h = 28
  local cx, cy = x0, y0
  local dl = ImGui.GetWindowDrawList(ctx)
  local ev = nil
  local fs = UI.size.font
  local _, th = UI.text_size(ctx, "Ag", "regular", fs)

  for i, name in ipairs(names) do
    local tw = UI.text_size(ctx, name, "regular", fs)
    local bw = tw + 26
    if cx > x0 and cx + bw > x0 + avail - (h + 4) then cx, cy = x0, cy + h + 4 end
    ImGui.SetCursorScreenPos(ctx, cx, cy)
    if ImGui.InvisibleButton(ctx, "##tab" .. i, bw, h) then ev = { select = i } end
    if ImGui.IsItemClicked(ctx, 1) then ev = { context = i } end
    local hovered = ImGui.IsItemHovered(ctx)
    local sel = i == selected
    if sel then
      ImGui.DrawList_AddRectFilled(dl, cx, cy, cx + bw, cy + h, T.frame, 4,
        ImGui.DrawFlags_RoundCornersTop)
      ImGui.DrawList_AddRectFilled(dl, cx, cy + h - 2, cx + bw, cy + h, T.accent)
    elseif hovered then
      ImGui.DrawList_AddRectFilled(dl, cx, cy, cx + bw, cy + h, UI.alpha(T.frame_hover, 0.6), 4,
        ImGui.DrawFlags_RoundCornersTop)
    end
    draw_text(ctx, dl, "regular", fs, cx + 13, cy + (h - th) / 2,
      (sel or hovered) and T.text or T.text_dim, name)
    cx = cx + bw + 4
  end

  if cx > x0 and cx + h > x0 + avail then cx, cy = x0, cy + h + 4 end
  ImGui.SetCursorScreenPos(ctx, cx, cy)
  if UI.icon_button(ctx, "##add", "plus", { size = h, tip = "New preset" }) then
    ev = { add = true }
  end

  ImGui.DrawList_AddLine(dl, x0, cy + h + 0.5, x0 + avail, cy + h + 0.5, T.divider, 1)
  ImGui.SetCursorScreenPos(ctx, x0, cy + h + 1)
  ImGui.Dummy(ctx, avail, 4)
  ImGui.PopID(ctx)
  return ev
end

--- Segmented control: "Dark | Light | Custom". Returns the clicked index when
--- it differs from `selected`, else nil. w: total width (default: fit text).
--- tips (optional): one hover tooltip per option (UI.tip).
function UI.segmented(ctx, id, options, selected, w, tips)
  ImGui.PushID(ctx, id)
  local h = ImGui.GetFrameHeight(ctx)
  local x0, y0 = ImGui.GetCursorScreenPos(ctx)
  local fs = UI.size.font
  local widths, total = {}, 0
  for i, opt in ipairs(options) do
    widths[i] = UI.text_size(ctx, opt, "regular", fs) + 28
    total = total + widths[i]
  end
  if w and w > 0 then
    for i = 1, #options do widths[i] = w / #options end
    total = w
  end
  local dl = ImGui.GetWindowDrawList(ctx)
  local r = UI.size.rounding
  ImGui.DrawList_AddRectFilled(dl, x0, y0, x0 + total, y0 + h, T.track, r + 1)
  local _, th = UI.text_size(ctx, "Ag", "regular", fs)
  local result, cx = nil, x0
  for i, opt in ipairs(options) do
    ImGui.SetCursorScreenPos(ctx, cx, y0)
    if ImGui.InvisibleButton(ctx, "##seg" .. i, widths[i], h) and i ~= selected then result = i end
    local hovered = ImGui.IsItemHovered(ctx)
    if tips and tips[i] then UI.tip(ctx, tips[i]) end
    local sel = i == selected
    if sel then
      ImGui.DrawList_AddRectFilled(dl, cx + 2, y0 + 2, cx + widths[i] - 2, y0 + h - 2, T.raised, r)
    end
    local tw = UI.text_size(ctx, opt, "regular", fs)
    draw_text(ctx, dl, "regular", fs, cx + (widths[i] - tw) / 2, y0 + (h - th) / 2,
      (sel or hovered) and T.text or T.text_dim, opt)
    cx = cx + widths[i]
  end
  ImGui.SetCursorScreenPos(ctx, x0, y0)
  ImGui.Dummy(ctx, total, h)
  ImGui.PopID(ctx)
  return result
end

--- A sidebar row: icon + label, accent bar and lighter background when selected.
function UI.nav_item(ctx, id, label, selected, icon)
  local w = ImGui.GetContentRegionAvail(ctx)
  local h = 30
  local x, y = ImGui.GetCursorScreenPos(ctx)
  local clicked = ImGui.InvisibleButton(ctx, id, math.max(w, 1), h)
  local hovered = ImGui.IsItemHovered(ctx)
  local dl = ImGui.GetWindowDrawList(ctx)
  if selected then
    ImGui.DrawList_AddRectFilled(dl, x, y, x + w, y + h, T.frame_hover, UI.size.rounding)
    ImGui.DrawList_AddRectFilled(dl, x, y + 4, x + 3, y + h - 4, T.accent, 2)
  elseif hovered then
    ImGui.DrawList_AddRectFilled(dl, x, y, x + w, y + h, UI.alpha(T.frame_hover, 0.5), UI.size.rounding)
  end
  local col = (selected or hovered) and T.text or T.text_dim
  local tx = x + 12
  if icon then
    UI.draw_icon(dl, icon, x + 20, y + h / 2, 13, col)
    tx = x + 36
  end
  local _, th = UI.text_size(ctx, "Ag", "regular", UI.size.font)
  draw_text(ctx, dl, "regular", UI.size.font, tx, y + (h - th) / 2, col, label, x + w - 4)
  return clicked
end

--- Centered message for an empty list: icon in a circle, title, dim text.
--- h: height to center in (default: the rest of the region).
function UI.empty_state(ctx, title, text, o)
  o = o or {}
  local aw, ah = ImGui.GetContentRegionAvail(ctx)
  local h = o.h or math.max(ah, 120)
  local x0, y0 = ImGui.GetCursorScreenPos(ctx)
  local dl = ImGui.GetWindowDrawList(ctx)
  local max_w = math.min(aw - 24, 380)

  UI.push_font(ctx, "regular", UI.size.small + 1)
  local lines = UI.wrap_words(text or "", max_w, function(s) return (ImGui.CalcTextSize(ctx, s)) end)
  local _, lh = ImGui.CalcTextSize(ctx, "Ag")
  UI.pop_font(ctx)
  local tw, th = UI.text_size(ctx, title or "", "regular", UI.size.font + 1)

  local r = 18
  local block = r * 2 + 12 + th + 6 + #lines * (lh + 2)
  local cy = y0 + math.max(0, (h - block) / 2)
  local cx = x0 + aw / 2

  ImGui.DrawList_AddCircleFilled(dl, cx, cy + r, r, T.frame)
  UI.draw_icon(dl, o.icon or "info", cx, cy + r, 16, T.text_dim)
  cy = cy + r * 2 + 12
  draw_text(ctx, dl, "regular", UI.size.font + 1, cx - tw / 2, cy, T.text, title or "")
  cy = cy + th + 6
  for _, line in ipairs(lines) do
    local lw = UI.text_size(ctx, line, "regular", UI.size.small + 1)
    draw_text(ctx, dl, "regular", UI.size.small + 1, cx - lw / 2, cy, T.text_dim, line)
    cy = cy + lh + 2
  end
  ImGui.Dummy(ctx, aw, h)
end

--- Dim text button (e.g. "Reset section defaults"). align_right: push it to
--- the right edge of the line.
function UI.footer_link(ctx, label, align_right)
  local tw, th = UI.text_size(ctx, label, "regular", UI.size.small + 1)
  if align_right then
    local avail = ImGui.GetContentRegionAvail(ctx)
    local x, y = ImGui.GetCursorScreenPos(ctx)
    ImGui.SetCursorScreenPos(ctx, x + math.max(0, avail - tw), y)
  end
  local x, y = ImGui.GetCursorScreenPos(ctx)
  local clicked = ImGui.InvisibleButton(ctx, label, tw, th + 4)
  local hovered = ImGui.IsItemHovered(ctx)
  draw_text(ctx, ImGui.GetWindowDrawList(ctx), "regular", UI.size.small + 1, x, y + 2,
    hovered and T.text or T.text_faint, label)
  return clicked
end

return UI
