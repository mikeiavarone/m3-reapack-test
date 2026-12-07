-- Piano Roll: scales, pitch names, and which pitch rows are visible.
return function(app)
  local ImGui, UI, ctx = app.ImGui, app.UI, app.ctx
  local state = app.state
  local Session = app.session
  local view = Session.view
  local Scales = app.scales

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

  local function update_pitch_rows()
    if state.gesture then return end
    local signature = table.concat({ view.fold, view.tonic, view.scale_index,
      tostring(view.show_outside), view.custom_revision or 0 }, "/")
    if view.pitch_target == state.target and view.pitch_signature == signature then return end
    view.pitch_target, view.pitch_signature = state.target, signature
    local previous = view.pitches
    local used, degrees, pitches, indices = {}, {}, {}, {}
    for _, note in ipairs(state.target.notes) do
      if note.first < state.target.last and note.last > state.target.first then used[note.pitch] = true end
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
      for _, note in ipairs(state.target.notes) do
        if not indices[note.pitch] then state.selection[note.index] = nil end
      end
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

  local function pitch_label(pitch)
    return pitch_names[pitch % 12 + 1] .. (pitch // 12 - 1)
  end

  Scales.update_pitch_rows = update_pitch_rows
  Scales.pitch_controls = pitch_controls
  Scales.pitch_label = pitch_label
end
