-- Piano Roll: mouse drags on the canvas.
return function(app)
  local api, title, ImGui, Core, ctx = app.api, app.title, app.ImGui, app.Core, app.ctx
  local state = app.state
  local Session, Commands, Lanes, Canvas = app.session, app.commands, app.lanes, app.canvas
  local command_modifier, view = Session.command_modifier, Session.view
  local lane_view = Lanes.lane_view
  local clamp = Core.clamp
  local Gestures = app.gestures

  local function new_note(qn, pitch)
    local grid = Session.grid_division()
    local start = view.snap and Core.grid_qn(qn, state.target.start_qn, grid, false) or qn
    local first = math.max(state.target.first, Session.tick_at(start))
    local last = math.min(state.target.last, Session.tick_at(math.max(start, Session.note_qn(state.target.first)) + grid))
    if first < last then
      return { first = first, last = last, pitch = pitch, velocity = view.velocity or 96,
        channel = view.channel or 0, muted = false }
    end
  end

  local function stretch_bounds()
    local notes = Commands.notes_for_edit()
    if #notes == 0 then return end
    local first, last = math.huge, -math.huge
    for _, note in ipairs(notes) do
      first = math.min(first, Session.note_qn(note.first))
      last = math.max(last, Session.note_qn(note.last))
    end
    return first, last, notes
  end

  local function ruler_qn(base, x, mods)
    local snap = view.snap and (mods & command_modifier) == 0
    local qn = clamp(Canvas.qn_at(base, x), state.target.start_qn, state.target.end_qn)
    return clamp(Session.note_qn(Session.tick_at(qn, snap, true)), state.target.start_qn, state.target.end_qn)
  end

  local function controller_gesture(base, slot, x, y)
    local point = Lanes.controller_hit(base, slot, x, y)
    local qn = Canvas.qn_at(base, x)
    if not point and (qn < state.target.start_qn or qn >= state.target.end_qn) then return end
    state.gesture = { kind = "controller", slot = slot, channel = lane_view.channel, point = point, x = x, y = y }
  end

  local function begin_gesture(base, x, y, mods)
    local qn, pitch = Canvas.qn_at(base, x), Canvas.pitch_at(base, y)
    local shift = (mods & ImGui.Mod_Shift) ~= 0
    if y < base.time_y then
      local left, right = Canvas.position(base, state.range[1]), Canvas.position(base, state.range[2])
      local edge = math.abs(x - left) < 9 and 1 or math.abs(x - right) < 9 and 2
      if edge then
        state.gesture = { kind = "loop", edge = edge, range = { state.range[1], state.range[2] } }
      else
        local safe_qn = clamp(qn, state.target.start_qn, state.target.end_qn)
        api.SetEditCurPos2(state.target.project, api.TimeMap2_QNToTime(state.target.project, safe_qn), false, false)
      end
      return
    end
    if y < base.y then
      if view.stretch and not state.target.reason then
        local first, last, notes = stretch_bounds()
        if first then
          local edge = math.abs(x - Canvas.position(base, first)) < 8 and first
            or math.abs(x - Canvas.position(base, last)) < 8 and last
          if edge then
            state.gesture = { kind = "stretch", anchor = edge == first and last or first, edge = edge, notes = notes, edits = {} }
            return
          end
        end
      end
      state.gesture = { kind = "time", start = ruler_qn(base, x, mods), x = x }
      return
    end
    if state.target.reason then return end

    local slot = Lanes.lane_at(base, y)
    if slot and slot.lane.message then
      controller_gesture(base, slot, x, y)
      return
    end
    if slot then
      local nearest, distance = nil, 7
      -- Draw order and hit order agree when a chord shares one velocity stem.
      for index = #state.target.notes, 1, -1 do
        local note = state.target.notes[index]
        local stem_x = Canvas.position(base, Session.note_qn(note.first))
        local stem_y = Lanes.lane_point_y(slot, note.velocity)
        local d = math.abs(stem_x - x)
        if view.pitch_indices[note.pitch] and d < distance and y >= stem_y - 7 then nearest, distance = note, d end
      end
      if nearest then
        if not state.selection[nearest.index] then
          if not shift then state.selection = {} end
          state.selection[nearest.index] = true
        end
        state.gesture = { kind = "velocity", y = y, slot = slot, notes = Session.selected(), edits = {} }
      end
      return
    end

    if y >= base.grid_bottom then return end
    local note, left, right = Canvas.hit_note(base, x, y)
    if ImGui.IsMouseDoubleClicked(ctx, ImGui.MouseButton_Left) and not view.draw then
      if note then
        Session.apply({ { index = note.index, delete = true } }, "Delete note")
      elseif qn >= state.target.start_qn and qn < state.target.end_qn then
        local added = new_note(qn, pitch)
        if added and Session.apply({ added }, "Draw note", true) then Session.audition(added, true) end
      end
      state.gesture = nil
    elseif view.draw then
      state.gesture = { kind = "paint", x = x, y = y, pending = {}, edits = {}, erase = note ~= nil }
    elseif note then
      if shift then
        state.selection[note.index] = not state.selection[note.index]
        if not state.selection[note.index] then return end
      elseif not state.selection[note.index] then
        state.selection = { [note.index] = true }
      end
      local edge_size = math.min((right - left) * .25, 7)
      local edge = x < left + edge_size and "first" or x > right - edge_size and "last"
      view.velocity, view.channel = note.velocity, note.channel
      state.gesture = { kind = edge and "resize" or "move", edge = edge, x = x, y = y, qn = qn,
        pitch = pitch, primary = note.index, preview_pitch = pitch, anchor = edge and note[edge] or note.first, notes = Session.selected(), edits = {} }
    else
      state.time_range = nil
      if not shift then state.selection = {} end
      state.gesture = { kind = "marquee", x = x, y = y, keep = state.selection, edits = {} }
    end
  end

  local function paint(base, drag, x, y)
    x, y = clamp(x, base.x, base.right), clamp(y, base.y, base.grid_bottom - 1)
    local grid = Session.grid_division()
    local pixels_per_cell = view.scale * grid
    local samples = math.max(1, math.ceil(math.max(math.abs(x - drag.x) / math.max(1, pixels_per_cell / 2),
      math.abs(y - drag.y) / (base.row / 2))))
    for step = 0, samples do
      local px = drag.x + (x - drag.x) * step / samples
      local py = drag.y + (y - drag.y) * step / samples
      local qn = Canvas.qn_at(base, px)
      if qn >= state.target.start_qn and qn < state.target.end_qn then
        local hit = Canvas.hit_note(base, px, py)
        if drag.erase then
          if hit and not drag.pending[hit.index] then
            drag.pending[hit.index] = true
            drag.edits[#drag.edits + 1] = { index = hit.index, delete = true }
          end
        elseif not hit then
          -- Dragged notes tile the visible grid even when note placement snap is off.
          local step_qn = Core.grid_qn(qn, state.target.start_qn, grid, false)
          local placed_qn = not view.snap and #drag.edits == 0 and qn or step_qn
          local note = new_note(placed_qn, Canvas.pitch_at(base, py))
          if note then
            local key = Canvas.pitch_at(base, py) .. ":" .. step_qn
            if not drag.pending[key] then
              drag.pending[key] = true
              local function overlaps(other)
                return other.pitch == note.pitch and other.channel == note.channel
                  and note.first < other.last and other.first < note.last
              end
              local clear = true
              for _, other in ipairs(state.target.notes) do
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
                  Session.audition(note, true)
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
    local drag = state.gesture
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
      local qn = point and Session.note_qn(point.tick) + (x - drag.x) / view.scale or Canvas.qn_at(base, x)
      local snap = view.snap and (mods & command_modifier) == 0
      local tick = point and math.abs(x - drag.x) < 2 and point.tick or Session.tick_at(qn, snap, true)
      local maximum = slot.lane.maximum or 127
      local scale = maximum / (slot.bottom - slot.top - 10)
      local value = point and point.value + (drag.y - y) * scale or (slot.bottom - 5 - y) * scale
      value = clamp(Core.round(value), 0, maximum)
      local shape = not point and lane_view.shape or nil
      if slot.lane.switch then
        value = value >= 64 and 127 or 0
        shape = 0
      end
      drag.edit = { index = point and point.index, tick = clamp(tick, state.target.first, state.target.last - 1), value = value, shape = shape }
    elseif drag.kind == "velocity" then
      local delta = Core.round((drag.y - y) * 127 / (drag.slot.bottom - drag.slot.top - 10))
      drag.edits = {}
      for _, note in ipairs(drag.notes) do
        local edit = Core.copy(note)
        edit.velocity = clamp(note.velocity + delta, 1, 127)
        if edit.velocity ~= note.velocity then drag.edits[#drag.edits + 1] = edit end
      end
    elseif drag.kind == "loop" then
      local qn = Canvas.qn_at(base, x)
      local step = view.snap and Session.grid_division() or .01
      if view.snap then qn = Core.grid_qn(qn, state.target.start_qn, step, true) end
      step = math.min(step, (state.range[2] - state.range[1]) / 2)
      if drag.edge == 1 then drag.range[1] = clamp(qn, state.target.start_qn, state.range[2] - step)
      else drag.range[2] = clamp(qn, state.range[1] + step, state.target.end_qn) end
    elseif drag.kind == "time" then
      if math.abs(x - drag.x) >= 3 then drag.finish = ruler_qn(base, x, mods) else drag.finish = nil end
    elseif drag.kind == "stretch" then
      local edge = ruler_qn(base, x, mods)
      local factor = (edge - drag.anchor) / (drag.edge - drag.anchor)
      drag.edits = factor > 0 and Core.stretch(drag.notes, drag.anchor, factor, Session.note_qn, Session.tick_at) or {}
    elseif drag.kind == "marquee" then
      local left, right = math.min(drag.x, x), math.max(drag.x, x)
      local top, bottom = math.min(drag.y, y), math.max(drag.y, y)
      state.selection = {}
      for index, value in pairs(drag.keep) do state.selection[index] = value end
      for _, note in ipairs(state.target.notes) do
        local x1, y1, x2, y2 = Canvas.note_bounds(base, note)
        if x1 < right and x2 > left and y1 < bottom and y2 > top then state.selection[note.index] = true end
      end
      drag.rect = { left, top, right, bottom }
    elseif drag.kind == "move" or drag.kind == "resize" then
      local anchor_qn = Session.note_qn(drag.anchor)
      local use_grid = view.snap and (mods & command_modifier) == 0
      local dest = anchor_qn + (x - drag.x) / view.scale
      local delta = math.abs(x - drag.x) >= 2 and Session.tick_at(dest, use_grid, true) - drag.anchor or 0
      if drag.kind == "move" then
        local row_delta = view.pitch_indices[Canvas.pitch_at(base, y)] - view.pitch_indices[drag.pitch]
        drag.edits = Commands.move_in_rows(drag.notes, delta, row_delta)
        local primary
        for _, edit in ipairs(drag.edits) do if edit.index == drag.primary then primary = edit end end
        local pitch = primary and primary.pitch or drag.pitch
        if pitch ~= drag.preview_pitch then
          drag.preview_pitch = pitch
          if primary then Session.audition(primary, true) else Session.stop_preview() end
        end
      else
        drag.edits = Core.resize(drag.notes, drag.edge, delta, state.target.first, state.target.last)
      end
    end
  end

  local function finish_gesture()
    local drag = state.gesture
    state.gesture = nil
    if drag.kind == "lane-size" then
      if drag.height ~= drag.first_height then
        lane_view.height = drag.height
        api.SetExtState(title, "ExpressionLanesHeight", tostring(drag.height), true)
      end
      return
    end
    if drag.kind == "controller" then
      if drag.edit then Lanes.edit_controller(drag.slot.lane, drag.channel, drag.edit) end
      return
    end
    if drag.kind == "loop" then
      state.range = drag.range
      if state.loop and not Core.update_loop(api, state.loop, state.range[1], state.range[2]) then state.loop = nil end
      return
    end
    if drag.kind == "time" then
      local finish = drag.finish or drag.start
      state.caret, state.time_range = math.min(drag.start, finish), nil
      if finish ~= drag.start then
        state.time_range = { state.caret, math.max(drag.start, finish) }
        state.selection = {}
      end
      return
    end
    local names = { stretch = "Stretch notes", paint = drag.erase and "Erase notes" or "Draw notes", velocity = "Edit velocity",
      move = "Move notes", resize = "Resize notes" }
    if names[drag.kind] then Session.apply(drag.edits, names[drag.kind], drag.kind == "paint" and not drag.erase) end
  end

  Gestures.stretch_bounds = stretch_bounds
  Gestures.begin_gesture = begin_gesture
  Gestures.update_gesture = update_gesture
  Gestures.finish_gesture = finish_gesture
end
