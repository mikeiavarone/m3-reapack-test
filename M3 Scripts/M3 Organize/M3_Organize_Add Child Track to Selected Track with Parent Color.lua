-- @description M3 Add Child Track to Selected Track with Parent Color
-- @author M3
-- @version 1.0
-- @about
--   Adds a new track inside each selected track, as its last child, in the parent track's color. A track that isn't a folder becomes one. The new track is selected.
--   Needs the M3 _Lib folder.

--[[
  M3_Organize_Add Child Track to Selected Track with Parent Color.lua  (v1.0, Beta)
  The rules live in _Lib/M3_Track Hierarchy.lua (tests: _Tests/M3_Track Hierarchy Tests.lua).
  One undo point; nothing happens (and no undo point) when no track can move.
]]

local dir = debug.getinfo(1, "S").source:match("^@(.*[/\\])") or ""
for _, lib in ipairs({ dir .. "_Lib/", dir .. "../_Lib/" }) do
  local f = io.open(lib .. "M3_Track Hierarchy.lua", "r")
  if f then
    f:close()
    return dofile(lib .. "M3_Track Hierarchy.lua").run("add_child", { parent_color = true })
  end
end
reaper.ShowMessageBox("This script needs M3_Track Hierarchy.lua in the M3 _Lib folder next to it.", "M3: library missing", 0)
