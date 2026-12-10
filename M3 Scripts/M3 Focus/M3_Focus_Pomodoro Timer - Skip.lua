-- Skips to the Pomodoro Timer's next phase, like the window's Skip button
-- (running or paused as before; a skipped focus session isn't counted).
-- The work is done by M3_Focus_Pomodoro Timer.lua, which must be in the same folder or in M3 Focus.
local directory = debug.getinfo(1, "S").source:match("^@(.+[/\\])") or ""
for _, path in ipairs({ directory .. "M3_Focus_Pomodoro Timer.lua",
    directory .. "../M3 Scripts/M3 Focus/M3_Focus_Pomodoro Timer.lua" }) do
  if reaper.file_exists(path) then
    M3_POMODORO_COMMAND = "skip"
    dofile(path)
    return
  end
end
reaper.ShowMessageBox("Can't find M3_Focus_Pomodoro Timer.lua beside this script. Reinstall M3 Workflow.", "M3 Pomodoro Timer", 0)
