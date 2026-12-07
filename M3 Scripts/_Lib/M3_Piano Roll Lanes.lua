-- Piano Roll: velocity and MIDI controller lanes.
return function(app)
  local api, title, ImGui, UI, Core, ctx = app.api, app.title, app.ImGui, app.UI, app.Core, app.ctx
  local state = app.state
  local Session, Canvas = app.session, app.canvas
  local colors = Session.colors
  local clamp = Core.clamp
  local Lanes = app.lanes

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
    if lane_view.target ~= state.target then
      lane_view.target, lane_view.points = state.target, Core.controller_points(api, state.target)
    end
    return lane_view.points[Core.controller_key(lane, lane_view.channel)] or {}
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
      if point.tick >= state.target.first and point.tick < state.target.last then
        local dx = Canvas.position(base, Session.note_qn(point.tick)) - x
        local dy = lane_point_y(slot, point.value) - y
        if dx * dx + dy * dy <= distance then nearest, distance = point, dx * dx + dy * dy end
      end
    end
    return nearest
  end

  local function edit_controller(lane, channel, edit)
    local written, message = Core.edit_controller(api, state.target, lane, channel, edit)
    state.status = message
    if written then
      local previous_selection = state.selection
      Session.refresh(true)
      state.selection = previous_selection
    end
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
    local first = math.max(base.x, Canvas.position(base, state.target.start_qn))
    local last = math.min(base.right, Canvas.position(base, state.target.end_qn))
    if last <= first then return end
    ImGui.DrawList_PushClipRect(dl, first, slot.top, last, slot.bottom, true)
    if lane.maximum then
      local center = lane_point_y(slot, 8192)
      line(dl, first, center, last, center, colors.border)
    end

    if state.gesture and state.gesture.kind == "controller" and state.gesture.slot.lane == lane and state.gesture.edit then
      local edit = state.gesture.edit
      local preview = {}
      for _, point in ipairs(points) do
        if point.index ~= edit.index and (edit.index or point.tick ~= edit.tick) then
          preview[#preview + 1] = point
        end
      end
      preview[#preview + 1] = {
        tick = edit.tick, value = edit.value, active = true,
        shape = edit.shape or (state.gesture.point and state.gesture.point.shape) or 0,
        tension = state.gesture.point and state.gesture.point.tension,
      }
      table.sort(preview, function(a, b) return a.tick < b.tick end)
      points = preview
    end
    for index, point in ipairs(points) do
      local x, y = Canvas.position(base, Session.note_qn(point.tick)), lane_point_y(slot, point.value)
      local following = points[index + 1]
      local next_x = following and Canvas.position(base, Session.note_qn(following.tick)) or last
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
      if x >= first and x < last and point.tick >= state.target.first and point.tick < state.target.last then
        dot(dl, x, y, point.active and 4 or 3, color)
      end
    end
    ImGui.DrawList_PopClipRect(dl)
  end

  Lanes.lanes = lanes
  Lanes.lane_view = lane_view
  Lanes.controller_shapes = controller_shapes
  Lanes.lane_controls = lane_controls
  Lanes.lane_at = lane_at
  Lanes.lane_point_y = lane_point_y
  Lanes.controller_hit = controller_hit
  Lanes.edit_controller = edit_controller
  Lanes.draw_controller_lane = draw_controller_lane
end
