-- Piano Roll: shared editor state, the selected item, note writes, grid, playback and audition.
return function(app)
  local api, ImGui, Core, Preview, NativeToolbar = app.api, app.ImGui, app.Core, app.Preview, app.NativeToolbar
  local state = app.state
  local clamp = Core.clamp
  local Session = app.session

  local colors = {
    dark = 0x161D22FF, light = 0x1E282FFF, piano_dark = 0x29333BFF, piano_light = 0xBCC7CAFF,
    lane = 0x12191FFF, line = 0x53656B65, border = 0x627780AC, text = 0xCDD9DDFF,
    black = 0x152229FF, teal = 0x36C8B6FF, muted = 0x658583FF, selected = 0xF4CF83FF,
    loop = 0x256A66FF, loop_on = 0x357F73FF, overlay = 0x57C5BE44, invalid = 0xF2A884FF,
  }
  local grids = { 4, 2, 1, .5, .25, .125, .0625 }
  local grid_names = { "1 bar (4 beats)", "1/2", "1/4", "1/8", "1/16", "1/32", "1/64" }
  local command_modifier = ImGui.Mod_Super | ImGui.Mod_Ctrl
  local view = { grid = 5, snap = true, draw = false, top = 73, focus = false, fit = true }
  local last_poll = 0

  local function stop_preview()
    Preview.stop(api, state.preview_note)
    state.preview_note = nil
  end

  local function audition(note, held)
    if not view.preview or not note or note.muted or api.GetPlayStateEx(state.target.project) ~= 0 then return end
    stop_preview()
    state.preview_note = Preview.play(api, state.target.project, state.target.track, note, held)
    if not state.preview_note then state.status = "REAPER could not preview this note." end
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
    if state.loop and project_open(state.loop.project) then Core.restore_loop(api, state.loop) end
    state.loop = nil
  end

  api.atexit(function()
    stop_preview()
    release_loop()
  end)

  local function refresh(force)
    local project, item, take = Core.target(api)
    local switching = not state.target or state.target.project ~= project or state.target.item ~= item or state.target.take ~= take
    if switching then
      release_loop()
      stop_preview()
      state.caret, state.time_range = nil, nil
      state.gesture, state.status, state.selection, state.range, state.native_watch = nil, nil, {}, {}, nil
      view.fit, view.focus = true, false
      state.target = item and Core.read(api, project, item, take) or { project = project }
      if item then state.range = { state.target.start_qn, state.target.end_qn } end
    elseif item then
      local now = api.time_precise()
      if force or now - last_poll >= .10 then
        last_poll = now
        if force or not Core.current(api, state.target) then
          local previous = state.target
          state.target = Core.read(api, project, item, take)
          if state.gesture then
            stop_preview()
            state.status = "The MIDI item changed. Edit cancelled."
          end
          state.gesture = nil
          if state.target.hash ~= previous.hash then
            state.selection = {}
            if state.native_watch then state.native_watch.signature = nil end
          end
          if state.target.start_qn ~= previous.start_qn or state.target.end_qn ~= previous.end_qn then
            local first, last = math.max(state.range[1], state.target.start_qn), math.min(state.range[2], state.target.end_qn)
            if last <= first then first, last = state.target.start_qn, state.target.end_qn end
            state.range = { first, last }
            if state.loop and not Core.update_loop(api, state.loop, first, last) then state.loop = nil end
            state.time_range = nil
            if state.caret then state.caret = clamp(state.caret, state.target.start_qn, state.target.end_qn) end
            view.fit = true
          end
        end
      end
    end
    if item and state.native_watch then
      local now = api.time_precise()
      if now >= state.native_watch.next_poll then
        state.native_watch.next_poll = now + .10
        local indices, signature = NativeToolbar.selection(api, take)
        if signature ~= state.native_watch.signature then
          state.selection = {}
          for _, index in ipairs(indices) do state.selection[index] = true end
          state.native_watch.signature = signature
        end
      end
    end
    if state.loop and not Core.owns_loop(api, state.loop) then
      state.loop = nil
      state.status = "REAPER’s loop settings changed."
    end
  end

  local function note_qn(tick)
    return api.MIDI_GetProjQNFromPPQPos(state.target.take, tick)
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
    return Core.tick_at(api, state.target, qn, use_grid and grid_division(), round)
  end

  local function selected()
    return Core.selected(state.target.notes, state.selection)
  end

  local function apply(edits, name, select_added)
    if #edits == 0 then return end
    state.native_watch = nil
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
    local written, message = Core.apply(api, state.target, edits, name)
    state.status = message
    if not written then
      if not Core.current(api, state.target) then refresh(true) end
      return false
    end
    refresh(true)
    state.selection = {}
    for _, note in ipairs(state.target.notes or {}) do
      if ((select_added == true or select_added == "both") and additions[key(note)])
          or (select_added ~= true and retain[key(note)]) then state.selection[note.index] = true end
    end
    return true
  end

  local function toggle_play()
    stop_preview()
    local playing = api.GetPlayStateEx(state.target.project)
    if (playing & 4) ~= 0 then return end
    if (playing & 1) ~= 0 then
      api.OnStopButtonEx(state.target.project)
    else
      if state.loop then
        local cursor = api.TimeMap2_timeToQN(state.target.project, api.GetCursorPositionEx(state.target.project))
        if cursor < state.range[1] or cursor >= state.range[2] then
          api.SetEditCurPos2(state.target.project, api.TimeMap2_QNToTime(state.target.project, state.range[1]), false, false)
        end
      end
      api.OnPlayButtonEx(state.target.project)
    end
  end

  local function toggle_loop()
    if state.loop then
      release_loop()
    else
      state.loop = Core.start_loop(api, state.target.project, state.range[1], state.range[2])
    end
  end

  local function grid_size(delta)
    view.grid = clamp(view.grid + delta, 1, #grids)
  end

  Session.colors = colors
  Session.grid_names = grid_names
  Session.command_modifier = command_modifier
  Session.view = view
  Session.stop_preview = stop_preview
  Session.audition = audition
  Session.refresh = refresh
  Session.note_qn = note_qn
  Session.grid_division = grid_division
  Session.grid_name = grid_name
  Session.tick_at = tick_at
  Session.selected = selected
  Session.apply = apply
  Session.toggle_play = toggle_play
  Session.toggle_loop = toggle_loop
  Session.grid_size = grid_size
end
