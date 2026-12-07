-- Piano Roll: toolbar, menus, Find Notes, Velocity Ramp and the mirrored REAPER toolbar.
return function(app)
  local api, ImGui, UI, ctx = app.api, app.ImGui, app.UI, app.ctx
  local Core, Preview, NativeToolbar = app.Core, app.Preview, app.NativeToolbar
  local state = app.state
  local Session, Scales, Commands, Lanes = app.session, app.scales, app.commands, app.lanes
  local colors, grid_names, view = Session.colors, Session.grid_names, Session.view
  local clamp = Core.clamp
  local Panels = app.panels

  local toolbar_entries, toolbar_contents, toolbar_poll = {}, nil, 0
  local toolbar_images = {}
  local find = {
    pitch = { false, 0, 127 }, velocity = { false, 1, 127 }, duration = { false, 0, 16 },
  }
  local quantize_settings = { strength = 100, mode = "Starts" }

  local function edit_menu()
    local reason, notes = state.target.reason, Commands.notes_for_edit()
    local editable, has_notes = not reason, #notes > 0
    if ImGui.MenuItem(ctx, "Copy", "Cmd+C", false, has_notes) then Commands.copy_notes(false) end
    if ImGui.MenuItem(ctx, "Cut", "Cmd+X", false, editable and has_notes) then Commands.copy_notes(true) end
    if ImGui.MenuItem(ctx, "Paste", "Cmd+V", false, editable and state.clipboard ~= nil) then Commands.paste_notes() end
    ImGui.Separator(ctx)
    if ImGui.MenuItem(ctx, "Find Notes…") then
      find.request, find.target, find.in_time = true, state.target, false
    end
    if ImGui.MenuItem(ctx, "Split", "Cmd+E", false, editable and (state.caret ~= nil or state.time_range ~= nil)) then Commands.split_notes() end
    if ImGui.MenuItem(ctx, "Join", "Cmd+J", false, editable and has_notes) then Session.apply(Core.join(notes), "Join notes") end
    if ImGui.MenuItem(ctx, "Legato", nil, false, editable and has_notes) then
      Session.apply(Core.legato(notes, state.target.notes, state.time_range and Session.tick_at(state.time_range[2]) or state.target.last), "Legato")
    end
    if ImGui.MenuItem(ctx, "Stretch", nil, view.stretch or false, editable and has_notes) then
      view.stretch = not view.stretch
    end
  end

  local function toolbar()
    ImGui.BeginDisabled(ctx, state.target.reason ~= nil)
    if UI.button(ctx, "Draw", nil, nil, view.draw and "primary" or nil) then view.draw = not view.draw end
    ImGui.SameLine(ctx)
    if UI.button(ctx, "Quantize") then Commands.quantize() end
    ImGui.EndDisabled(ctx)
    ImGui.SameLine(ctx)
    ImGui.SetNextItemWidth(ctx, 66)
    if ImGui.BeginCombo(ctx, "##grid", Session.grid_name(view.grid, view.triplet)) then
      for index = 1, #grid_names do
        if ImGui.Selectable(ctx, Session.grid_name(index, view.triplet), index == view.grid) then view.grid = index end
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
    if UI.button(ctx, (api.GetPlayStateEx(state.target.project) & 1) == 0 and "Play" or "Stop", 53) then Session.toggle_play() end
    ImGui.SameLine(ctx)
    if UI.button(ctx, "Loop Playback", nil, nil, state.loop and "primary" or nil) then Session.toggle_loop() end

    Lanes.lane_controls()
    ImGui.SameLine(ctx)
    if UI.button(ctx, "Edit") then ImGui.OpenPopup(ctx, "##edit-notes") end
    if ImGui.BeginPopup(ctx, "##edit-notes") then
      edit_menu()
      ImGui.EndPopup(ctx)
    end
    ImGui.SameLine(ctx)
    ImGui.BeginDisabled(ctx, state.target.reason ~= nil)
    if UI.button(ctx, "Quantize Settings") then
      if not quantize_settings.grid then
        quantize_settings.grid, quantize_settings.triplet = view.grid, view.triplet
      end
      ImGui.OpenPopup(ctx, "##quantize-settings")
    end
    if ImGui.BeginPopup(ctx, "##quantize-settings") then
      local settings = quantize_settings
      if ImGui.BeginCombo(ctx, "Grid", Session.grid_name(settings.grid, settings.triplet)) then
        for index = 1, #grid_names do
          if ImGui.Selectable(ctx, Session.grid_name(index, settings.triplet), index == settings.grid) then settings.grid = index end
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
        Commands.quantize(settings)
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
      if not view.preview then Session.stop_preview() end
    end
    ImGui.EndDisabled(ctx)
    if ImGui.IsItemHovered(ctx, ImGui.HoveredFlags_AllowWhenDisabled) then
      ImGui.SetTooltip(ctx, can_preview and "Audition notes while transport is stopped."
        or "Note Preview requires SWS with track MIDI preview support.")
    end
    ImGui.SameLine(ctx)
    if UI.button(ctx, "Pattern") then ImGui.OpenPopup(ctx, "##pattern") end
    if ImGui.BeginPopup(ctx, "##pattern") then
      if ImGui.MenuItem(ctx, "Double Pattern", nil, false, not state.target.reason) then Commands.double_pattern() end
      if ImGui.BeginMenu(ctx, "Item Start and End", not state.target.reason and api.BR_SetItemEdges ~= nil) then
        local bounds = view.trim
        if not bounds or bounds.target ~= state.target then
          bounds = { target = state.target, first = state.target.start_qn, last = state.target.end_qn }
          view.trim = bounds
        end
        local changed, value = ImGui.InputDouble(ctx, "Start (project beats from zero)", bounds.first, 0, 0, "%.6f")
        if changed then bounds.first = value end
        changed, value = ImGui.InputDouble(ctx, "End (project beats from zero)", bounds.last, 0, 0, "%.6f")
        if changed then bounds.last = value end
        if UI.button(ctx, "Apply Bounds") then
          Commands.set_item_bounds(bounds.first, bounds.last)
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
    Scales.pitch_controls()
  end

  local function toggle_grid() view.show_grid = view.show_grid == false end
  local function toggle_snap() view.snap = not view.snap end

  local function mapped_toggle(read, write)
    return { active = read, run = write }
  end

  local mapped_commands = {
    [1014] = mapped_toggle(function() return view.snap end, toggle_snap),
    [1017] = mapped_toggle(function() return view.show_grid ~= false end, toggle_grid),
    [40009] = { run = Commands.quantize, edit = true, detail = "Quick quantize selected note starts in M3." },
    [40469] = { run = Commands.quantize, edit = true },
    [40210] = { run = function() Session.grid_size(-1) end },
    [40212] = { run = function() Session.grid_size(1) end },
    [40466] = { run = function() view.fit = true end },
    [40882] = { run = Commands.repeat_notes, edit = true },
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
    local snapshot, chosen = state.target, state.selection
    -- Native actions can show dialogs or open another window. Run after the ImGui frame.
    api.defer(function()
      local ran, message = NativeToolbar.dispatch(api, Core, snapshot, chosen, entry.id)
      state.status = message
      if ran and state.target.item == snapshot.item and state.target.take == snapshot.take then
        state.native_watch = { next_poll = 0 }
        Session.refresh(true)
      end
    end)
  end

  local function mirrored_toolbar()
    read_reaper_toolbar()
    if #toolbar_entries == 0 then
      UI.text_dim(ctx, "Customize REAPER’s MIDI piano roll toolbar to show it here.")
      return
    end
    local editor = NativeToolbar.editor(api, state.target.take)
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
          local disabled = not entry.id or file_action or (not mapped or mapped.edit) and state.target.reason ~= nil
          local name = entry.label
          local detail
          if not entry.id then detail = "Action unavailable in this REAPER profile."
          elseif file_action then detail = "MIDI file commands stay in REAPER."
          elseif disabled then detail = state.target.reason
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
    state.selection, state.time_range, state.native_watch = {}, nil, nil
    for _, note in ipairs(matches) do state.selection[note.index] = true end
  end

  local function find_matches()
    local filters, invalid = {}, false
    local candidates = {}
    for _, note in ipairs(state.target.notes) do
      if view.pitch_indices[note.pitch] and Core.contained(note, state.target) then candidates[#candidates + 1] = note end
    end
    for _, key in ipairs({ "pitch", "velocity", "duration" }) do
      local bounds = find[key]
      if bounds[1] then
        invalid = invalid or bounds[2] > bounds[3]
        filters[key] = { bounds[2], bounds[3] }
      end
    end
    if find.in_time then filters.time = state.time_range end
    return not invalid and next(filters) ~= nil and Core.find_notes(candidates, filters, Session.note_qn) or nil
  end

  local function find_notes_panel()
    if find.request then
      if find.target == state.target then ImGui.OpenPopup(ctx, "Find Notes") end
      find.request = nil
    end
    if not ImGui.BeginPopup(ctx, "Find Notes") then return end
    if find.target ~= state.target then
      ImGui.CloseCurrentPopup(ctx)
      ImGui.EndPopup(ctx)
      return
    end

    filter_range("Pitch", find.pitch, function(label, value)
      ImGui.SetNextItemWidth(ctx, 105)
      if ImGui.BeginCombo(ctx, label, Scales.pitch_label(value)) then
        for pitch = 0, 127 do
          if ImGui.Selectable(ctx, Scales.pitch_label(pitch), pitch == value) then value = pitch end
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
    ImGui.BeginDisabled(ctx, not state.time_range)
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
    for _, note in ipairs(Commands.notes_for_edit()) do
      if Core.contained(note, state.target) then contained[#contained + 1] = note end
    end
    return contained
  end

  local function draft_ramp(notes)
    return { target = state.target, notes = notes, first = 40, last = 110, request = true }
  end

  local function velocity_ramp_panel(base)
    if not state.ramp then return end
    if state.ramp.request then
      if state.ramp.target == state.target and base.velocity then
        ImGui.OpenPopup(ctx, "Velocity Ramp")
      else
        state.ramp = nil
        return
      end
      state.ramp.request = nil
    end
    if ImGui.IsPopupOpen(ctx, "Velocity Ramp") then
      ImGui.SetNextWindowPos(ctx, base.left + 8, base.top + 6, ImGui.Cond_Appearing)
    end
    if not ImGui.BeginPopup(ctx, "Velocity Ramp") then
      state.ramp = nil
      return
    end
    if state.ramp.target ~= state.target or not base.velocity then
      state.ramp = nil
      ImGui.CloseCurrentPopup(ctx)
      ImGui.EndPopup(ctx)
      return
    end

    ImGui.SetNextItemWidth(ctx, 110)
    local _, first = ImGui.InputInt(ctx, "Start velocity", state.ramp.first, 1)
    ImGui.SetNextItemWidth(ctx, 110)
    local _, last = ImGui.InputInt(ctx, "End velocity", state.ramp.last, 1)
    state.ramp.first, state.ramp.last = clamp(first, 1, 127), clamp(last, 1, 127)
    local edits = Core.velocity_ramp(state.ramp.notes, state.ramp.first, state.ramp.last, Session.note_qn) or {}
    state.ramp.preview = {}
    for _, edit in ipairs(edits) do state.ramp.preview[edit.index] = edit.velocity end
    ImGui.BeginDisabled(ctx, #edits == 0)
    if UI.button(ctx, "Apply Ramp") then
      state.ramp = nil
      Session.apply(edits, "Velocity ramp")
      ImGui.CloseCurrentPopup(ctx)
    end
    ImGui.EndDisabled(ctx)
    ImGui.SameLine(ctx)
    if UI.button(ctx, "Cancel") then
      state.ramp = nil
      ImGui.CloseCurrentPopup(ctx)
    end
    ImGui.EndPopup(ctx)
  end

  Panels.edit_menu = edit_menu
  Panels.toolbar = toolbar
  Panels.mirrored_toolbar = mirrored_toolbar
  Panels.find_notes_panel = find_notes_panel
  Panels.ramp_notes = ramp_notes
  Panels.draft_ramp = draft_ramp
  Panels.velocity_ramp_panel = velocity_ramp_panel
end
