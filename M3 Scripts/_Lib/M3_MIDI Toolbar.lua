-- Read the saved REAPER toolbar and hand off native commands to a verified editor.
local M = { section = 32060 }

function M.parse(contents)
  local section, entries, icons = false, {}, {}
  for line in contents:gmatch("[^\r\n]+") do
    local header = line:match("^%s*%[([^%]]+)%]")
    if header then
      if section then break end
      section = header:lower() == "midi piano roll toolbar"
    elseif section then
      local index, command, label = line:match("^item_(%d+)%s*=%s*(%S+)%s*(.*)$")
      if index then
        local number = tonumber(command)
        if command:sub(1, 1) == "_" or number and (number > 0 or number == -1) then
          entries[#entries + 1] = { index = tonumber(index), command = number or command, label = label }
        end
      else
        local icon_index, icon = line:match("^icon_(%d+)%s*=%s*(.-)%s*$")
        if icon_index and icon ~= "" then icons[tonumber(icon_index)] = icon end
      end
    end
  end
  table.sort(entries, function(a, b) return a.index < b.index end)
  for _, entry in ipairs(entries) do entry.icon = icons[entry.index] end
  return entries
end

function M.resolve(api, entries)
  local section = api.SectionFromUniqueID(M.section)
  for _, entry in ipairs(entries) do
    if entry.command ~= -1 then
      local command = entry.command
      if type(command) == "string" then command = api.NamedCommandLookup(command) end
      local name = command and command > 0 and api.kbd_getTextFromCmd(command, section)
      entry.id = name and name ~= "" and command or nil
      if entry.label == "" then entry.label = name or tostring(entry.command) end
    end
  end
  return entries
end

function M.editor(api, take)
  local editor = api.MIDIEditor_GetActive()
  if editor and api.MIDIEditor_GetMode(editor) == 0 and api.MIDIEditor_GetTake(editor) == take
      and api.MIDIEditor_EnumTakes(editor, 0, true) == take
      and not api.MIDIEditor_EnumTakes(editor, 1, true) then
    return editor
  end
end

function M.selection(api, take)
  local indices = {}
  local index = api.MIDI_EnumSelNotes(take, -1)
  while index >= 0 do
    indices[#indices + 1] = index
    index = api.MIDI_EnumSelNotes(take, index)
  end
  return indices, table.concat(indices, ",")
end

function M.dispatch(api, core, state, selection, id)
  if not id or id == 1005 or id == 1013 then return false, "File actions stay in REAPER." end
  if state.reason or not core.current(api, state) then return false, state.reason or "The MIDI item changed." end
  local project, take = state.project, state.take
  local editor = M.editor(api, take)
  if not editor then
    -- This is the explicit, visible handoff. Never route to the last-focused take without checking it.
    api.Main_OnCommandEx(40153, 0, project)
    editor = M.editor(api, take)
  end
  if not editor then return false, "Open the same MIDI take as the only editable take in REAPER." end
  if not core.current(api, state) then return false, "The MIDI item changed. Try the button again." end

  local indices = M.selection(api, take)
  local native = {}
  for _, index in ipairs(indices) do native[index] = true end
  local before
  for _, note in ipairs(state.notes) do
    local wanted = selection[note.index] == true
    if wanted ~= (native[note.index] == true) then
      if not before then
        local read
        read, before = api.MIDI_GetAllEvts(take)
        if not read then return false, "Could not read the native note selection." end
      end
      if not api.MIDI_SetNote(take, note.index, wanted, nil, nil, nil, nil, nil, nil, true) then
        api.MIDI_SetAllEvts(take, before)
        api.MIDI_Sort(take)
        return false, "Could not pass the note selection to REAPER."
      end
    end
  end
  if before then api.MIDI_Sort(take) end
  if not api.MIDIEditor_OnCommand(editor, id) then
    if before and api.ValidatePtr2(project, take, "MediaItem_Take*") then
      api.MIDI_SetAllEvts(take, before)
      api.MIDI_Sort(take)
    end
    return false, "REAPER could not run this MIDI action."
  end
  return true
end

return M
