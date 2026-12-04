-- MIDI and transport operations for M3 Piano Roll. No editor window is created here.
local M = {}

function M.clamp(value, first, last)
  return math.max(first, math.min(last, value))
end

function M.round(value)
  return math.floor(value + .5)
end

function M.target(api)
  local project = api.EnumProjects(-1)
  if api.CountSelectedMediaItems(project) ~= 1 then return project end
  local item = api.GetSelectedMediaItem(project, 0)
  local take = api.GetActiveTake(item)
  if take and api.TakeIsMIDI(take) then return project, item, take end
  return project
end

local function unique_pool(api, project, item, take)
  local _, guid = api.GetSetMediaItemTakeInfo_String(take, "GUID", "", false)
  local ok, chunk = api.GetItemStateChunk(item, "", false)
  local first = ok and chunk:find("\nGUID " .. guid .. "\n", 1, true)
  if not first then return false end
  local next_take = chunk:find("\nTAKE\n", first) or chunk:find("\nTAKE SEL\n", first)
  local pool = chunk:sub(first, next_take and next_take - 1):match("\nPOOLEDEVTS (%b{})")
  if not pool then return false end

  -- Even unshared REAPER MIDI sources have a pool GUID. Count actual uses.
  local count = 0
  for index = 0, api.CountMediaItems(project) - 1 do
    local candidate = api.GetMediaItem(project, index)
    for take_index = 0, api.CountTakes(candidate) - 1 do
      if api.TakeIsMIDI(api.GetTake(candidate, take_index)) then
        local read, data = api.GetItemStateChunk(candidate, "", false)
        if not read then return false end
        for other_pool in data:gmatch("\nPOOLEDEVTS (%b{})") do
          if other_pool == pool then
            count = count + 1
            if count > 1 then return false end
          end
        end
        break
      end
    end
  end
  return count == 1
end

local function edit_block(api, project, item, take, source)
  if api.GetMediaItemInfo_Value(item, "C_LOCK") ~= 0 then return "Unlock the MIDI item to edit." end
  if api.GetMediaItemInfo_Value(item, "B_LOOPSRC") ~= 0 then
    return "Turn off Loop source in Item Properties to edit."
  end
  local source_type = api.GetMediaSourceType(source)
  if source_type == "MIDIPOOL" then return "Use an unpooled MIDI item to edit." end
  if source_type ~= "MIDI" or api.GetMediaSourceFileName(source, "") ~= "" then
    return "Use an in-project MIDI source to edit."
  end
  if not unique_pool(api, project, item, take) then return "Use an unpooled MIDI item to edit." end
end

function M.read(api, project, item, take)
  local position = api.GetMediaItemInfo_Value(item, "D_POSITION")
  local duration = api.GetMediaItemInfo_Value(item, "D_LENGTH")
  local source = api.GetMediaItemTake_Source(take)
  local source_length, in_beats = api.GetMediaSourceLength(source)
  local rate = api.GetMediaItemTakeInfo_Value(take, "D_PLAYRATE")
  local source_start_qn = api.MIDI_GetProjQNFromPPQPos(take, 0)
  local start_tick = api.MIDI_GetPPQPosFromProjTime(take, position)
  local end_tick = api.MIDI_GetPPQPosFromProjTime(take, position + duration)
  local source_end = in_beats and api.MIDI_GetPPQPosFromProjQN(take, source_start_qn + source_length / rate)
  local editable_start = math.max(0, math.ceil(start_tick - 1e-6))
  local editable_end = math.floor(math.min(end_tick, source_end or end_tick) + 1e-6)
  local ok, hash = api.MIDI_GetHash(take, false)
  local reason = edit_block(api, project, item, take, source)
  if not ok or not in_beats or editable_end <= editable_start then
    reason = reason or "This MIDI source has no editable range."
  end

  local notes = {}
  local _, count, controller_count = api.MIDI_CountEvts(take)
  for index = 0, count - 1 do
    local read, _, muted, first, last, channel, pitch, velocity = api.MIDI_GetNote(take, index)
    if read then
      notes[#notes + 1] = {
        index = index, first = first, last = last, pitch = pitch, velocity = velocity,
        channel = channel, muted = muted,
      }
    else
      reason = "REAPER could not read all MIDI notes."
    end
  end
  local track = api.GetMediaItem_Track(item)
  local _, track_name = api.GetTrackName(track)
  local take_name = api.GetTakeName(take)
  local changes = api.GetProjectStateChangeCount(project)
  return {
    project = project, item = item, take = take, notes = notes, controller_count = controller_count, hash = hash,
    changes = changes, reason = reason, first = editable_start, last = editable_end,
    track = track, source_start_qn = source_start_qn,
    source_end_qn = in_beats and source_start_qn + source_length / rate,
    start_qn = api.TimeMap2_timeToQN(project, position),
    end_qn = api.TimeMap2_timeToQN(project, position + duration),
    name = take_name ~= "" and take_name or track_name,
  }
