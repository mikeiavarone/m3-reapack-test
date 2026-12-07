-- Piano Roll: note commands and keyboard shortcuts.
return function(app)
  local api, ImGui, Core, ctx = app.api, app.ImGui, app.Core, app.ctx
  local state = app.state
  local Session, Canvas = app.session, app.canvas
  local command_modifier, view = Session.command_modifier, Session.view
  local clamp = Core.clamp
  local Commands = app.commands

  local function move_in_rows(notes, delta, rows, octave)
    local edits = Core.move(notes, delta, 0, state.target.first, state.target.last)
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

  local function notes_for_edit()
    local notes = Session.selected()
    if #notes > 0 or not state.time_range then return notes end
    for _, note in ipairs(state.target.notes) do
      local onset = Session.note_qn(note.first)
      if view.pitch_indices[note.pitch] and onset >= state.time_range[1] and onset < state.time_range[2] then
        notes[#notes + 1] = note
      end
    end
    return notes
  end

  local function copy_notes(cut)
    local notes, copied, edits = notes_for_edit(), {}, {}
    if #notes == 0 then return end
    local origin = math.huge
    for _, note in ipairs(notes) do origin = math.min(origin, Session.note_qn(note.first)) end
    if state.time_range and #Session.selected() == 0 then origin = state.time_range[1] end
    for _, note in ipairs(notes) do
      local copy = Core.copy(note)
      copy.index, copy.first, copy.last = nil, Session.note_qn(note.first) - origin, Session.note_qn(note.last) - origin
      copied[#copied + 1] = copy
      edits[#edits + 1] = { index = note.index, delete = true }
    end
    if not cut or Session.apply(edits, "Cut notes") then state.clipboard = copied end
  end

  local function paste_notes()
    if not state.clipboard then return end
    local anchor = state.time_range and state.time_range[1] or state.caret or state.target.start_qn
    local edits = {}
    for _, note in ipairs(state.clipboard) do
      local edit = Core.copy(note)
      edit.first, edit.last = Session.tick_at(anchor + note.first), Session.tick_at(anchor + note.last)
      edits[#edits + 1] = edit
    end
    Session.apply(edits, "Paste notes", true)
  end

  local function split_notes()
    if not state.caret and not state.time_range then return end
    local notes = Session.selected()
    if #notes == 0 then
      for _, note in ipairs(state.target.notes) do
        if view.pitch_indices[note.pitch] then notes[#notes + 1] = note end
      end
    end
    local cuts = state.time_range and { Session.tick_at(state.time_range[1]), Session.tick_at(state.time_range[2]) } or { Session.tick_at(state.caret) }
    Session.apply(Core.split(notes, cuts), "Split notes", "both")
  end

  local function quantize(settings)
    local edits = {}
    local mode = settings and settings.mode or "Starts"
    local strength = settings and settings.strength / 100 or 1
    local function quantized(tick)
      local grid = Session.grid_division(settings)
      local nearest = Core.tick_at(api, state.target, Session.note_qn(tick), grid, true)
      return Core.round(tick + (nearest - tick) * strength)
    end
    for _, note in ipairs(notes_for_edit()) do
      local edit = Core.copy(note)
      if mode ~= "Ends" then edit.first = quantized(note.first) end
      if mode == "Starts" then edit.last = edit.first + note.last - note.first
      else edit.last = quantized(note.last) end
      if edit.first ~= note.first or edit.last ~= note.last then edits[#edits + 1] = edit end
    end
    Session.apply(edits, "Quantize")
  end

  local function set_item_bounds(first, last)
    local written, message = Core.trim(api, state.target, first, last)
    state.status = message
    if written then Session.refresh(true) end
  end

  local function double_pattern()
    local written, message = Core.double_pattern(api, state.target)
    state.status = message
    if written then Session.refresh(true) end
  end

  local function repeat_notes()
    local notes, edits = Session.selected(), {}
    if #notes == 0 then return end
    local first, last = math.huge, -math.huge
    for _, note in ipairs(notes) do
      first, last = math.min(first, note.first), math.max(last, note.last)
    end
    local grid = view.snap and Session.grid_division()
    local steps = grid and Core.grid_span_steps(api, state.target, first, last, grid)
    local offset = last - first
    for _, note in ipairs(notes) do
      local edit = Core.copy(note)
      edit.index = nil
      if grid then
        edit.first = note.first + Core.grid_shift(api, state.target, note.first, grid, steps)
        edit.last = note.last + Core.grid_shift(api, state.target, note.last, grid, steps)
      else
        edit.first, edit.last = note.first + offset, note.last + offset
      end
      edits[#edits + 1] = edit
    end
    Session.apply(edits, "Duplicate notes", true)
  end

  local function pressed(key, repeatable)
    return ImGui.IsKeyPressed(ctx, key, repeatable or false)
  end

  local function keys(base, mods)
    if not view.focus or state.gesture or ImGui.IsAnyItemActive(ctx) or not ImGui.IsWindowFocused(ctx)
        or ImGui.IsPopupOpen(ctx, "", ImGui.PopupFlags_AnyPopupId | ImGui.PopupFlags_AnyPopupLevel) then return end
    local cmd = (mods & command_modifier) ~= 0
    local shift = (mods & ImGui.Mod_Shift) ~= 0
    if pressed(ImGui.Key_Space) then Session.toggle_play() end
    if cmd and pressed(ImGui.Key_1) then Session.grid_size(1) end
    if cmd and pressed(ImGui.Key_2) then Session.grid_size(-1) end
    if cmd and pressed(ImGui.Key_3) then view.triplet = not view.triplet end
    if cmd and pressed(ImGui.Key_4) then view.snap = not view.snap end
    if not cmd and pressed(ImGui.Key_Z) then Canvas.fit(base, Session.selected()) end
    if not cmd and pressed(ImGui.Key_X) then Canvas.fit(base, {}) end
    if cmd and pressed(ImGui.Key_A) then
      state.selection = {}
      for _, note in ipairs(state.target.notes) do
        if view.pitch_indices[note.pitch] then state.selection[note.index] = true end
      end
    end
    if pressed(ImGui.Key_Escape) then
      Session.stop_preview()
      state.caret, state.time_range, view.stretch = nil, nil, false
    end
    if cmd and pressed(ImGui.Key_C) then copy_notes(false) end
    if state.target.reason then return end
    if cmd and pressed(ImGui.Key_X) then copy_notes(true) end
    if cmd and pressed(ImGui.Key_V) then paste_notes() end
    if cmd and pressed(ImGui.Key_E) then split_notes() end
    if cmd and pressed(ImGui.Key_J) then Session.apply(Core.join(notes_for_edit()), "Join notes") end
    if cmd and (pressed(ImGui.Key_Z) or pressed(ImGui.Key_Y)) then
      if shift or pressed(ImGui.Key_Y) then api.Undo_DoRedo2(state.target.project)
      else api.Undo_DoUndo2(state.target.project) end
      Session.refresh(true)
      return
    end
    if not cmd and pressed(ImGui.Key_B) then view.draw = not view.draw end
    if cmd and pressed(ImGui.Key_D) then repeat_notes() end
    if cmd and pressed(ImGui.Key_U) then quantize() end
    local notes = Session.selected()
    if pressed(ImGui.Key_Delete) or pressed(ImGui.Key_Backspace) then
      local edits = {}
      for _, note in ipairs(notes) do edits[#edits + 1] = { index = note.index, delete = true } end
      Session.apply(edits, "Delete notes")
    end
    if #notes == 0 or cmd then return end
    local pitch_delta = (pressed(ImGui.Key_UpArrow, true) and 1 or 0) - (pressed(ImGui.Key_DownArrow, true) and 1 or 0)
    local steps = (pressed(ImGui.Key_RightArrow, true) and 1 or 0) - (pressed(ImGui.Key_LeftArrow, true) and 1 or 0)
    if pitch_delta ~= 0 or steps ~= 0 then
      local anchor = notes[1].first
      for _, note in ipairs(notes) do anchor = math.min(anchor, note.first) end
      local delta = steps ~= 0 and Core.grid_shift(api, state.target, anchor, Session.grid_division(), steps) or 0
      Session.apply(move_in_rows(notes, delta, pitch_delta, shift), "Move notes")
    end
  end

  Commands.move_in_rows = move_in_rows
  Commands.notes_for_edit = notes_for_edit
  Commands.copy_notes = copy_notes
  Commands.paste_notes = paste_notes
  Commands.split_notes = split_notes
  Commands.quantize = quantize
  Commands.set_item_bounds = set_item_bounds
  Commands.double_pattern = double_pattern
  Commands.repeat_notes = repeat_notes
  Commands.pressed = pressed
  Commands.keys = keys
end
