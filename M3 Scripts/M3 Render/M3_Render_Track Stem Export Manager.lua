--[[
  M3_Render_Track Stem Export Manager.lua  (Beta)

  Like Region Stem Export Manager, for sessions kept under one mix bus:
  each track selected in REAPER becomes a stem (exactly the selection,
  folder tracks included), instead of a saved list of stem buses. The
  assets are still the selected NVK folder items, and every other option
  works the same.

  This file only starts M3_Render_Region Stem Export Manager.lua (same
  folder) in its "tracks" variant, so both tools share one engine.
--]]

local dir = debug.getinfo(1, "S").source:match("@(.+[/\\])") or ""
local main = dir .. "M3_Render_Region Stem Export Manager.lua"
local f = io.open(main, "r")
if not f then
  reaper.ShowMessageBox("M3 Track Stem Export Manager needs M3_Render_Region Stem Export Manager.lua "
    .. "in the same folder (M3 Render), which does the exporting.", "Missing Region Stem Export Manager", 0)
  return
end
f:close()
M3_STEM_EXPORT_VARIANT = "tracks"
dofile(main)