end

function M.current(api, take_state)
  local project, item, take = M.target(api)
  if project ~= take_state.project or item ~= take_state.item or take ~= take_state.take
      or api.GetProjectStateChangeCount(project) ~= take_state.changes then
    return false
  end
  local ok, hash = api.MIDI_GetHash(take, false)
  return ok and hash == take_state.hash
end

function M.grid_qn(qn, anchor, grid, nearest)
  local units = (qn - anchor) / grid
  return anchor + (nearest and M.round(units) or math.floor(units + 1e-9)) * grid
end

function M.tick_at(api, state, qn, grid, round)
  if grid then qn = M.grid_qn(qn, state.start_qn, grid, round) end
  return M.round(api.MIDI_GetPPQPosFromProjQN(state.take, qn))
end

local function grid_position(api, state, tick, grid)
  local qn = api.MIDI_GetProjQNFromPPQPos(state.take, tick)
  local aligned = M.grid_qn(qn, state.start_qn, grid, true)
  return M.tick_at(api, state, aligned) == tick and aligned or qn
end

function M.grid_shift(api, state, tick, grid, steps)
  local qn = grid_position(api, state, tick, grid)
  return M.tick_at(api, state, qn + steps * grid) - tick
end

function M.grid_span_steps(api, state, first, last, grid)
  local span = grid_position(api, state, last, grid) - grid_position(api, state, first, grid)
  local steps = math.max(1, math.ceil(span / grid - 1e-9))
  if first + M.grid_shift(api, state, first, grid, steps) < last then steps = steps + 1 end
  return steps
end

function M.contained(note, state)
  return note.first >= state.first and note.last <= state.last
end

local function within(value, bounds)
  return not bounds or (value >= bounds[1] and value <= bounds[2])
end

