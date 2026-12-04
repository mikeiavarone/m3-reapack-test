-- Send a bug report, idea, or feedback from REAPER through Formspree.
local form_endpoint = "https://formspree.io/f/xyewvode"
local M = {}
local title = "M3 Send Feedback"
local categories = { "Bug", "Idea", "Feedback" }
local general = "General / Other"
local timeout = 12

function M.new_draft(source)
  return { category = "Feedback", script = source or general, title = "", message = "", email = "" }
end

local function trim(value)
  return value:match("^%s*(.-)%s*$")
end

function M.has_message(draft)
  return trim(draft.message) ~= ""
end

local function json_string(value)
  return '"' .. value:gsub('[%z\1-\31\\"]', function(byte)
    return string.format("\\u%04x", byte:byte())
  end) .. '"'
end

function M.payload(draft, diagnostics)
  local subject, email = trim(draft.title), trim(draft.email)
  if not M.has_message(draft) then return nil, "Enter a message for your report." end
  if subject:find("%c") or #subject > 200 then return nil, "Use a short, single-line subject (200 bytes or fewer)." end
  if #draft.message > 12000 then return nil, "Shorten your message to 12,000 bytes or fewer." end
  if email ~= "" and (#email > 254 or not email:match("^[^%s%c@,<>]+@[^%s%c@,<>]+%.[^%s%c@,<>]+$")) then
    return nil, "Enter a valid reply email or leave it blank."
  end

  local fields = {
    category = draft.category,
    script = draft.script,
    subject = "[M3 " .. draft.category .. "] " .. (subject == "" and draft.script or subject),
    message = draft.message,
    email = email ~= "" and email or nil,
  }
  if draft.category == "Bug" then
    fields.reaper_version, fields.os = diagnostics.version, diagnostics.os
  end

  local encoded = {}
  for key, value in pairs(fields) do
    encoded[#encoded + 1] = json_string(key) .. ":" .. json_string(value)
  end
  return "{" .. table.concat(encoded, ",") .. "}"
end

function M.config_problem(endpoint, os_name)
  if not os_name:find("OSX", 1, true) and not os_name:find("macOS", 1, true) then
    return "Sending feedback is currently available on macOS."
  end
  if not endpoint:match("^https://formspree%.io/f/[a-zA-Z0-9]+$") then
    return "Feedback sending is awaiting Formspree setup."
  end
end

local function quote(value)
  return "'" .. value:gsub("'", "'\\''") .. "'"
end

local function write_file(path, data)
  local file = io.open(path, "wb")
  if not file then return false end
  local written = file:write(data)
  return file:close() and written
end

local function dispose(request)
  if not request then return end
  os.remove(request.worker)
  os.remove(request.payload)
  os.remove(request.status)
end

local function start_request(r, endpoint, payload)
  local ok, worker = pcall(os.tmpname)
  if not ok then return nil, "Could not create a temporary file for feedback." end
  local payload_ok, payload_path = pcall(os.tmpname)
  if not payload_ok then
    os.remove(worker)
    return nil, "Could not create a temporary file for feedback."
  end
  local request = {
    worker = worker, payload = payload_path, status = worker .. ".status",
    deadline = r.time_precise() + timeout + 2,
  }
  -- Pass paths and the public endpoint to the worker. Draft contents never become shell code.
  local command = table.concat({
    "worker=" .. quote(request.worker),
    "report=" .. quote(request.payload),
    "status=" .. quote(request.status),
    "endpoint=" .. quote(endpoint),
    "timeout=" .. timeout,
    [[
umask 077
response=$(/usr/bin/curl --disable --silent --proto '=https' --connect-timeout 5 \
  --max-time "$timeout" --max-filesize 65536 --write-out '\n%{http_code}' \
  --header 'Accept: application/json' --header 'Content-Type: application/json' \
  --data-binary "@$report" -- "$endpoint")
exit_code=$?
/bin/rm -f -- "$report"
http=${response##*
}
body=${response%"$http"}
if [ "$exit_code" -eq 28 ]; then
  result=timeout
elif [ "$exit_code" -ne 0 ]; then
  result=connection
else
  case "$http" in
    429) result=rate_limit ;;
    2??)
      if printf '%s' "$body" | /usr/bin/plutil -extract next raw -expect string -o /dev/null -- - >/dev/null 2>&1; then
        result=sent
      else
        result=unconfirmed
      fi ;;
    *) result=rejected ;;
  esac
fi
if [ -f "$worker" ]; then
  printf '%s\n' "$result" > "$status"
  if [ ! -f "$worker" ]; then /bin/rm -f -- "$status"; fi
fi
]],
  }, "\n")

  if write_file(request.payload, payload) and write_file(worker, command) then
    local launch_ok, launched = pcall(r.ExecProcess, '/bin/sh "' .. worker .. '"', -1)
    if launch_ok and launched then return request end
  end
  dispose(request)
  return nil, "Could not start sending feedback. Please try again."
