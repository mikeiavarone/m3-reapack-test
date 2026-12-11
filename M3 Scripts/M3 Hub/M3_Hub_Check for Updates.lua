-- M3 Check for Updates: compare the installed M3 Workflow bundle with its published stable version.
local r = reaper
local path = assert(debug.getinfo(1, "S").source:match("^@(.*)$"))
local directory = path:match("^(.*[/\\])")
-- The shared library sits at the M3 Scripts root, one level above M3 Hub.
local library_directory = directory .. "../_Lib/"
local title = "M3 Check for Updates"
local loaded, M = pcall(dofile, library_directory .. "M3_Updates.lua")
if not loaded then
  r.ShowMessageBox("Keep the shared _Lib folder at the M3 Scripts root, one level above this script's folder.", title, 0)
  return
end
if ... == "test" then return M end
local from_indicator = ... == "from_indicator"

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
local bundle, latest, update_available, status, request
local syncing, next_sync_check = false, 0

if not from_indicator then r.atexit(function() M.dispose(request) end) end
local function show_result()
  update_available = latest and r.ReaPack_CompareVersions(latest, bundle.version) > 0
  if not latest then
    status = "Could not check for updates. Try again or check in ReaPack."
  elseif not update_available then
    status = "You’re up to date."
  elseif bundle.pinned then
    status = "An update is available. Unpin M3 Workflow in ReaPack to apply it."
  else
    status = "An update is available. Update Now runs ReaPack's Synchronize packages, which downloads and installs it (along with any other ReaPack updates)."
  end
end

local function check(use_cache)
  latest = nil
  update_available = false
  bundle, status = M.installed_bundle(r, path)
  if status then return end
  if use_cache then
    latest = M.cached_version(r, bundle)
    if latest then
      show_result()
      return
    end
  end
  request, status = M.start(r, bundle.version_url)
  if request then status = "Checking for updates…" end
end

local function poll()
  if not request then return end
  local done, version = M.poll(r, request)
  if not done then return end
  request, latest = nil, version
  M.cache_result(r, bundle, version)
  show_result()
end

-- After Update Now, watch the installed version until the new one is in.
local function watch_sync()
  if not syncing or r.time_precise() < next_sync_check then return end
  next_sync_check = r.time_precise() + 1
  local current = M.installed_bundle(r, path)
  if current and latest and r.ReaPack_CompareVersions(current.version, latest) >= 0 then
    bundle, syncing, update_available = current, false, false
    status = "Updated to " .. current.version .. ". Close and reopen any open M3 windows to use the new version."
  end
end

local function loop()
  poll()
  watch_sync()
  local open_browser, sync_now = false, false
  UI.push_theme(ctx)
  local visible, open = UI.begin_window(ctx, { title = "Check for Updates", w = 480, h = 280 })
  if visible then
    local notifications, snooze_until = M.preferences(r)
    if bundle then ImGui.Text(ctx, "Installed version  " .. bundle.version) end
    if latest then ImGui.Text(ctx, "Latest stable version  " .. latest) end
    ImGui.TextWrapped(ctx, status or "")
    ImGui.Spacing(ctx)

    if update_available then
      if bundle.pinned then
        open_browser = ImGui.Button(ctx, "Open ReaPack")
      elseif syncing then
        ImGui.BeginDisabled(ctx)
        UI.button(ctx, "Updating…", nil, nil, "success")
        ImGui.EndDisabled(ctx)
      else
        sync_now = UI.button(ctx, "Update Now", nil, nil, "success")
      end
      if notifications then
        ImGui.SameLine(ctx)
        if ImGui.Button(ctx, "Remind Me Later") then
          M.snooze(r, os.time())
          open = false
        end
      end
    end
    if not request and ImGui.Button(ctx, "Check Again") then
      check()
    end

    if not notifications then
      ImGui.TextDisabled(ctx, "Update notifications are disabled.")
    elseif snooze_until > os.time() then
      ImGui.TextDisabled(ctx, "Update notifications are snoozed.")
    end
    local label = notifications and "Disable Update Notifications" or "Enable Update Notifications"
    if ImGui.Button(ctx, label) then M.set_notifications(r, not notifications) end
    UI.end_window(ctx)
  end
  UI.pop_theme(ctx)
  if sync_now then
    if M.synchronize(r) then
      syncing, next_sync_check = true, 0
      status = "ReaPack is downloading and installing the update. Its report window lists what changed."
      r.defer(loop)
    else
      r.ReaPack_BrowsePackages('"M3 Workflow"')
    end
  elseif open_browser then
    r.ReaPack_BrowsePackages('"M3 Workflow"')
  elseif open then
    r.defer(loop)
  else
    M.dispose(request)
  end
end

check(from_indicator)
r.defer(loop)
