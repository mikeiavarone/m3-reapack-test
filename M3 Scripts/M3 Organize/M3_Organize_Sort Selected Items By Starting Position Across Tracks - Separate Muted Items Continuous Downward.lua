-- @description M3 Sort Selected Items By Starting Position Across Tracks - Separate Muted Items Continuous Downward
-- @author M3
-- @version 2.0
-- @changelog
--   Crossfaded items stay together as one step of the staircase.
--   Never drops an item on top of another item; it skips down to the next free track.
--   Skips folder and hidden tracks, leaves locked items in place.
-- @about
--   Arranges the selected items in a downward staircase, in order of start
--   time, starting at the topmost track that holds a selected item. Unmuted
--   items come first; after one empty track, the muted items follow in the
--   same pattern. Items crossfaded on the same track move together.
--   Needs the M3 _Lib folder.

--[[
  M3_Organize_Sort Selected Items By Starting Position Across Tracks - Separate Muted Items Continuous Downward.lua  (v2.0)
  The rules live in _Lib/M3_Staircase.lua (tests: _Tests/M3_Staircase Tests.lua).
  v1 (in git history) put every item on its own track, which split crossfades, and could drop items on top of unselected items.
]]

local lib = (debug.getinfo(1, "S").source:match("^@(.*[/\\])") or "") .. "../_Lib/"
local f = io.open(lib .. "M3_Staircase.lua", "r")
if not f then
  reaper.ShowMessageBox("This script needs M3_Staircase.lua in the M3 _Lib folder:\n" .. lib, "M3: library missing", 0)
  return
end
f:close()
return dofile(lib .. "M3_Staircase.lua").run({ mode = "down", split_muted = true, undo = "M3: Sort selected items downward, muted separate" })
