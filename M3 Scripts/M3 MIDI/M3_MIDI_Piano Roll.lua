-- Dockable MIDI writing editor for one selected REAPER item.
local api = reaper
local title = "M3 Piano Roll"
if not api.ImGui_GetBuiltinPath then
  api.ShowMessageBox("Install ReaImGui 0.10 or newer from ReaPack to open M3 Piano Roll.", title, 0)
  return
end
package.path = api.ImGui_GetBuiltinPath() .. "/?.lua;" .. package.path
local ok, ImGui = pcall(function() return require "imgui" "0.10" end)
if not ok then
  api.ShowMessageBox("Update ReaImGui to version 0.10 or newer in ReaPack.", title, 0)
  return
end

local directory = debug.getinfo(1, "S").source:match("^@(.+[/\\])")
local UI = dofile(directory .. "../_Lib/M3_UI.lua")
local Core = dofile(directory .. "../_Lib/M3_Piano Roll Core.lua")
local Preview = dofile(directory .. "../_Lib/M3_Piano Roll Preview.lua")
local NativeToolbar = dofile(directory .. "../_Lib/M3_MIDI Toolbar.lua")
local ctx = ImGui.CreateContext(title)
UI.attach(ctx, ImGui)

local colors = {
  dark = 0x161D22FF, light = 0x1E282FFF, piano_dark = 0x29333BFF, piano_light = 0xBCC7CAFF,
  lane = 0x12191FFF, line = 0x53656B65, border = 0x627780AC, text = 0xCDD9DDFF,
  black = 0x152229FF, teal = 0x36C8B6FF, muted = 0x658583FF, selected = 0xF4CF83FF,
  loop = 0x256A66FF, loop_on = 0x357F73FF, overlay = 0x57C5BE44, invalid = 0xF2A884FF,
}
local grids = { 4, 2, 1, .5, .25, .125, .0625 }
local grid_names = { "1 bar (4 beats)", "1/2", "1/4", "1/8", "1/16", "1/32", "1/64" }
local black_keys = { [1] = true, [3] = true, [6] = true, [8] = true, [10] = true }
local clamp = Core.clamp
local command_modifier = ImGui.Mod_Super | ImGui.Mod_Ctrl
local view = { grid = 5, snap = true, draw = false, top = 73, focus = false, fit = true }
local target, loop, gesture, status
local selection = {}
local range = {}
local last_poll = 0
local toolbar_visible = api.GetExtState(title, "ShowReaperToolbar") == "1"
local toolbar_entries, toolbar_contents, toolbar_poll = {}, nil, 0
local toolbar_images = {}
local native_watch
local clipboard, caret, time_range, preview_note
local find = {
  pitch = { false, 0, 127 }, velocity = { false, 1, 127 }, duration = { false, 0, 16 },
}
local ramp
local quantize_settings = { strength = 100, mode = "Starts" }
local pitch_names = { "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B" }
local scales = {
  { "Major", { 0, 2, 4, 5, 7, 9, 11 } },
  { "Natural Minor", { 0, 2, 3, 5, 7, 8, 10 } },
  { "Major Pentatonic", { 0, 2, 4, 7, 9 } },
  { "Minor Pentatonic", { 0, 3, 5, 7, 10 } },
  { "Dorian", { 0, 2, 3, 5, 7, 9, 10 } },
  { "Phrygian", { 0, 1, 3, 5, 7, 8, 10 } },
  { "Lydian", { 0, 2, 4, 6, 7, 9, 11 } },
  { "Mixolydian", { 0, 2, 4, 5, 7, 9, 10 } },
  { "Locrian", { 0, 1, 3, 5, 6, 8, 10 } },
}
view.fold, view.tonic, view.scale_index = "All Notes", 0, 1
view.show_outside, view.custom = true, { [0] = true }

local lanes = {
  { id = "velocity", name = "Velocity" },
  { id = "cc1", name = "Mod Wheel", message = 0xB0, controller = 1 },
  { id = "cc11", name = "Expression", message = 0xB0, controller = 11 },
  { id = "cc64", name = "Sustain Pedal", message = 0xB0, controller = 64, switch = true },
  { id = "bend", name = "Pitch Bend", message = 0xE0, maximum = 16383 },
  { id = "pressure", name = "Channel Pressure", message = 0xD0 },
}
local lane_view = {
  channel = 0, shape = 1, custom = 74, scroll = 1, visible = { velocity = true },
  height = tonumber(api.GetExtState(title, "ExpressionLanesHeight")),
}

local function find_cc(number)
  for _, lane in ipairs(lanes) do if lane.controller == number then return lane end end
end

