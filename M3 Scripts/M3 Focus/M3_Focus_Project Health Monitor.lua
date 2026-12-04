-- Scan the active REAPER project without changing its content or settings.
-- The window rescans a second after edits stop; files changed on disk need "Scan project".
-- Files outside the project folder are grouped by folder. Item findings select the item.
local r = reaper
local M = {}

function M.normalize(path, windows)
  if windows then path = path:gsub("\\", "/") end
  local root = windows and path:match("^//[^/]+/[^/]+")
  root = root or (windows and path:match("^%a:/")) or path:match("^/") or ""
  local parts = {}
  for part in path:sub(#root + 1):gmatch("[^/]+") do
    if part == ".." and #parts > 0 and parts[#parts] ~= ".." then
      table.remove(parts)
    elseif part ~= "." and (part ~= ".." or root == "") then
      parts[#parts + 1] = part
    end
  end
  if #parts == 0 then return root end
  local separator = root ~= "" and root:sub(-1) ~= "/" and "/" or ""
  return root .. separator .. table.concat(parts, "/")
end

function M.media_path(path, folder, windows)
  if windows then path = path:gsub("\\", "/") end
  local absolute = path:sub(1, 1) == "/" or (windows and path:match("^%a:/"))
  if not absolute then
    if path:match("^%a[%w+%.%-]*://") or folder == "" then return end
    path = folder .. path
  end
  return path
end

local function source_path(take)
  local source = r.GetMediaItemTake_Source(take)
  while source do
    local path = r.GetMediaSourceFileName(source, "")
    if path and path ~= "" then return path end
    source = r.GetMediaSourceParent(source)
  end
end

local function track_label(track)
  local number = r.GetMediaTrackInfo_Value(track, "IP_TRACKNUMBER")
  if number < 0 then return "Master" end
  local _, name = r.GetTrackName(track, "")
  return ("Track %d · %s"):format(number, name)
end

local function item_location(item, take)
  local position = r.GetMediaItemInfo_Value(item, "D_POSITION")
  local track = track_label(r.GetMediaItemTrack(item))
  local name = r.GetTakeName(take)
  return ("%s · %s"):format(track, name ~= "" and name or "Unnamed take"), position
end

--- The folder part of a normalized path ("" when there is none).
function M.folder_of(path)
  return path:match("^(.*)/[^/]*$") or ""
end

local function scan_media(proj, folder, windows, add)
  local sources, ordered = {}, {}
  local prefix = folder:gsub("/+$", "") .. "/"
  if windows then prefix = prefix:lower() end
  for index = 0, r.CountMediaItems(proj) - 1 do
    local item = r.GetMediaItem(proj, index)
    local active = r.GetActiveTake(item)
    for slot = 0, r.CountTakes(item) - 1 do
      local take = r.GetTake(item, slot)
      local filename = take and source_path(take)
      local path = filename and M.media_path(filename, folder, windows)
      if path then
        local key = windows and path:lower() or path
        local source = sources[key]
        if not source then
          source = { path = path, count = 0 }
          sources[key] = source
          ordered[#ordered + 1] = source
        end
        source.count = source.count + 1
        if not source.take or (not source.active and take == active) then
          source.take, source.item, source.active = take, item, take == active
        end
      end
    end
  end
  -- Unavailable files are listed one by one. Files outside the project folder are grouped
  -- by their folder, so a sample library gives one finding instead of one per file.
  local outside, folders = {}, {}
  for _, source in ipairs(ordered) do
    local key = M.normalize(source.path, windows)
    local compare = windows and key:lower() or key
    local missing = not r.file_exists(source.path)
    local external = folder ~= "" and compare:sub(1, #prefix) ~= prefix
    if missing then
      local location, position = item_location(source.item, source.take)
      local count = source.count > 1 and (" · %d takes use this path"):format(source.count) or ""
      add(source.active and "Error" or "Warning", "media", "Media file unavailable",
        source.path .. "\n" .. location .. count, { position = position, item = source.item })
    elseif external then
      local dir = M.folder_of(key)
      local group_key = windows and dir:lower() or dir
      local group = outside[group_key]
      if not group then
        group = { folder = dir, sources = {} }
        outside[group_key] = group
        folders[#folders + 1] = group
      end
      group.sources[#group.sources + 1] = source
    end
  end
  for _, group in ipairs(folders) do
    local first = group.sources[1]
    local location, position = item_location(first.item, first.take)
    local detail
    if #group.sources == 1 then
      local count = first.count > 1 and (" · %d takes use this path"):format(first.count) or ""
      detail = first.path .. "\n" .. location .. count
    else
      detail = ("%d files in %s\nFirst: %s"):format(#group.sources, group.folder, location)
    end
    add("Warning", "external", "Media outside project folder", detail, { position = position, item = first.item })
  end
end

local function scan_fx(object, is_take, count, offset, report)
  local offline = is_take and r.TakeFX_GetOffline or r.TrackFX_GetOffline
  local get_name = is_take and r.TakeFX_GetFXName or r.TrackFX_GetFXName
  local config = is_take and r.TakeFX_GetNamedConfigParm or r.TrackFX_GetNamedConfigParm
  local function visit(index)
    if offline(object, index) then
      local _, name = get_name(object, index, "")
      report(index, name)
    end
    if not config then return end
    local ok, children = config(object, index, "container_count")
    if not ok then return end
    for slot = 0, (tonumber(children) or 0) - 1 do
      local found, child = config(object, index, "container_item." .. slot)
      if found and tonumber(child) then visit(tonumber(child)) end
    end
  end
  for slot = 0, count - 1 do visit(offset + slot) end
end

function M.scan(proj, file)
  local windows = r.GetOS():find("^Win") ~= nil
  local path = M.normalize(file, windows)
  local folder = path:match("^(.*[/])[^/]+$") or ""
  local report = {
    project = proj, file = file, change = r.GetProjectStateChangeCount(proj),
    dirty = r.IsProjectDirty(proj) ~= 0, findings = {},
  }
  local function add(level, kind, title, detail, target)
    report.findings[#report.findings + 1] = {
      level = level, kind = kind, title = title, detail = detail, target = target,
    }
  end

  if file == "" then
    add("Info", "save", "Project has no saved file", "Save the project to establish a folder for checking external media.")
  elseif report.dirty then
    add("Info", "save", "Unsaved changes", "The project has changes since its last save.")
  end
  local function setting(key) return r.GetSetProjectInfo(proj, key, 0, false) end
  local project_rate, render_rate = setting("PROJECT_SRATE"), setting("RENDER_SRATE")
  if setting("PROJECT_SRATE_USE") ~= 0 and project_rate > 0 and render_rate > 0
    and project_rate ~= render_rate then
    add("Warning", "rate", "Project and render sample rates differ",
      ("Project %g Hz · Render %g Hz"):format(project_rate, render_rate))
  end

  scan_media(proj, folder, windows, add)
  for slot = -1, r.CountTracks(proj) - 1 do
    local track = slot < 0 and r.GetMasterTrack(proj) or r.GetTrack(proj, slot)
    local function scan_track_chain(count, offset, chain)
      scan_fx(track, false, count, offset, function(index, name)
        add("Warning", "fx", "Offline FX", track_label(track) .. " · " .. chain .. "\n" .. name,
          { track = track, fx = index })
      end)
    end
    scan_track_chain(r.TrackFX_GetCount(track), 0, "Track FX")
    if slot >= 0 then scan_track_chain(r.TrackFX_GetRecCount(track), 0x1000000, "Input FX") end
  end
  for index = 0, r.CountMediaItems(proj) - 1 do
    local item = r.GetMediaItem(proj, index)
    for slot = 0, r.CountTakes(item) - 1 do
      local take = r.GetTake(item, slot)
      if take then
        scan_fx(take, true, r.TakeFX_GetCount(take), 0, function(_, name)
          local location, position = item_location(item, take)
          add("Warning", "fx", "Offline take FX", location .. "\n" .. name, { position = position, item = item })
        end)
      end
    end
  end

  local regions, counts = {}, {}
  local _, markers, region_count = r.CountProjectMarkers(proj)
  for index = 0, markers + region_count - 1 do
    local ok, is_region, position, _, name, id = r.EnumProjectMarkers3(proj, index)
    if ok > 0 and is_region then
      local key = name:match("^%s*(.-)%s*$"):lower()
      if key ~= "" then
        regions[#regions + 1] = { key = key, name = name, position = position, id = id }
        counts[key] = (counts[key] or 0) + 1
      end
    end
  end
  for _, region in ipairs(regions) do
    if counts[region.key] > 1 then
      add("Warning", "region", "Duplicate region name",
        ("Region %d · %s · %d regions share this name"):format(region.id, region.name, counts[region.key]),
        { position = region.position })
    end
  end
  return report
end

function M.is_current(report, proj, file)
  return report.project == proj and report.file == file
    and report.change == r.GetProjectStateChangeCount(proj)
    and report.dirty == (r.IsProjectDirty(proj) ~= 0)
end

function M.navigate(report, target)
  local proj, file = r.EnumProjects(-1, "")
  if not M.is_current(report, proj, file) then return false end
  if target.position then
    if target.item and r.ValidatePtr2(proj, target.item, "MediaItem*") then
      r.SelectAllMediaItems(proj, false)
      r.SetMediaItemSelected(target.item, true)
      r.UpdateArrange()
    end
    r.SetEditCurPos2(proj, target.position, true, false)
  elseif r.ValidatePtr2(proj, target.track, "MediaTrack*") then
    r.TrackFX_Show(target.track, target.fx, 1)
  else
    return false
  end
  return true
end

--- Seconds without edits before the window rescans by itself.
M.RESCAN_DELAY = 1

if rawget(_G, "M3_PROJECT_HEALTH_NO_WINDOW") then return M end

local title = "Project Health Monitor"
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

local ctx = ImGui.CreateContext("M3 " .. title)
UI.attach(ctx, ImGui)
local update_monitor = UI.update_monitor(script)
local flags = { external = true, region = true }
local colors = { Error = UI.tokens.error, Warning = UI.tokens.warn, Info = UI.tokens.text_dim }
local levels = { "Error", "Warning", "Info" }
local report, changed_at, last_change

local function draw(proj, file)
  local name = r.GetProjectName(proj)
  ImGui.TextWrapped(ctx, name ~= "" and name or "Untitled project")
  local now = r.time_precise()
  if ImGui.Button(ctx, "Scan project") or not report or report.project ~= proj then
    report, changed_at = M.scan(proj, file), nil
  elseif not M.is_current(report, proj, file) then
    -- Rescan once edits pause, so a scan doesn't run on every frame of a drag.
    local change = r.GetProjectStateChangeCount(proj)
    if not changed_at or change ~= last_change then changed_at, last_change = now, change end
    if now - changed_at >= M.RESCAN_DELAY then report, changed_at = M.scan(proj, file), nil end
  end
  ImGui.SameLine(ctx)
  UI.text_faint(ctx, "Updates after edits")
  local current = M.is_current(report, proj, file)
  if not current then ImGui.TextWrapped(ctx, "Project changed. Updating…") end
  local _
  _, flags.external = ImGui.Checkbox(ctx, "Show external media", flags.external)
  _, flags.region = ImGui.Checkbox(ctx, "Show duplicate region names", flags.region)

  local found = false
  for _, level in ipairs(levels) do
    local heading = false
    for index, entry in ipairs(report.findings) do
      if entry.level == level and flags[entry.kind] ~= false then
        if not heading then
          ImGui.SeparatorText(ctx, level == "Info" and "Information" or level .. "s")
          heading, found = true, true
        end
        ImGui.TextColored(ctx, colors[level], entry.title)
        if entry.target then
          ImGui.SameLine(ctx)
          ImGui.BeginDisabled(ctx, not current)
          local action = entry.target.track and "Show FX chain" or entry.target.item and "Select item" or "Go to position"
          if ImGui.SmallButton(ctx, action .. "##" .. index) then M.navigate(report, entry.target) end
          ImGui.EndDisabled(ctx)
        end
        ImGui.TextWrapped(ctx, entry.detail)
        ImGui.Spacing(ctx)
      end
    end
  end
  if not found then ImGui.TextDisabled(ctx, "No findings for the displayed checks.") end
end

local function loop()
  UI.push_theme(ctx)
  local visible, open = UI.begin_window(ctx, {
    title = title, update_monitor = update_monitor, w = 620, h = 510, min_w = 430, min_h = 240,
  })
  if visible then
    local proj, file = r.EnumProjects(-1, "")
    if proj then draw(proj, file) end
    UI.end_window(ctx)
  end
  UI.pop_theme(ctx)
  if open then r.defer(loop) end
end

r.defer(loop)
