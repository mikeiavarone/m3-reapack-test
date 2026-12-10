--[[
  M3_Pomodoro Timer: a focus/break timer in a dockable REAPER window.

  Custom focus, short break, and long break lengths, the number of focus
  sessions before a long break (0 = no long breaks), a pin button that keeps
  the window on top, and an optional reminder chime every N
  minutes. When a reminder lands on the end of a phase, only the end sound
  plays. Sounds play outside REAPER's audio engine, so playback, recording,
  and the project are never touched.

  Closing the window pauses the timer and remembers where it was.
  Space starts or pauses while the window has focus.

  "Focus only" (2026-12-10) leaves out the breaks: each focus session is
  followed by the next one.

  "Start or Pause", "Reset" and "Skip" actions (for shortcuts and toolbars) set
  the global M3_POMODORO_COMMAND and run this file. With the window open they
  pass the command to it through a session ExtState; with it closed, Start or
  Pause opens the window and starts it, and Reset and Skip change the saved
  timer. The Start or Pause toolbar button is lit while the timer runs.
--]]
local r = reaper

----------------------------------------------------------------------
-- Timer logic: pure Lua, no REAPER calls (tested by _Tests/M3_Focus_Pomodoro Timer Tests.lua)
----------------------------------------------------------------------
local P = {}

P.PHASES = { "focus", "short", "long" }
P.LABELS = { focus = "Focus", short = "Short Break", long = "Long Break" }

function P.defaults()
  return {
    focus = 25 * 60, short = 5 * 60, long = 15 * 60,
    sessions = 4,              -- focus sessions before a long break; 0 = no long breaks
    reminder = 0,              -- reminder interval in focus; 0 = off
    break_reminders = false,   -- also remind during breaks
    auto_start = true,         -- start the next phase without a click
    focus_only = false,        -- no breaks: focus follows focus
  }
end

function P.new()
  return { phase = "focus", elapsed = 0, running = false, cycle = 0, completed = 0 }
end

function P.duration(state, settings)
  return math.max(1, settings[state.phase] or 1)
end

function P.remaining(state, settings)
  return math.max(0, P.duration(state, settings) - state.elapsed)
end

local function reminder_interval(state, settings)
  local interval = settings.reminder or 0
  if interval <= 0 then return end
  if state.phase ~= "focus" and not settings.break_reminders then return end
  return interval
end

--- Elapsed time of the next reminder in this phase, or nil. A reminder that
--- would land on the end of the phase is dropped: the end sound wins.
function P.next_reminder(state, settings)
  local interval = reminder_interval(state, settings)
  if not interval then return end
  local at = (math.floor(state.elapsed / interval + 1e-9) + 1) * interval
  if at < P.duration(state, settings) - 1e-6 then return at end
end

