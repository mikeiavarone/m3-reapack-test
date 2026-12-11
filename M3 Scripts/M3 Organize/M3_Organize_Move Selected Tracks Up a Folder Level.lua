-- @description M3 Move Selected Tracks Up a Folder Level
-- @author M3
-- @version 1.0
-- @about
--   Moves each selected track (with its children) out of its folder, to just after that folder, one level up. A subfolder becomes a folder of its own.
--   Needs the M3 _Lib folder.

--[[
  M3_Organize_Move Selected Tracks Up a Folder Level.lua  (v1.0, Beta)
  The rules live in _Lib/M3_Track Hierarchy.lua (tests: _Tests/M3_Track Hierarchy Tests.lua).
  One undo point; nothing happens (and no undo point) when no track can move.
]]

local dir = debug.getinfo(1, "S").source:match("^@(.*[/\\])") or ""
for _, lib in ipairs({ dir .. "_Lib/", dir .. "../_Lib/" }) do
  local f = io.open(lib .. "M3_Track Hierarchy.lua", "r")
  if f then
    f:close()
    return dofile(lib .. "M3_Track Hierarchy.lua").run("outdent")
  end
end
reaper.ShowMessageBox("This script needs M3_Track Hierarchy.lua in the M3 _Lib folder next to it.", "M3: library missing", 0)