local function add_cc(number)
  local lane = find_cc(number)
  if lane then return lane end
  lane = { id = "cc" .. number, name = "CC " .. number, message = 0xB0, controller = number }
  lanes[#lanes + 1] = lane
  return lane
end

local function store_lanes()
  local fields = { "v1" }
  for _, lane in ipairs(lanes) do
    fields[#fields + 1] = lane.id .. "=" .. (lane_view.visible[lane.id] and "1" or "0")
  end
  api.SetExtState(title, "ExpressionLanes", table.concat(fields, ";"), true)
end

for id, visible in api.GetExtState(title, "ExpressionLanes"):gmatch("(%w+)=([01])") do
  local number = tonumber(id:match("^cc(%d+)$"))
  if number and number <= 119 then add_cc(number) end
  lane_view.visible[id] = visible == "1"
end

local function lane_points(lane)
  if lane_view.target ~= target then
    lane_view.target, lane_view.points = target, Core.controller_points(api, target)
  end
  return lane_view.points[Core.controller_key(lane, lane_view.channel)] or {}
end

local function stop_preview()
  Preview.stop(api, preview_note)
  preview_note = nil
end

local function audition(note, held)
  if not view.preview or not note or note.muted or api.GetPlayStateEx(target.project) ~= 0 then return end
  stop_preview()
  preview_note = Preview.play(api, target.project, target.track, note, held)
  if not preview_note then status = "REAPER could not preview this note." end
end

local function project_open(project)
  local index = 0
  while true do
    local open = api.EnumProjects(index)
    if not open then return false end
    if open == project then return true end
    index = index + 1
  end
end

local function release_loop()
  if loop and project_open(loop.project) then Core.restore_loop(api, loop) end
  loop = nil
end

api.atexit(function()
  stop_preview()
  release_loop()
end)

local function refresh(force)
  local project, item, take = Core.target(api)
  local switching = not target or target.project ~= project or target.item ~= item or target.take ~= take
  if switching then
    release_loop()
    stop_preview()
    caret, time_range = nil, nil
    gesture, status, selection, range, native_watch = nil, nil, {}, {}, nil
    view.fit, view.focus = true, false
    target = item and Core.read(api, project, item, take) or { project = project }
    if item then range = { target.start_qn, target.end_qn } end
  elseif item then
    local now = api.time_precise()
    if force or now - last_poll >= .10 then
      last_poll = now
      if force or not Core.current(api, target) then
        local previous = target
        target = Core.read(api, project, item, take)
        if gesture then
          stop_preview()
          status = "The MIDI item changed. Edit cancelled."
        end
        gesture = nil
        if target.hash ~= previous.hash then
          selection = {}
          if native_watch then native_watch.signature = nil end
        end
        if target.start_qn ~= previous.start_qn or target.end_qn ~= previous.end_qn then
          local first, last = math.max(range[1], target.start_qn), math.min(range[2], target.end_qn)
          if last <= first then first, last = target.start_qn, target.end_qn end
          range = { first, last }
          if loop and not Core.update_loop(api, loop, first, last) then loop = nil end
          time_range = nil
          if caret then caret = clamp(caret, target.start_qn, target.end_qn) end
          view.fit = true
        end
      end
    end
  end
  if item and native_watch then
    local now = api.time_precise()
    if now >= native_watch.next_poll then
      native_watch.next_poll = now + .10
      local indices, signature = NativeToolbar.selection(api, take)
      if signature ~= native_watch.signature then
        selection = {}
        for _, index in ipairs(indices) do selection[index] = true end
        native_watch.signature = signature
      end
    end
  end
  if loop and not Core.owns_loop(api, loop) then
    loop = nil
    status = "REAPER’s loop settings changed."
  end
end

local function note_qn(tick)
  return api.MIDI_GetProjQNFromPPQPos(target.take, tick)
end

local function grid_division(settings)
  settings = settings or view
  local division = grids[settings.grid]
  return settings.triplet and settings.grid > 1 and division * (2 / 3) or division
end

local function grid_name(index, triplet)
  return grid_names[index] .. (triplet and index > 1 and "T" or "")
end

local function tick_at(qn, use_grid, round)
  return Core.tick_at(api, target, qn, use_grid and grid_division(), round)
end

local function selected()
  return Core.selected(target.notes, selection)
end

local function apply(edits, name, select_added)
  if #edits == 0 then return end
  native_watch = nil
  local retain, additions = {}, {}
  local changes = {}
  local function key(note)
    return string.format("%.0f/%.0f/%d/%d", note.first, note.last, note.pitch, note.channel)
  end
  for _, edit in ipairs(edits) do
    if edit.index then changes[edit.index] = edit
    else additions[key(edit)] = true end
  end
  for _, note in ipairs(selected()) do
    local edit = changes[note.index]
    if not edit or not edit.delete then retain[key(edit or note)] = true end
  end
  local written, message = Core.apply(api, target, edits, name)
  status = message
  if not written then
    if not Core.current(api, target) then refresh(true) end
    return false
  end
  refresh(true)
  selection = {}
  for _, note in ipairs(target.notes or {}) do
    if ((select_added == true or select_added == "both") and additions[key(note)])
        or (select_added ~= true and retain[key(note)]) then selection[note.index] = true end
  end
  return true
end

local function update_pitch_rows()
  if gesture then return end
  local signature = table.concat({ view.fold, view.tonic, view.scale_index,
    tostring(view.show_outside), view.custom_revision or 0 }, "/")
  if view.pitch_target == target and view.pitch_signature == signature then return end
  view.pitch_target, view.pitch_signature = target, signature
  local previous = view.pitches
  local used, degrees, pitches, indices = {}, {}, {}, {}
  for _, note in ipairs(target.notes) do
    if note.first < target.last and note.last > target.first then used[note.pitch] = true end
  end
  for _, interval in ipairs(scales[view.scale_index][2]) do degrees[(view.tonic + interval) % 12] = true end
  for pitch = 0, 127 do
    local in_set = view.fold == "Scale" and degrees[pitch % 12] or view.fold == "Custom" and view.custom[pitch % 12]
    if view.fold == "All Notes" or (view.fold == "Used Notes" and (not next(used) or used[pitch]))
        or in_set or ((view.fold == "Scale" or view.fold == "Custom") and view.show_outside and used[pitch]) then
      pitches[#pitches + 1] = pitch
      indices[pitch] = #pitches
    end
  end
  if previous then
    local old_pitch = previous[view.top]
    if old_pitch then
      for i, pitch in ipairs(pitches) do
        view.top = i
        if pitch >= old_pitch then break end
      end
    end
  end
  view.pitches, view.pitch_indices = pitches, indices
  if view.fold ~= "All Notes" then
    for _, note in ipairs(target.notes) do
      if not indices[note.pitch] then selection[note.index] = nil end
    end
  end
end

local function move_in_rows(notes, delta, rows, octave)
  local edits = Core.move(notes, delta, 0, target.first, target.last)
  if rows == 0 then return edits end
  local low, high = -127, 127
  if not octave then
    for _, note in ipairs(notes) do
      local index = view.pitch_indices[note.pitch]
      if not index then return edits end
      low, high = math.max(low, 1 - index), math.min(high, #view.pitches - index)
    end
    rows = clamp(rows, low, high)
    if rows == 0 then return edits end
  end
  local moved = {}
  for _, edit in ipairs(edits) do moved[edit.index] = edit end
  for _, note in ipairs(notes) do
    local pitch = octave and (note.pitch + rows * 12) or view.pitches[view.pitch_indices[note.pitch] + rows]
    if not view.pitch_indices[pitch] then return edits end
  end
  for _, note in ipairs(notes) do
    local edit = moved[note.index] or Core.copy(note)
    if not moved[note.index] then edits[#edits + 1] = edit end
    edit.pitch = octave and note.pitch + rows * 12 or view.pitches[view.pitch_indices[note.pitch] + rows]
  end
  return edits
end

local function row(base, pitch)
  return base.y + (view.top - (view.pitch_indices[pitch] or -1000)) * base.row
end

local function position(base, qn)
  return base.x + (qn - view.first) * view.scale
end

local function qn_at(base, x)
  return view.first + (x - base.x) / view.scale
end

local function pitch_at(base, y)
  return view.pitches[view.top - math.floor((clamp(y, base.y, base.grid_bottom - 1) - base.y) / base.row)]
end

local function fit(base, notes)
  local first, last = target.start_qn, target.end_qn
  if #notes > 0 then
    local low, high = #view.pitches, 0
    first, last = math.huge, -math.huge
    for _, note in ipairs(notes) do
      local index = view.pitch_indices[note.pitch] or view.top
      low, high = math.min(low, index), math.max(high, index)
      first, last = math.min(first, note_qn(note.first)), math.max(last, note_qn(note.last))
    end
    view.top = clamp(math.floor((low + high + base.rows) / 2), base.rows, #view.pitches)
  else
    view.top = clamp((view.pitch_indices[60] or (#view.pitches + 1) // 2) + base.rows // 2, base.rows, #view.pitches)
  end
  local padding = math.max(.03, (last - first) * .035)
  view.first = math.max(target.start_qn - padding, first - padding)
  view.scale = clamp(base.w / math.max(.125, last + padding - view.first), 1, 2200)
end

local function note_bounds(base, note)
  local first, last = position(base, note_qn(note.first)), position(base, note_qn(note.last))
  local top = row(base, note.pitch)
  return first, top + 2, math.max(first + 3, last), top + base.row - 2
end

local function hit_note(base, x, y)
  local pitch = pitch_at(base, y)
  for index = #target.notes, 1, -1 do
    local note = target.notes[index]
    if note.pitch == pitch then
      local left, _, right = note_bounds(base, note)
      if x >= left and x < right then return note, left, right end
    end
  end
end

local function toggle_play()
  stop_preview()
  local playing = api.GetPlayStateEx(target.project)
  if (playing & 4) ~= 0 then return end
  if (playing & 1) ~= 0 then
    api.OnStopButtonEx(target.project)
  else
    if loop then
      local cursor = api.TimeMap2_timeToQN(target.project, api.GetCursorPositionEx(target.project))
      if cursor < range[1] or cursor >= range[2] then
        api.SetEditCurPos2(target.project, api.TimeMap2_QNToTime(target.project, range[1]), false, false)
      end
    end
    api.OnPlayButtonEx(target.project)
  end
end

local function toggle_loop()
  if loop then
    release_loop()
  else
    loop = Core.start_loop(api, target.project, range[1], range[2])
  end
end

local function grid_size(delta)
  view.grid = clamp(view.grid + delta, 1, #grids)
end

local function notes_for_edit()
  local notes = selected()
  if #notes > 0 or not time_range then return notes end
  for _, note in ipairs(target.notes) do
    local onset = note_qn(note.first)
    if view.pitch_indices[note.pitch] and onset >= time_range[1] and onset < time_range[2] then
      notes[#notes + 1] = note
    end
  end
  return notes
end

local function copy_notes(cut)
  local notes, copied, edits = notes_for_edit(), {}, {}
  if #notes == 0 then return end
  local origin = math.huge
  for _, note in ipairs(notes) do origin = math.min(origin, note_qn(note.first)) end
  if time_range and #selected() == 0 then origin = time_range[1] end
  for _, note in ipairs(notes) do
    local copy = Core.copy(note)
    copy.index, copy.first, copy.last = nil, note_qn(note.first) - origin, note_qn(note.last) - origin
    copied[#copied + 1] = copy
    edits[#edits + 1] = { index = note.index, delete = true }
  end
  if not cut or apply(edits, "Cut notes") then clipboard = copied end
end

local function paste_notes()
  if not clipboard then return end
  local anchor = time_range and time_range[1] or caret or target.start_qn
  local edits = {}
  for _, note in ipairs(clipboard) do
    local edit = Core.copy(note)
    edit.first, edit.last = tick_at(anchor + note.first), tick_at(anchor + note.last)
    edits[#edits + 1] = edit
  end
  apply(edits, "Paste notes", true)
end

local function split_notes()
  if not caret and not time_range then return end
  local notes = selected()
  if #notes == 0 then
    for _, note in ipairs(target.notes) do
      if view.pitch_indices[note.pitch] then notes[#notes + 1] = note end
    end
  end
  local cuts = time_range and { tick_at(time_range[1]), tick_at(time_range[2]) } or { tick_at(caret) }
  apply(Core.split(notes, cuts), "Split notes", "both")
end

local function quantize(settings)
  local edits = {}
  local mode = settings and settings.mode or "Starts"
  local strength = settings and settings.strength / 100 or 1
  local function quantized(tick)
    local grid = grid_division(settings)
    local nearest = Core.tick_at(api, target, note_qn(tick), grid, true)
    return Core.round(tick + (nearest - tick) * strength)
  end
  for _, note in ipairs(notes_for_edit()) do
    local edit = Core.copy(note)
    if mode ~= "Ends" then edit.first = quantized(note.first) end
    if mode == "Starts" then edit.last = edit.first + note.last - note.first
    else edit.last = quantized(note.last) end
    if edit.first ~= note.first or edit.last ~= note.last then edits[#edits + 1] = edit end
  end
  apply(edits, "Quantize")
end

local function set_item_bounds(first, last)
  local written, message = Core.trim(api, target, first, last)
  status = message
  if written then refresh(true) end
end

local function double_pattern()
  local written, message = Core.double_pattern(api, target)
  status = message
  if written then refresh(true) end
end

local function repeat_notes()
  local notes, edits = selected(), {}
  if #notes == 0 then return end
  local first, last = math.huge, -math.huge
  for _, note in ipairs(notes) do
    first, last = math.min(first, note.first), math.max(last, note.last)
  end
  local grid = view.snap and grid_division()
  local steps = grid and Core.grid_span_steps(api, target, first, last, grid)
  local offset = last - first
  for _, note in ipairs(notes) do
    local edit = Core.copy(note)
    edit.index = nil
    if grid then
      edit.first = note.first + Core.grid_shift(api, target, note.first, grid, steps)
      edit.last = note.last + Core.grid_shift(api, target, note.last, grid, steps)
    else
      edit.first, edit.last = note.first + offset, note.last + offset
    end
    edits[#edits + 1] = edit
  end
  apply(edits, "Duplicate notes", true)
end

local function pressed(key, repeatable)
  return ImGui.IsKeyPressed(ctx, key, repeatable or false)
end

local function keys(base, mods)
  if not view.focus or gesture or ImGui.IsAnyItemActive(ctx) or not ImGui.IsWindowFocused(ctx)
      or ImGui.IsPopupOpen(ctx, "", ImGui.PopupFlags_AnyPopupId | ImGui.PopupFlags_AnyPopupLevel) then return end
  local cmd = (mods & command_modifier) ~= 0
  local shift = (mods & ImGui.Mod_Shift) ~= 0
  if pressed(ImGui.Key_Space) then toggle_play() end
  if cmd and pressed(ImGui.Key_1) then grid_size(1) end
  if cmd and pressed(ImGui.Key_2) then grid_size(-1) end
  if cmd and pressed(ImGui.Key_3) then view.triplet = not view.triplet end
  if cmd and pressed(ImGui.Key_4) then view.snap = not view.snap end
  if not cmd and pressed(ImGui.Key_Z) then fit(base, selected()) end
  if not cmd and pressed(ImGui.Key_X) then fit(base, {}) end
  if cmd and pressed(ImGui.Key_A) then
    selection = {}
    for _, note in ipairs(target.notes) do
      if view.pitch_indices[note.pitch] then selection[note.index] = true end
    end
  end
  if pressed(ImGui.Key_Escape) then
    stop_preview()
    caret, time_range, view.stretch = nil, nil, false
  end
  if cmd and pressed(ImGui.Key_C) then copy_notes(false) end
  if target.reason then return end
  if cmd and pressed(ImGui.Key_X) then copy_notes(true) end
  if cmd and pressed(ImGui.Key_V) then paste_notes() end
  if cmd and pressed(ImGui.Key_E) then split_notes() end
  if cmd and pressed(ImGui.Key_J) then apply(Core.join(notes_for_edit()), "Join notes") end
  if cmd and (pressed(ImGui.Key_Z) or pressed(ImGui.Key_Y)) then
    if shift or pressed(ImGui.Key_Y) then api.Undo_DoRedo2(target.project)
    else api.Undo_DoUndo2(target.project) end
    refresh(true)
    return
  end
  if not cmd and pressed(ImGui.Key_B) then view.draw = not view.draw end
  if cmd and pressed(ImGui.Key_D) then repeat_notes() end
  if cmd and pressed(ImGui.Key_U) then quantize() end
  local notes = selected()
  if pressed(ImGui.Key_Delete) or pressed(ImGui.Key_Backspace) then
    local edits = {}
    for _, note in ipairs(notes) do edits[#edits + 1] = { index = note.index, delete = true } end
    apply(edits, "Delete notes")
  end
  if #notes == 0 or cmd then return end
  local pitch_delta = (pressed(ImGui.Key_UpArrow, true) and 1 or 0) - (pressed(ImGui.Key_DownArrow, true) and 1 or 0)
  local steps = (pressed(ImGui.Key_RightArrow, true) and 1 or 0) - (pressed(ImGui.Key_LeftArrow, true) and 1 or 0)
  if pitch_delta ~= 0 or steps ~= 0 then
    local anchor = notes[1].first
    for _, note in ipairs(notes) do anchor = math.min(anchor, note.first) end
    local delta = steps ~= 0 and Core.grid_shift(api, target, anchor, grid_division(), steps) or 0
    apply(move_in_rows(notes, delta, pitch_delta, shift), "Move notes")
  end
end

local function edit_menu()
  local reason, notes = target.reason, notes_for_edit()
  local editable, has_notes = not reason, #notes > 0
  if ImGui.MenuItem(ctx, "Copy", "Cmd+C", false, has_notes) then copy_notes(false) end
  if ImGui.MenuItem(ctx, "Cut", "Cmd+X", false, editable and has_notes) then copy_notes(true) end
  if ImGui.MenuItem(ctx, "Paste", "Cmd+V", false, editable and clipboard ~= nil) then paste_notes() end
  ImGui.Separator(ctx)
  if ImGui.MenuItem(ctx, "Find Notes…") then
    find.request, find.target, find.in_time = true, target, false
  end
  if ImGui.MenuItem(ctx, "Split", "Cmd+E", false, editable and (caret ~= nil or time_range ~= nil)) then split_notes() end
  if ImGui.MenuItem(ctx, "Join", "Cmd+J", false, editable and has_notes) then apply(Core.join(notes), "Join notes") end
  if ImGui.MenuItem(ctx, "Legato", nil, false, editable and has_notes) then
    apply(Core.legato(notes, target.notes, time_range and tick_at(time_range[2]) or target.last), "Legato")
  end
  if ImGui.MenuItem(ctx, "Stretch", nil, view.stretch or false, editable and has_notes) then
    view.stretch = not view.stretch
  end
end

local function pitch_controls()
  ImGui.SetNextItemWidth(ctx, 105)
  if ImGui.BeginCombo(ctx, "##pitch-fold", view.fold) then
    for _, mode in ipairs({ "All Notes", "Used Notes", "Scale", "Custom" }) do
      if ImGui.Selectable(ctx, mode, view.fold == mode) then view.fold = mode end
    end
    ImGui.EndCombo(ctx)
  end
  if view.fold ~= "Scale" and view.fold ~= "Custom" then return end
  ImGui.SameLine(ctx)
  if UI.button(ctx, view.fold == "Scale" and (pitch_names[view.tonic + 1] .. " " .. scales[view.scale_index][1])
      or "Pitch classes") then ImGui.OpenPopup(ctx, "##pitch-settings") end
  if ImGui.BeginPopup(ctx, "##pitch-settings") then
    local changed, checked = ImGui.Checkbox(ctx, "Show existing outside notes", view.show_outside)
    if changed then view.show_outside = checked end
    if view.fold == "Scale" then
      if ImGui.BeginCombo(ctx, "Tonic", pitch_names[view.tonic + 1]) then
        for index, name in ipairs(pitch_names) do
          if ImGui.Selectable(ctx, name, view.tonic == index - 1) then view.tonic = index - 1 end
        end
        ImGui.EndCombo(ctx)
      end
      if ImGui.BeginCombo(ctx, "Scale", scales[view.scale_index][1]) then
        for index, scale in ipairs(scales) do
          if ImGui.Selectable(ctx, scale[1], view.scale_index == index) then view.scale_index = index end
        end
        ImGui.EndCombo(ctx)
      end
    else
      local count = 0
      for _ in pairs(view.custom) do count = count + 1 end
      for index, name in ipairs(pitch_names) do
        local pc = index - 1
        ImGui.BeginDisabled(ctx, count == 1 and view.custom[pc] == true)
        local toggled, enabled = ImGui.Checkbox(ctx, name, view.custom[pc] == true)
        ImGui.EndDisabled(ctx)
        if toggled then
          view.custom[pc] = enabled or nil
          view.custom_revision = (view.custom_revision or 0) + 1
        end
        if index % 4 ~= 0 then ImGui.SameLine(ctx) end
      end
    end
    ImGui.EndPopup(ctx)
  end
end

local controller_shapes = { { "Hold", 0 }, { "Linear", 1 }, { "Smooth", 2 } }

local function lane_controls()
  if UI.button(ctx, "Lanes") then ImGui.OpenPopup(ctx, "##expression-lanes") end
  if not ImGui.BeginPopup(ctx, "##expression-lanes") then return end
  for _, lane in ipairs(lanes) do
    local changed, visible = ImGui.Checkbox(ctx, lane.name .. "##" .. lane.id, lane_view.visible[lane.id] or false)
    if changed then
      lane_view.visible[lane.id] = visible
      store_lanes()
    end
  end
  ImGui.Separator(ctx)
  ImGui.SetNextItemWidth(ctx, 96)
  local changed, number = ImGui.InputInt(ctx, "CC number", lane_view.custom, 1, 10)
  if changed then lane_view.custom = clamp(number, 0, 119) end
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Show CC") then
    local lane = add_cc(lane_view.custom)
    lane_view.visible[lane.id] = true
    lane_view.scroll = #lanes
    store_lanes()
  end
  ImGui.SetNextItemWidth(ctx, 96)
  if ImGui.BeginCombo(ctx, "MIDI channel", tostring(lane_view.channel + 1)) then
    for channel = 0, 15 do
      if ImGui.Selectable(ctx, tostring(channel + 1), channel == lane_view.channel) then lane_view.channel = channel end
    end
    ImGui.EndCombo(ctx)
  end
  ImGui.SetNextItemWidth(ctx, 96)
  if ImGui.BeginCombo(ctx, "New points", controller_shapes[lane_view.shape + 1][1]) then
    for _, shape in ipairs(controller_shapes) do
      if ImGui.Selectable(ctx, shape[1], lane_view.shape == shape[2]) then lane_view.shape = shape[2] end
    end
    ImGui.EndCombo(ctx)
  end
  ImGui.EndPopup(ctx)
end

local function toolbar()
  ImGui.BeginDisabled(ctx, target.reason ~= nil)
  if UI.button(ctx, "Draw", nil, nil, view.draw and "primary" or nil) then view.draw = not view.draw end
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Quantize") then quantize() end
  ImGui.EndDisabled(ctx)
  ImGui.SameLine(ctx)
  ImGui.SetNextItemWidth(ctx, 66)
  if ImGui.BeginCombo(ctx, "##grid", grid_name(view.grid, view.triplet)) then
    for index = 1, #grid_names do
      if ImGui.Selectable(ctx, grid_name(index, view.triplet), index == view.grid) then view.grid = index end
    end
    ImGui.Separator(ctx)
    local changed, triplet = ImGui.Checkbox(ctx, "Triplets (Cmd+3)", view.triplet or false)
    if changed then view.triplet = triplet end
    ImGui.EndCombo(ctx)
  end
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Snap", nil, nil, view.snap and "primary" or nil) then view.snap = not view.snap end
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Fit") then view.fit = true end
  ImGui.SameLine(ctx)
  if UI.button(ctx, (api.GetPlayStateEx(target.project) & 1) == 0 and "Play" or "Stop", 53) then toggle_play() end
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Loop Playback", nil, nil, loop and "primary" or nil) then toggle_loop() end

  lane_controls()
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Edit") then ImGui.OpenPopup(ctx, "##edit-notes") end
  if ImGui.BeginPopup(ctx, "##edit-notes") then
    edit_menu()
    ImGui.EndPopup(ctx)
  end
  ImGui.SameLine(ctx)
  ImGui.BeginDisabled(ctx, target.reason ~= nil)
  if UI.button(ctx, "Quantize Settings") then
    if not quantize_settings.grid then
      quantize_settings.grid, quantize_settings.triplet = view.grid, view.triplet
    end
    ImGui.OpenPopup(ctx, "##quantize-settings")
  end
  if ImGui.BeginPopup(ctx, "##quantize-settings") then
    local settings = quantize_settings
    if ImGui.BeginCombo(ctx, "Grid", grid_name(settings.grid, settings.triplet)) then
      for index = 1, #grid_names do
        if ImGui.Selectable(ctx, grid_name(index, settings.triplet), index == settings.grid) then settings.grid = index end
      end
      ImGui.EndCombo(ctx)
    end
    local triplets_changed, triplet = ImGui.Checkbox(ctx, "Triplets", settings.triplet or false)
    if triplets_changed then settings.triplet = triplet end
    local changed, strength = ImGui.SliderInt(ctx, "Strength", settings.strength, 0, 100, "%d%%")
    if changed then settings.strength = strength end
    if ImGui.BeginCombo(ctx, "Adjust", settings.mode) then
      for _, mode in ipairs({ "Starts", "Ends", "Both" }) do
        if ImGui.Selectable(ctx, mode, settings.mode == mode) then settings.mode = mode end
      end
      ImGui.EndCombo(ctx)
    end
    if UI.button(ctx, "Apply") then
      quantize(settings)
      ImGui.CloseCurrentPopup(ctx)
    end
    ImGui.EndPopup(ctx)
  end
  ImGui.EndDisabled(ctx)
  ImGui.SameLine(ctx)
  local can_preview = Preview.available(api)
  ImGui.BeginDisabled(ctx, not can_preview)
  if UI.button(ctx, "Note Preview", nil, nil, view.preview and "primary" or nil) then
    view.preview = not view.preview
    if not view.preview then stop_preview() end
  end
  ImGui.EndDisabled(ctx)
  if ImGui.IsItemHovered(ctx, ImGui.HoveredFlags_AllowWhenDisabled) then
    ImGui.SetTooltip(ctx, can_preview and "Audition notes while transport is stopped."
      or "Note Preview requires SWS with track MIDI preview support.")
  end
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Pattern") then ImGui.OpenPopup(ctx, "##pattern") end
  if ImGui.BeginPopup(ctx, "##pattern") then
    if ImGui.MenuItem(ctx, "Double Pattern", nil, false, not target.reason) then double_pattern() end
    if ImGui.BeginMenu(ctx, "Item Start and End", not target.reason and api.BR_SetItemEdges ~= nil) then
      local bounds = view.trim
      if not bounds or bounds.target ~= target then
        bounds = { target = target, first = target.start_qn, last = target.end_qn }
        view.trim = bounds
      end
      local changed, value = ImGui.InputDouble(ctx, "Start (project beats from zero)", bounds.first, 0, 0, "%.6f")
      if changed then bounds.first = value end
      changed, value = ImGui.InputDouble(ctx, "End (project beats from zero)", bounds.last, 0, 0, "%.6f")
      if changed then bounds.last = value end
      if UI.button(ctx, "Apply Bounds") then
        set_item_bounds(bounds.first, bounds.last)
        ImGui.CloseCurrentPopup(ctx)
      end
      ImGui.EndMenu(ctx)
    end
    if not api.BR_SetItemEdges then ImGui.TextDisabled(ctx, "Item trimming requires SWS.") end
    ImGui.EndPopup(ctx)
  end
  ImGui.SameLine(ctx)
  local pitch_width = (view.fold == "Scale" or view.fold == "Custom") and 265 or 110
  if ImGui.GetContentRegionAvail(ctx) < pitch_width then ImGui.NewLine(ctx) end
  pitch_controls()
end

local function toggle_grid() view.show_grid = view.show_grid == false end
local function toggle_snap() view.snap = not view.snap end

local function mapped_toggle(read, write)
  return { active = read, run = write }
end

local mapped_commands = {
  [1014] = mapped_toggle(function() return view.snap end, toggle_snap),
  [1017] = mapped_toggle(function() return view.show_grid ~= false end, toggle_grid),
  [40009] = { run = quantize, edit = true, detail = "Quick quantize selected note starts in M3." },
  [40469] = { run = quantize, edit = true },
  [40210] = { run = function() grid_size(-1) end },
  [40212] = { run = function() grid_size(1) end },
  [40466] = { run = function() view.fit = true end },
  [40882] = { run = repeat_notes, edit = true },
}

local function read_reaper_toolbar()
  local now = api.time_precise()
  if now < toolbar_poll then return end
  toolbar_poll = now + 1
  local snapshot = io.open(api.GetResourcePath() .. "/reaper-menu.ini", "rb")
  local contents = snapshot and snapshot:read("*a") or ""
  if snapshot then snapshot:close() end
  if contents ~= toolbar_contents then
    toolbar_contents = contents
    toolbar_entries = NativeToolbar.parse(contents)
    toolbar_images = {}
  end
  NativeToolbar.resolve(api, toolbar_entries)
end

local function toolbar_image(name)
  -- Only use loose icons from the resource directory. Theme-embedded icons fall back to text.
  if not name or name:find("[/\\:]") or name:find("..", 1, true) then return end
  if toolbar_images[name] ~= nil then return toolbar_images[name] or nil end
  local path = api.GetResourcePath() .. "/Data/toolbar_icons/" .. name
  local file = io.open(path, "rb")
  if not file then toolbar_images[name] = false; return end
  file:close()
  local ok, image = pcall(ImGui.CreateImage, path, ImGui.ImageFlags_NoErrors)
  if ok and image then ImGui.Attach(ctx, image) end
  toolbar_images[name] = ok and image or false
  return toolbar_images[name] or nil
end

local function execute_toolbar(entry)
  local mapped = mapped_commands[entry.id]
  if mapped then
    mapped.run()
    return
  end
  local snapshot, chosen = target, selection
  -- Native actions can show dialogs or open another window. Run after the ImGui frame.
  api.defer(function()
    local ran, message = NativeToolbar.dispatch(api, Core, snapshot, chosen, entry.id)
    status = message
    if ran and target.item == snapshot.item and target.take == snapshot.take then
      native_watch = { next_poll = 0 }
      refresh(true)
    end
  end)
end

local function mirrored_toolbar()
  read_reaper_toolbar()
  if #toolbar_entries == 0 then
    UI.text_dim(ctx, "Customize REAPER’s MIDI piano roll toolbar to show it here.")
    return
  end
  local editor = NativeToolbar.editor(api, target.take)
  local height = ImGui.GetFrameHeight(ctx) + 19
  if ImGui.BeginChild(ctx, "##reaper-midi-toolbar", 0, height, 0,
      ImGui.WindowFlags_HorizontalScrollbar) then
    for index, entry in ipairs(toolbar_entries) do
      if index > 1 then ImGui.SameLine(ctx) end
      ImGui.PushID(ctx, entry.index)
      if entry.command == -1 then
        ImGui.TextColored(ctx, colors.border, "|")
      else
        local mapped = mapped_commands[entry.id]
        local file_action = entry.id == 1005 or entry.id == 1013
        local disabled = not entry.id or file_action or (not mapped or mapped.edit) and target.reason ~= nil
        local name = entry.label
        local detail
        if not entry.id then detail = "Action unavailable in this REAPER profile."
        elseif file_action then detail = "MIDI file commands stay in REAPER."
        elseif disabled then detail = target.reason
        elseif mapped then detail = mapped.detail or "Runs in M3 Piano Roll."
        else detail = "Runs in REAPER’s MIDI editor on the current take." end
        local active = mapped and mapped.active and mapped.active()
          or not disabled and not mapped and editor and api.GetToggleCommandStateEx(NativeToolbar.section, entry.id) == 1
        ImGui.BeginDisabled(ctx, disabled)
        local image = toolbar_image(entry.icon)
        local clicked
        if image then
          local w, h = ImGui.Image_GetSize(image)
          local sprite = w >= h * 2.7 and w % 3 == 0
          if active then
            ImGui.PushStyleColor(ctx, ImGui.Col_Button, UI.tokens.accent)
          end
          clicked = ImGui.ImageButton(ctx, "##action", image, math.min(46, 16 * (sprite and w / 3 or w) / h),
            16, 0, 0, sprite and 1 / 3 or 1, 1)
          if active then ImGui.PopStyleColor(ctx) end
        else
          clicked = UI.button(ctx, name .. ((mapped or disabled) and "" or " ↗") .. "###action",
            nil, nil, active and "primary" or nil)
        end
        ImGui.EndDisabled(ctx)
        if ImGui.IsItemHovered(ctx, ImGui.HoveredFlags_ForTooltip | ImGui.HoveredFlags_AllowWhenDisabled) then
          ImGui.SetTooltip(ctx, name .. "\n" .. detail)
        end
        if clicked then execute_toolbar(entry) end
      end
      ImGui.PopID(ctx)
    end
    if ImGui.IsWindowHovered(ctx) then
      local vertical, horizontal = ImGui.GetMouseWheel(ctx)
      if vertical ~= 0 and horizontal == 0 then
        ImGui.SetScrollX(ctx, ImGui.GetScrollX(ctx) - vertical * 70)
      end
    end
    ImGui.EndChild(ctx)
  end
end

local function new_note(qn, pitch)
  local grid = grid_division()
  local start = view.snap and Core.grid_qn(qn, target.start_qn, grid, false) or qn
  local first = math.max(target.first, tick_at(start))
  local last = math.min(target.last, tick_at(math.max(start, note_qn(target.first)) + grid))
  if first < last then
    return { first = first, last = last, pitch = pitch, velocity = view.velocity or 96,
      channel = view.channel or 0, muted = false }
  end
end

local function stretch_bounds()
  local notes = notes_for_edit()
  if #notes == 0 then return end
  local first, last = math.huge, -math.huge
  for _, note in ipairs(notes) do
    first = math.min(first, note_qn(note.first))
    last = math.max(last, note_qn(note.last))
  end
  return first, last, notes
end

local function ruler_qn(base, x, mods)
  local snap = view.snap and (mods & command_modifier) == 0
  local qn = clamp(qn_at(base, x), target.start_qn, target.end_qn)
  return clamp(note_qn(tick_at(qn, snap, true)), target.start_qn, target.end_qn)
end

local function lane_at(base, y)
  for _, slot in ipairs(base.lanes) do
    if y >= slot.top and y < slot.bottom then return slot end
  end
end

local function lane_point_y(slot, value)
  return slot.bottom - 5 - value / (slot.lane.maximum or 127) * (slot.bottom - slot.top - 10)
end

local function controller_hit(base, slot, x, y)
  local nearest, distance = nil, 36
  for _, point in ipairs(lane_points(slot.lane)) do
    if point.tick >= target.first and point.tick < target.last then
      local dx = position(base, note_qn(point.tick)) - x
      local dy = lane_point_y(slot, point.value) - y
      if dx * dx + dy * dy <= distance then nearest, distance = point, dx * dx + dy * dy end
    end
  end
  return nearest
end

local function edit_controller(lane, channel, edit)
  local written, message = Core.edit_controller(api, target, lane, channel, edit)
  status = message
  if written then
    local previous_selection = selection
    refresh(true)
    selection = previous_selection
  end
end

local function controller_gesture(base, slot, x, y)
  local point = controller_hit(base, slot, x, y)
  local qn = qn_at(base, x)
  if not point and (qn < target.start_qn or qn >= target.end_qn) then return end
  gesture = { kind = "controller", slot = slot, channel = lane_view.channel, point = point, x = x, y = y }
end

local function begin_gesture(base, x, y, mods)
  local qn, pitch = qn_at(base, x), pitch_at(base, y)
  local shift = (mods & ImGui.Mod_Shift) ~= 0
  if y < base.time_y then
    local left, right = position(base, range[1]), position(base, range[2])
    local edge = math.abs(x - left) < 9 and 1 or math.abs(x - right) < 9 and 2
    if edge then
      gesture = { kind = "loop", edge = edge, range = { range[1], range[2] } }
    else
      local safe_qn = clamp(qn, target.start_qn, target.end_qn)
      api.SetEditCurPos2(target.project, api.TimeMap2_QNToTime(target.project, safe_qn), false, false)
    end
    return
  end
  if y < base.y then
    if view.stretch and not target.reason then
      local first, last, notes = stretch_bounds()
      if first then
        local edge = math.abs(x - position(base, first)) < 8 and first
          or math.abs(x - position(base, last)) < 8 and last
        if edge then
          gesture = { kind = "stretch", anchor = edge == first and last or first, edge = edge, notes = notes, edits = {} }
          return
        end
      end
    end
    gesture = { kind = "time", start = ruler_qn(base, x, mods), x = x }
    return
  end
  if target.reason then return end

  local slot = lane_at(base, y)
  if slot and slot.lane.message then
    controller_gesture(base, slot, x, y)
    return
  end
  if slot then
    local nearest, distance = nil, 7
    -- Draw order and hit order agree when a chord shares one velocity stem.
    for index = #target.notes, 1, -1 do
      local note = target.notes[index]
      local stem_x = position(base, note_qn(note.first))
      local stem_y = lane_point_y(slot, note.velocity)
      local d = math.abs(stem_x - x)
      if view.pitch_indices[note.pitch] and d < distance and y >= stem_y - 7 then nearest, distance = note, d end
    end
    if nearest then
      if not selection[nearest.index] then
        if not shift then selection = {} end
        selection[nearest.index] = true
      end
      gesture = { kind = "velocity", y = y, slot = slot, notes = selected(), edits = {} }
    end
    return
  end

  if y >= base.grid_bottom then return end
  local note, left, right = hit_note(base, x, y)
  if ImGui.IsMouseDoubleClicked(ctx, ImGui.MouseButton_Left) and not view.draw then
    if note then
      apply({ { index = note.index, delete = true } }, "Delete note")
    elseif qn >= target.start_qn and qn < target.end_qn then
      local added = new_note(qn, pitch)
      if added and apply({ added }, "Draw note", true) then audition(added, true) end
    end
    gesture = nil
  elseif view.draw then
    gesture = { kind = "paint", x = x, y = y, pending = {}, edits = {}, erase = note ~= nil }
  elseif note then
    if shift then
      selection[note.index] = not selection[note.index]
      if not selection[note.index] then return end
    elseif not selection[note.index] then
      selection = { [note.index] = true }
    end
    local edge_size = math.min((right - left) * .25, 7)
    local edge = x < left + edge_size and "first" or x > right - edge_size and "last"
    view.velocity, view.channel = note.velocity, note.channel
    gesture = { kind = edge and "resize" or "move", edge = edge, x = x, y = y, qn = qn,
      pitch = pitch, primary = note.index, preview_pitch = pitch, anchor = edge and note[edge] or note.first, notes = selected(), edits = {} }
  else
    time_range = nil
    if not shift then selection = {} end
    gesture = { kind = "marquee", x = x, y = y, keep = selection, edits = {} }
  end
end

local function paint(base, drag, x, y)
  x, y = clamp(x, base.x, base.right), clamp(y, base.y, base.grid_bottom - 1)
  local grid = grid_division()
  local pixels_per_cell = view.scale * grid
  local samples = math.max(1, math.ceil(math.max(math.abs(x - drag.x) / math.max(1, pixels_per_cell / 2),
    math.abs(y - drag.y) / (base.row / 2))))
  for step = 0, samples do
    local px = drag.x + (x - drag.x) * step / samples
    local py = drag.y + (y - drag.y) * step / samples
    local qn = qn_at(base, px)
    if qn >= target.start_qn and qn < target.end_qn then
      local hit = hit_note(base, px, py)
      if drag.erase then
        if hit and not drag.pending[hit.index] then
          drag.pending[hit.index] = true
          drag.edits[#drag.edits + 1] = { index = hit.index, delete = true }
        end
      elseif not hit then
        -- Dragged notes tile the visible grid even when note placement snap is off.
        local step_qn = Core.grid_qn(qn, target.start_qn, grid, false)
        local placed_qn = not view.snap and #drag.edits == 0 and qn or step_qn
        local note = new_note(placed_qn, pitch_at(base, py))
        if note then
          local key = pitch_at(base, py) .. ":" .. step_qn
          if not drag.pending[key] then
            drag.pending[key] = true
            local function overlaps(other)
              return other.pitch == note.pitch and other.channel == note.channel
                and note.first < other.last and other.first < note.last
            end
            local clear = true
            for _, other in ipairs(target.notes) do
              if overlaps(other) then
                clear = false
                break
              end
            end
            if clear then
              for _, other in ipairs(drag.edits) do
                if overlaps(other) then
                  clear = false
                  break
                end
              end
            end
            if clear then
              drag.edits[#drag.edits + 1] = note
              if drag.preview_pitch ~= note.pitch then
                drag.preview_pitch = note.pitch
                audition(note, true)
              end
            end
          end
        end
      end
    end
  end
  drag.x, drag.y = x, y
end

local function update_gesture(base, x, y, mods)
  local drag = gesture
  if drag.kind == "lane-size" then
    drag.height = clamp(Core.round(drag.first_height + drag.y - y), base.lane_min, base.lane_max)
  elseif drag.kind == "paint" then
    paint(base, drag, x, y)
  elseif drag.kind == "controller" then
    local slot, point = drag.slot, drag.point
    if point and math.abs(x - drag.x) < 2 and math.abs(y - drag.y) < 2 then
      drag.edit = nil
      return
    end
    local qn = point and note_qn(point.tick) + (x - drag.x) / view.scale or qn_at(base, x)
    local snap = view.snap and (mods & command_modifier) == 0
    local tick = point and math.abs(x - drag.x) < 2 and point.tick or tick_at(qn, snap, true)
    local maximum = slot.lane.maximum or 127
    local scale = maximum / (slot.bottom - slot.top - 10)
    local value = point and point.value + (drag.y - y) * scale or (slot.bottom - 5 - y) * scale
    value = clamp(Core.round(value), 0, maximum)
    local shape = not point and lane_view.shape or nil
    if slot.lane.switch then
      value = value >= 64 and 127 or 0
      shape = 0
    end
    drag.edit = { index = point and point.index, tick = clamp(tick, target.first, target.last - 1), value = value, shape = shape }
  elseif drag.kind == "velocity" then
    local delta = Core.round((drag.y - y) * 127 / (drag.slot.bottom - drag.slot.top - 10))
    drag.edits = {}
    for _, note in ipairs(drag.notes) do
      local edit = Core.copy(note)
      edit.velocity = clamp(note.velocity + delta, 1, 127)
      if edit.velocity ~= note.velocity then drag.edits[#drag.edits + 1] = edit end
    end
  elseif drag.kind == "loop" then
    local qn = qn_at(base, x)
    local step = view.snap and grid_division() or .01
    if view.snap then qn = Core.grid_qn(qn, target.start_qn, step, true) end
    step = math.min(step, (range[2] - range[1]) / 2)
    if drag.edge == 1 then drag.range[1] = clamp(qn, target.start_qn, range[2] - step)
    else drag.range[2] = clamp(qn, range[1] + step, target.end_qn) end
  elseif drag.kind == "time" then
    if math.abs(x - drag.x) >= 3 then drag.finish = ruler_qn(base, x, mods) else drag.finish = nil end
  elseif drag.kind == "stretch" then
    local edge = ruler_qn(base, x, mods)
    local factor = (edge - drag.anchor) / (drag.edge - drag.anchor)
    drag.edits = factor > 0 and Core.stretch(drag.notes, drag.anchor, factor, note_qn, tick_at) or {}
  elseif drag.kind == "marquee" then
    local left, right = math.min(drag.x, x), math.max(drag.x, x)
    local top, bottom = math.min(drag.y, y), math.max(drag.y, y)
    selection = {}
    for index, value in pairs(drag.keep) do selection[index] = value end
    for _, note in ipairs(target.notes) do
      local x1, y1, x2, y2 = note_bounds(base, note)
      if x1 < right and x2 > left and y1 < bottom and y2 > top then selection[note.index] = true end
    end
    drag.rect = { left, top, right, bottom }
  elseif drag.kind == "move" or drag.kind == "resize" then
    local anchor_qn = note_qn(drag.anchor)
    local use_grid = view.snap and (mods & command_modifier) == 0
    local dest = anchor_qn + (x - drag.x) / view.scale
    local delta = math.abs(x - drag.x) >= 2 and tick_at(dest, use_grid, true) - drag.anchor or 0
    if drag.kind == "move" then
      local row_delta = view.pitch_indices[pitch_at(base, y)] - view.pitch_indices[drag.pitch]
      drag.edits = move_in_rows(drag.notes, delta, row_delta)
      local primary
      for _, edit in ipairs(drag.edits) do if edit.index == drag.primary then primary = edit end end
      local pitch = primary and primary.pitch or drag.pitch
      if pitch ~= drag.preview_pitch then
        drag.preview_pitch = pitch
        if primary then audition(primary, true) else stop_preview() end
      end
    else
      drag.edits = Core.resize(drag.notes, drag.edge, delta, target.first, target.last)
    end
  end
end

local function finish_gesture()
  local drag = gesture
  gesture = nil
  if drag.kind == "lane-size" then
    if drag.height ~= drag.first_height then
      lane_view.height = drag.height
      api.SetExtState(title, "ExpressionLanesHeight", tostring(drag.height), true)
    end
    return
  end
  if drag.kind == "controller" then
    if drag.edit then edit_controller(drag.slot.lane, drag.channel, drag.edit) end
    return
  end
  if drag.kind == "loop" then
    range = drag.range
    if loop and not Core.update_loop(api, loop, range[1], range[2]) then loop = nil end
    return
  end
  if drag.kind == "time" then
    local finish = drag.finish or drag.start
    caret, time_range = math.min(drag.start, finish), nil
    if finish ~= drag.start then
      time_range = { caret, math.max(drag.start, finish) }
      selection = {}
    end
    return
  end
  local names = { stretch = "Stretch notes", paint = drag.erase and "Erase notes" or "Draw notes", velocity = "Edit velocity",
    move = "Move notes", resize = "Resize notes" }
  if names[drag.kind] then apply(drag.edits, names[drag.kind], drag.kind == "paint" and not drag.erase) end
end

local function pitch_label(pitch)
  return pitch_names[pitch % 12 + 1] .. (pitch // 12 - 1)
end

local function filter_range(label, bounds, input)
  local changed, enabled = ImGui.Checkbox(ctx, label, bounds[1])
  if changed then bounds[1] = enabled end
  if enabled then
    ImGui.PushID(ctx, label)
    bounds[2] = input("Minimum", bounds[2])
    bounds[3] = input("Maximum", bounds[3])
    ImGui.PopID(ctx)
  end
end

local function replace_note_selection(matches)
  selection, time_range, native_watch = {}, nil, nil
  for _, note in ipairs(matches) do selection[note.index] = true end
end

local function find_matches()
  local filters, invalid = {}, false
  local candidates = {}
  for _, note in ipairs(target.notes) do
    if view.pitch_indices[note.pitch] and Core.contained(note, target) then candidates[#candidates + 1] = note end
  end
  for _, key in ipairs({ "pitch", "velocity", "duration" }) do
    local bounds = find[key]
    if bounds[1] then
      invalid = invalid or bounds[2] > bounds[3]
      filters[key] = { bounds[2], bounds[3] }
    end
  end
  if find.in_time then filters.time = time_range end
  return not invalid and next(filters) ~= nil and Core.find_notes(candidates, filters, note_qn) or nil
end

local function find_notes_panel()
  if find.request then
    if find.target == target then ImGui.OpenPopup(ctx, "Find Notes") end
    find.request = nil
  end
  if not ImGui.BeginPopup(ctx, "Find Notes") then return end
  if find.target ~= target then
    ImGui.CloseCurrentPopup(ctx)
    ImGui.EndPopup(ctx)
    return
  end

  filter_range("Pitch", find.pitch, function(label, value)
    ImGui.SetNextItemWidth(ctx, 105)
    if ImGui.BeginCombo(ctx, label, pitch_label(value)) then
      for pitch = 0, 127 do
        if ImGui.Selectable(ctx, pitch_label(pitch), pitch == value) then value = pitch end
      end
      ImGui.EndCombo(ctx)
    end
    return value
  end)
  filter_range("Velocity", find.velocity, function(label, value)
    ImGui.SetNextItemWidth(ctx, 105)
    local _, entered = ImGui.InputInt(ctx, label, value, 1)
    return clamp(entered, 1, 127)
  end)
  filter_range("Duration (quarter-note beats)", find.duration, function(label, value)
    ImGui.SetNextItemWidth(ctx, 105)
    local _, entered = ImGui.InputDouble(ctx, label, value, .125, 1, "%.6f")
    return math.max(0, entered)
  end)
  ImGui.BeginDisabled(ctx, not time_range)
  local changed, in_time = ImGui.Checkbox(ctx, "Within time selection", find.in_time or false)
  if changed then find.in_time = in_time end
  ImGui.EndDisabled(ctx)

  local matches = find_matches()
  if matches then ImGui.Text(ctx, string.format("%d matching notes", #matches))
  else ImGui.TextDisabled(ctx, "Enable a filter and set a valid range.") end
  ImGui.BeginDisabled(ctx, not matches)
  if UI.button(ctx, "Select Matches") then
    replace_note_selection(matches)
    ImGui.CloseCurrentPopup(ctx)
  end
  ImGui.EndDisabled(ctx)
  ImGui.EndPopup(ctx)
end

local function ramp_notes()
  local contained = {}
  for _, note in ipairs(notes_for_edit()) do
    if Core.contained(note, target) then contained[#contained + 1] = note end
  end
  return contained
end

local function draft_ramp(notes)
  return { target = target, notes = notes, first = 40, last = 110, request = true }
end

local function velocity_ramp_panel(base)
  if not ramp then return end
  if ramp.request then
    if ramp.target == target and base.velocity then
      ImGui.OpenPopup(ctx, "Velocity Ramp")
    else
      ramp = nil
      return
    end
    ramp.request = nil
  end
  if ImGui.IsPopupOpen(ctx, "Velocity Ramp") then
    ImGui.SetNextWindowPos(ctx, base.left + 8, base.top + 6, ImGui.Cond_Appearing)
  end
  if not ImGui.BeginPopup(ctx, "Velocity Ramp") then
    ramp = nil
    return
  end
  if ramp.target ~= target or not base.velocity then
    ramp = nil
    ImGui.CloseCurrentPopup(ctx)
    ImGui.EndPopup(ctx)
    return
  end

  ImGui.SetNextItemWidth(ctx, 110)
  local _, first = ImGui.InputInt(ctx, "Start velocity", ramp.first, 1)
  ImGui.SetNextItemWidth(ctx, 110)
  local _, last = ImGui.InputInt(ctx, "End velocity", ramp.last, 1)
  ramp.first, ramp.last = clamp(first, 1, 127), clamp(last, 1, 127)
  local edits = Core.velocity_ramp(ramp.notes, ramp.first, ramp.last, note_qn) or {}
  ramp.preview = {}
  for _, edit in ipairs(edits) do ramp.preview[edit.index] = edit.velocity end
  ImGui.BeginDisabled(ctx, #edits == 0)
  if UI.button(ctx, "Apply Ramp") then
    ramp = nil
    apply(edits, "Velocity ramp")
    ImGui.CloseCurrentPopup(ctx)
  end
  ImGui.EndDisabled(ctx)
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Cancel") then
    ramp = nil
    ImGui.CloseCurrentPopup(ctx)
  end
  ImGui.EndPopup(ctx)
end

local function controller_curve(shape, tension, t)
  if shape == 2 then return t * t * (3 - 2 * t) end
  if shape == 3 then return 1 - (1 - t) ^ 3 end
  if shape == 4 then return t ^ 3 end
  if shape == 5 then return t + clamp(tension or 0, -1, 1) * t * (1 - t) end
  return t
end

local function draw_controller_lane(base, dl, slot)
  local lane, points = slot.lane, lane_points(slot.lane)
  local line, dot = ImGui.DrawList_AddLine, ImGui.DrawList_AddCircleFilled
  local first = math.max(base.x, position(base, target.start_qn))
  local last = math.min(base.right, position(base, target.end_qn))
  if last <= first then return end
  ImGui.DrawList_PushClipRect(dl, first, slot.top, last, slot.bottom, true)
  if lane.maximum then
    local center = lane_point_y(slot, 8192)
    line(dl, first, center, last, center, colors.border)
  end

  if gesture and gesture.kind == "controller" and gesture.slot.lane == lane and gesture.edit then
    local edit = gesture.edit
    local preview = {}
    for _, point in ipairs(points) do
      if point.index ~= edit.index and (edit.index or point.tick ~= edit.tick) then
        preview[#preview + 1] = point
      end
    end
    preview[#preview + 1] = {
      tick = edit.tick, value = edit.value, active = true,
      shape = edit.shape or (gesture.point and gesture.point.shape) or 0,
      tension = gesture.point and gesture.point.tension,
    }
    table.sort(preview, function(a, b) return a.tick < b.tick end)
    points = preview
  end
  for index, point in ipairs(points) do
    local x, y = position(base, note_qn(point.tick)), lane_point_y(slot, point.value)
    local following = points[index + 1]
    local next_x = following and position(base, note_qn(following.tick)) or last
    local color = point.active and colors.selected or point.muted and colors.muted or colors.teal
    if next_x >= first and x <= last then
      local next_y = following and lane_point_y(slot, following.value) or y
      if point.shape == 0 then
        line(dl, math.max(x, first), y, math.min(next_x, last), y, color, 1.4)
        if following then line(dl, next_x, y, next_x, next_y, color, 1.4) end
      elseif not following or point.shape == 1 or x >= next_x then
        line(dl, x, y, next_x, next_y, color, 1.4)
      else
        local section_start = clamp((first - x) / (next_x - x), 0, 1)
        local section_end = clamp((last - x) / (next_x - x), 0, 1)
        local function position_on_curve(t)
          return x + (next_x - x) * t, y + (next_y - y) * controller_curve(point.shape, point.tension, t)
        end
        local px, py = position_on_curve(section_start)
        for segment = 1, 12 do
          local nx, ny = position_on_curve(section_start + (section_end - section_start) * segment / 12)
          line(dl, px, py, nx, ny, color, 1.4)
          px, py = nx, ny
        end
      end
    end
    if x >= first and x < last and point.tick >= target.first and point.tick < target.last then
      dot(dl, x, y, point.active and 4 or 3, color)
    end
  end
  ImGui.DrawList_PopClipRect(dl)
end

local function draw_canvas(base, dl)
  local rect, line, label = ImGui.DrawList_AddRectFilled, ImGui.DrawList_AddLine, ImGui.DrawList_AddText
  rect(dl, base.left, base.top, base.right, base.bottom, colors.lane, 4)
  ImGui.DrawList_PushClipRect(dl, base.left, base.top, base.right, base.bottom, true)

  UI.push_font(ctx, "regular", UI.size.small)
  label(dl, base.left + 9, base.top + 17, colors.text, "Pitch")
  for _, slot in ipairs(base.lanes) do
    ImGui.DrawList_PushClipRect(dl, base.left, slot.top, base.x - 3, slot.bottom, true)
    label(dl, base.left + 6, slot.top + 5, colors.text, slot.lane.name)
    if slot.lane.message then
      local detail = "Ch " .. (lane_view.channel + 1)
      if slot.lane.controller then
        local controller = "CC " .. slot.lane.controller
        if controller ~= slot.lane.name then detail = controller .. " · " .. detail end
      end
      if slot.bottom - slot.top >= 34 then
        label(dl, base.left + 6, slot.top + 18, colors.muted, detail)
      end
    end
    ImGui.DrawList_PopClipRect(dl)
    line(dl, base.left, slot.top, base.right, slot.top, colors.border)
  end
  for index = view.top, view.top - base.rows + 1, -1 do
    local pitch = view.pitches[index]
    local y = row(base, pitch)
    local black = black_keys[pitch % 12]
    rect(dl, base.x, y, base.right, y + base.row, black and colors.dark or colors.light)
    rect(dl, base.left, y, base.x - (black and 11 or 1), y + base.row - 1,
      black and colors.piano_dark or colors.piano_light)
    local note_name = api.GetTrackMIDINoteNameEx(target.project, target.track, pitch, view.channel or 0)
    if note_name and note_name ~= "" then
      ImGui.DrawList_PushClipRect(dl, base.left, y, base.x - 2, y + base.row, true)
      label(dl, base.left + 5, y + 2, black and colors.text or colors.black, note_name)
      ImGui.DrawList_PopClipRect(dl)
    elseif pitch % 12 == 0 or view.fold ~= "All Notes" then
      label(dl, base.left + 5, y + 2, black and colors.text or colors.black, pitch_label(pitch))
    end
    if pitch % 12 == 0 then line(dl, base.x, y + base.row, base.right, y + base.row, colors.line) end
  end

  ImGui.DrawList_PushClipRect(dl, base.x, base.top, base.right, base.bottom, true)
  local active_range, active_caret = time_range, caret
  if gesture and gesture.kind == "time" then
    local finish = gesture.finish or gesture.start
    active_range = { math.min(gesture.start, finish), math.max(gesture.start, finish) }
    active_caret = active_range[1]
  end
  if active_range then
    rect(dl, position(base, active_range[1]), base.time_y, position(base, active_range[2]), base.bottom, colors.overlay)
  end
  if active_caret then
    local x = position(base, active_caret)
    line(dl, x, base.time_y, x, base.bottom, colors.selected)
  end
  if view.stretch then
    local first, last = stretch_bounds()
    if first then
      for _, edge in ipairs({ first, last }) do
        local x = position(base, edge)
        rect(dl, x - 4, base.y - 10, x + 4, base.y, colors.selected, 2)
      end
    end
  end
  local blank_left = position(base, target.start_qn)
  local blank_right = position(base, target.end_qn)
  if blank_left > base.x then rect(dl, base.x, base.y, blank_left, base.bottom, 0x0E151AC9) end
  if blank_right < base.right then rect(dl, blank_right, base.y, base.right, base.bottom, 0x0E151AC9) end
  local displayed_grid = grid_division()
  while displayed_grid * view.scale < 7 do displayed_grid = displayed_grid * 2 end
  local first = math.max(view.first, target.start_qn)
  local last = math.min(view.first + base.w / view.scale, target.end_qn)
  if view.show_grid ~= false then
    local grid_index = math.ceil((first - target.start_qn) / displayed_grid - 1e-9)
    while target.start_qn + grid_index * displayed_grid <= last + 1e-9 do
      local x = position(base, target.start_qn + grid_index * displayed_grid)
      line(dl, x, base.y, x, base.bottom, colors.line)
      grid_index = grid_index + 1
    end
  end
  local measure, measure_first, measure_last = api.TimeMap_QNToMeasures(target.project, first)
  while measure_last > measure_first and measure_first <= last do
    local x = position(base, measure_first)
    if x >= base.x - .1 then
      line(dl, x, base.top + 17, x, base.bottom, colors.border, 1.5)
      label(dl, x + 4, base.top + 17, colors.text, tostring(measure + 1))
    end
    if view.scale > 38 then
      for qn = measure_first + 1, measure_last - .001 do
        local beat_x = position(base, qn)
        label(dl, beat_x + 4, base.top + 17, colors.text,
          string.format("%d.%d", measure + 1, math.floor(qn - measure_first + 1.5)))
      end
    end
    local next_measure, next_first, next_last = api.TimeMap_QNToMeasures(target.project, measure_last + 1e-7)
    if next_last <= measure_last then break end
    measure, measure_first, measure_last = next_measure, next_first, next_last
  end

  local loop_range = gesture and gesture.kind == "loop" and gesture.range or range
  local loop_x1, loop_x2 = position(base, loop_range[1]), position(base, loop_range[2])
  rect(dl, loop_x1, base.top + 2, loop_x2, base.top + 14, loop and colors.loop_on or colors.loop, 3)
  rect(dl, loop_x1, base.top + 2, loop_x1 + 5, base.top + 14, colors.teal, 2)
  rect(dl, loop_x2 - 5, base.top + 2, loop_x2, base.top + 14, colors.teal, 2)
  line(dl, blank_left, base.time_y, blank_left, base.bottom, colors.border)
  line(dl, blank_right, base.time_y, blank_right, base.bottom, colors.border)
  for _, slot in ipairs(base.lanes) do
    if slot.lane.message then draw_controller_lane(base, dl, slot) end
  end

  local changes = {}
  if gesture then
    for _, edit in ipairs(gesture.edits or {}) do if edit.index then changes[edit.index] = edit end end
  end
  local function draw_note(note, active)
    if not view.pitch_indices[note.pitch] then return end
    local x1, y1, x2, y2 = note_bounds(base, note)
    if x2 < base.x or x1 >= base.right then return end
    local color = active and colors.selected or note.muted and colors.muted or colors.teal
    if y1 >= base.y and y2 <= base.grid_bottom then
      rect(dl, x1, y1, x2, y2, color, 3)
      local resize_mark = active and x2 - x1 > 14
      if resize_mark then
        line(dl, x2 - 4, y1 + 3, x2 - 4, y2 - 3, UI.alpha(colors.black, .45))
      end
      local text_x = math.max(x1, base.x) + 3
      local text_right = math.min(x2 - (resize_mark and 7 or 3), base.right - 3)
      if text_right - text_x >= 12 then
        local text = pitch_label(note.pitch)
        local width, height = ImGui.CalcTextSize(ctx, text)
        if text_x + width <= text_right then
          label(dl, text_x, math.floor((y1 + y2 - height) / 2), colors.black, text)
        end
      end
    end
    if base.velocity then
      local preview = ramp and ramp.target == target and ramp.preview and ramp.preview[note.index]
      local stem_top = lane_point_y(base.velocity, preview or note.velocity)
      local stem_color = preview and colors.selected or color
      line(dl, x1, stem_top, x1, base.velocity.bottom - 5, stem_color, active and 2 or 1)
      ImGui.DrawList_AddCircleFilled(dl, x1, stem_top, active and 3.5 or 2.5, stem_color)
    end
  end
  for _, note in ipairs(target.notes) do
    local updated = changes[note.index] or note
    if not updated.delete then draw_note(updated, selection[note.index]) end
  end
  if gesture then
    for _, edit in ipairs(gesture.edits or {}) do if not edit.index then draw_note(edit, true) end end
    if gesture.rect then
      local x1, y1, x2, y2 = table.unpack(gesture.rect)
      rect(dl, x1, clamp(y1, base.y, base.grid_bottom), x2, clamp(y2, base.y, base.grid_bottom), colors.overlay)
    end
  end

  UI.pop_font(ctx)

  local playing = api.GetPlayStateEx(target.project)
  local clock = (playing & 1) ~= 0 and api.GetPlayPositionEx(target.project) or api.GetCursorPositionEx(target.project)
  local playhead = position(base, api.TimeMap2_timeToQN(target.project, clock))
  line(dl, playhead, base.top + 14, playhead, base.bottom, colors.text, 1.5)
  ImGui.DrawList_PopClipRect(dl)
  if base.divider_y then
    local y = base.divider_y
    local middle = (base.left + base.right) / 2
    local active = base.divider_hovered or (gesture and gesture.kind == "lane-size")
    rect(dl, base.left, y, base.right, y + base.divider_height, active and colors.piano_dark or colors.lane)
    line(dl, base.left, y + .5, base.right, y + .5, colors.border)
    line(dl, middle - 15, y + 4, middle + 15, y + 4, active and colors.teal or colors.text, 2)
  end
  ImGui.DrawList_PopClipRect(dl)
end

local function visible_bounds(base)
  local margin = .25
  return target.start_qn - margin, math.max(target.start_qn - margin,
    target.end_qn + margin - base.w / view.scale)
end

local function canvas()
  update_pitch_rows()
  local left, top = ImGui.GetCursorScreenPos(ctx)
  local available_w, available_h = ImGui.GetContentRegionAvail(ctx)
  local row_height, header_height = 17, 43
  local enabled = {}
  for _, lane in ipairs(lanes) do if lane_view.visible[lane.id] then enabled[#enabled + 1] = lane end end
  local lane_count = #enabled
  local footer_height = lane_count > 1 and 70 or 46
  local height = math.max(100, available_h - footer_height)
  local divider_height = lane_count > 0 and 8 or 0
  local minimum_grid = math.max(row_height, math.min(row_height * 3, height - header_height - divider_height - 30))
  local lane_max = height - header_height - divider_height - minimum_grid
  local lane_min = math.min(34, lane_max)
  local default_height = lane_count == 1 and 65 or lane_count * 36
  local resizing = gesture and gesture.kind == "lane-size"
  local requested_height = resizing and gesture.height or lane_view.height or default_height
  local total_lane_height = lane_count > 0 and clamp(requested_height, lane_min, lane_max) or 0
  local displayed_lanes = math.min(lane_count, math.max(1, total_lane_height // 34))
  local scroll_max = math.max(1, lane_count - displayed_lanes + 1)
  lane_view.scroll = clamp(lane_view.scroll, 1, scroll_max)
  local pitch_height = height - header_height - total_lane_height - divider_height
  local rows = math.min(#view.pitches, math.max(1, math.floor(pitch_height / row_height)))
  if lane_count == 0 then height = header_height + rows * row_height end
  local keyboard_width = 104
  local base = {
    left = left, top = top, x = left + keyboard_width, y = top + header_height, time_y = top + 15, row = row_height, rows = rows,
    w = math.max(1, available_w - keyboard_width), right = left + available_w, bottom = top + height,
    lanes = {}, lane_min = lane_min, lane_max = lane_max, divider_height = divider_height,
  }
  base.grid_bottom = base.y + rows * row_height
  if displayed_lanes > 0 then
    local lanes_top = base.bottom - total_lane_height
    base.divider_y = lanes_top - divider_height
    for index = 1, displayed_lanes do
      local lane = enabled[lane_view.scroll + index - 1]
      local lane_top = lanes_top + math.floor((index - 1) * total_lane_height / displayed_lanes)
      local lane_bottom = lanes_top + math.floor(index * total_lane_height / displayed_lanes)
      local slot = { lane = lane, top = lane_top, bottom = lane_bottom }
      base.lanes[index] = slot
      if not lane.message then base.velocity = slot end
    end
  end
  if view.fit then
    fit(base, {})
    if #target.notes > 0 then
      local low, high = #view.pitches, 0
      for _, note in ipairs(target.notes) do
        local index = view.pitch_indices[note.pitch]
        if index then low, high = math.min(low, index), math.max(high, index) end
      end
      if high > 0 then view.top = math.floor((low + high + rows) / 2) end
    end
    view.fit, view.previous_rows = false, rows
  end
  if view.previous_rows and view.previous_rows ~= rows then
    view.top = view.top + math.floor((rows - view.previous_rows) / 2)
  end
  view.previous_rows = rows
  view.top = clamp(view.top, rows, #view.pitches)
  view.first = clamp(view.first, visible_bounds(base))

  ImGui.InvisibleButton(ctx, "##piano-roll-canvas", available_w, height)
  local hovered, focused = ImGui.IsItemHovered(ctx), ImGui.IsWindowFocused(ctx)
  local x, y = ImGui.GetMousePos(ctx)
  local mods = ImGui.GetKeyMods(ctx)
  base.divider_hovered = hovered and base.divider_y and y >= base.divider_y and y < base.divider_y + divider_height
  if base.divider_hovered or resizing then
    ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_ResizeNS)
  end
  if ImGui.IsMouseClicked(ctx, ImGui.MouseButton_Left) then
    view.focus = hovered
    if base.divider_hovered then
      gesture = { kind = "lane-size", y = y, first_height = total_lane_height, height = total_lane_height }
    elseif hovered and x >= base.x then
      native_watch = nil
      begin_gesture(base, x, y, mods)
    elseif hovered and y >= base.y and y < base.grid_bottom then
      audition({ pitch = pitch_at(base, y), channel = view.channel or 0, velocity = view.velocity or 96 }, true)
    end
  end
  if preview_note and (not focused or pressed(ImGui.Key_Escape)
      or ImGui.IsMouseReleased(ctx, ImGui.MouseButton_Left) or api.GetPlayStateEx(target.project) ~= 0
      or api.time_precise() >= preview_note.deadline) then
    stop_preview()
  end
  if gesture then
    if not focused or pressed(ImGui.Key_Escape) then
      gesture = nil
      stop_preview()
    else
      update_gesture(base, x, y, mods)
      if ImGui.IsMouseReleased(ctx, ImGui.MouseButton_Left) then
        finish_gesture()
        stop_preview()
      end
    end
  elseif hovered then
    local vertical, horizontal = ImGui.GetMouseWheel(ctx)
    if vertical ~= 0 and (mods & command_modifier) ~= 0 then
      local qn = qn_at(base, x)
      view.scale = clamp(view.scale * 1.25 ^ vertical, 1, 2200)
      view.first = qn - (x - base.x) / view.scale
    elseif vertical ~= 0 and (mods & ImGui.Mod_Shift) ~= 0 then
      view.first = view.first - vertical * math.max(.25, base.w / view.scale * .13)
    elseif vertical ~= 0 and lane_at(base, y) then
      local steps = math.max(1, Core.round(math.abs(vertical)))
      lane_view.scroll = clamp(lane_view.scroll + (vertical < 0 and steps or -steps), 1, scroll_max)
    elseif vertical ~= 0 then
      view.top = clamp(view.top + Core.round(vertical * 3), rows, #view.pitches)
    end
    if horizontal ~= 0 then view.first = view.first - horizontal * math.max(.25, base.w / view.scale * .13) end
    view.first = clamp(view.first, visible_bounds(base))
  end

  -- Actions such as undo may replace the currently selected item.
  keys(base, mods)
  if not target.item then return end
  local hovered_slot = hovered and lane_at(base, y)
  local hovered_point = hovered_slot and hovered_slot.lane.message and x >= base.x
    and not gesture and controller_hit(base, hovered_slot, x, y)
  if hovered_point then
    local lane = hovered_slot.lane
    local value = hovered_point.value
    local display = lane.switch and (value >= 64 and "On" or "Off")
      or lane.maximum and string.format("%+d", value - 8192) or tostring(value)
    ImGui.SetTooltip(ctx, lane.name .. "  " .. display)
  end
  if hovered and ImGui.IsMouseReleased(ctx, ImGui.MouseButton_Right) then
    local slot = hovered_slot
    if slot and slot.lane.message and x >= base.x then
      local point = hovered_point
      if point and not target.reason then
        lane_view.menu = { target = target, lane = slot.lane, channel = lane_view.channel, point = point }
        ImGui.OpenPopup(ctx, "##controller-edit")
      end
    elseif slot and slot == base.velocity then
      ImGui.OpenPopup(ctx, "##velocity-edit")
    elseif y < base.grid_bottom then
      ImGui.OpenPopup(ctx, "##canvas-edit")
    end
  end
  if ImGui.BeginPopup(ctx, "##canvas-edit") then
    edit_menu()
    ImGui.EndPopup(ctx)
  end
  if ImGui.BeginPopup(ctx, "##controller-edit") then
    local menu = lane_view.menu
    if menu.target ~= target then ImGui.CloseCurrentPopup(ctx)
    else
      if ImGui.MenuItem(ctx, "Delete point") then
        edit_controller(menu.lane, menu.channel, { index = menu.point.index, delete = true })
      end
      if not menu.lane.switch then
        for _, shape in ipairs(controller_shapes) do
          if ImGui.MenuItem(ctx, shape[1], nil, menu.point.shape == shape[2]) then
            edit_controller(menu.lane, menu.channel, { index = menu.point.index, shape = shape[2] })
          end
        end
      end
    end
    ImGui.EndPopup(ctx)
  end
  if ImGui.BeginPopup(ctx, "##velocity-edit") then
    local notes = ramp_notes()
    local available = not target.reason and Core.velocity_ramp(notes, 40, 110, note_qn) ~= nil
    if ImGui.MenuItem(ctx, "Velocity Ramp…", nil, false, available) then ramp = draft_ramp(notes) end
    if not available then ImGui.TextDisabled(ctx, target.reason or "Select notes at two or more positions.") end
    ImGui.EndPopup(ctx)
  end
  find_notes_panel()
  velocity_ramp_panel(base)
  draw_canvas(base, ImGui.GetWindowDrawList(ctx))
  local minimum, maximum = visible_bounds(base)
  if maximum - minimum > .001 then
    ImGui.SetNextItemWidth(ctx, available_w)
    local moved, value = ImGui.SliderDouble(ctx, "##scroll-timeline", view.first, minimum, maximum, "Timeline")
    if moved then view.first = value end
  else
    ImGui.Dummy(ctx, 1, 12)
  end
  if scroll_max > 1 then
    local changed, offset = ImGui.SliderInt(ctx, "##lane-scroll", lane_view.scroll, 1, scroll_max,
      string.format("Lanes %d–%d of %d", lane_view.scroll, lane_view.scroll + displayed_lanes - 1, #enabled))
    if changed then lane_view.scroll = offset end
  end
  local warning = status or target.reason
  if warning then ImGui.TextColored(ctx, colors.invalid, warning) end
end

-- Start floating even if ReaImGui saved this window in a docker last time.
local dock_request = 0
local function request_dock(docked)
  if docked then
    dock_request = 0
    return
  end
  for index = 0, 15 do
    if api.DockGetPosition(index) == 0 then
      dock_request = ~index
      return
    end
  end
  status = "Set a REAPER docker to the bottom first."
end

local function frame()
  refresh(false)
  if dock_request then
    ImGui.SetNextWindowDockID(ctx, dock_request)
    dock_request = nil
  end

  UI.push_theme(ctx)
  UI.push_font(ctx, "regular", UI.size.font)
  local visible, open, _, docked = UI.begin_window(ctx, {
    id = title, title = "Piano Roll", w = 1000, h = 540,
    min_w = 540, min_h = 235, fixed = true, esc_closes = false, report_docked = true,
  })
  if visible then
    if target.item then
      toolbar()
      ImGui.SameLine(ctx)
      if ImGui.GetContentRegionAvail(ctx) < 190 then ImGui.NewLine(ctx) end
      if UI.button(ctx, docked and "Undock" or "Dock", 58) then request_dock(docked) end
      ImGui.SameLine(ctx)
      if UI.button(ctx, "REAPER Toolbar", nil, nil, toolbar_visible and "primary" or nil) then
        toolbar_visible = not toolbar_visible
        api.SetExtState(title, "ShowReaperToolbar", toolbar_visible and "1" or "0", true)
      end
      ImGui.SameLine(ctx)
      local clip_name = (target.name or ""):gsub("[\r\n]", " ")
      if ImGui.CalcTextSize(ctx, clip_name) <= ImGui.GetContentRegionAvail(ctx) then UI.text_dim(ctx, clip_name)
      else ImGui.Dummy(ctx, 1, 1) end
      if toolbar_visible then mirrored_toolbar() end
      canvas()
    else
      if UI.button(ctx, docked and "Undock" or "Dock", 58) then request_dock(docked) end
      ImGui.SameLine(ctx)
      UI.text_dim(ctx, "Select one MIDI item in the arrange view.")
      if status then ImGui.TextColored(ctx, colors.invalid, status) end
    end
    UI.end_window(ctx)
  else
    gesture = nil
    stop_preview()
  end
  UI.pop_font(ctx)
  UI.pop_theme(ctx)
  if open then api.defer(frame) end
end

if api.set_action_options then api.set_action_options(1 | 4) end
api.defer(frame)
