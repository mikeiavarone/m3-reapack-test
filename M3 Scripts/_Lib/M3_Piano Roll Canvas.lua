-- Piano Roll: layout, hit testing, drawing, scroll and zoom.
return function(app)
  local api, ImGui, UI, Core, ctx = app.api, app.ImGui, app.UI, app.Core, app.ctx
  local state = app.state
  local Session, Scales, Commands = app.session, app.scales, app.commands
  local Lanes, Gestures, Panels = app.lanes, app.gestures, app.panels
  local colors, command_modifier, view = Session.colors, Session.command_modifier, Session.view
  local controller_shapes, lane_view, lanes = Lanes.controller_shapes, Lanes.lane_view, Lanes.lanes
  local clamp = Core.clamp
  local Canvas = app.canvas

  local black_keys = { [1] = true, [3] = true, [6] = true, [8] = true, [10] = true }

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
    local first, last = state.target.start_qn, state.target.end_qn
    if #notes > 0 then
      local low, high = #view.pitches, 0
      first, last = math.huge, -math.huge
      for _, note in ipairs(notes) do
        local index = view.pitch_indices[note.pitch] or view.top
        low, high = math.min(low, index), math.max(high, index)
        first, last = math.min(first, Session.note_qn(note.first)), math.max(last, Session.note_qn(note.last))
      end
      view.top = clamp(math.floor((low + high + base.rows) / 2), base.rows, #view.pitches)
    else
      view.top = clamp((view.pitch_indices[60] or (#view.pitches + 1) // 2) + base.rows // 2, base.rows, #view.pitches)
    end
    local padding = math.max(.03, (last - first) * .035)
    view.first = math.max(state.target.start_qn - padding, first - padding)
    view.scale = clamp(base.w / math.max(.125, last + padding - view.first), 1, 2200)
  end

  local function note_bounds(base, note)
    local first, last = position(base, Session.note_qn(note.first)), position(base, Session.note_qn(note.last))
    local top = row(base, note.pitch)
    return first, top + 2, math.max(first + 3, last), top + base.row - 2
  end

  local function hit_note(base, x, y)
    local pitch = pitch_at(base, y)
    for index = #state.target.notes, 1, -1 do
      local note = state.target.notes[index]
      if note.pitch == pitch then
        local left, _, right = note_bounds(base, note)
        if x >= left and x < right then return note, left, right end
      end
    end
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
      local note_name = api.GetTrackMIDINoteNameEx(state.target.project, state.target.track, pitch, view.channel or 0)
      if note_name and note_name ~= "" then
        ImGui.DrawList_PushClipRect(dl, base.left, y, base.x - 2, y + base.row, true)
        label(dl, base.left + 5, y + 2, black and colors.text or colors.black, note_name)
        ImGui.DrawList_PopClipRect(dl)
      elseif pitch % 12 == 0 or view.fold ~= "All Notes" then
        label(dl, base.left + 5, y + 2, black and colors.text or colors.black, Scales.pitch_label(pitch))
      end
      if pitch % 12 == 0 then line(dl, base.x, y + base.row, base.right, y + base.row, colors.line) end
    end

    ImGui.DrawList_PushClipRect(dl, base.x, base.top, base.right, base.bottom, true)
    local active_range, active_caret = state.time_range, state.caret
    if state.gesture and state.gesture.kind == "time" then
      local finish = state.gesture.finish or state.gesture.start
      active_range = { math.min(state.gesture.start, finish), math.max(state.gesture.start, finish) }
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
      local first, last = Gestures.stretch_bounds()
      if first then
        for _, edge in ipairs({ first, last }) do
          local x = position(base, edge)
          rect(dl, x - 4, base.y - 10, x + 4, base.y, colors.selected, 2)
        end
      end
    end
    local blank_left = position(base, state.target.start_qn)
    local blank_right = position(base, state.target.end_qn)
    if blank_left > base.x then rect(dl, base.x, base.y, blank_left, base.bottom, 0x0E151AC9) end
    if blank_right < base.right then rect(dl, blank_right, base.y, base.right, base.bottom, 0x0E151AC9) end
    local displayed_grid = Session.grid_division()
    while displayed_grid * view.scale < 7 do displayed_grid = displayed_grid * 2 end
    local first = math.max(view.first, state.target.start_qn)
    local last = math.min(view.first + base.w / view.scale, state.target.end_qn)
    if view.show_grid ~= false then
      local grid_index = math.ceil((first - state.target.start_qn) / displayed_grid - 1e-9)
      while state.target.start_qn + grid_index * displayed_grid <= last + 1e-9 do
        local x = position(base, state.target.start_qn + grid_index * displayed_grid)
        line(dl, x, base.y, x, base.bottom, colors.line)
        grid_index = grid_index + 1
      end
    end
    local measure, measure_first, measure_last = api.TimeMap_QNToMeasures(state.target.project, first)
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
      local next_measure, next_first, next_last = api.TimeMap_QNToMeasures(state.target.project, measure_last + 1e-7)
      if next_last <= measure_last then break end
      measure, measure_first, measure_last = next_measure, next_first, next_last
    end

    local loop_range = state.gesture and state.gesture.kind == "loop" and state.gesture.range or state.range
    local loop_x1, loop_x2 = position(base, loop_range[1]), position(base, loop_range[2])
    rect(dl, loop_x1, base.top + 2, loop_x2, base.top + 14, state.loop and colors.loop_on or colors.loop, 3)
    rect(dl, loop_x1, base.top + 2, loop_x1 + 5, base.top + 14, colors.teal, 2)
    rect(dl, loop_x2 - 5, base.top + 2, loop_x2, base.top + 14, colors.teal, 2)
    line(dl, blank_left, base.time_y, blank_left, base.bottom, colors.border)
    line(dl, blank_right, base.time_y, blank_right, base.bottom, colors.border)
    for _, slot in ipairs(base.lanes) do
      if slot.lane.message then Lanes.draw_controller_lane(base, dl, slot) end
    end

    local changes = {}
    if state.gesture then
      for _, edit in ipairs(state.gesture.edits or {}) do if edit.index then changes[edit.index] = edit end end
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
          local text = Scales.pitch_label(note.pitch)
          local width, height = ImGui.CalcTextSize(ctx, text)
          if text_x + width <= text_right then
            label(dl, text_x, math.floor((y1 + y2 - height) / 2), colors.black, text)
          end
        end
      end
      if base.velocity then
        local preview = state.ramp and state.ramp.target == state.target and state.ramp.preview and state.ramp.preview[note.index]
        local stem_top = Lanes.lane_point_y(base.velocity, preview or note.velocity)
        local stem_color = preview and colors.selected or color
        line(dl, x1, stem_top, x1, base.velocity.bottom - 5, stem_color, active and 2 or 1)
        ImGui.DrawList_AddCircleFilled(dl, x1, stem_top, active and 3.5 or 2.5, stem_color)
      end
    end
    for _, note in ipairs(state.target.notes) do
      local updated = changes[note.index] or note
      if not updated.delete then draw_note(updated, state.selection[note.index]) end
    end
    if state.gesture then
      for _, edit in ipairs(state.gesture.edits or {}) do if not edit.index then draw_note(edit, true) end end
      if state.gesture.rect then
        local x1, y1, x2, y2 = table.unpack(state.gesture.rect)
        rect(dl, x1, clamp(y1, base.y, base.grid_bottom), x2, clamp(y2, base.y, base.grid_bottom), colors.overlay)
      end
    end

    UI.pop_font(ctx)

    local playing = api.GetPlayStateEx(state.target.project)
    local clock = (playing & 1) ~= 0 and api.GetPlayPositionEx(state.target.project) or api.GetCursorPositionEx(state.target.project)
    local playhead = position(base, api.TimeMap2_timeToQN(state.target.project, clock))
    line(dl, playhead, base.top + 14, playhead, base.bottom, colors.text, 1.5)
    ImGui.DrawList_PopClipRect(dl)
    if base.divider_y then
      local y = base.divider_y
      local middle = (base.left + base.right) / 2
      local active = base.divider_hovered or (state.gesture and state.gesture.kind == "lane-size")
      rect(dl, base.left, y, base.right, y + base.divider_height, active and colors.piano_dark or colors.lane)
      line(dl, base.left, y + .5, base.right, y + .5, colors.border)
      line(dl, middle - 15, y + 4, middle + 15, y + 4, active and colors.teal or colors.text, 2)
    end
    ImGui.DrawList_PopClipRect(dl)
  end

  local function visible_bounds(base)
    local margin = .25
    return state.target.start_qn - margin, math.max(state.target.start_qn - margin,
      state.target.end_qn + margin - base.w / view.scale)
  end

  local function canvas()
    Scales.update_pitch_rows()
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
    local resizing = state.gesture and state.gesture.kind == "lane-size"
    local requested_height = resizing and state.gesture.height or lane_view.height or default_height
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
      if #state.target.notes > 0 then
        local low, high = #view.pitches, 0
        for _, note in ipairs(state.target.notes) do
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
        state.gesture = { kind = "lane-size", y = y, first_height = total_lane_height, height = total_lane_height }
      elseif hovered and x >= base.x then
        state.native_watch = nil
        Gestures.begin_gesture(base, x, y, mods)
      elseif hovered and y >= base.y and y < base.grid_bottom then
        Session.audition({ pitch = pitch_at(base, y), channel = view.channel or 0, velocity = view.velocity or 96 }, true)
      end
    end
    if state.preview_note and (not focused or Commands.pressed(ImGui.Key_Escape)
        or ImGui.IsMouseReleased(ctx, ImGui.MouseButton_Left) or api.GetPlayStateEx(state.target.project) ~= 0
        or api.time_precise() >= state.preview_note.deadline) then
      Session.stop_preview()
    end
    if state.gesture then
      if not focused or Commands.pressed(ImGui.Key_Escape) then
        state.gesture = nil
        Session.stop_preview()
      else
        Gestures.update_gesture(base, x, y, mods)
        if ImGui.IsMouseReleased(ctx, ImGui.MouseButton_Left) then
          Gestures.finish_gesture()
          Session.stop_preview()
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
      elseif vertical ~= 0 and Lanes.lane_at(base, y) then
        local steps = math.max(1, Core.round(math.abs(vertical)))
        lane_view.scroll = clamp(lane_view.scroll + (vertical < 0 and steps or -steps), 1, scroll_max)
      elseif vertical ~= 0 then
        view.top = clamp(view.top + Core.round(vertical * 3), rows, #view.pitches)
      end
      if horizontal ~= 0 then view.first = view.first - horizontal * math.max(.25, base.w / view.scale * .13) end
      view.first = clamp(view.first, visible_bounds(base))
    end

    -- Actions such as undo may replace the currently selected item.
    Commands.keys(base, mods)
    if not state.target.item then return end
    local hovered_slot = hovered and Lanes.lane_at(base, y)
    local hovered_point = hovered_slot and hovered_slot.lane.message and x >= base.x
      and not state.gesture and Lanes.controller_hit(base, hovered_slot, x, y)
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
        if point and not state.target.reason then
          lane_view.menu = { target = state.target, lane = slot.lane, channel = lane_view.channel, point = point }
          ImGui.OpenPopup(ctx, "##controller-edit")
        end
      elseif slot and slot == base.velocity then
        ImGui.OpenPopup(ctx, "##velocity-edit")
      elseif y < base.grid_bottom then
        ImGui.OpenPopup(ctx, "##canvas-edit")
      end
    end
    if ImGui.BeginPopup(ctx, "##canvas-edit") then
      Panels.edit_menu()
      ImGui.EndPopup(ctx)
    end
    if ImGui.BeginPopup(ctx, "##controller-edit") then
      local menu = lane_view.menu
      if menu.target ~= state.target then ImGui.CloseCurrentPopup(ctx)
      else
        if ImGui.MenuItem(ctx, "Delete point") then
          Lanes.edit_controller(menu.lane, menu.channel, { index = menu.point.index, delete = true })
        end
        if not menu.lane.switch then
          for _, shape in ipairs(controller_shapes) do
            if ImGui.MenuItem(ctx, shape[1], nil, menu.point.shape == shape[2]) then
              Lanes.edit_controller(menu.lane, menu.channel, { index = menu.point.index, shape = shape[2] })
            end
          end
        end
      end
      ImGui.EndPopup(ctx)
    end
    if ImGui.BeginPopup(ctx, "##velocity-edit") then
      local notes = Panels.ramp_notes()
      local available = not state.target.reason and Core.velocity_ramp(notes, 40, 110, Session.note_qn) ~= nil
      if ImGui.MenuItem(ctx, "Velocity Ramp…", nil, false, available) then state.ramp = Panels.draft_ramp(notes) end
      if not available then ImGui.TextDisabled(ctx, state.target.reason or "Select notes at two or more positions.") end
      ImGui.EndPopup(ctx)
    end
    Panels.find_notes_panel()
    Panels.velocity_ramp_panel(base)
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
    local warning = state.status or state.target.reason
    if warning then ImGui.TextColored(ctx, colors.invalid, warning) end
  end

  Canvas.position = position
  Canvas.qn_at = qn_at
  Canvas.pitch_at = pitch_at
  Canvas.fit = fit
  Canvas.note_bounds = note_bounds
  Canvas.hit_note = hit_note
  Canvas.show = canvas
end
