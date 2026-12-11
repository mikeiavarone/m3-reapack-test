-- @description M3 Move Selected Tracks Down a Folder Level
-- @author M3
-- @version 1.0
-- @about
--   Moves each selected track (with its children) into the track above it at the same level, as its last child. That track becomes a folder if it wasn't.
--   Needs the M3 _Lib folder.

--[[
  M3_Organize_Move Selected Tracks Down a Folder Level.lua  (v1.0, Beta)
  The rules live in _Lib/M3_Track Hierarchy.lua (tests: _Tests/M3_Track Hierarchy Tests.lua).
  One undo point; nothing happens (and no undo point) when no track can move.
]]

local dir = debug.getinfo(1, "S").source:match("^@(.*[/\\])") or ""
for _, lib in ipairs({ dir .. "_Lib/", dir .. "../_Lib/" }) do
  local f = io.open(lib .. "M3_Track Hierarchy.lua", "r")
  if f then
    f:close()
    return dofile(lib .. "M3_Track Hierarchy.lua").run("indent")
  end
end
reaper.ShowMessageBox("This script needs M3_Track Hierarchy.lua in the M3 _Lib folder next to it.", "M3: library missing", 0)
