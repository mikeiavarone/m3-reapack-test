-- Starts the Pomodoro Timer, or pauses it if it's running (keeping the time). Opens the window if it's closed.
-- Its toolbar button is lit while the timer runs.
-- The work is done by M3_Focus_Pomodoro Timer.lua, which must be in the same folder or in M3 Focus.
local directory = debug.getinfo(1, "S").source:match("^@(.+[/\\])") or ""
for _, path in ipairs({ directory .. "M3_Focus_Pomodoro Timer.lua",
    directory .. "../M3 Scripts/M3 Focus/M3_Focus_Pomodoro Timer.lua" }) do
  if reaper.file_exists(path) then
    M3_POMODORO_COMMAND = "toggle"
    dofile(path)
    return
  end
end
reaper.ShowMessageBox("Can't find M3_Focus_Pomodoro Timer.lua beside this script. Reinstall M3 Workflow.", "M3 Pomodoro Timer", 0)
