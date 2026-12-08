-- A quick menu at the mouse to pick the pitch algorithm and "Preserve pitch" for the
-- selected items. For an algorithm's options, use Pitch Mode Menu (the window).
local D = {}

-- gfx.showmenu treats some characters as markup.
local function label(text)
  text = tostring(text):gsub("|", "/"):gsub("&", "&&")
  if text:match("^[!#<>]") then text = " " .. text end
  return text
end

-- Returns the menu text and, for each clickable item in order, what it does.
-- Separators don't count as items in gfx.showmenu.
function D.build_menu(P, modes, current, preserve)
  local current_mode = P.decode(current)
  local parts, choices = {}, {}
  local function add(text, choice, ticked)
    parts[#parts + 1] = (ticked and "!" or "") .. text
    choices[#choices + 1] = choice
  end
  add("Preserve pitch when changing rate", P.PRESERVE, preserve)
  parts[#parts + 1] = ""
  add("Project default", { value = -1, name = "Project default" }, current_mode == -1)
  for _, entry in ipairs(modes) do
    -- Each take keeps its own option if it already uses this algorithm.
    add(label(entry.name), { mode = entry.mode, name = entry.name }, current_mode == entry.mode)
  end
  parts[#parts + 1] = ""
  add("More options in Item Properties...", "more")
  return table.concat(parts, "|"), choices
end

-- The window script holds the pitch logic; load it without opening its window.
function D.load_logic(directory)
  for _, path in ipairs({ directory .. "M3_Edit_Pitch Mode Menu.lua",
      directory .. "../M3 Scripts/M3 Edit/M3_Edit_Pitch Mode Menu.lua" }) do
    local chunk = loadfile(path, "t", setmetatable({ reaper = false }, { __index = _G }))
    if chunk then return chunk() end
  end
end

if not reaper then return D end

local api = reaper
local title = "M3 Pitch Mode Menu Dropdown"
local P = D.load_logic(debug.getinfo(1, "S").source:match("^@(.+[/\\])"))
if not P then
  api.ShowMessageBox("Can't find M3_Edit_Pitch Mode Menu.lua beside this script. Reinstall M3 Workflow.", title, 0)
  return
end

local takes = P.selected_takes(api)
if #takes == 0 then
  api.ShowMessageBox("Select one or more audio items first.", title, 0)
  return
end
local value, preserve = P.state(api, takes)
local menu, choices = D.build_menu(P, P.modes(api), value, preserve)

-- A hidden window at the mouse, so the menu opens there.
local x, y = api.GetMousePosition()
gfx.init(title, 0, 0, 0, x, y)
gfx.x, gfx.y = gfx.screentoclient(x, y)
local picked = gfx.showmenu(menu)
gfx.quit()

local choice = choices[picked]
if not choice then return end
if choice == "more" then
  api.Main_OnCommand(40009, 0) -- Item properties: Show media item properties
  return
end
api.Undo_BeginBlock()
local undo_name = P.apply(api, takes, choice)
api.UpdateArrange()
api.Undo_EndBlock(undo_name or "Set pitch mode", -1)
