-- Repeat selected notes within the active MIDI take without changing its source length.
local function stop(message)
  reaper.ShowConsoleMsg("M3 MIDI Duplicate Selected Notes: " .. message .. "\n")
end

local function is_unshared_midi(project, item, take)
  local source = reaper.GetMediaItemTake_Source(take)
  if reaper.GetMediaSourceType(source) ~= "MIDI" or reaper.GetMediaSourceFileName(source, "") ~= "" then
    return false
  end
  local _, guid = reaper.GetSetMediaItemTakeInfo_String(take, "GUID", "", false)
  local ok, chunk = reaper.GetItemStateChunk(item, "", false)
  local take_start = ok and chunk:find("\nGUID " .. guid .. "\n", 1, true)
  if not take_start then return false end

  -- REAPER assigns a pool identifier even to sources that currently have one take.
  local next_take = chunk:find("\nTAKE", take_start + 1, true)
  local take_chunk = chunk:sub(take_start, next_take and next_take - 1)
  local pool = take_chunk:match("\nPOOLEDEVTS ([^\r\n]+)")
  if not pool then return false end

  local occurrences = 0
  for index = 0, reaper.CountMediaItems(project) - 1 do
    local candidate = reaper.GetMediaItem(project, index)
    for take_index = 0, reaper.CountTakes(candidate) - 1 do
      if reaper.TakeIsMIDI(reaper.GetTake(candidate, take_index)) then
        local read, candidate_chunk = reaper.GetItemStateChunk(candidate, "", false)
        if not read then return false end
        for candidate_pool in candidate_chunk:gmatch("\nPOOLEDEVTS ([^\r\n]+)") do
          if candidate_pool == pool then
            occurrences = occurrences + 1
            if occurrences > 1 then return false end
          end
        end
        break
      end
    end
  end
  return occurrences == 1
end

local function main()
  local editor = reaper.MIDIEditor_GetActive()
  if not editor or reaper.MIDIEditor_GetMode(editor) ~= 0 then return end
  local project = reaper.EnumProjects(-1)
  local take = reaper.MIDIEditor_GetTake(editor)
  if not take or not reaper.ValidatePtr2(project, take, "MediaItem_Take*")
      or reaper.MIDI_EnumSelNotes(take, -1) == -1 then return end
  local item = reaper.GetMediaItemTake_Item(take)
  if reaper.GetMediaItemInfo_Value(item, "C_LOCK") ~= 0 then
    return stop("Unlock the active MIDI item first.")
  end
  if reaper.GetMediaItemInfo_Value(item, "B_LOOPSRC") ~= 0 or not is_unshared_midi(project, item, take) then
    return stop("Use an unpooled, in-project MIDI item with Loop source off.")
  end

  local selected, lanes = {}, {}
  local first, last = math.huge, -math.huge
  local _, count = reaper.MIDI_CountEvts(take)
  for index = 0, count - 1 do
    local ok, is_selected, muted, start_ppq, end_ppq, channel, pitch, velocity = reaper.MIDI_GetNote(take, index)
    if not ok then return stop("The MIDI notes could not be read.") end
    local lane = channel * 128 + pitch
    local note = {
      index = index, muted = muted, start_ppq = start_ppq, end_ppq = end_ppq,
      channel = channel, pitch = pitch, velocity = velocity, lane = lane,
    }
    lanes[lane] = lanes[lane] or {}
    table.insert(lanes[lane], note)
    if is_selected then
      selected[#selected + 1] = note
      first = math.min(first, start_ppq)
      last = math.max(last, end_ppq)
    end
  end
  if last <= first then return end

  local offset = last - first
  local grid = reaper.MIDI_GetGrid(take)
  if reaper.GetToggleCommandStateEx(32060, 1014) == 1 and grid > 0 then
    local grid_ticks = reaper.MIDI_GetPPQPosFromProjQN(take, grid) - reaper.MIDI_GetPPQPosFromProjQN(take, 0)
    if grid_ticks > 0 then
      -- Round the phrase duration up to a grid interval, preserving its pickup and swing.
      offset = math.floor(math.ceil(offset / grid_ticks - 1e-9) * grid_ticks + 0.5)
    end
  end

  local position = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
  local duration = reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
  local item_start = reaper.MIDI_GetPPQPosFromProjTime(take, position)
  local item_end = reaper.MIDI_GetPPQPosFromProjTime(take, position + duration)
  local source_length, is_qn = reaper.GetMediaSourceLength(reaper.GetMediaItemTake_Source(take))
  local rate = reaper.GetMediaItemTakeInfo_Value(take, "D_PLAYRATE")
  local source_start_qn = reaper.MIDI_GetProjQNFromPPQPos(take, 0)
  local source_end = is_qn and reaper.MIDI_GetPPQPosFromProjQN(take, source_start_qn + source_length / rate)
  if not source_end or first < math.max(0, item_start) - 1e-6
      or last + offset > math.min(item_end, source_end) + 1e-6 then
    return stop("The repeat needs more room inside the active MIDI item.")
  end

  -- An overlap on the same pitch and channel can re-pair MIDI note-ons and note-offs.
  for _, note in ipairs(selected) do
    for _, existing in ipairs(lanes[note.lane]) do
      if note.start_ppq + offset < existing.end_ppq and note.end_ppq + offset > existing.start_ppq then
        return stop("The repeat would overlap an existing note of the same pitch and channel.")
      end
    end
  end

  local ok, original = reaper.MIDI_GetAllEvts(take)
  if not ok then return stop("The MIDI source could not be read.") end

  reaper.Undo_BeginBlock2(project)
  reaper.MIDI_DisableSort(take)
  local changed = true
  for _, note in ipairs(selected) do
    changed = reaper.MIDI_SetNote(take, note.index, false, nil, nil, nil, nil, nil, nil, true)
    if not changed then break end
  end
  if changed then
    for _, note in ipairs(selected) do
      changed = reaper.MIDI_InsertNote(take, true, note.muted, note.start_ppq + offset, note.end_ppq + offset,
        note.channel, note.pitch, note.velocity, true)
      if not changed then break end
    end
  end
  if not changed then reaper.MIDI_SetAllEvts(take, original) end
  reaper.MIDI_Sort(take)
  reaper.Undo_EndBlock2(project, "M3: Duplicate selected MIDI notes", -1)
  reaper.UpdateArrange()
  if not changed then stop("REAPER could not write the repeat.") end
end

main()
