-- Toggles REAPER's low-pass fade on both fades of the selected items: on for both, or off for both.
-- The first selected item decides: if its low pass is on, it's turned off for every
-- selected item; otherwise it's turned on for all of them. The core is _Lib/M3_Fade Filter.lua.
local directory = debug.getinfo(1, "S").source:match("@(.+[/\\])")
local filter = dofile(directory .. "../_Lib/M3_Fade Filter.lua")
filter.run(filter.BOTH, "Toggle low pass on both fades")