function M.find_notes(notes, filters, to_qn)
  local matches = {}
  for _, note in ipairs(notes) do
    local onset = to_qn(note.first)
    local duration = filters.duration and M.round((to_qn(note.last) - onset) * 1e6) / 1e6
    if within(note.pitch, filters.pitch) and within(note.velocity, filters.velocity)
        and within(duration, filters.duration)
        and (not filters.time or (onset >= filters.time[1] and onset < filters.time[2])) then
      matches[#matches + 1] = note
    end
  end
  return matches
end

function M.velocity_ramp(notes, start_velocity, end_velocity, to_qn)
  local first, last = math.huge, -math.huge
  for _, note in ipairs(notes) do
    local onset = to_qn(note.first)
    first, last = math.min(first, onset), math.max(last, onset)
  end
  if last <= first then return nil end
  local edits = {}
  for _, note in ipairs(notes) do
    local t = (to_qn(note.first) - first) / (last - first)
    local velocity = M.round(start_velocity + t * (end_velocity - start_velocity))
    if velocity ~= note.velocity then
      local edit = M.copy(note)
      edit.velocity = velocity
      edits[#edits + 1] = edit
    end
  end
  return edits
end

function M.selected(notes, selection)
  local result = {}
  for _, note in ipairs(notes) do
    if selection[note.index] then result[#result + 1] = note end
  end
  return result
end

function M.move(notes, delta, pitch_delta, first, last)
  local low, high, low_pitch, high_pitch = first - last, last - first, -127, 127
  for _, note in ipairs(notes) do
    low = math.max(low, first - note.first)
    high = math.min(high, last - note.last)
    low_pitch = math.max(low_pitch, -note.pitch)
    high_pitch = math.min(high_pitch, 127 - note.pitch)
  end
  if low > high then return {} end
  delta = M.clamp(delta, low, high)
  pitch_delta = M.clamp(pitch_delta, low_pitch, high_pitch)
  local edits = {}
  for _, note in ipairs(notes) do
    if delta ~= 0 or pitch_delta ~= 0 then
      local edit = M.copy(note)
      edit.first, edit.last, edit.pitch = note.first + delta, note.last + delta, note.pitch + pitch_delta
      edits[#edits + 1] = edit
    end
  end
  return edits
end

function M.copy(note)
  return {
    index = note.index, first = note.first, last = note.last, pitch = note.pitch,
    velocity = note.velocity, channel = note.channel, muted = note.muted,
  }
end

function M.resize(notes, edge, delta, first, last)
  local low, high = first - last, last - first
  for _, note in ipairs(notes) do
    if edge == "first" then
      low = math.max(low, first - note.first)
      high = math.min(high, note.last - note.first - 1)
    else
      low = math.max(low, note.first - note.last + 1)
      high = math.min(high, last - note.last)
    end
  end
  if low > high then return {} end
  delta = M.clamp(delta, low, high)
  local edits = {}
  for _, note in ipairs(notes) do
    if delta ~= 0 then
      local edit = M.copy(note)
      edit[edge] = edit[edge] + delta
      edits[#edits + 1] = edit
    end
  end
  return edits
end

local function overlaps(a, b)
  return a.pitch == b.pitch and a.channel == b.channel and a.first < b.last and b.first < a.last
end

local function validate(state, edits)
  local replaced, lanes, original = {}, {}, {}
  for _, note in ipairs(state.notes) do original[note.index] = note end
  for _, edit in ipairs(edits) do
    if edit.index then replaced[edit.index] = true end
    if not edit.delete and (edit.first < state.first or edit.last > state.last or edit.first >= edit.last) then
      return "The edit extends beyond the MIDI item."
    end
  end

  local function add(note)
    local lane = note.channel * 128 + note.pitch
    lanes[lane] = lanes[lane] or {}
    table.insert(lanes[lane], note)
  end
  for _, note in ipairs(state.notes) do
    if not replaced[note.index] then add(note) end
  end
  for _, edit in ipairs(edits) do
    if not edit.delete then
      for _, note in ipairs(lanes[edit.channel * 128 + edit.pitch] or {}) do
        -- A velocity-only change should leave an existing overlap alone.
        local old = original[edit.index]
        local other = original[note.index]
        if overlaps(edit, note) and not (old and other and overlaps(old, other)
            and edit.first == old.first and edit.last == old.last
            and note.first == other.first and note.last == other.last) then
          return "The edit overlaps notes of the same pitch and channel."
        end
      end
      add(edit)
    end
  end
end

function M.apply(api, state, edits, title)
  if #edits == 0 then return false end
  if not M.current(api, state) then return false, "The MIDI item changed. Edit cancelled." end
  local fresh = M.read(api, state.project, state.item, state.take)
  local error_message = fresh.reason or validate(fresh, edits)
  if error_message then return false, error_message end
  local take, project = fresh.take, fresh.project
  local read, original = api.MIDI_GetAllEvts(take)
  if not read then return false, "REAPER could not read the MIDI source." end
  local deleted = {}

  api.Undo_BeginBlock2(project)
  local wrote, detail = xpcall(function()
    api.MIDI_DisableSort(take)
    for _, edit in ipairs(edits) do
      if edit.delete then
        deleted[#deleted + 1] = edit.index
      elseif edit.index then
        assert(api.MIDI_SetNote(take, edit.index, nil, nil, edit.first, edit.last, nil,
          edit.pitch, edit.velocity, true))
      end
    end
    table.sort(deleted, function(a, b) return a > b end)
    for _, index in ipairs(deleted) do assert(api.MIDI_DeleteNote(take, index)) end
    for _, edit in ipairs(edits) do
      if not edit.index then
        assert(api.MIDI_InsertNote(take, false, edit.muted, edit.first, edit.last,
          edit.channel, edit.pitch, edit.velocity, true))
      end
    end
    api.MIDI_Sort(take)
  end, debug.traceback)
  if not wrote then
    local restored = api.MIDI_SetAllEvts(take, original)
    api.MIDI_Sort(take)
    api.ShowConsoleMsg(detail .. "\n")
    error_message = restored and "REAPER rejected the edit. The MIDI was restored."
      or "REAPER rejected the edit. Use Undo to restore the MIDI."
  end
  api.Undo_EndBlock2(project, wrote and ("M3 Piano Roll: " .. title) or "M3 Piano Roll: Restore MIDI", -1)
  api.UpdateArrange()
  return wrote, error_message
end

local function transport_state(api, project)
  local first, last = api.GetSet_LoopTimeRange2(project, false, true, 0, 0, false)
  local selection_start, selection_end = api.GetSet_LoopTimeRange2(project, false, false, 0, 0, false)
  return { first, last, api.GetSetRepeatEx(project, -1), selection_start, selection_end }
end

function M.owns_loop(api, session)
  local current = transport_state(api, session.project)
  for index, value in ipairs(session.applied) do
    if math.abs(current[index] - value) > 1e-7 then return false end
  end
  return true
end

function M.update_loop(api, session, first_qn, last_qn)
  if not M.owns_loop(api, session) then return false end
  local project = session.project
  local first = api.TimeMap2_QNToTime(project, first_qn)
  local last = api.TimeMap2_QNToTime(project, last_qn)
  api.GetSet_LoopTimeRange2(project, true, true, first, last, false)
  api.GetSetRepeatEx(project, 1)
  session.applied = transport_state(api, project)
  return true
end

function M.start_loop(api, project, first, last)
  local previous = transport_state(api, project)
  local session = { project = project, previous = previous, applied = previous }
  if M.update_loop(api, session, first, last) then return session end
end

function M.restore_loop(api, session)
  if not M.owns_loop(api, session) then return false end
  local project, previous = session.project, session.previous
  api.GetSet_LoopTimeRange2(project, true, true, previous[1], previous[2], false)
  api.GetSetRepeatEx(project, previous[3])
  local current = transport_state(api, project)
  if current[4] ~= previous[4] or current[5] ~= previous[5] then
    api.GetSet_LoopTimeRange2(project, true, false, previous[4], previous[5], false)
  end
  return true
end

function M.split(notes, cuts)
  local edits = {}
  for _, note in ipairs(notes) do
    local segment = M.copy(note)
    for _, tick in ipairs(cuts) do
      if tick > segment.first and tick < note.last then
        segment.last = tick
        edits[#edits + 1] = segment
        segment = M.copy(note)
        segment.index, segment.first = nil, tick
      end
    end
    if not segment.index then edits[#edits + 1] = segment end
  end
  return edits
end

function M.join(notes)
  local edits, lanes = {}, {}
  for _, note in ipairs(notes) do
    local lane = note.channel * 128 + note.pitch
    lanes[lane] = lanes[lane] or {}
    table.insert(lanes[lane], note)
  end
  for _, group in pairs(lanes) do
    if #group > 1 then
      table.sort(group, function(a, b)
        if a.first == b.first then return a.index < b.index end
        return a.first < b.first
      end)
      local joined = M.copy(group[1])
      edits[#edits + 1] = joined
      for i = 2, #group do
        joined.last = math.max(joined.last, group[i].last)
        edits[#edits + 1] = { index = group[i].index, delete = true }
      end
    end
  end
  return edits
end

function M.legato(notes, all_notes, limit)
  local edits = {}
  for _, note in ipairs(notes) do
    local last = limit
    for _, next_note in ipairs(notes) do
      if next_note.first > note.first then last = math.min(last, next_note.first) end
    end
    for _, next_note in ipairs(all_notes) do
      if next_note.pitch == note.pitch and next_note.channel == note.channel and next_note.first > note.first then
        last = math.min(last, next_note.first)
      end
    end
    if last > note.first and last ~= note.last then
      local edit = M.copy(note)
      edit.last = last
      edits[#edits + 1] = edit
    end
  end
  return edits
end

function M.stretch(notes, anchor, factor, to_qn, to_tick)
  local edits = {}
  for _, note in ipairs(notes) do
    local edit = M.copy(note)
    edit.first = to_tick(anchor + (to_qn(note.first) - anchor) * factor)
    edit.last = to_tick(anchor + (to_qn(note.last) - anchor) * factor)
    if edit.first ~= note.first or edit.last ~= note.last then edits[#edits + 1] = edit end
  end
  return edits
end

local function overlaps_extension(api, state, first, last)
  for i = 0, api.CountTrackMediaItems(state.track) - 1 do
    local item = api.GetTrackMediaItem(state.track, i)
    local start = api.GetMediaItemInfo_Value(item, "D_POSITION")
    local finish = start + api.GetMediaItemInfo_Value(item, "D_LENGTH")
    if item ~= state.item and start < last - 1e-8 and finish > first + 1e-8 then return true end
  end
  return false
end

local function change_item(api, state, title, change)
  if not M.current(api, state) then return false, "The MIDI item changed. Edit cancelled." end
  if state.reason then return false, state.reason end
  local saved, chunk = api.GetItemStateChunk(state.item, "", false)
  if not saved then return false, "REAPER could not snapshot the item." end
  api.Undo_BeginBlock2(state.project)
  local ok, detail = pcall(change)
  if not ok then
    local restored = api.SetItemStateChunk(state.item, chunk, false)
    api.ShowConsoleMsg(tostring(detail) .. "\n")
    detail = restored and "REAPER rejected the change. The item was restored."
      or "REAPER rejected the change. Use Undo to restore the item."
  end
  api.Undo_EndBlock2(state.project, "M3 Piano Roll: " .. title, -1)
  api.UpdateArrange()
  return ok, detail
end

local function controller_key(message, controller, channel)
  return (message * 128 + (controller or 0)) * 16 + channel
end

function M.controller_key(lane, channel)
  return controller_key(lane.message, lane.controller, channel)
end

function M.controller_points(api, state)
  local points = {}
  for index = 0, state.controller_count - 1 do
    local ok, _, muted, tick, message, channel, first, second = api.MIDI_GetCC(state.take, index)
    if ok and (message == 0xB0 or message == 0xD0 or message == 0xE0) then
      local controller = message == 0xB0 and first or nil
      local channel_key = controller_key(message, controller, channel)
      local shape_ok, shape, tension = api.MIDI_GetCCShape(state.take, index)
      local value = message == 0xB0 and second or message == 0xD0 and first or first + second * 128
      points[channel_key] = points[channel_key] or {}
      table.insert(points[channel_key], { index = index, tick = tick, value = value, muted = muted,
        shape = shape_ok and shape or 0, tension = shape_ok and tension or 0 })
    end
  end
  for _, lane in pairs(points) do
    table.sort(lane, function(a, b)
      if a.tick == b.tick then return a.index < b.index end
      return a.tick < b.tick
    end)
  end
  return points
end

function M.edit_controller(api, state, lane, channel, edit)
  if not M.current(api, state) then return false, "The MIDI item changed. Edit cancelled." end
  local fresh = M.read(api, state.project, state.item, state.take)
  if fresh.reason then return false, fresh.reason end
  local points = M.controller_points(api, fresh)[M.controller_key(lane, channel)] or {}
  local original
  for _, point in ipairs(points) do
    if point.index == edit.index then original = point end
  end
  if edit.index and not original then return false, "The MIDI event changed. Edit cancelled." end
  local tick = edit.tick or (original and original.tick)
  if not tick or tick < fresh.first or tick >= fresh.last then return false, "Set the event inside the MIDI item." end

  if not edit.delete then
    for _, point in ipairs(points) do
      if point.tick == tick and point.index ~= edit.index then
        if not original then original = point
        elseif tick ~= original.tick then return false, "This lane already has a point at that position." end
      end
    end
  end
  local index = original and original.index
  local value = edit.value or (original and original.value)
  local shape = edit.shape
  if original and not edit.index and not lane.switch then shape = nil end
  if not edit.delete and not value then return false, "Set a MIDI value for this point." end
  if original and not edit.delete and tick == original.tick and value == original.value
      and (shape == nil or shape == original.shape) then return true end
  return change_item(api, fresh, (edit.delete and "Delete " or "Edit ") .. lane.name, function()
    local take = fresh.take
    local ok, detail = pcall(function()
      if edit.delete then
        assert(api.MIDI_DeleteCC(take, index))
      else
        local first, second
        if lane.message == 0xB0 then first, second = lane.controller, value
        elseif lane.message == 0xD0 then first, second = value, 0
        else first, second = value % 128, value // 128 end
        if index then
          assert(api.MIDI_SetCC(take, index, nil, nil, tick, nil, nil, first, second, true))
        else
          index = fresh.controller_count
          api.MIDI_DisableSort(take)
          assert(api.MIDI_InsertCC(take, false, false, tick, lane.message, channel, first, second))
          local read, _, _, inserted_tick, message, inserted_channel, inserted_first, inserted_second =
            api.MIDI_GetCC(take, index)
          assert(read and inserted_tick == tick and message == lane.message and inserted_channel == channel
            and inserted_first == first and inserted_second == second)
        end
        if shape ~= nil then assert(api.MIDI_SetCCShape(take, index, shape, 0, true)) end
      end
    end)
    api.MIDI_Sort(take)
    if not ok then error(detail, 0) end
  end)
end

function M.trim(api, state, first, last)
  if not api.BR_SetItemEdges then return false, "Item trimming requires SWS." end
  if api.CountTakes(state.item) ~= 1 then return false, "Select an item with one take to trim." end
  if not state.source_end_qn or first < math.max(0, state.source_start_qn) - 1e-8
      or last > state.source_end_qn + 1e-8 or last <= first
      or M.tick_at(api, state, last) <= M.tick_at(api, state, first) then
    return false, "Set item bounds within the MIDI source."
  end
  if math.abs(first - state.start_qn) < 1e-8 and math.abs(last - state.end_qn) < 1e-8 then return true end
  local start_time = api.TimeMap2_QNToTime(state.project, first)
  local end_time = api.TimeMap2_QNToTime(state.project, last)
  return change_item(api, state, "Trim item", function()
    local read, original = api.MIDI_GetAllEvts(state.take)
    assert(read)
    assert(api.BR_SetItemEdges(state.item, start_time, end_time))
    local take = api.GetActiveTake(state.item)
    local ok, buffer = api.MIDI_GetAllEvts(take)
    assert(ok)
    if buffer ~= original then assert(api.MIDI_SetAllEvts(take, original)) end
    -- REAPER can rebase a trimmed source to start at the new left edge.
    local origin = api.MIDI_GetProjQNFromPPQPos(take, 0)
    if math.abs(origin - state.source_start_qn) > 1e-7 then
      local offset = api.GetMediaItemTakeInfo_Value(take, "D_STARTOFFS")
      local rate = api.GetMediaItemTakeInfo_Value(take, "D_PLAYRATE")
      local seconds = api.TimeMap2_QNToTime(state.project, origin)
        - api.TimeMap2_QNToTime(state.project, state.source_start_qn)
      assert(api.SetMediaItemTakeInfo_Value(take, "D_STARTOFFS", offset + seconds * rate))
    end
    local after = M.read(api, state.project, state.item, take)
    assert(math.abs(after.start_qn - first) < 1e-7 and math.abs(after.end_qn - last) < 1e-7)
    assert(math.abs(after.source_start_qn - state.source_start_qn) < 1e-7)
    assert(math.abs(after.source_end_qn - state.source_end_qn) < 1e-7)
  end)
end

function M.double_events(buffer, first, last)
  local retained, copies, tick, cursor = {}, {}, 0, 1
  local terminal
  while cursor <= #buffer do
    local delta, flags, message, next_cursor = string.unpack("i4Bs4", buffer, cursor)
    if delta < 0 then return nil end
    tick, cursor = tick + delta, next_cursor
    local status, data1, data2 = message:byte(1, 3)
    if cursor > #buffer and tick == last and status == 0xB0 and data1 == 123 and data2 == 0 then
      terminal = { tick = last + (last - first), flags = flags, message = message }
    else
      if tick > last then return nil end
      local event = { tick = tick, flags = flags, message = message }
      retained[#retained + 1] = event
      local note_off = status and ((status & 0xF0) == 0x80 or ((status & 0xF0) == 0x90 and data2 == 0))
      if (tick > first or tick == first and not note_off) and (tick < last or note_off) then
        copies[#copies + 1] = { tick = tick + last - first, flags = flags & 0xFE, message = message }
      end
    end
  end
  if not terminal then return nil end
  retained[#retained + 1] = terminal
  local packed, previous, copy_index = {}, 0, 1
  local function pack(event)
    packed[#packed + 1] = string.pack("i4Bs4", event.tick - previous, event.flags, event.message)
    previous = event.tick
  end
  for _, event in ipairs(retained) do
    while copies[copy_index] and copies[copy_index].tick < event.tick do
      pack(copies[copy_index])
      copy_index = copy_index + 1
    end
    if event == terminal then
      while copies[copy_index] do pack(copies[copy_index]); copy_index = copy_index + 1 end
    end
    pack(event)
  end
  return table.concat(packed)
end

function M.double_pattern(api, state)
  if state.reason then return false, state.reason end
  if not M.current(api, state) then return false, "The MIDI item changed. Edit cancelled." end
  if api.CountTakes(state.item) ~= 1 then return false, "Double Pattern requires one take." end
  local start_qn, end_qn = state.start_qn, state.end_qn
  local new_end = end_qn + end_qn - start_qn
  local first, last = M.tick_at(api, state, start_qn), M.tick_at(api, state, end_qn)
  if not state.source_end_qn or math.abs(state.source_end_qn - end_qn) > 1e-7 or first < 0
      or first >= last or math.abs(api.MIDI_GetProjQNFromPPQPos(state.take, first) - start_qn) > 1e-7
      or math.abs(api.MIDI_GetProjQNFromPPQPos(state.take, last) - end_qn) > 1e-7 then
    return false, "Double Pattern requires item edges on MIDI ticks and the right edge at the source end."
  end
  if M.tick_at(api, state, new_end) ~= last + (last - first) then
    return false, "The tempo or meter map changes the number of MIDI ticks in the doubled span."
  end
  for _, note in ipairs(state.notes) do
    if (note.first < first and note.last > first) or (note.first < last and note.last > last) then
      return false, "Move or split notes crossing an item edge before doubling."
    end
  end
  local finish = api.TimeMap2_QNToTime(state.project, new_end)
  if overlaps_extension(api, state, api.TimeMap2_QNToTime(state.project, end_qn), finish) then
    return false, "Double Pattern needs room on the track after the item."
  end
  local read, original = api.MIDI_GetAllEvts(state.take)
  local doubled = read and M.double_events(original, first, last)
  if not doubled then return false, "REAPER could not identify the end of the MIDI source." end
  return change_item(api, state, "Double pattern", function()
    assert(api.MIDI_SetAllEvts(state.take, doubled))
    assert(api.SetMediaItemLength(state.item, finish - api.TimeMap2_QNToTime(state.project, start_qn), false))
    local after = M.read(api, state.project, state.item, state.take)
    assert(math.abs(after.end_qn - new_end) < 1e-7 and math.abs(after.source_end_qn - new_end) < 1e-7)
  end)
end

return M
