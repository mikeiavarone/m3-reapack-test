--[[
  M3_Render_Region Stem Export Manager.lua  (Beta)

  Renders stems for sound-effect assets built with NVK folder items. Each
  selected folder item gives an asset's name and its exact start and end;
  every chosen stem track renders over that range, so all files of an asset
  have the same length and line up in the client's session. Each asset also
  gets its own full render (the master over the same range). Nothing renders
  the whole session. By default the assets go in the chosen folder and their
  stems in a "Stems" subfolder, optionally one folder per asset inside it.

  Two engines, switchable in the window, for long-term comparison:
    - Time bounds: one render per asset, custom time bounds, the stem tracks
      selected. Never touches regions or the Region Render Matrix.
    - Regions + matrix: temporary regions and Region Render Matrix entries,
      one render for every asset. Other regions' matrix entries are taken off
      for the render and put back (a recovery record in the project puts them
      back the next time the window opens if REAPER stops mid-render).
  Both gave bit-identical files in the proof of concept (2026-12-11). See
  docs/research/Region Stem Export Manager.md.

  Stem signal: "Through master" (each stem through its parents, the mix bus,
  the master and the returns it sends to) or "Track output" (the track's own
  output only).

  Afterwards the project's render settings, track and item selection, regions
  and matrix entries are as they were. Nothing here adds an undo point.

  Track Stem Export Manager (2026-12-11) runs this same file with
  M3_STEM_EXPORT_VARIANT = "tracks": the stems are the tracks selected in
  REAPER (exactly the selection, folders included) instead of a saved list
  of stem buses, for sessions kept under one mix bus. Its window options are
  saved apart (M3_TrackStemExportManager); the project's Folder and the
  matrix recovery record are shared.

  Remove stems that came out silent (2026-12-11): after the export, each
  stem's real level is read from REAPER's render statistics; a stem with
  no sound (blank MIDI or silent audio items fool REAPER's likely-silent
  guess) is deleted. Only files this export just wrote are touched.

  Options (2026-12-11): skip files that are likely silent (REAPER's own
  render option, on for the export only), and with it skip the stem of an
  asset that has only one (the asset's own render is still exported);
  close the window and open the render folder when an export is done; the
  Assets list folds up.

  The table at the top is pure Lua (tests: ../_Tests/M3_Render_Region Stem
  Export Manager Tests.lua, with M3_REGION_STEM_EXPORT_CORE set). Needs
  ReaImGui 0.10+, _Lib/ (the M3 look) and Multiple Preset Render, in this
  folder (render settings and presets). js_ReaScriptAPI gives a real folder
  picker (optional).
--]]

local M = {}

----------------------------------------------------------------------
-- 1. Core: pure Lua, no reaper.* calls (tested offline)
----------------------------------------------------------------------

local function trim(s) return (tostring(s or ""):match("^%s*(.-)%s*$")) end
M.trim = trim

M.ENGINES = { "bounds", "matrix" }
M.ENGINE_LABELS = { bounds = "Time bounds", matrix = "Regions + matrix" }
M.MODES = { "master", "track" }
M.MODE_LABELS = { master = "Through master", track = "Track output" }
M.DEFAULT_STEM_PATTERN = "$region_$track"
M.DEFAULT_TRACK_STEM_PATTERN = "$region_STEM_$track"   -- Track Stem: the team's naming (2026-12-11)
M.DEFAULT_ASSET_PATTERN = "$region"
M.DEFAULT_STEMS_FOLDER = "Stems"

-- RENDER_SETTINGS bits (REAPER SDK): &1|&2 stems only, &8 render matrix,
-- &128 selected tracks via master. CLEAR_MASK: every source bit plus
-- pre-fader stems (8192), only stem channels sent to parent (16384),
-- items as a single file (4<<16) and parallel render via master (8<<16).
M.CLEAR_MASK = 0x10EB | 8192 | 16384 | (4 << 16) | (8 << 16)

--- The RENDER_SETTINGS source bits for one pass.
--- engine: "bounds"|"matrix"; kind: "asset"|"stems"; mode: "master"|"track".
function M.source_bits(engine, kind, mode)
  if engine == "matrix" then
    if kind == "stems" and mode == "master" then return 8 | 128 end
    return 8   -- the asset render is the master track's matrix entry
  end
  if kind == "asset" then return 0 end
  return mode == "master" and 128 or 3
end

function M.settings_value(cur, bits) return (math.floor(cur) & ~M.CLEAR_MASK) | bits end

--- RENDER_TAILFLAG with the tail off for the bounds the engine uses
--- (&1 custom time bounds, &8 markers/regions).
function M.tail_value(cur, engine) return math.floor(cur) & ~(engine == "matrix" and 8 or 1) end

--- RENDER_ADDTOPROJ with REAPER's "do not render files that are likely
--- silent" (&2) on or off; "add rendered files to project" (&1) is kept.
function M.addtoproj_value(cur, skip_silent)
  local v = math.floor(cur or 0) & ~2
  return skip_silent and (v | 2) or v
end

--- RENDER_BOUNDSFLAG: 0 custom time bounds, 3 all project regions.
function M.bounds_flag(engine) return engine == "matrix" and 3 or 0 end

--- An asset's name: the folder item's take name, else the last marker at or
--- before its start. markers: { {pos, name} }. Returns name, "item"|"marker"|nil.
function M.asset_name(take_name, markers, pos)
  local n = trim(take_name)
  if n ~= "" then return n, "item" end
  local best
  for _, m in ipairs(markers or {}) do
    if m.pos <= pos + 1e-9 and (not best or m.pos >= best.pos) then best = m end
  end
  if best and trim(best.name) ~= "" then return trim(best.name), "marker" end
  return "", nil
end

--- Why a name can't be used for files, or nil.
function M.name_problem(name)
  if trim(name) == "" then return "has no name: name the folder item, or add a marker at its start" end
  if name:find("$", 1, true) then return "contains $, which REAPER reads as a file name wildcard" end
  if name:find('[/\\:%*%?"<>|]') then return 'contains a character a file name can\'t have ( / \\ : * ? " < > | )' end
  return nil
end

--- Problems per asset: { {index, text} }. Includes same-name assets (case ignored).
function M.asset_problems(assets)
  local out, seen = {}, {}
  for i, a in ipairs(assets) do
    local p = M.name_problem(a.name)
    if p then
      out[#out + 1] = { index = i, text = p }
    else
      local key = a.name:lower()
      if seen[key] then
        out[#out + 1] = { index = i, text = ("has the same name as asset %d"):format(seen[key]) }
      else
        seen[key] = i
      end
    end
  end
  return out
end

--- Why a file name pattern can't be used, or nil. kind: "stems"|"asset".
function M.pattern_problem(pattern, kind)
  local p = trim(pattern)
  local what = kind == "stems" and "Stem names" or "Asset names"
  if p == "" then return what .. " is empty." end
  if not p:find("$region", 1, true) then return what .. " needs $region (the asset name), so each asset gets its own file." end
  if kind == "stems" and not p:find("$track", 1, true) then
    return "Stem names needs $track, or every stem of an asset gets the same file name."
  end
  return nil
end

--- The pattern for one asset in the time-bounds engine: there is no region,
--- so $region becomes the asset's name.
function M.literal_pattern(pattern, name)
  return (trim(pattern):gsub("%$region", function() return name end))
end

--- A folder name typed by the user, trimmed, with "\" as "/" and no slashes
--- at either end ("" for none).
function M.clean_folder(folder)
  local f = trim(folder):gsub("\\", "/"):gsub("/+", "/")
  return (f:gsub("^/", ""):gsub("/$", ""))
end

--- Why the stems folder can't be used, or nil. It's a folder inside the
--- render folder: no "..", no drive or absolute path, no characters a file
--- name can't have.
function M.folder_problem(folder)
  local raw = trim(folder)
  if raw == "" then return nil end
  if raw:match("^[/\\]") or raw:match("^%a:") then
    return "Stems folder must be a folder inside the render folder, not a full path."
  end
  local f = M.clean_folder(raw)
  for part in f:gmatch("[^/]+") do
    if trim(part) == ".." or trim(part) == "." then return "Stems folder can't contain \".\" or \"..\"." end
  end
  if f:find('[:%*%?"<>|]') then return 'Stems folder contains a character a folder name can\'t have ( : * ? " < > | ).' end
  if f:find("$", 1, true) then return "Stems folder can't contain $." end
  return nil
end

--- The full stem pattern: the stems folder, a folder per asset if asked,
--- then the stem names. ("Stems", false, "$region_$track") -> "Stems/$region_$track"
function M.stem_pattern_path(folder, per_asset, pattern)
  local parts = {}
  local f = M.clean_folder(folder)
  if f ~= "" then parts[#parts + 1] = f end
  if per_asset then parts[#parts + 1] = "$region" end
  parts[#parts + 1] = trim(pattern)
  return table.concat(parts, "/")
end

--- "Track 37 — Music"
function M.track_label(t)
  local n = trim(t.name)
  return ("Track %d \u{2014} %s"):format(t.num, n ~= "" and n or "(unnamed)")
end

function M.is_named(t) return trim(t.name) ~= "" end
function M.is_folder(t) return t.depth == 1 end

--- Tracks the dropdown shows. opts: hide_unnamed, folders_only. Keeps the
--- real track numbers.
function M.visible_tracks(tracks, opts)
  local out = {}
  for _, t in ipairs(tracks) do
    if (not opts.hide_unnamed or M.is_named(t)) and (not opts.folders_only or M.is_folder(t)) then
      out[#out + 1] = t
    end
  end
  return out
end

function M.index_tracks(tracks)
  local by = {}
  for _, t in ipairs(tracks) do by[t.guid] = t end
  return by
end

--- One row per chosen target: { guid, track = t or nil, missing, hidden }.
--- hidden: the filters would not show it (it still renders).
function M.target_rows(targets, tracks, opts)
  local by = M.index_tracks(tracks)
  local shown = {}
  for _, t in ipairs(M.visible_tracks(tracks, opts)) do shown[t.guid] = true end
  local out = {}
  for _, g in ipairs(targets) do
    local t = by[g]
    out[#out + 1] = { guid = g, track = t, missing = t == nil, hidden = t ~= nil and not shown[g] }
  end
  return out
end

--- Targets that sit inside another target (that audio would be in two
--- stems): { {parent = t, child = t} }.
function M.nested_targets(targets, tracks)
  local by = M.index_tracks(tracks)
  local chosen = {}
  for _, g in ipairs(targets) do chosen[g] = true end
  local out = {}
  for _, g in ipairs(targets) do
    local t = by[g]
    local p = t and t.parent
    while p do
      if chosen[p] then out[#out + 1] = { parent = by[p], child = t } break end
      p = by[p] and by[p].parent
    end
  end
  return out
end

function M.has_target(targets, guid)
  for _, g in ipairs(targets) do if g == guid then return true end end
  return false
end

--- Track Stem's Bus dropdown: the tracks inside a folder track, in project
--- order. scope "children": the tracks directly under it (sub-folders
--- included, each one stem); "leaves": every non-folder track at any depth.
function M.bus_tracks(tracks, bus_guid, scope)
  local by = M.index_tracks(tracks)
  local out = {}
  for _, t in ipairs(tracks) do
    if scope == "leaves" then
      if not M.is_folder(t) then
        local p = t.parent
        while p and p ~= bus_guid do p = by[p] and by[p].parent end
        if p == bus_guid then out[#out + 1] = t.guid end
      end
    elseif t.parent == bus_guid then
      out[#out + 1] = t.guid
    end
  end
  return out
end

--- The same tracks, in any order.
function M.same_set(a, b)
  if #a ~= #b then return false end
  local in_a = {}
  for _, g in ipairs(a) do in_a[g] = true end
  for _, g in ipairs(b) do if not in_a[g] then return false end end
  return true
end

--- The tracks of several buses together, in project order, each once.
function M.buses_tracks(tracks, buses, scope)
  local want = {}
  for _, b in ipairs(buses) do
    for _, g in ipairs(M.bus_tracks(tracks, b, scope)) do want[g] = true end
  end
  local out = {}
  for _, t in ipairs(tracks) do if want[t.guid] then out[#out + 1] = t.guid end end
  return out
end

function M.serialize_targets(targets) return table.concat(targets, ";") end
function M.parse_targets(s)
  local out = {}
  for g in tostring(s or ""):gmatch("[^;]+") do
    if not M.has_target(out, g) then out[#out + 1] = g end
  end
  return out
end

--- The render passes of one export. what: "asset"|"stems"|"both".
--- Time bounds: one pass per asset and kind. Matrix: one pass per kind.
function M.passes(engine, n_assets, what)
  local kinds = what == "both" and { "asset", "stems" } or { what }
  local out = {}
  for _, k in ipairs(kinds) do
    if engine == "matrix" then
      local all = {}
      for i = 1, n_assets do all[i] = i end
      out[#out + 1] = { kind = k, assets = all }
    else
      for i = 1, n_assets do out[#out + 1] = { kind = k, assets = { i } } end
    end
  end
  return out
end

--- The render folder: this tool's own folder for the project if set, else
--- Multiple Preset Render's Directory for the project, else the default
--- (Bounced Files next to the project). Returns path, "own"|"mpr"|"default".
function M.resolve_dest(own, mpr, default)
  if trim(own) ~= "" then return trim(own), "own" end
  if trim(mpr) ~= "" then return trim(mpr), "mpr" end
  return trim(default), "default"
end

--- The first problem that blocks an export, or nil.
--- s: { what, assets, rows (target_rows), stem_pattern, asset_pattern, stems_folder, dest }
function M.export_problem(s)
  if #s.assets == 0 then return "Select the NVK folder items of the assets to export." end
  local ap = M.asset_problems(s.assets)
  if #ap > 0 then return ("Asset %d %s."):format(ap[1].index, ap[1].text) end
  if s.what ~= "asset" then
    if #s.rows == 0 then return s.no_stems or "Add at least one stem track." end
    for _, r in ipairs(s.rows) do
      if r.missing then return "A chosen stem track was deleted from the project. Remove it or pick another." end
    end
    local p = M.pattern_problem(s.stem_pattern, "stems") or M.folder_problem(s.stems_folder)
    if p then return p end
  end
  if s.what ~= "stems" then
    local p = M.pattern_problem(s.asset_pattern, "asset")
    if p then return p end
  end
  if trim(s.dest) == "" then return "Choose a folder to render to (or save the project first)." end
  return nil
end

-- Recovery record for the matrix engine, saved in the project before the
-- matrix is changed:
--   v1
--   R|<region number>|<start>|<end>|<name>     a temporary region
--   M|<region number>|<guid>,<guid>            matrix entries to put back
function M.serialize_recovery(rec)
  local lines = { "v1" }
  for _, r in ipairs(rec.regions or {}) do
    lines[#lines + 1] = ("R|%d|%.10f|%.10f|%s"):format(r.idx, r.pos, r.rend, (tostring(r.name):gsub("[\r\n|]", " ")))
  end
  for _, m in ipairs(rec.matrix or {}) do
    lines[#lines + 1] = ("M|%d|%s"):format(m.idx, table.concat(m.guids, ","))
  end
  return table.concat(lines, "\n")
end

function M.parse_recovery(s)
  if not s or not s:match("^v1") then return nil end
  local rec = { regions = {}, matrix = {} }
  for line in s:gmatch("[^\n]+") do
    local idx, pos, rend, name = line:match("^R|(%-?%d+)|([^|]+)|([^|]+)|(.*)$")
    if idx then
      rec.regions[#rec.regions + 1] = { idx = tonumber(idx), pos = tonumber(pos), rend = tonumber(rend), name = name }
    else
      local midx, guids = line:match("^M|(%-?%d+)|(.*)$")
      if midx then
        local list = {}
        for g in guids:gmatch("[^,]+") do list[#list + 1] = g end
        rec.matrix[#rec.matrix + 1] = { idx = tonumber(midx), guids = list }
      end
    end
  end
  return rec
end

--- Files a pass would write with nothing skipped. kind: "asset"|"stems";
--- n_assets: the assets in the pass; n_stems: the stem tracks.
function M.expected_files(kind, n_assets, n_stems)
  return kind == "stems" and n_assets * n_stems or n_assets
end

--- Counts of a result list: written, total (files kept: written or missing),
--- skipped (REAPER left them out as likely silent; passes carry `expected`),
--- single (lone stems left out, before the render (`single` on a pass) or
--- removed after it (file.removed == "single")), removed (stems deleted
--- after the render because they came out silent: file.removed == "silent").
function M.count_files(results)
  local written, total, skipped, single, removed = 0, 0, 0, 0, 0
  for _, r in ipairs(results or {}) do
    for _, f in ipairs(r.files) do
      if f.removed == "silent" then removed = removed + 1
      elseif f.removed == "single" then single = single + 1
      else
        total = total + 1
        if f.exists then written = written + 1 end
      end
    end
    local s = r.single or 0
    single = single + s
    if r.expected and r.expected > #r.files + s then skipped = skipped + r.expected - #r.files - s end
  end
  return written, total, skipped, single, removed
end

--- REAPER's RENDER_STATS ("FILE:path;LENGTH:…;PEAK:-11.2;…;FILE:…") as
--- { [path] = { peak = dB or nil } }. A file with no sound has no PEAK.
function M.parse_render_stats(s)
  local out, cur = {}, nil
  for part in tostring(s or ""):gmatch("[^;]+") do
    local k, v = part:match("^(%u+):(.*)$")
    if k == "FILE" then cur = {}; out[v] = cur
    elseif k == "PEAK" and cur then cur.peak = tonumber(v) end
  end
  return out
end

M.SILENT_DB = -90
--- Whether a rendered file counts as silent: a peak below the threshold, or
--- none in the stats (REAPER leaves it out for files with no sound).
function M.is_silent(peak_db, threshold)
  if peak_db == nil then return true end
  return peak_db < (threshold or M.SILENT_DB)
end

--- Lone stems after removing silent ones: for files { asset = k, removed,
--- exists }, the indexes of the files that are their asset's only stem left.
function M.lone_after_removal(files)
  local by = {}
  for i, f in ipairs(files) do
    if f.exists and not f.removed and f.asset then
      by[f.asset] = by[f.asset] or {}
      table.insert(by[f.asset], i)
    end
  end
  local out = {}
  for _, list in pairs(by) do if #list == 1 then out[#out + 1] = list[1] end end
  table.sort(out)
  return out
end

--- The extra part of a heading or message:
--- ", 2 skipped as likely silent, 1 silent stem removed, 1 single stem left out".
function M.left_out_text(skipped, single, removed)
  local t = ""
  if (skipped or 0) > 0 then t = t .. (", %d skipped as likely silent"):format(skipped) end
  if (removed or 0) > 0 then t = t .. (", %d silent stem%s removed"):format(removed, removed == 1 and "" or "s") end
  if (single or 0) > 0 then t = t .. (", %d single stem%s left out"):format(single, single == 1 and "" or "s") end
  return t
end

--- What an export's result means. REAPER leaves likely-silent files out of
--- its list, so `skipped` comes from count_files; missing files (listed but
--- not written) mean the render was canceled or failed.
--- Returns text, status ("ok"|"warn"), complete (true when nothing failed).
function M.done_summary(written, total, skipped, engine_label, single, removed)
  local function files(n) return ("%d file%s"):format(n, n == 1 and "" or "s") end
  local missing = total - written
  local skip = M.left_out_text(skipped, single, removed)
  if missing == 0 then
    return ("Done: %s written%s (%s engine)."):format(files(written), skip, engine_label or ""), "ok", true
  end
  return ("%d of %s written, %d missing (canceled?)%s."):format(written, files(total), missing, skip), "warn", false
end

if rawget(_G, "M3_REGION_STEM_EXPORT_CORE") then return M end

----------------------------------------------------------------------
-- 2. REAPER: assets, tracks, the two engines
----------------------------------------------------------------------
local TRACKS = rawget(_G, "M3_STEM_EXPORT_VARIANT") == "tracks"
local WINDOW_TITLE = TRACKS and "Track Stem Export Manager" or "Region Stem Export Manager"
local SCRIPT_TITLE = "M3 " .. WINDOW_TITLE
local SCRIPT_DIR = debug.getinfo(1, "S").source:match("@(.+[/\\])") or ""

-- Multiple Preset Render's REAPER layer: render-settings snapshot/restore,
-- presets, target conflicts.
local R
for _, path in ipairs({ SCRIPT_DIR .. "M3_Render_Multiple Preset Render.lua",
    SCRIPT_DIR .. "../M3 Scripts/M3 Render/M3_Render_Multiple Preset Render.lua" }) do
  local f = io.open(path, "r")
  if f then
    f:close()
    rawset(_G, "M3_MULTIPLE_PRESET_RENDER_NO_WINDOW", true)
    local ok, mod = pcall(dofile, path)
    rawset(_G, "M3_MULTIPLE_PRESET_RENDER_NO_WINDOW", nil)
    if ok and type(mod) == "table" then R = mod break end
  end
end
if not R then
  reaper.ShowMessageBox(SCRIPT_TITLE .. " needs M3_Render_Multiple Preset Render.lua (in M3 Render), "
    .. "which it uses for render settings and presets.", "Missing Multiple Preset Render", 0)
  return
end
M.R = R

local EXT = "M3_RegionStemExportManager"   -- project state (Folder, stem list, recovery), shared by both tools
M.EXT = EXT
local OPT_EXT = TRACKS and "M3_TrackStemExportManager" or EXT   -- window options
local RECOVERY_KEY = "recovery"

function M.read_tracks(proj)
  local out = {}
  for i = 0, reaper.CountTracks(proj) - 1 do
    local tr = reaper.GetTrack(proj, i)
    local _, name = reaper.GetSetMediaTrackInfo_String(tr, "P_NAME", "", false)
    local par = reaper.GetParentTrack(tr)
    out[#out + 1] = {
      guid = reaper.GetTrackGUID(tr), num = i + 1, name = name, track = tr,
      depth = math.floor(reaper.GetMediaTrackInfo_Value(tr, "I_FOLDERDEPTH")),
      parent = par and reaper.GetTrackGUID(par) or nil,
    }
  end
  return out
end

--- A track (or the master) by GUID, or nil.
function M.track_by_guid(proj, g)
  local m = reaper.GetMasterTrack(proj)
  if reaper.GetTrackGUID(m) == g then return m end
  for i = 0, reaper.CountTracks(proj) - 1 do
    local t = reaper.GetTrack(proj, i)
    if reaper.GetTrackGUID(t) == g then return t end
  end
end

--- markers { {pos, name} }, regions { {idx, pos, rend, name} }
function M.read_markers(proj)
  local markers, regions, i = {}, {}, 0
  while true do
    local rv, isrgn, pos, rend, name, idx = reaper.EnumProjectMarkers3(proj, i)
    if rv == 0 then break end
    if isrgn then
      regions[#regions + 1] = { idx = idx, pos = pos, rend = rend, name = name }
    else
      markers[#markers + 1] = { pos = pos, name = name }
    end
    i = i + 1
  end
  return markers, regions
end

--- An NVK folder item: P_EXT:nvk_item_type = folder. Fallback, in case NVK
--- changes that key: an empty item on a folder parent track.
function M.folder_item_kind(item)
  local _, kind = reaper.GetSetMediaItemInfo_String(item, "P_EXT:nvk_item_type", "", false)
  if kind == "folder" then return "nvk" end
  local tr = reaper.GetMediaItem_Track(item)
  if reaper.GetMediaTrackInfo_Value(tr, "I_FOLDERDEPTH") ~= 1 then return nil end
  local tk = reaper.GetActiveTake(item)
  if not tk then return "empty" end
  if reaper.GetMediaSourceType(reaper.GetMediaItemTake_Source(tk), "") == "EMPTY" then return "empty" end
  return nil
end

--- The selected folder items, by position: { {item, name, from, pos, len} },
--- and how many other selected items were skipped.
function M.find_assets(proj)
  local markers = M.read_markers(proj)
  local out, skipped = {}, 0
  for i = 0, reaper.CountSelectedMediaItems(proj) - 1 do
    local it = reaper.GetSelectedMediaItem(proj, i)
    if M.folder_item_kind(it) then
      local tk = reaper.GetActiveTake(it)
      local take_name = tk and select(2, reaper.GetSetMediaItemTakeInfo_String(tk, "P_NAME", "", false)) or ""
      local pos = reaper.GetMediaItemInfo_Value(it, "D_POSITION")
      local name, from = M.asset_name(take_name, markers, pos)
      out[#out + 1] = { item = it, name = name, from = from, pos = pos,
        len = reaper.GetMediaItemInfo_Value(it, "D_LENGTH") }
    else
      skipped = skipped + 1
    end
  end
  table.sort(out, function(a, b) return a.pos < b.pos end)
  return out, skipped
end

local function matrix_guids(proj, idx)
  local list, n = {}, 0
  while true do
    local tr = reaper.EnumRegionRenderMatrix(proj, idx, n)
    if not tr then break end
    list[#list + 1] = reaper.GetTrackGUID(tr)
    n = n + 1
  end
  return list
end

local function set_matrix(proj, idx, guids, flag)
  for _, g in ipairs(guids) do
    local tr = M.track_by_guid(proj, g)
    if tr then reaper.SetRegionRenderMatrix(proj, idx, tr, flag) end
  end
end

--- Puts back what an interrupted matrix export left: deletes its temporary
--- regions (only where number, range and name still match) and re-adds the
--- matrix entries it took off. Returns true if there was something to do.
function M.recover(proj)
  local _, s = reaper.GetProjExtState(proj, EXT, RECOVERY_KEY)
  local rec = M.parse_recovery(s)
  if not rec then return false end
  local _, regions = M.read_markers(proj)
  for _, r in ipairs(rec.regions) do
    for _, cur in ipairs(regions) do
      if cur.idx == r.idx and math.abs(cur.pos - r.pos) < 1e-6 and math.abs(cur.rend - r.rend) < 1e-6
          and cur.name == r.name then
        reaper.DeleteProjectMarker(proj, r.idx, true)
        break
      end
    end
  end
  for _, m in ipairs(rec.matrix) do set_matrix(proj, m.idx, m.guids, 1) end
  reaper.SetProjExtState(proj, EXT, RECOVERY_KEY, "")
  reaper.UpdateArrange()
  return true
end

-- Selection is saved and put back item by item and track by track, changing
-- only what differs: SelectAllMediaItems would add an undo point.
local function selection(proj)
  local s = { items = {}, tracks = {} }
  for i = 0, reaper.CountMediaItems(proj) - 1 do
    local it = reaper.GetMediaItem(proj, i)
    s.items[it] = reaper.IsMediaItemSelected(it)
  end
  for i = 0, reaper.CountTracks(proj) - 1 do
    local t = reaper.GetTrack(proj, i)
    s.tracks[t] = reaper.IsTrackSelected(t)
  end
  return s
end

local function restore_selection(proj, s)
  for i = 0, reaper.CountMediaItems(proj) - 1 do
    local it = reaper.GetMediaItem(proj, i)
    local want = s.items[it] == true
    if reaper.IsMediaItemSelected(it) ~= want then reaper.SetMediaItemSelected(it, want) end
  end
  for i = 0, reaper.CountTracks(proj) - 1 do
    local t = reaper.GetTrack(proj, i)
    local want = s.tracks[t] == true
    if reaper.IsTrackSelected(t) ~= want then reaper.SetTrackSelected(t, want) end
  end
end

local function select_only(proj, tracks)
  local want = {}
  for _, t in ipairs(tracks) do want[t] = true end
  for i = 0, reaper.CountTracks(proj) - 1 do
    local t = reaper.GetTrack(proj, i)
    if reaper.IsTrackSelected(t) ~= (want[t] == true) then reaper.SetTrackSelected(t, want[t] == true) end
  end
end

--- A second check for a file the stats say has no peak: REAPER's gain to
--- normalize its peak to 0 dB is 1.0 for a file with no sound.
local function confirm_silent(path)
  if not reaper.CalculateNormalization then return true end
  local src = reaper.PCM_Source_CreateFromFile(path)
  if not src then return false end
  local gain = reaper.CalculateNormalization(src, 2, 0, 0, 0)
  reaper.PCM_Source_Destroy(src)
  return math.abs((gain or 0) - 1) < 1e-9
end

--- After an export: deletes the stems that came out silent, then (single)
--- the stems left as their asset's only one. Only this export's files, and
--- only those REAPER's stats describe.
local function remove_silent_stems(out, single)
  local stems = {}
  for _, pass in ipairs(out) do
    if pass.kind == "stems" then
      for _, f in ipairs(pass.files) do
        stems[#stems + 1] = f
        if f.exists and f.stats and M.is_silent(f.peak)
            and (f.peak ~= nil or confirm_silent(f.path)) and os.remove(f.path) then
          f.removed = "silent"
        end
      end
    end
  end
  if single then
    for _, i in ipairs(M.lone_after_removal(stems)) do
      if os.remove(stems[i].path) then stems[i].removed = "single" end
    end
  end
end

local function set(proj, k, v) reaper.GetSetProjectInfo(proj, k, v, true) end
local function sets(proj, k, v) reaper.GetSetProjectInfo_String(proj, k, v, true) end

--- Runs an export, or with dry = true only lists its files.
--- job: { engine, mode, what, targets (guids), dest, stem_pattern,
---        asset_pattern, stems_folder, per_asset, format (preset name or ""),
---        skip_silent, skip_single (leave out an asset's stem when it's
---        its only one: before the render with skip_silent, after it with
---        remove_silent), remove_silent (delete stems that came out
---        silent), P (parsed presets) }
--- Returns { {index, kind, label, files = { {path, exists} }} }. Everything
--- is put back afterwards, also on error (then the error is raised again).
function M.export(proj, job, assets, dry)
  local snap = R.snapshot(proj)
  local sel = selection(proj)
  local stems = {}
  for _, g in ipairs(job.targets) do
    local tr = M.track_by_guid(proj, g)
    if not tr then error("A chosen stem track is no longer in the project.", 0) end
    stems[#stems + 1] = tr
  end
  local temp, saved = {}, {}
  local out = {}
  local ok, err = pcall(function()
    if job.format ~= "" and job.P and job.P.by_name[job.format] then R.apply_format(proj, job.P.by_name[job.format]) end
    sets(proj, "RENDER_FILE", job.dest)
    if not dry then reaper.RecursiveCreateDirectory(job.dest, 0) end
    local cur_settings = snap.num.RENDER_SETTINGS
    local cur_tail = snap.num.RENDER_TAILFLAG
    set(proj, "RENDER_ADDTOPROJ", M.addtoproj_value(snap.num.RENDER_ADDTOPROJ, job.skip_silent))

    if job.engine == "matrix" then
      -- Isolate: take every region's matrix entries off, remembering them,
      -- and write the recovery record before changing anything.
      local _, regions = M.read_markers(proj)
      for _, r in ipairs(regions) do
        local g = matrix_guids(proj, r.idx)
        if #g > 0 then saved[#saved + 1] = { idx = r.idx, guids = g } end
      end
      local rec_regions = {}
      local function write_recovery()
        if dry then return end   -- a preview never renders
        reaper.SetProjExtState(proj, EXT, RECOVERY_KEY, M.serialize_recovery({ regions = rec_regions, matrix = saved }))
      end
      write_recovery()
      for _, m in ipairs(saved) do set_matrix(proj, m.idx, m.guids, -1) end
      for _, a in ipairs(assets) do
        local idx = reaper.AddProjectMarker2(proj, true, a.pos, a.pos + a.len, a.name, -1, 0)
        temp[#temp + 1] = idx
        rec_regions[#rec_regions + 1] = { idx = idx, pos = a.pos, rend = a.pos + a.len, name = a.name }
      end
      write_recovery()
    end

    for pi, pass in ipairs(M.passes(job.engine, #assets, job.what)) do
      local pattern = pass.kind == "stems" and M.stem_pattern_path(job.stems_folder, job.per_asset, job.stem_pattern)
        or job.asset_pattern
      set(proj, "RENDER_SETTINGS", M.settings_value(cur_settings, M.source_bits(job.engine, pass.kind, job.mode)))
      set(proj, "RENDER_TAILFLAG", M.tail_value(cur_tail, job.engine))
      set(proj, "RENDER_BOUNDSFLAG", M.bounds_flag(job.engine))
      local label
      local lone = pass.kind == "stems" and job.skip_single and job.skip_silent
      local single = 0
      local asset_of = {}   -- stem path -> asset index (for lone stems after removal)
      if job.engine == "matrix" then
        local tracks = pass.kind == "stems" and stems or { reaper.GetMasterTrack(proj) }
        local master_g = { reaper.GetTrackGUID(reaper.GetMasterTrack(proj)) }
        local function clear_all()
          for _, idx in ipairs(temp) do
            set_matrix(proj, idx, job.targets, -1)
            set_matrix(proj, idx, master_g, -1)
          end
        end
        local function add(idx)
          for _, tr in ipairs(tracks) do reaper.SetRegionRenderMatrix(proj, idx, tr, 1) end
        end
        sets(proj, "RENDER_PATTERN", M.trim(pattern))
        -- Lone stems: ask REAPER, one region at a time, how many stems it
        -- would write (likely-silent ones are left out of the list).
        local keep = {}
        for k in ipairs(temp) do keep[k] = true end
        if pass.kind == "stems" and (lone or job.remove_silent) then
          for k, idx in ipairs(temp) do
            clear_all()
            add(idx)
            local _, t = reaper.GetSetProjectInfo_String(proj, "RENDER_TARGETS", "", false)
            local list = R.split_targets(t)
            for _, path in ipairs(list) do asset_of[path] = k end
            if lone and #list == 1 then keep[k] = false; single = single + 1 end
          end
        end
        clear_all()
        for k, idx in ipairs(temp) do if keep[k] then add(idx) end end
        label = pass.kind == "stems" and "Stems" or "Assets"
      else
        local a = assets[pass.assets[1]]
        if pass.kind == "stems" then select_only(proj, stems) end
        set(proj, "RENDER_STARTPOS", a.pos)
        set(proj, "RENDER_ENDPOS", a.pos + a.len)
        sets(proj, "RENDER_PATTERN", M.literal_pattern(pattern, a.name))
        label = (pass.kind == "stems" and "Stems" or "Asset") .. " \u{00B7} " .. a.name
      end
      local _, t = reaper.GetSetProjectInfo_String(proj, "RENDER_TARGETS", "", false)
      local paths = R.split_targets(t)
      if lone and job.engine ~= "matrix" and #paths == 1 then paths, single = {}, 1 end
      local stats = {}
      if not dry and #paths > 0 then
        reaper.Main_OnCommand(42230, 0) -- render, most recent settings, auto-close
        if job.remove_silent and pass.kind == "stems" then
          stats = M.parse_render_stats(select(2, reaper.GetSetProjectInfo_String(proj, "RENDER_STATS", "", false)))
        end
      end
      local files = {}
      for _, path in ipairs(paths) do
        local st = stats[path]
        files[#files + 1] = { path = path, exists = R.exists(path),
          asset = job.engine == "matrix" and asset_of[path] or pass.assets[1],
          stats = st ~= nil, peak = st and st.peak }
      end
      out[#out + 1] = { index = pi, kind = pass.kind, label = label, files = files, single = single,
        expected = M.expected_files(pass.kind, job.engine == "matrix" and #assets or #pass.assets, #stems) }
    end
  end)

  if ok and not dry and job.remove_silent then remove_silent_stems(out, job.skip_single) end

  -- Put everything back, always.
  for _, idx in ipairs(temp) do reaper.DeleteProjectMarker(proj, idx, true) end
  for _, m in ipairs(saved) do set_matrix(proj, m.idx, m.guids, 1) end
  if job.engine == "matrix" and not dry then reaper.SetProjExtState(proj, EXT, RECOVERY_KEY, "") end
  R.restore(proj, snap)
  restore_selection(proj, sel)
  reaper.UpdateArrange()
  if not ok then error(err, 0) end
  return out
end

-- For tests through the bridge: parts 1 and 2, no window.
if rawget(_G, "M3_REGION_STEM_EXPORT_NO_WINDOW") then return M end

----------------------------------------------------------------------
-- 3. Window (ReaImGui + the shared M3 look, _Lib/M3_UI.lua)
----------------------------------------------------------------------
if not reaper.ImGui_GetBuiltinPath then
  reaper.ShowMessageBox(SCRIPT_TITLE .. " needs the ReaImGui extension (0.10 or newer).\n\n"
    .. "Install it with ReaPack:\n  Extensions > ReaPack > Browse packages > search 'ReaImGui'",
    "Missing ReaImGui", 0)
  return
end
package.path = reaper.ImGui_GetBuiltinPath() .. "/?.lua"
local ImGui = require "imgui" "0.10"

local lib_dir, lib_file
for _, candidate in ipairs({ SCRIPT_DIR .. "../M3 Scripts/_Lib/", SCRIPT_DIR .. "../_Lib/", SCRIPT_DIR .. "_Lib/" }) do
  lib_file = io.open(candidate .. "M3_UI.lua", "r")
  if lib_file then lib_dir = candidate break end
end
if not lib_file then
  reaper.ShowMessageBox(SCRIPT_TITLE .. " can't find its _Lib folder, which holds the M3 Workflow look.\n\n"
    .. "Keep the shared _Lib folder at the M3 Scripts root, one level above M3 Render.",
    "Missing _Lib folder", 0)
  return
end
lib_file:close()
package.path = lib_dir .. "?.lua;" .. package.path
local UI = require "M3_UI"
local T = UI.tokens

local MODAL_ID = TRACKS and "###m3_track_stem_export_modal" or "###m3_region_stem_export_modal"
local ctx = ImGui.CreateContext(SCRIPT_TITLE)
UI.attach(ctx, ImGui)
local update_monitor = UI.update_monitor(debug.getinfo(1, "S").source:sub(2))

local NO_FOLDER = "<none>"   -- saved stems_folder meaning "next to the assets"
local function get_ext(k, default)
  local v = reaper.GetExtState(OPT_EXT, k)
  if v == "" then return default end
  return v
end
local opts = {
  engine = get_ext("engine", TRACKS and "matrix" or "bounds"),   -- Track Stem: the team's region-matrix process
  mode = get_ext("mode", "master"),
  hide_unnamed = get_ext("hide_unnamed", "1") == "1",
  folders_only = get_ext("folders_only", "0") == "1",
  stem_pattern = get_ext("stem_pattern", TRACKS and M.DEFAULT_TRACK_STEM_PATTERN or M.DEFAULT_STEM_PATTERN),
  asset_pattern = get_ext("asset_pattern", M.DEFAULT_ASSET_PATTERN),
  stems_folder = get_ext("stems_folder", M.DEFAULT_STEMS_FOLDER),
  per_asset = get_ext("per_asset", "0") == "1",
  format = get_ext("format", ""),
  files_open = get_ext("files_open", "1") == "1",
  assets_open = get_ext("assets_open", "1") == "1",
  stems_open = get_ext("stems_open", "1") == "1",
  skip_silent = get_ext("skip_silent", TRACKS and "1" or "0") == "1",
  skip_single = get_ext("skip_single", "0") == "1",
  remove_silent = get_ext("remove_silent", TRACKS and "1" or "0") == "1",
  close_when_done = get_ext("close_when_done", "0") == "1",
  open_when_done = get_ext("open_when_done", "0") == "1",
  bus_scope = get_ext("bus_scope", "children"),   -- Track Stem's Bus dropdown: "children" | "leaves"
}
if opts.bus_scope ~= "leaves" then opts.bus_scope = "children" end
if opts.engine ~= "matrix" then opts.engine = "bounds" end
if opts.mode ~= "track" then opts.mode = "master" end

if opts.stems_folder == NO_FOLDER then opts.stems_folder = "" end

local function save_opts()
  for k, v in pairs(opts) do
    if type(v) == "boolean" then v = v and "1" or "0" end
    if k == "stems_folder" and M.trim(v) == "" then v = NO_FOLDER end
    reaper.SetExtState(OPT_EXT, k, v, true)
  end
end

local ui = {
  popup = nil, popup_pending = false,
  run = nil,          -- "asset"|"stems"|"both": export at the start of the next frame
  plan = nil,         -- Preview: { passes, conflicts }
  results = nil,      -- after an export
  close = false,      -- close the window after this frame
  toast = nil, toast_until = 0,
}
local function show_popup(p) ui.popup, ui.popup_pending = p, true end
local function toast(text, secs) ui.toast, ui.toast_until = text, reaper.time_precise() + (secs or 6) end

-- Per-project state (stem tracks, directory), reloaded when the tab changes.
local cur_proj, targets, dest = nil, {}, ""
local buses = {}   -- Track Stem: the buses picked in the Bus rows (project ExtState "buses")
local tracks, assets, skipped = {}, {}, 0
local state_count, last_scan = -1, 0

local function save_targets()
  reaper.SetProjExtState(cur_proj, EXT, "targets", M.serialize_targets(targets))
  ui.plan = nil
end
local function set_dest(d)
  dest = d
  reaper.SetProjExtState(cur_proj, EXT, "dest", d)
  ui.plan = nil
end

--- Multiple Preset Render's Directory for this project (ProjExtState), so
--- the folder doesn't have to be entered twice.
local MPR_SECTION = "M3_MultiplePresetRender"
local function mpr_dest(proj)
  local _, d = reaper.GetProjExtState(proj, MPR_SECTION, "dest")
  return d or ""
end

local function active_dest(proj)
  return (M.resolve_dest(dest, mpr_dest(proj), R.default_dest(proj)))
end

local function scan(proj, force)
  if proj ~= cur_proj then
    cur_proj = proj
    if not TRACKS then
      local _, t = reaper.GetProjExtState(proj, EXT, "targets")
      targets = M.parse_targets(t)
    else
      local _, b = reaper.GetProjExtState(proj, EXT, "buses")
      buses = M.parse_targets(b)
    end
    local _, d = reaper.GetProjExtState(proj, EXT, "dest")
    dest = d or ""
    ui.plan, ui.results = nil, nil
    if M.recover(proj) then
      toast("Put back regions and matrix entries left by an interrupted export.", 10)
    end
    force = true
  end
  local count = reaper.GetProjectStateChangeCount(proj)
  local now = reaper.time_precise()
  if force or count ~= state_count or now - last_scan > 0.5 then
    if count ~= state_count then ui.plan = nil end
    state_count, last_scan = count, now
    tracks = M.read_tracks(proj)
    assets, skipped = M.find_assets(proj)
    if TRACKS then
      local sel = {}
      for i = 0, reaper.CountSelectedTracks(proj) - 1 do
        sel[#sel + 1] = reaper.GetTrackGUID(reaper.GetSelectedTrack(proj, i))
      end
      if M.serialize_targets(sel) ~= M.serialize_targets(targets) then ui.plan = nil end
      targets = sel
    end
  end
end

-- Presets (format only), re-read every 2 s like Multiple Preset Render.
local P, preset_text, preset_checked, format_list = { list = {}, by_name = {} }, nil, -1, {}
local function reload_presets(force)
  local now = reaper.time_precise()
  if not force and now - preset_checked < 2 then return end
  preset_checked = now
  local text = R.read_preset_file()
  if text == preset_text then return end
  preset_text = text
  P = R.parse_presets(text)
  format_list = R.format_names(P)
end

local function plural(n, w) return ("%d %s%s"):format(n, w, n == 1 and "" or "s") end

local function make_job(proj, what)
  return {
    engine = opts.engine, mode = opts.mode, what = what, targets = targets,
    dest = active_dest(proj), stem_pattern = opts.stem_pattern, asset_pattern = opts.asset_pattern,
    stems_folder = opts.stems_folder, per_asset = opts.per_asset,
    format = P.by_name[opts.format] and opts.format or "", P = P, skip_silent = opts.skip_silent,
    skip_single = (opts.skip_silent or opts.remove_silent) and opts.skip_single,
    remove_silent = opts.remove_silent,
  }
end

local NO_FILTERS = { hide_unnamed = false, folders_only = false }   -- Track Stem: the selection as is

local function problem_for(proj, what)
  return M.export_problem({
    what = what, assets = assets, rows = M.target_rows(targets, tracks, TRACKS and NO_FILTERS or opts),
    no_stems = TRACKS and "Select at least one track to export as a stem." or nil,
    stem_pattern = opts.stem_pattern, asset_pattern = opts.asset_pattern, stems_folder = opts.stems_folder,
    dest = active_dest(proj),
  })
end

--- Lists the files without rendering. Returns plan, conflicts or nil, message.
local function make_plan(proj, what)
  local ok, passes = pcall(M.export, proj, make_job(proj, what), assets, true)
  if not ok then return nil, tostring(passes) end
  return passes, R.mark_target_conflicts(passes, reaper.GetOS())
end

-- Actions -------------------------------------------------------------

local function do_export(what)
  local proj = reaper.EnumProjects(-1)
  scan(proj, true)
  local problem = problem_for(proj, what)
  if problem then show_popup({ title = "Can't Export", message = problem }) return end
  local ok, res = pcall(M.export, proj, make_job(proj, what), assets, false)
  if not ok then
    show_popup({ title = "Export Stopped", message = "REAPER reported an error:\n\n" .. tostring(res)
      .. "\n\nThe project's render settings, selection, regions and matrix were put back as they were." })
    return
  end
  ui.results, ui.plan = res, nil
  local written, total, skipped, single, removed = M.count_files(res)
  local text, status, complete = M.done_summary(written, total, skipped, M.ENGINE_LABELS[opts.engine], single, removed)
  toast(text, status == "ok" and 6 or 10)
  if opts.open_when_done and written > 0 then
    R.open_folder(R.results_folder(res, active_dest(proj)))
  end
  if opts.close_when_done and complete then ui.close = true end
end

local function export_clicked(what)
  local proj = reaper.EnumProjects(-1)
  local problem = problem_for(proj, what)
  if problem then show_popup({ title = "Can't Export", message = problem }) return end
  local plan, conflicts = make_plan(proj, what)
  if not plan then show_popup({ title = "Can't Export", message = conflicts }) return end
  if #conflicts > 0 then
    ui.plan = { what = what, passes = plan, conflicts = conflicts }
    show_popup({ title = "Files Share a Name",
      message = ("%s would be written more than once, for example:\n%s\n\nCheck the stem tracks' names and the name patterns.")
        :format(plural(#conflicts, "file"), conflicts[1].path) })
    return
  end
  local existing, n = {}, 0
  for _, pass in ipairs(plan) do
    for _, f in ipairs(pass.files) do
      n = n + 1
      if f.exists then existing[#existing + 1] = f.path end
    end
  end
  if n == 0 then show_popup({ title = "Nothing to Export", message = "This export would write no files." }) return end
  if #existing > 0 then
    local list = {}
    for k = 1, math.min(#existing, 8) do list[k] = "  \u{2022} " .. R.file_name(existing[k]) end
    if #existing > 8 then list[#list + 1] = ("  \u{2026} and %d more"):format(#existing - 8) end
    show_popup({ kind = "overwrite", what = what, title = "Files Already There",
      message = ("%s already exist%s in %s and will be replaced:\n\n%s\n\nREAPER also asks before it replaces them: %s.")
        :format(plural(#existing, "file"), #existing == 1 and "s" or "", R.folder_of(existing[1]), table.concat(list, "\n"),
          opts.engine == "matrix" and "once per export" or "once per asset with the Time bounds engine") })
    return
  end
  ui.run = what
end

local function browse_dest(proj)
  local start = active_dest(proj)
  if reaper.JS_Dialog_BrowseForFolder then
    local rv, folder = reaper.JS_Dialog_BrowseForFolder("Choose the folder to render to", start)
    if rv == 1 and folder and folder ~= "" then set_dest(folder) end
  else
    local rv, file = reaper.GetUserFileNameForRead(start, "Pick any file inside the folder to render to", "")
    if rv then set_dest(R.folder_of(file)) end
  end
end

-- Drawing ---------------------------------------------------------------

local function draw_popup()
  if ui.popup_pending then
    ImGui.OpenPopup(ctx, MODAL_ID)
    ui.popup_pending = false
  end
  local p = ui.popup
  if not p then return end
  local cx, cy = ImGui.Viewport_GetCenter(ImGui.GetWindowViewport(ctx))
  ImGui.SetNextWindowPos(ctx, cx, cy, ImGui.Cond_Appearing, 0.5, 0.5)
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_WindowPadding, 18, 14)
  local open = ImGui.BeginPopupModal(ctx, p.title .. MODAL_ID, nil, ImGui.WindowFlags_AlwaysAutoResize)
  ImGui.PopStyleVar(ctx)
  if not open then
    if p == ui.popup and not ui.popup_pending then ui.popup = nil end
    return
  end
  ImGui.PushTextWrapPos(ctx, ImGui.GetCursorPosX(ctx) + 520)
  ImGui.Text(ctx, p.message or "")
  ImGui.PopTextWrapPos(ctx)
  ImGui.Dummy(ctx, 0, 8)
  local close = false
  if p.kind == "overwrite" then
    if UI.button(ctx, "Replace and Export", nil, 30, "danger") then close = true; ui.run = p.what end
    ImGui.SameLine(ctx)
    if UI.button(ctx, "Cancel", 90, 30, "ghost") then close = true end
  else
    if UI.button(ctx, "OK", 120, 30, "primary") then close = true end
  end
  if not close and ImGui.IsKeyPressed(ctx, ImGui.Key_Escape, false) then close = true end
  if close then
    ImGui.CloseCurrentPopup(ctx)
    ui.popup = nil
  end
  ImGui.EndPopup(ctx)
end

local function heading(label, right, right_col) UI.section(ctx, label, right, right_col, true) end

local function fmt_time(s) return ("%.3f"):format(s) end

--- One stem row: a track dropdown and a remove button. Returns "remove" or nil.
local function draw_target_row(i, row, visible)
  local action
  ImGui.PushID(ctx, "t" .. i)
  local avail = ImGui.GetContentRegionAvail(ctx)
  ImGui.SetNextItemWidth(ctx, math.min(avail - ImGui.GetFrameHeight(ctx) - 8, 460))
  local shown = row.missing and "(deleted track)" or M.track_label(row.track)
  if ImGui.BeginCombo(ctx, "##track", shown, ImGui.ComboFlags_HeightLarge) then
    for k, t in ipairs(visible) do
      ImGui.PushID(ctx, tostring(k))
      local taken = t.guid ~= row.guid and M.has_target(targets, t.guid)
      if ImGui.Selectable(ctx, M.track_label(t), t.guid == row.guid,
          taken and ImGui.SelectableFlags_Disabled or 0) and t.guid ~= row.guid then
        targets[i] = t.guid
        save_targets()
      end
      if t.guid == row.guid then ImGui.SetItemDefaultFocus(ctx) end
      ImGui.PopID(ctx)
    end
    if #visible == 0 then UI.text_faint(ctx, "No tracks match the filters.") end
    ImGui.EndCombo(ctx)
  end
  ImGui.SameLine(ctx, nil, 8)
  if UI.icon_button(ctx, "##remove", "close", { tip = "Remove this stem" }) then action = "remove" end
  if row.missing then
    ImGui.SameLine(ctx)
    ImGui.AlignTextToFramePadding(ctx)
    UI.text_status(ctx, "deleted from the project", "error")
  elseif row.hidden then
    ImGui.SameLine(ctx)
    ImGui.AlignTextToFramePadding(ctx)
    UI.text_faint(ctx, "hidden by the filters (still exported)")
  elseif not M.is_named(row.track) then
    ImGui.SameLine(ctx)
    ImGui.AlignTextToFramePadding(ctx)
    UI.text_status(ctx, "unnamed: its file has no track name", "warn")
  end
  ImGui.PopID(ctx)
  return action
end

local function draw_stems()
  heading("Stems", #targets > 0 and plural(#targets, "track") or nil)
  local c1, v1 = UI.checkbox(ctx, "Hide unnamed tracks", opts.hide_unnamed)
  if c1 then opts.hide_unnamed = v1; save_opts() end
  UI.tip(ctx, "Only list tracks you named. Track numbers stay as in the project.")
  ImGui.SameLine(ctx, 0, 18)
  local c2, v2 = UI.checkbox(ctx, "Folder tracks only", opts.folders_only)
  if c2 then opts.folders_only = v2; save_opts() end
  UI.tip(ctx, "Only list folder tracks.")
  ImGui.Dummy(ctx, 0, 2)
  local visible = M.visible_tracks(tracks, opts)
  local rows = M.target_rows(targets, tracks, opts)
  local remove_at
  for i, row in ipairs(rows) do
    if draw_target_row(i, row, visible) == "remove" then remove_at = i end
  end
  if remove_at then table.remove(targets, remove_at); save_targets() end
  local next_free
  for _, t in ipairs(visible) do
    if not M.has_target(targets, t.guid) then next_free = t break end
  end
  ImGui.BeginDisabled(ctx, next_free == nil)
  if UI.button(ctx, "+  Add track", nil, nil, "ghost") then
    targets[#targets + 1] = next_free.guid
    save_targets()
  end
  ImGui.EndDisabled(ctx)
  for _, n in ipairs(M.nested_targets(targets, tracks)) do
    UI.text_status(ctx, ("%s is inside %s, so its audio is in both stems."):format(
      M.track_label(n.child), M.track_label(n.parent)), "warn")
  end
end

local ENGINE_TIPS = {
  "One render per asset over its exact time range, with the stem tracks selected.\n"
    .. "Doesn't touch regions or the Region Render Matrix.",
  "Adds a temporary region per asset and renders all assets at once through the Region Render Matrix.\n"
    .. "Other regions' matrix entries are taken off for the render and put back afterwards.",
}
local MODE_TIPS = {
  "Each stem through its parent folders, the mix bus, the master and the returns it sends to.",
  "Each stem track's own output: no parent folder FX, mix bus or returns.",
}

local function label_col(text)
  UI.label(ctx, text, 110)
end

local function draw_render(proj)
  heading("Render")
  label_col("Engine")
  local e = UI.segmented(ctx, "engine", { M.ENGINE_LABELS.bounds, M.ENGINE_LABELS.matrix },
    opts.engine == "matrix" and 2 or 1, 300, ENGINE_TIPS)
  if e then opts.engine = M.ENGINES[e]; save_opts(); ui.plan = nil end

  label_col("Stem signal")
  local m = UI.segmented(ctx, "mode", { M.MODE_LABELS.master, M.MODE_LABELS.track },
    opts.mode == "track" and 2 or 1, 300, MODE_TIPS)
  if m then opts.mode = M.MODES[m]; save_opts(); ui.plan = nil end

  label_col("Format")
  ImGui.SetNextItemWidth(ctx, 300)
  local shown = P.by_name[opts.format] and opts.format or "Project's render format"
  if ImGui.BeginCombo(ctx, "##format", shown, ImGui.ComboFlags_HeightLarge) then
    if ImGui.Selectable(ctx, "Project's render format", not P.by_name[opts.format]) then
      opts.format = ""; save_opts()
    end
    for k, name in ipairs(format_list) do
      ImGui.PushID(ctx, tostring(k))
      if ImGui.Selectable(ctx, name, name == opts.format) then opts.format = name; save_opts() end
      ImGui.PopID(ctx)
      local desc = R.describe_format(P.by_name[name])
      if desc ~= "" then
        ImGui.SameLine(ctx, math.max(ImGui.CalcTextSize(ctx, name) + 24, 220))
        UI.text_faint(ctx, desc)
      end
    end
    ImGui.EndCombo(ctx)
  end
  UI.tip(ctx, "Format, sample rate, bit depth and channels: the project's current Render window settings, or a saved preset.")

  label_col("Folder")
  local avail = ImGui.GetContentRegionAvail(ctx)
  local bh = ImGui.GetFrameHeight(ctx)
  ImGui.SetNextItemWidth(ctx, avail - 90 - bh - 16)
  local mpr = mpr_dest(proj)
  local hint = M.trim(mpr) ~= "" and "Same as Multiple Preset Render if left blank"
    or "Defaults to Bounced Files if left blank"
  local changed, v = ImGui.InputTextWithHint(ctx, "##dest", hint, dest)
  if changed then set_dest(v) end
  UI.tip(ctx, "Where the files go. Saved in this project.\n"
    .. "Left blank, it uses the Directory Multiple Preset Render saved for this project,\n"
    .. "or Bounced Files next to the project.")
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Browse\u{2026}", 90) then browse_dest(proj) end
  ImGui.SameLine(ctx)
  local d = active_dest(proj)
  if UI.icon_button(ctx, "##open_dest", "folder", { tip = "Open the folder", disabled = d == "" }) then
    reaper.RecursiveCreateDirectory(d, 0)
    R.open_folder(d)
  end
  local _, from = M.resolve_dest(dest, mpr, R.default_dest(proj))
  if from ~= "own" and d ~= "" then
    ImGui.SetCursorPosX(ctx, 110)
    UI.text_faint(ctx, "\u{2192} " .. d .. (from == "mpr" and "   (Multiple Preset Render's Directory)" or "   (default)"))
  elseif from == "own" and M.trim(mpr) ~= "" and M.trim(mpr) ~= M.trim(dest) then
    ImGui.SetCursorPosX(ctx, 110)
    if UI.footer_link(ctx, "Use Multiple Preset Render's Directory (" .. M.trim(mpr) .. ")") then set_dest("") end
  end

  label_col("Stem names")
  ImGui.SetNextItemWidth(ctx, 220)
  local c1, v1 = ImGui.InputText(ctx, "##stem_pattern", opts.stem_pattern)
  if c1 then opts.stem_pattern = v1; save_opts(); ui.plan = nil end
  UI.tip(ctx, "$region is the asset's name, $track the stem track's name. Other REAPER wildcards work too.")
  ImGui.SameLine(ctx, 0, 24)
  ImGui.AlignTextToFramePadding(ctx)
  UI.text_dim(ctx, "Asset names")
  ImGui.SameLine(ctx)
  ImGui.SetNextItemWidth(ctx, 160)
  local c2, v2 = ImGui.InputText(ctx, "##asset_pattern", opts.asset_pattern)
  if c2 then opts.asset_pattern = v2; save_opts(); ui.plan = nil end
  UI.tip(ctx, "The file of each asset's full render. $region is the asset's name.")

  label_col("Stems folder")
  ImGui.SetNextItemWidth(ctx, 220)
  local c3, v3 = ImGui.InputTextWithHint(ctx, "##stems_folder", "(next to the assets)", opts.stems_folder)
  if c3 then opts.stems_folder = v3; save_opts(); ui.plan = nil end
  UI.tip(ctx, "A folder inside the render folder for the stems. Leave it empty to put the stems next to the assets.")
  ImGui.SameLine(ctx, 0, 24)
  local c4, v4 = UI.checkbox(ctx, "Folder per asset", opts.per_asset)
  if c4 then opts.per_asset = v4; save_opts(); ui.plan = nil end
  UI.tip(ctx, "Put each asset's stems in their own folder inside the stems folder.")
  ImGui.SetCursorPosX(ctx, 110)
  UI.text_faint(ctx, "\u{2192} " .. M.stem_pattern_path(opts.stems_folder, opts.per_asset, opts.stem_pattern) .. ".wav")

  local problems = {
    M.pattern_problem(opts.stem_pattern, "stems"), M.pattern_problem(opts.asset_pattern, "asset"),
    M.folder_problem(opts.stems_folder),
  }
  for i = 1, 3 do
    if problems[i] then ImGui.SetCursorPosX(ctx, 110); UI.text_status(ctx, problems[i], "error") end
  end

  label_col("Options")
  local c5, v5 = UI.checkbox(ctx, "Skip files that are likely silent", opts.skip_silent)
  if c5 then opts.skip_silent = v5; save_opts(); ui.plan = nil end
  UI.tip(ctx, "REAPER's \"Do not render files that are likely silent\", on for these exports only.\n"
    .. "REAPER guesses from media items: a stem with no items over an asset's range\n"
    .. "(itself or, for a folder, its children) isn't written. A track whose sound\n"
    .. "comes only from FX, a synth or sends also counts as silent.")
  ImGui.SameLine(ctx, 0, 18)
  local c9, v9 = UI.checkbox(ctx, "Remove stems that came out silent", opts.remove_silent)
  if c9 then opts.remove_silent = v9; save_opts() end
  UI.tip(ctx, "After the export, checks each stem's real level. A stem with no sound\n"
    .. "(for example from blank MIDI or audio items, which REAPER still renders)\n"
    .. "is deleted. Only files this export wrote are touched; asset files never are.")
  ImGui.SetCursorPosX(ctx, 110)
  local can_single = opts.skip_silent or opts.remove_silent
  ImGui.BeginDisabled(ctx, not can_single)
  local c8, v8 = UI.checkbox(ctx, "Skip the stem when an asset has only one", opts.skip_single)
  ImGui.EndDisabled(ctx)
  if c8 then opts.skip_single = v8; save_opts(); ui.plan = nil end
  if UI.tooltips_on() and ImGui.IsItemHovered(ctx, ImGui.HoveredFlags_AllowWhenDisabled) then
    ImGui.SetTooltip(ctx, "When only one of an asset's stems has sound, that stem is the same as the\n"
      .. "asset's own render, so it isn't exported. The asset's render still is.\n"
      .. (can_single and "Counts only the stems with sound."
        or "Needs one of the silent options, which find the stems with sound."))
  end
  ImGui.SetCursorPosX(ctx, 110)
  local c6, v6 = UI.checkbox(ctx, "Close this window when done", opts.close_when_done)
  if c6 then opts.close_when_done = v6; save_opts() end
  UI.tip(ctx, "Close this window after an export that wrote every file\n(files skipped or removed as silent count as done).")
  ImGui.SameLine(ctx, 0, 18)
  local c7, v7 = UI.checkbox(ctx, "Open render folder when done", opts.open_when_done)
  if c7 then opts.open_when_done = v7; save_opts() end
  UI.tip(ctx, "Open the folder the files went to after an export.\n"
    .. "When assets and stems are in different folders, opens the render folder.")
end

--- A section heading with a chevron that folds the section; key names the
--- saved option ("files_open"|"assets_open").
local function fold_heading(key, label, right, right_col)
  ImGui.Dummy(ctx, 0, 4)
  local x0, y0 = ImGui.GetCursorScreenPos(ctx)
  local avail = ImGui.GetContentRegionAvail(ctx)
  local text = tostring(label):upper()
  local tw, th = UI.text_size(ctx, text, "bold", UI.size.title)
  local icon = th + 2
  if ImGui.InvisibleButton(ctx, "##fold_" .. key, icon + 6 + tw, th) then
    opts[key] = not opts[key]
    save_opts()
  end
  local hovered = ImGui.IsItemHovered(ctx)
  local dl = ImGui.GetWindowDrawList(ctx)
  local col = hovered and T.text or T.text_dim
  UI.draw_icon(dl, opts[key] and "chevron_down" or "chevron_right", x0 + icon / 2, y0 + th / 2, icon * 0.6, col)
  UI.draw_text(ctx, dl, "bold", UI.size.title, x0 + icon + 6, y0, col, text)
  if right and right ~= "" then
    local rw, rh = UI.text_size(ctx, right, "regular", UI.size.small)
    UI.draw_text(ctx, dl, "regular", UI.size.small, x0 + avail - rw, y0 + (th - rh) / 2, right_col or T.text_faint, right)
  end
end

local function draw_assets()
  local problems = {}
  for _, pr in ipairs(M.asset_problems(assets)) do problems[pr.index] = pr.text end
  local n_problems = 0
  for _ in pairs(problems) do n_problems = n_problems + 1 end
  local right, right_col
  if #assets > 0 then
    right = plural(#assets, "folder item")
    if n_problems > 0 then right, right_col = right .. " \u{00B7} " .. plural(n_problems, "problem"), T.error end
  end
  fold_heading("assets_open", "Assets", right, right_col)
  if not opts.assets_open then return end
  if #assets == 0 then
    UI.text_faint(ctx, "Select the NVK folder items of the assets to export.")
    if skipped > 0 then
      UI.text_faint(ctx, ("%s selected, none of them folder items."):format(plural(skipped, "item")))
    end
    return
  end
  local h = math.min(#assets, 5) * UI.size.row_h + 2
  if UI.begin_panel(ctx, "##assets", 0, h, { padding = false }) then
    UI.virtual_list(ctx, #assets, UI.size.row_h, function(k)
      local a = assets[k]
      local tag, col
      if problems[k] then tag, col = "problem", T.error
      elseif a.from == "marker" then tag = "from marker" end
      UI.list_row(ctx, "##a" .. k, {
        prefix = tostring(k), prefix_w = 22, text = a.name ~= "" and a.name or "(no name)",
        text_col = problems[k] and T.error or nil,
        right = ("%s \u{2013} %s s  (%s s)"):format(fmt_time(a.pos), fmt_time(a.pos + a.len), fmt_time(a.len)),
        tag = tag, tag_col = col,
      })
      if problems[k] then UI.tip(ctx, "This asset " .. problems[k] .. ".") end
      if not problems[k] and a.from == "marker" then UI.tip(ctx, "The folder item has no name, so the marker at its start names it.") end
    end)
    UI.end_panel(ctx)
  end
  if skipped > 0 then
    UI.text_faint(ctx, ("%s selected that aren't folder items are skipped."):format(plural(skipped, "other item")))
  end
end

--- Track Stem's Bus dropdown: selects exactly these tracks in REAPER.
local function select_tracks(proj, guids)
  local want = {}
  for _, g in ipairs(guids) do want[g] = true end
  for _, t in ipairs(tracks) do
    local tr = M.track_by_guid(proj, t.guid)
    if tr then reaper.SetTrackSelected(tr, want[t.guid] == true) end
  end
  reaper.UpdateArrange()
  reaper.TrackList_AdjustWindows(false)
  scan(proj, true)
end

local SCOPE_LABELS = { "Children", "Every track" }
local SCOPE_KEYS = { "children", "leaves" }
local SCOPE_TIPS = {
  "Selects the tracks directly under the bus. A sub-folder is one stem with everything inside it.",
  "Selects every track inside the bus at any depth, leaving out the folder tracks themselves:\n"
    .. "each individual track is one stem.",
}

local function save_buses()
  reaper.SetProjExtState(cur_proj, EXT, "buses", M.serialize_targets(buses))
end

--- Selects the tracks of every bus row (nothing when there are none).
local function select_buses(proj)
  select_tracks(proj, M.buses_tracks(tracks, buses, opts.bus_scope))
end

--- One bus row: a folder-track dropdown and a remove button. Returns "remove" or nil.
local function draw_bus_row(proj, i, by)
  local action
  ImGui.PushID(ctx, "bus" .. i)
  local t = by[buses[i]]
  ImGui.SetNextItemWidth(ctx, 360)
  local shown = t and ("%s  (%d)"):format(M.track_label(t), #M.bus_tracks(tracks, t.guid, opts.bus_scope))
    or "(deleted track)"
  if ImGui.BeginCombo(ctx, "##bus", shown, ImGui.ComboFlags_HeightLarge) then
    local any = false
    for k, f in ipairs(tracks) do
      if M.is_folder(f) then
        any = true
        ImGui.PushID(ctx, "b" .. k)
        local taken = f.guid ~= buses[i] and M.has_target(buses, f.guid)
        if ImGui.Selectable(ctx, ("%s  (%d)"):format(M.track_label(f), #M.bus_tracks(tracks, f.guid, opts.bus_scope)),
            f.guid == buses[i], taken and ImGui.SelectableFlags_Disabled or 0) and f.guid ~= buses[i] then
          buses[i] = f.guid
          save_buses()
          select_buses(proj)
        end
        if f.guid == buses[i] then ImGui.SetItemDefaultFocus(ctx) end
        ImGui.PopID(ctx)
      end
    end
    if not any then UI.text_faint(ctx, "The project has no folder tracks.") end
    ImGui.EndCombo(ctx)
  end
  ImGui.SameLine(ctx, nil, 8)
  if UI.icon_button(ctx, "##remove", "close", { tip = "Remove this bus" }) then action = "remove" end
  if not t then
    ImGui.SameLine(ctx)
    ImGui.AlignTextToFramePadding(ctx)
    UI.text_status(ctx, "deleted from the project", "error")
  end
  ImGui.PopID(ctx)
  return action
end

local function draw_bus_picker(proj)
  local by = M.index_tracks(tracks)
  label_col("Buses")
  local cur = opts.bus_scope == "leaves" and 2 or 1
  local s = UI.segmented(ctx, "bus_scope", SCOPE_LABELS, cur, 220, SCOPE_TIPS)
  if s and s ~= cur then
    opts.bus_scope = SCOPE_KEYS[s]
    save_opts()
    if #buses > 0 then select_buses(proj) end
  end
  ImGui.SameLine(ctx, 0, 10)
  ImGui.AlignTextToFramePadding(ctx)
  UI.text_faint(ctx, "pick buses to select the tracks inside them")
  local remove_at
  for i = 1, #buses do
    if draw_bus_row(proj, i, by) == "remove" then remove_at = i end
  end
  if remove_at then
    table.remove(buses, remove_at)
    save_buses()
    select_buses(proj)
  end
  local next_free
  for _, t in ipairs(tracks) do
    if M.is_folder(t) and not M.has_target(buses, t.guid) then next_free = t break end
  end
  ImGui.BeginDisabled(ctx, next_free == nil)
  if UI.button(ctx, "+  Add bus", nil, nil, "ghost") then
    buses[#buses + 1] = next_free.guid
    save_buses()
    select_buses(proj)
  end
  ImGui.EndDisabled(ctx)
  UI.tip(ctx, "Adds a bus row. Pick a mix bus or folder track in it to select the tracks inside it.\n"
    .. "The selected tracks are the stems; you can still change the selection in REAPER.")
  if #buses > 0 and not M.same_set(M.buses_tracks(tracks, buses, opts.bus_scope), targets) then
    ImGui.SameLine(ctx, 0, 12)
    ImGui.AlignTextToFramePadding(ctx)
    UI.text_faint(ctx, "Selection changed in REAPER \u{00B7}")
    ImGui.SameLine(ctx, 0, 4)
    if UI.footer_link(ctx, "Select again") then select_buses(proj) end
  end
  ImGui.Dummy(ctx, 0, 2)
end

--- Track Stem Export Manager: the selected tracks, read-only.
local function draw_selected_stems(proj)
  local by = M.index_tracks(tracks)
  fold_heading("stems_open", "Stems", #targets > 0 and plural(#targets, "selected track") or nil)
  if not opts.stems_open then return end
  draw_bus_picker(proj)
  if #targets == 0 then
    UI.text_faint(ctx, "Add a bus above, or select the tracks to export as stems (each selected track becomes one stem).")
    return
  end
  local h = math.min(#targets, 6) * UI.size.row_h + 2
  if UI.begin_panel(ctx, "##stems", 0, h, { padding = false }) then
    UI.virtual_list(ctx, #targets, UI.size.row_h, function(k)
      local t = by[targets[k]]
      if not t then return end
      local tag, col
      if not M.is_named(t) then tag, col = "unnamed", T.warn
      elseif t.depth == 1 then tag = "folder" end
      UI.list_row(ctx, "##s" .. k, { text = M.track_label(t), tag = tag, tag_col = col })
      if tag == "unnamed" then UI.tip(ctx, "This track has no name, so its file has no track name.") end
      if tag == "folder" then UI.tip(ctx, "A folder track: its stem has the audio of the tracks inside it.") end
    end)
    UI.end_panel(ctx)
  end
  local nested = M.nested_targets(targets, tracks)
  if #nested == 1 then
    UI.text_status(ctx, ("%s is inside %s, so its audio is in both stems."):format(
      M.track_label(nested[1].child), M.track_label(nested[1].parent)), "warn")
  elseif #nested > 1 then
    UI.text_status(ctx, ("%d selected tracks are inside other selected tracks, so their audio is in both stems.")
      :format(#nested), "warn")
  end
end

local function draw_file_rows(id, passes, tag_for)
  if not opts.files_open then return end
  local rows = {}
  for _, p in ipairs(passes) do
    for _, f in ipairs(p.files) do rows[#rows + 1] = { p = p, f = f } end
  end
  if #rows == 0 then return end
  local h = math.min(#rows, 8) * UI.size.row_h + 2
  if UI.begin_panel(ctx, id, 0, h, { padding = false }) then
    UI.virtual_list(ctx, #rows, UI.size.row_h, function(k)
      local row = rows[k]
      local tag, col = tag_for(row.f)
      if UI.list_row(ctx, "##f" .. k, {
        prefix = row.p.kind == "asset" and "Asset" or "Stem", prefix_w = 40, text = R.file_name(row.f.path),
        right = R.folder_of(row.f.path), tag = tag, tag_col = col,
      }) then R.open_folder(R.folder_of(row.f.path)) end
      if ImGui.IsItemHovered(ctx) then ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_Hand) end
    end)
    UI.end_panel(ctx)
  end
end

local function draw_files(proj)
  if ui.results then
    local written, total, skipped, single, removed = M.count_files(ui.results)
    fold_heading("files_open", "Last export", ("%d of %s written%s"):format(written, plural(total, "file"),
      M.left_out_text(skipped, single, removed)),
      written < total and T.error or nil)
    draw_file_rows("##results", ui.results, function(f)
      if f.removed == "silent" then return "removed (silent)", T.text_faint end
      if f.removed == "single" then return "removed (single)", T.text_faint end
      if f.exists then return "written", T.ok end
      return "missing", T.error
    end)
    if UI.footer_link(ctx, "Clear", true) then ui.results = nil end
    return
  end
  if not ui.plan then
    heading("Output files")
    if UI.button(ctx, "Preview") then
      local what = #targets > 0 and "both" or "asset"
      local problem = problem_for(proj, what)
      if problem then
        show_popup({ title = "Can't Preview", message = problem })
      else
        local plan, conflicts = make_plan(proj, what)
        if plan then ui.plan = { what = what, passes = plan, conflicts = conflicts }
        else show_popup({ title = "Can't Preview", message = conflicts }) end
      end
    end
    ImGui.SameLine(ctx)
    ImGui.AlignTextToFramePadding(ctx)
    UI.text_faint(ctx, "lists every file Export Assets + Stems would write, without rendering")
    return
  end
  local n, ex = 0, 0
  for _, p in ipairs(ui.plan.passes) do
    for _, f in ipairs(p.files) do n = n + 1; if f.exists and not f.conflict then ex = ex + 1 end end
  end
  local _, _, skipped, single = M.count_files(ui.plan.passes)
  fold_heading("files_open", "Output files", ("%s%s \u{00B7} %s engine"):format(plural(n, "file"),
    M.left_out_text(skipped, single), M.ENGINE_LABELS[opts.engine]))
  for _, c in ipairs(ui.plan.conflicts) do
    UI.text_status(ctx, "More than once: " .. R.file_name(c.path), "error")
  end
  if ex > 0 then UI.text_faint(ctx, ("%d already there (would be replaced)"):format(ex)) end
  draw_file_rows("##plan", ui.plan.passes, function(f)
    if f.conflict then return "conflict", T.error end
    if f.exists then return "replaces", T.warn end
    return "new", nil
  end)
  if UI.footer_link(ctx, "Hide", true) then ui.plan = nil end
end

local function draw_footer(proj)
  ImGui.Dummy(ctx, 0, 6)
  local avail = ImGui.GetContentRegionAvail(ctx)
  local gap = 8
  local w = (avail - 2 * gap) / 3
  local buttons = {
    { "asset", "Export Assets" }, { "stems", "Export Stems" }, { "both", "Export Assets + Stems" },
  }
  for i, b in ipairs(buttons) do
    if i > 1 then ImGui.SameLine(ctx, 0, gap) end
    local problem = problem_for(proj, b[1])
    ImGui.BeginDisabled(ctx, problem ~= nil)
    if UI.button(ctx, b[2], w, 36, "accent_hover") then export_clicked(b[1]) end
    ImGui.EndDisabled(ctx)
    if problem and ImGui.IsItemHovered(ctx, ImGui.HoveredFlags_AllowWhenDisabled) then
      ImGui.SetTooltip(ctx, problem)
    end
  end
  if ui.toast and reaper.time_precise() < ui.toast_until then
    UI.text_status(ctx, ui.toast, ui.toast:find("missing", 1, true) and "warn" or "ok")
  end
end

local function project_label(proj)
  local name = reaper.GetProjectName(proj)
  if name == "" then return "Unsaved project" end
  return (name:gsub("%.[Rr][Pp][Pp]$", ""))
end

-- The file list at the bottom (Output files / Last export) is hidden to keep the
-- window small; the status line under the buttons reports the result. Set to
-- true to bring it back.
local SHOW_FILE_LIST = false

local fit_width, fit_height

local function loop()
  if ui.run then
    local what = ui.run
    ui.run = nil
    do_export(what)   -- outside the ImGui frame: REAPER renders synchronously
  end
  reload_presets(false)
  local proj = reaper.EnumProjects(-1)
  scan(proj, false)

  UI.push_theme(ctx)
  local visible, open = UI.begin_window(ctx, {
    update_monitor = update_monitor,
    title = WINDOW_TITLE, id = SCRIPT_TITLE, context = project_label(proj), tips = true,
    w = 760, h = 760, min_w = 640, min_h = 240, fixed = true,
    fit_w = fit_width, fit_h = fit_height,
  })
  if visible then
    ImGui.BeginGroup(ctx)
    draw_assets()
    if TRACKS then draw_selected_stems(proj) else draw_stems() end
    draw_render(proj)
    if SHOW_FILE_LIST then draw_files(proj) end
    draw_footer(proj)
    ImGui.EndGroup(ctx)
    local _, body_height = ImGui.GetItemRectSize(ctx)
    local _, padding_y = ImGui.GetStyleVar(ctx, ImGui.StyleVar_WindowPadding)
    fit_height = math.ceil(UI.size.topbar_h + body_height + 2 * padding_y)
    fit_width = ImGui.GetWindowWidth(ctx)
    draw_popup()
    UI.end_window(ctx)
  end
  UI.pop_theme(ctx)
  if open and not ui.close then reaper.defer(loop) end
end

reaper.atexit(save_opts)
reload_presets(true)
reaper.defer(loop)