end

local errors = {
  timeout = "The request timed out. Delivery could not be confirmed.",
  connection = "Could not connect to the feedback service. Check your connection and try again.",
  rate_limit = "The feedback service is receiving too many reports. Please try again later.",
  rejected = "The feedback service rejected the report. Please try again later.",
  unconfirmed = "The feedback service returned an unexpected response. Delivery could not be confirmed.",
}

function M.send(state, r, endpoint)
  if state.request then return end
  local problem = M.config_problem(endpoint, state.diagnostics.os)
  local payload
  if not problem then payload, problem = M.payload(state.draft, state.diagnostics) end
  if payload then state.request, problem = start_request(r, endpoint, payload) end
  state.status = state.request and "Sending…" or problem
  state.status_kind = state.request and "pending" or "error"
end

function M.poll(state, r)
  local request = state.request
  if not request then return end
  local status = io.open(request.status, "r")
  local result
  if status then
    result = status:read("*a"):match("^([%a_]+)\n$")
    status:close()
  end
  if not result and r.time_precise() < request.deadline then return end

  dispose(request)
  state.request = nil
  if result == "sent" then
    state.draft = M.new_draft(state.origin)
    state.status, state.status_kind = "Feedback sent. Thank you!", "ok"
  else
    state.status, state.status_kind = errors[result or "timeout"] or errors.unconfirmed, "error"
  end
end

-- "M3 Render/M3_Render_Multiple Preset Render.lua" becomes "Multiple Preset Render".
function M.display_name(path)
  local file = path:match("([^/\\]+)%.lua$")
  if not file then return end
  local name = file:match("^M3_(.+)$") or file
  local folder = path:match("M3 (%a+)[/\\][^/\\]+$")
  return folder and name:match("^" .. folder .. "_(.+)$") or name
end