--- Reminder positions in this phase as fractions of its length (for the ring).
function P.reminder_marks(state, settings)
  local marks, interval = {}, reminder_interval(state, settings)
  if not interval then return marks end
  local duration = P.duration(state, settings)
  local at = interval
  while at < duration - 1e-6 and #marks < 200 do
    marks[#marks + 1] = at / duration
    at = at + interval
  end
  return marks
end

--- True when long breaks are on (sessions before a long break > 0).
function P.long_breaks(settings)
  return (settings.sessions or 0) >= 1
end

--- The phase that follows the current one. A skipped focus session doesn't count,
--- so it only leads to a long break if one was already due.
function P.next_phase(state, settings, skipped)
  if state.phase ~= "focus" or settings.focus_only then return "focus" end
  local done = state.cycle + (skipped and 0 or 1)
  if P.long_breaks(settings) and done >= settings.sessions then return "long" end
  return "short"
end

--- Ends the current phase and moves to the next one. Returns the finished phase.
--- skipped = true (the Skip button): a focus session that was cut short isn't
--- counted, neither in today's total nor toward the long break.
function P.finish(state, settings, skipped)
  local finished = state.phase
  local next_phase = P.next_phase(state, settings, skipped)
  if finished == "focus" and settings.focus_only then
    -- No breaks: count the session; the long-break count stays where it was.
    if not skipped then state.completed = state.completed + 1 end
  elseif finished == "focus" and skipped then
    if next_phase == "long" then state.cycle = settings.sessions end
  elseif finished == "focus" then
    state.completed = state.completed + 1
    if next_phase == "long" then
      state.cycle = settings.sessions
    elseif P.long_breaks(settings) then
      state.cycle = state.cycle + 1
    else
      state.cycle = 0
    end
  elseif finished == "long" then
    state.cycle = 0
  end
  state.phase, state.elapsed = next_phase, 0
  state.running = state.running and settings.auto_start and true or false
  return finished
end

--- Moves the clock forward by dt seconds. Returns the one event to announce:
--- { kind = "end", phase = finished phase } beats { kind = "reminder" }, so a
--- reminder never plays over (or instead of) the end of a phase.
function P.advance(state, settings, dt)
  local event
  local guard = 0
  while state.running and dt > 0 and guard < 1000 do
    guard = guard + 1
    local duration = P.duration(state, settings)
    local target = P.next_reminder(state, settings) or duration
    if state.elapsed + dt < target then
      state.elapsed = state.elapsed + dt
      dt = 0
    else
      dt = dt - math.max(0, target - state.elapsed)
      state.elapsed = target
      if target >= duration then
        event = { kind = "end", phase = P.finish(state, settings) }
      elseif not event or event.kind ~= "end" then
        event = { kind = "reminder", phase = state.phase }
      end
    end
  end
  -- A reminder found after an end in the same step belongs to a phase the
  -- user hasn't seen yet; the end announcement still takes priority.
  return event
end

--- Longest gap between two frames that still counts as time passing. A longer gap means
--- the computer slept or REAPER was blocked, so the timer pauses instead of catching up.
P.MAX_GAP = 10 * 60

--- Like P.advance, but a gap longer than P.MAX_GAP pauses the timer where it was and
--- returns { kind = "gap" } instead of counting that time.
function P.step(state, settings, dt)
  if dt > P.MAX_GAP then
    if not state.running then return end
    state.running = false
    return { kind = "gap", phase = state.phase }
  end
  return P.advance(state, settings, dt)
end

--- The Skip button and action: on to the next phase, running or paused as before.
function P.skip(state, settings)
  local was = state.running
  P.finish(state, settings, true)
  state.running = was
end

--- Turns Focus only on or off. Turning it on during a break goes straight to focus.
function P.set_focus_only(state, settings, on)
  settings.focus_only = on and true or false
  if on and state.phase ~= "focus" then state.phase, state.elapsed = "focus", 0 end
end

--- Back to the start of the current phase, paused.
function P.reset(state)
  state.elapsed, state.running = 0, false
end

--- Back to the first focus session of a fresh cycle, paused.
function P.restart_cycle(state)
  state.phase, state.elapsed, state.running, state.cycle = "focus", 0, false, 0
end

--- Applies a Start or Pause ("toggle"), Reset or Skip action. Pausing keeps the
--- time; Reset goes back to the start of the phase, paused, and Skip moves on,
--- like the window's buttons.
function P.command(state, name, settings)
  if name == "toggle" then state.running = not state.running
  elseif name == "reset" then P.reset(state)
  elseif name == "skip" and settings then P.skip(state, settings)
  else return false end
  return true
end

--- Reads "name|time" from the command ExtState. Returns the name, or nil when
--- it's malformed or older than max_age seconds (left from a window that closed).
function P.parse_command(text, now, max_age)
  local name, t = (text or ""):match("^(%a+)|([%d%.]+)$")
  if not name or now - tonumber(t) > (max_age or 5) then return nil end
  return name
end

--- "MM:SS", or "H:MM:SS" from an hour up. Rounds up so 0:00 means done.
function P.format(seconds)
  local s = math.max(0, math.ceil(seconds - 1e-6))
  local h, m = s // 3600, (s % 3600) // 60
  if h > 0 then return ("%d:%02d:%02d"):format(h, m, s % 60) end
  return ("%02d:%02d"):format(m, s % 60)
end

-- Settings and state as "key=value;..." strings for REAPER's ExtState.
local NUMBERS = { focus = true, short = true, long = true, sessions = true, reminder = true,
  elapsed = true, cycle = true, completed = true, volume = true }

function P.serialize(t)
  local keys = {}
  for k, v in pairs(t) do
    local kind = type(v)
    if kind == "number" or kind == "boolean" or kind == "string" then keys[#keys + 1] = k end
  end
  table.sort(keys)
  local parts = {}
  for _, k in ipairs(keys) do
    parts[#parts + 1] = k .. "=" .. tostring(t[k]):gsub("[;=%%]", function(c)
      return ("%%%02X"):format(c:byte())
    end)
  end
  return table.concat(parts, ";")
end

--- Reads a string from P.serialize onto a copy of `base`, keeping each key's type.
function P.deserialize(text, base)
  local out = {}
  for k, v in pairs(base) do out[k] = v end
  for k, v in (text or ""):gmatch("([^;=]+)=([^;]*)") do
    v = v:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
    local kind = type(base[k])
    if kind == "number" or (kind == "nil" and NUMBERS[k]) then
      out[k] = tonumber(v) or base[k]
    elseif kind == "boolean" then
      out[k] = v == "true"
    elseif kind == "string" then
      out[k] = v
    end
  end
  return out
end

if rawget(_G, "M3_POMODORO_NO_WINDOW") then return P end

local title = "Pomodoro Timer"
local SECTION = "M3_Pomodoro Timer"
local ALIVE_KEY, COMMAND_KEY = "alive", "command"   -- session ExtState, shared with the actions
local TOGGLE_KEY = "toggle_action"   -- "section|named command ID" of Start or Pause, for its toolbar light

----------------------------------------------------------------------
-- Start or Pause / Reset / Skip actions
----------------------------------------------------------------------
local command = rawget(_G, "M3_POMODORO_COMMAND")
if command then
  M3_POMODORO_COMMAND = nil
  local now = r.time_precise()
  if command == "toggle" then
    local _, _, section, id = r.get_action_context()
    local named = id and id > 0 and r.ReverseNamedCommandLookup(id)
    if named then r.SetExtState(SECTION, TOGGLE_KEY, section .. "|_" .. named, true) end
  end
  local alive = tonumber(r.GetExtState(SECTION, ALIVE_KEY)) or -1e9
  if now - alive < 2 then
    r.SetExtState(SECTION, COMMAND_KEY, command .. "|" .. now, false)
  elseif command == "toggle" then   -- a closed window is paused: open it running
    -- Open the window through its own action, so its toolbar button lights up.
    r.SetExtState(SECTION, COMMAND_KEY, "toggle|" .. now, false)
    local id = r.AddRemoveReaScript(true, 0, debug.getinfo(1, "S").source:sub(2), false)
    if id and id > 0 then r.Main_OnCommand(id, 0) end
  elseif command == "reset" or command == "skip" then
    local saved = P.new()
    saved.day = ""
    saved = P.deserialize(r.GetExtState(SECTION, "state"), saved)
    P.command(saved, command, P.deserialize(r.GetExtState(SECTION, "settings"), P.defaults()))
    r.SetExtState(SECTION, "state", P.serialize(saved), true)
  end
  return
end

if not r.ImGui_GetBuiltinPath then
  r.ShowMessageBox("Install ReaImGui 0.10 or newer from ReaPack.", title, 0)
  return
end
package.path = r.ImGui_GetBuiltinPath() .. "/?.lua;" .. package.path
local imgui_ok, ImGui = pcall(function() return require "imgui" "0.10" end)
if not imgui_ok then
  r.ShowMessageBox("Update ReaImGui to version 0.10 or newer in ReaPack.", title, 0)
  return
end
local script = debug.getinfo(1, "S").source:sub(2)
local directory = script:match("^(.*[/\\])")
local ui_ok, UI = pcall(dofile, directory .. "../_Lib/M3_UI.lua")
if not ui_ok then
  r.ShowMessageBox("Keep the shared _Lib folder at the M3 Scripts root, one level above M3 Focus.", title, 0)
  return
end
local T = UI.tokens

----------------------------------------------------------------------
-- Sounds: played by the OS, independent of REAPER's transport and audio device
----------------------------------------------------------------------
local WINDOWS = r.GetOS():find("^Win") ~= nil
local SOUND_DIRS = WINDOWS and { "C:\\Windows\\Media\\" }
  or { "/System/Library/Sounds/", (os.getenv("HOME") or "") .. "/Library/Sounds/" }

local function list_sounds()
  local sounds = {}
  for _, dir in ipairs(SOUND_DIRS) do
    local i = 0
    while true do
      local file = r.EnumerateFiles(dir, i)
      if not file then break end
      local ext = file:match("%.(%w+)$")
      ext = ext and ext:lower()
      if ext == "wav" or (not WINDOWS and (ext == "aiff" or ext == "aif" or ext == "mp3" or ext == "m4a")) then
        sounds[#sounds + 1] = { name = file:gsub("%.%w+$", ""), path = dir .. file }
      end
      i = i + 1
    end
  end
  table.sort(sounds, function(a, b) return a.name:lower() < b.name:lower() end)
  return sounds
end
local SOUNDS = list_sounds()

local function find_sound(name)
  for _, s in ipairs(SOUNDS) do if s.name:lower() == name:lower() then return s.path end end
  return SOUNDS[1] and SOUNDS[1].path or ""
end

local function play(path, volume)
  if not path or path == "" or not r.file_exists(path) then return end
  if WINDOWS then
    local cmd = ('powershell -NoProfile -WindowStyle Hidden -Command "(New-Object Media.SoundPlayer \'%s\').PlaySync()"')
      :format(path:gsub("'", "''"))
    r.ExecProcess(cmd, -2)
  else
    r.ExecProcess(('/usr/bin/afplay -v %.2f "%s"'):format(volume or 1, path:gsub('"', '\\"')), -1)
  end
end

----------------------------------------------------------------------
-- Settings and state, kept in REAPER's ExtState
----------------------------------------------------------------------
local base = P.defaults()
base.sound_focus_end = find_sound(WINDOWS and "Windows Notify System Generic" or "Glass")
base.sound_break_end = find_sound(WINDOWS and "chimes" or "Hero")
base.sound_reminder = find_sound(WINDOWS and "ding" or "Tink")
base.volume = 0.8
base.pinned = false
local settings = P.deserialize(r.GetExtState(SECTION, "settings"), base)

local state_base = P.new()
state_base.day = ""
local state = P.deserialize(r.GetExtState(SECTION, "state"), state_base)
state.running = false

--- Starts today's count at 0 on a new day, even while the window stays open overnight.
local function roll_day()
  local today = os.date("%Y-%m-%d")
  if state.day ~= today then state.completed, state.day = 0, today end
end
roll_day()

local function save()
  r.SetExtState(SECTION, "settings", P.serialize(settings), true)
  r.SetExtState(SECTION, "state", P.serialize(state), true)
end

----------------------------------------------------------------------
-- Toolbar toggle: lit while the window is open
----------------------------------------------------------------------
local _, action_file, action_section, action_id = r.get_action_context()
local owns_action = action_id and action_id > 0 and action_file
  and action_file:find("M3_Focus_Pomodoro Timer.lua", 1, true) ~= nil
local function set_toggle(on)
  if not owns_action then return end
  r.SetToggleCommandState(action_section, action_id, on and 1 or 0)
  r.RefreshToolbar2(action_section, action_id)
end
set_toggle(true)
local light_toggle   -- defined with the window code below
r.atexit(function()
  state.running = false
  save()
  r.DeleteExtState(SECTION, ALIVE_KEY, false)
  light_toggle(false)
  set_toggle(false)
end)

----------------------------------------------------------------------
-- Window
----------------------------------------------------------------------
local ctx = ImGui.CreateContext("M3 " .. title)
UI.attach(ctx, ImGui)
local update_monitor = UI.update_monitor(script)

local TOPMOST = ImGui.WindowFlags_TopMost or 0
local PHASE_COLOR = { focus = T.accent, short = T.ok, long = UI.hex("2EC4B6") }
local last_time = r.time_precise()
local show_settings = false
local banner, banner_until = nil, 0
local pulse_until = 0

local function announce(event, now)
  if not event then return end
  if event.kind == "gap" then
    banner, banner_until = "Paused while the computer was asleep or REAPER was busy.", now + 8
    save()
    return
  end
  if event.kind == "reminder" then
    play(settings.sound_reminder, settings.volume)
    pulse_until = now + 1.2
    return
  end
  if event.phase == "focus" then
    play(settings.sound_focus_end, settings.volume)
    banner = state.phase == "long" and "Focus done. Long break time."
      or state.phase == "focus" and "Focus done. On to the next one."
      or "Focus done. Take a break."
  else
    play(settings.sound_break_end, settings.volume)
    banner = "Break over. Back to focus."
  end
  if not state.running then banner = banner .. " Press Start when ready." end
  banner_until = now + 8
  pulse_until = now + 2
  save()
end

--- Lights the Start or Pause action's toolbar button while the timer runs.
local lit = nil
function light_toggle(on)
  if on == lit then return end
  lit = on
  local section, named = r.GetExtState(SECTION, TOGGLE_KEY):match("^(%d+)|(.+)$")
  local id = named and r.NamedCommandLookup(named) or 0
  if id > 0 then
    r.SetToggleCommandState(tonumber(section), id, on and 1 or 0)
    r.RefreshToolbar2(tonumber(section), id)
  end
end

local last_alive = -1
--- Tells the actions the window is open, and runs a command they left.
local function poll_command(now)
  if now - last_alive > 0.5 then
    r.SetExtState(SECTION, ALIVE_KEY, tostring(now), false)
    last_alive = now
  end
  local text = r.GetExtState(SECTION, COMMAND_KEY)
  if text == "" then return end
  r.DeleteExtState(SECTION, COMMAND_KEY, false)
  local name = P.parse_command(text, now)
  if name and P.command(state, name, settings) then
    banner = nil
    save()
  end
end

local function toggle_running()
  state.running = not state.running
  if state.running then banner = nil end
  save()
end

local function draw_ring(cx, cy, radius, color, now)
  local dl = ImGui.GetWindowDrawList(ctx)
  local thick = math.max(5, radius * 0.07)
  local frac = state.elapsed / P.duration(state, settings)
  local top = -math.pi / 2
  ImGui.DrawList_AddCircle(dl, cx, cy, radius, T.frame, 96, thick)
  if frac > 0 then
    ImGui.DrawList_PathArcTo(dl, cx, cy, radius, top, top + 2 * math.pi * math.min(1, frac), 96)
    ImGui.DrawList_PathStroke(dl, color, 0, thick)
  end
  for _, mark in ipairs(P.reminder_marks(state, settings)) do
    local a = top + 2 * math.pi * mark
    local mx, my = cx + math.cos(a) * radius, cy + math.sin(a) * radius
    ImGui.DrawList_AddCircleFilled(dl, mx, my, thick * 0.45,
      mark <= frac and T.on_accent or T.text_faint)
  end
  -- Brief glow on a reminder or phase change.
  if now < pulse_until then
    local t = (pulse_until - now) / 2
    ImGui.DrawList_AddCircle(dl, cx, cy, radius + thick * 1.4, UI.alpha(color, math.min(0.6, t)), 96, 2)
  end

  -- Phase label, time, and session dots inside the ring.
  local time = P.format(P.remaining(state, settings))
  local tsize = math.floor(radius * 0.42)
  local tw, th = UI.text_size(ctx, time, "bold", tsize)
  UI.draw_text(ctx, dl, "bold", tsize, cx - tw / 2, cy - th / 2,
    state.running and T.text or T.text_dim, time)
  local label = P.LABELS[state.phase]:upper()
  local lsize = math.max(11, math.floor(radius * 0.1))
  local lw, lh = UI.text_size(ctx, label, "bold", lsize)
  UI.draw_text(ctx, dl, "bold", lsize, cx - lw / 2, cy - th / 2 - lh - 4, color, label)

  if not P.long_breaks(settings) or settings.focus_only then return end
  local n = settings.sessions
  local dot, gap = math.max(3, radius * 0.035), math.max(8, radius * 0.11)
  local dots_w = (n - 1) * gap
  local dy = cy + th / 2 + dot + 10
  local done = state.cycle
  for i = 1, n do
    local dx = cx - dots_w / 2 + (i - 1) * gap
    if i <= done then
      ImGui.DrawList_AddCircleFilled(dl, dx, dy, dot, PHASE_COLOR.focus)
    elseif i == done + 1 and state.phase == "focus" then
      ImGui.DrawList_AddCircle(dl, dx, dy, dot, PHASE_COLOR.focus, 0, 1.5)
    else
      ImGui.DrawList_AddCircle(dl, dx, dy, dot, T.text_faint, 0, 1)
    end
  end
end

local function centered_text(text, col)
  local w = ImGui.GetContentRegionAvail(ctx)
  local tw = ImGui.CalcTextSize(ctx, text)
  ImGui.SetCursorPosX(ctx, ImGui.GetCursorPosX(ctx) + math.max(0, (w - tw) / 2))
  ImGui.TextColored(ctx, col or T.text_dim, text)
end

local function draw_timer(now)
  local color = PHASE_COLOR[state.phase]
  local avail_w, avail_h = ImGui.GetContentRegionAvail(ctx)
  local footer = 108
  local diameter = math.max(120, math.min(avail_w - 20, avail_h - footer, 300))
  local x, y = ImGui.GetCursorScreenPos(ctx)
  draw_ring(x + avail_w / 2, y + diameter / 2 + 6, diameter / 2 - 8, color, now)
  ImGui.Dummy(ctx, avail_w, diameter + 12)

  -- Status line: banner, or the next reminder, or the next phase.
  UI.push_font(ctx, "regular", UI.size.small)
  if banner and now < banner_until then
    centered_text(banner, color)
  else
    banner = nil
    local nxt = P.next_reminder(state, settings)
    if nxt then
      centered_text(("Next reminder in %s"):format(P.format(nxt - state.elapsed)))
    else
      centered_text(("Next: %s"):format(P.LABELS[P.next_phase(state, settings)]), T.text_faint)
    end
  end
  UI.pop_font(ctx)
  ImGui.Dummy(ctx, 0, 4)

  -- Controls: Start/Pause, Reset, Skip.
  local w = ImGui.GetContentRegionAvail(ctx)
  local small = 72
  local main_w = math.max(100, w - 2 * small - 16)
  local label = state.running and "Pause" or (state.elapsed > 0 and "Resume" or "Start")
  UI.push_font(ctx, "bold", UI.size.font + 1)
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_FrameRounding, 6)
  if UI.button(ctx, label .. "##run", main_w, 36, state.running and nil or "primary") then
    toggle_running()
  end
  ImGui.PopStyleVar(ctx)
  UI.pop_font(ctx)
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Reset", small, 36) then P.reset(state); banner = nil; save() end
  if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, "Restart this phase") end
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Skip", small, 36) then
    P.skip(state, settings)
    banner = nil
    save()
  end
  if ImGui.IsItemHovered(ctx) then
    ImGui.SetTooltip(ctx, "Go to " .. P.LABELS[P.next_phase(state, settings, true)]
      .. (state.phase == "focus" and " (a skipped session isn't counted)" or ""))
  end

  UI.push_font(ctx, "regular", UI.size.small)
  centered_text(("%d focus session%s today"):format(state.completed,
    state.completed == 1 and "" or "s"), T.text_faint)
  UI.pop_font(ctx)
end

local function minutes_input(label, key, min, max, col)
  UI.label(ctx, label, col)
  ImGui.SetNextItemWidth(ctx, 120)
  local minutes = settings[key] / 60
  local changed, v = ImGui.InputInt(ctx, "##" .. key, math.floor(minutes + 0.5), 1, 5)
  if changed then
    settings[key] = math.max(min, math.min(max, v)) * 60
    save()
  end
  ImGui.SameLine(ctx)
  UI.text_faint(ctx, key == "reminder" and settings.reminder == 0 and "off" or "min")
end

local function sound_picker(label, key, col)
  UI.label(ctx, label, col)
  local current = settings[key]
  local name = current:match("([^/\\]+)$") or "None"
  name = name:gsub("%.%w+$", "")
  ImGui.SetNextItemWidth(ctx, 150)
  if ImGui.BeginCombo(ctx, "##" .. key, name) then
    for _, s in ipairs(SOUNDS) do
      if ImGui.Selectable(ctx, s.name, s.path == current) then
        settings[key] = s.path
        play(s.path, settings.volume)
        save()
      end
    end
    ImGui.Separator(ctx)
    if ImGui.Selectable(ctx, "Choose file...") then
      local ok, path = r.GetUserFileNameForRead("", "Choose a sound", "wav;aiff;aif;mp3;m4a")
      if ok and path ~= "" then settings[key] = path; save() end
    end
    ImGui.EndCombo(ctx)
  end
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Test##" .. key, 0, 0, "ghost") then play(settings[key], settings.volume) end
end

local function draw_settings()
  local col = 150
  UI.section(ctx, "Durations")
  minutes_input("Focus", "focus", 1, 600, col)
  local changed, v = UI.checkbox(ctx, "Focus only (no breaks)", settings.focus_only)
  if changed then P.set_focus_only(state, settings, v); banner = nil; save() end
  ImGui.BeginDisabled(ctx, settings.focus_only)
  minutes_input("Short break", "short", 1, 600, col)
  UI.label(ctx, "Long break after", col)
  ImGui.SetNextItemWidth(ctx, 120)
  changed, v = ImGui.InputInt(ctx, "##sessions", settings.sessions, 1, 1)
  if changed then settings.sessions = math.max(0, math.min(12, v)); save() end
  ImGui.SameLine(ctx)
  UI.text_faint(ctx, P.long_breaks(settings) and "sessions" or "off")
  ImGui.BeginDisabled(ctx, not P.long_breaks(settings))
  minutes_input("Long break", "long", 1, 600, col)
  ImGui.EndDisabled(ctx)
  UI.text_faint(ctx, "Set sessions to 0 for no long breaks.")
  ImGui.EndDisabled(ctx)

  UI.section(ctx, "Reminder")
  minutes_input("Every", "reminder", 0, 600, col)
  changed, v = UI.checkbox(ctx, "Remind during breaks too", settings.break_reminders)
  if changed then settings.break_reminders = v; save() end
  UI.text_faint(ctx, "A reminder that lands on the end of a phase is skipped.")

  UI.section(ctx, "Sounds")
  sound_picker("Focus ends", "sound_focus_end", col)
  sound_picker("Break ends", "sound_break_end", col)
  sound_picker("Reminder", "sound_reminder", col)
  if not WINDOWS then
    UI.label(ctx, "Volume", col)
    changed, v = UI.slider_float(ctx, "##volume", settings.volume, 0, 1, "%.2f", 150)
    if changed then settings.volume = v end
    if ImGui.IsItemDeactivatedAfterEdit(ctx) then save() end
  end

  UI.section(ctx, "Flow")
  changed, v = UI.checkbox(ctx, "Start the next phase automatically", settings.auto_start)
  if changed then settings.auto_start = v; save() end
  ImGui.Dummy(ctx, 0, 4)
  if UI.button(ctx, "Restart cycle") then P.restart_cycle(state); banner = nil; save() end
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Reset today's count", 0, 0, "ghost") then state.completed = 0; save() end
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Defaults", 0, 0, "ghost") then
    for k, val in pairs(base) do
      if k ~= "pinned" then settings[k] = val end
    end
    save()
  end
  ImGui.Dummy(ctx, 0, 6)
end

local function loop()
  local now = r.time_precise()
  local dt = math.max(0, now - last_time)
  last_time = now
  roll_day()
  poll_command(now)
  light_toggle(state.running)
  announce(P.step(state, settings, dt), now)

  UI.push_theme(ctx)
  local visible, open, clicked = UI.begin_window(ctx, {
    title = title,
    update_monitor = update_monitor, w = 360, h = 470, min_w = 320, min_h = 300,
    flags = settings.pinned and TOPMOST or 0,
    icons = {
      { id = "pin", icon = "pin", tip = settings.pinned and "Unpin" or "Keep on top",
        selected = settings.pinned },
      { id = "settings", icon = "gear", tip = "Settings", selected = show_settings },
    },
  })
  if clicked == "settings" then show_settings = not show_settings end
  if clicked == "pin" then settings.pinned = not settings.pinned; save() end
  if visible then
    if show_settings then draw_settings() else draw_timer(now) end
    if ImGui.IsWindowFocused(ctx, ImGui.FocusedFlags_RootAndChildWindows)
      and not ImGui.IsAnyItemActive(ctx) and ImGui.IsKeyPressed(ctx, ImGui.Key_Space, false) then
      toggle_running()
    end
    UI.end_window(ctx)
  end
  UI.pop_theme(ctx)
  if open then r.defer(loop) end
end

r.defer(loop)
