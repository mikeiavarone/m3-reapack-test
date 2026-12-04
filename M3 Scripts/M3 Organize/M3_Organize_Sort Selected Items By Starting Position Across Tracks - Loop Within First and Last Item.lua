-- @description M3 Sort Selected Items By Starting Position Across Tracks - Loop Within First and Last Item
-- @author M3
-- @version 2.0
-- @changelog
--   Crossfaded items stay together as one step of the staircase.
--   Never drops an item on top of another item; a step that fits nowhere gets a new track below the others.
--   Leaves locked items in place.
-- @about
--   Deals the selected items out in start-time order across the tracks they
--   already use, wrapping back to the top track. Items crossfaded on the
--   same track move together. Needs the M3 _Lib folder.

--[[
  M3_Organize_Sort Selected Items By Starting Position Across Tracks - Loop Within First and Last Item.lua  (v2.0)
  The rules live in _Lib/M3_Staircase.lua (tests: _Tests/M3_Staircase Tests.lua).
  v1 (in git history) dealt out every item on its own, which split crossfades, and could stack items on top of each other.
]]

local lib = (debug.getinfo(1, "S").source:match("^@(.*[/\\])") or "") .. "../_Lib/"
local f = io.open(lib .. "M3_Staircase.lua", "r")
if not f then
  reaper.ShowMessageBox("This script needs M3_Staircase.lua in the M3 _Lib folder:\n" .. lib, "M3: library missing", 0)
  return
end
f:close()
return dofile(lib .. "M3_Staircase.lua").run({ mode = "loop", undo = "M3: Sort selected items, loop within tracks" })