-- The script menu: "General / Other", then the released scripts by name.
function M.script_choices(released)
  local scripts, seen = {}, {}
  for _, path in ipairs(released) do
    local name = M.display_name(path)
    if name and name ~= "Send Feedback" and not seen[name] then
      scripts[#scripts + 1], seen[name] = name, true
    end
  end
  table.sort(scripts, function(a, b) return a:lower() < b:lower() end)
  table.insert(scripts, 1, general)
  return scripts
end

if ... == "test" then return M end

local r = reaper
local path = debug.getinfo(1, "S").source:sub(2)
local directory = path:match("^(.*[/\\])")
-- The shared library sits at the M3 Scripts root, one level above M3 Hub.
local library_directory = directory .. "../_Lib/"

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
local ui_ok, UI = pcall(dofile, library_directory .. "M3_UI.lua")
if not ui_ok then
  r.ShowMessageBox("Keep the shared _Lib folder at the M3 Scripts root, one level above this script's folder.", title, 0)
  return
end

local ctx = ImGui.CreateContext(title)
UI.attach(ctx, ImGui)
local released_ok, released = pcall(dofile, library_directory .. "M3_Released Scripts.lua")
local scripts = M.script_choices(released_ok and type(released) == "table" and released or {})
local diagnostics = { version = r.GetAppVersion(), os = r.GetOS() }
local setup_problem = M.config_problem(form_endpoint, diagnostics.os)
local section = "M3_Send Feedback"
local form, sending, draft_id = nil, {}, 0

local function close_form()
  if form.request then sending[#sending + 1] = form end
  form = nil
end

local function open_form(source)
  if form then close_form() end
  draft_id = draft_id + 1
  form = {
    id = draft_id,
    focus = true, origin = source, draft = M.new_draft(source), diagnostics = diagnostics,
  }
end

local function open_pending()
  local pending = r.GetExtState(section, "pending")
  if pending == "" then return end
  r.DeleteExtState(section, "pending", false)
  open_form(pending)
end

if r.set_action_options then r.set_action_options(2) end
r.SetExtState(section, "running", "1", false)
r.atexit(function()
  r.DeleteExtState(section, "running", false)
  if form then dispose(form.request) end
  for _, state in ipairs(sending) do dispose(state.request) end
end)
open_pending()
if not form then open_form() end

local function choose(label, value, values)
  UI.label(ctx, label)
  ImGui.SetNextItemWidth(ctx, -1)
  if ImGui.BeginCombo(ctx, "##" .. label, value) then
    for _, option in ipairs(values) do
      if ImGui.Selectable(ctx, option, option == value) then value = option end
    end
    ImGui.EndCombo(ctx)
  end
  return value
end

local function input(label, value)
  UI.label(ctx, label)
  ImGui.SetNextItemWidth(ctx, -1)
  local _, edited = ImGui.InputText(ctx, "##" .. label, value)
  return edited
end

local function draw_form(state)
  local draft = state.draft
  ImGui.BeginDisabled(ctx, state.request ~= nil)
  draft.category = choose("Category", draft.category, categories)
  draft.script = choose("M3 script", draft.script, scripts)
  draft.title = input("Subject (optional)", draft.title)

  UI.label(ctx, "Message (required. Please be as specific as possible)")
  if draft.category == "Bug" then
    UI.text_dim(ctx, "What happened, what did you expect, and how can we reproduce it?")
  end
  local _, message = ImGui.InputTextMultiline(ctx, "##message", draft.message, -1, 130)
  draft.message = message
  draft.email = input("Reply email (optional)", draft.email)
  ImGui.EndDisabled(ctx)

  if draft.category == "Bug" then
    ImGui.TextWrapped(ctx, "Included with your report: REAPER " .. state.diagnostics.version .. " · " .. state.diagnostics.os)
  end
  ImGui.TextWrapped(ctx, "Your report is sent to M3 Workflow through Formspree.")
  ImGui.Spacing(ctx)

  local can_send = not setup_problem and not state.request and M.has_message(draft)
  if UI.primary_action(ctx, state.request and "Sending…" or "Send Feedback", can_send) then
    M.send(state, r, form_endpoint)
  end
  local status = setup_problem or state.status
  if status and state.status_kind ~= "pending" then
    local color = state.status_kind == "ok" and UI.tokens.ok or setup_problem and UI.tokens.text_dim or UI.tokens.error
    ImGui.PushStyleColor(ctx, ImGui.Col_Text, color)
    ImGui.TextWrapped(ctx, status)
    ImGui.PopStyleColor(ctx)
  end
end

local function loop()
  open_pending()
  for index = #sending, 1, -1 do
    local state = sending[index]
    M.poll(state, r)
    if not state.request then table.remove(sending, index) end
  end
  if form then
    M.poll(form, r)
    UI.push_theme(ctx)
    if form.focus then
      ImGui.SetNextWindowFocus(ctx)
      form.focus = false
    end
    local visible, open = UI.begin_window(ctx, {
      title = "Send Feedback", w = 540, h = 610, feedback = false,
    })
    if visible then
      ImGui.PushID(ctx, tostring(form.id))
      draw_form(form)
      ImGui.PopID(ctx)
      UI.end_window(ctx)
    end
    UI.pop_theme(ctx)
    if not open then close_form() end
  end
  if form or #sending > 0 then r.defer(loop) end
end

r.defer(loop)
