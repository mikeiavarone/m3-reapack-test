-- M3 MIDI writing setup. Bind this action in the MIDI Editor section.
local section, snapshot_key = "M3_MIDIWriting", "PreviousMouseModifiers"
local modifiers = {
  { context = "MM_CTX_MIDI_PIANOROLL_CLK", draw = "4 m" }, -- Insert note
  { context = "MM_CTX_MIDI_PIANOROLL", draw = "22 m" }, -- Paint notes
  { context = "MM_CTX_MIDI_NOTE_CLK", draw = "6 m" }, -- Erase note
  { context = "MM_CTX_MIDI_NOTE", draw = "3 m" }, -- Erase notes
}

local function notice(message)
  reaper.ShowConsoleMsg("M3 MIDI Draw Mode: " .. message .. "\n")
end

local snapshot = reaper.GetExtState(section, snapshot_key)
if snapshot ~= "" then
  local previous = {}
  for value in snapshot:gmatch("[^|]+") do
    previous[#previous + 1] = value
  end
  if #previous ~= #modifiers then
    notice("The saved mouse settings could not be read. Restore the MIDI mouse modifiers from your backup.")
    return
  end
  for index, modifier in ipairs(modifiers) do
    -- Keep any assignment the user changed independently while Draw Mode was on.
    if reaper.GetMouseModifier(modifier.context, 0) == modifier.draw then
      reaper.SetMouseModifier(modifier.context, 0, previous[index])
      if reaper.GetMouseModifier(modifier.context, 0) ~= previous[index] then
        notice("Some mouse settings could not be restored. See the M3 MIDI setup guide for recovery.")
        return
      end
    end
  end
  reaper.DeleteExtState(section, snapshot_key, true)
  return
end

local editor = reaper.MIDIEditor_GetActive()
if not editor or reaper.MIDIEditor_GetMode(editor) ~= 0 then return end

local previous = {}
for index, modifier in ipairs(modifiers) do
  local current = reaper.GetMouseModifier(modifier.context, 0)
  if not current or current == "" or current:find("|", 1, true) then
    notice("The current mouse settings could not be saved. Use the paint modifier in the setup guide.")
    return
  end
  previous[index] = current
end

-- Persist before switching so the action can restore settings after a restart.
reaper.SetExtState(section, snapshot_key, table.concat(previous, "|"), true)
for _, modifier in ipairs(modifiers) do
  reaper.SetMouseModifier(modifier.context, 0, modifier.draw)
  if reaper.GetMouseModifier(modifier.context, 0) ~= modifier.draw then
    notice("The draw assignments could not all be applied. Run this action again to restore your settings.")
    return
  end
end
