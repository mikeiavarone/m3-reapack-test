--[[
  M3_Organize_Move or Copy Items to Markers v1.2
  (named "Items to Marker" until 2026-12-02)
  Moves or copies the selected items to a marker you pick from a list, or
  copies them to several markers at once.

  How it works:
    - The window lists the project's markers (and regions, if you turn them on)
      from every ruler lane, with their number, name, color and time. Type in
      the search box to filter by name, number or lane name. With more than
      one ruler lane, each row shows its lane, and a dropdown lists one lane.
    - Pick Move or Copy, click a marker, then click the big button (or
      double-click the marker).
    - Copy to several markers: in Copy mode, Cmd-click (Ctrl-click on
      Windows) adds or removes a marker, Shift-click adds a range, and "Pick
      all shown" picks every marker the search and lane show. Each picked
      marker gets its own copy of the items, all in one undo point.
    - The items keep their spacing: the earliest item lands on the marker and
      the others follow. "Snap offset" lines up the earliest item's snap
      offset instead of its start.
    - Tracks: "Same tracks" keeps every item on its track. "Selected track"
      puts the top item on the first selected track, and the others keep
      their distance from it (in tracks). "Top of folder" puts the top item on
      the first track in the selected track's folder instead
      (a selected folder track uses its own first child).
    - Copies are independent: new GUIDs, unpooled MIDI, and their own item
      groups. The copies end up selected, so you can copy again from them.
    - Before it moves or copies, it checks the destination tracks: if the
      items would overlap items already there (or, copying to several
      markers, each other's copies), it says so at the bottom right and asks
      before going ahead. The "Moved"/"Copied" message shows at the bottom left.
    - One Undo reverts the whole move or copy. Locked items are never moved.

  Changes:
    v1.1 (2026-11-25): copy to several markers at once; the overlap warning
      moved to the bottom right, next to the done message (one line, not two).
    v1.1.1 (2026-11-25): the window no longer scrolls as a whole; only the
      marker list does, sized to fit, so the footer and its messages always show.
    v1.2 (2026-12-07): "Top of folder" (the selected track's folder).

  Tests: "_Tests/M3_Organize_Move or Copy Items to Markers Tests.lua" (plain Lua 5.4). With the global
  M3_ITEMS_TO_MARKER_CORE set, the file returns its core and opens no window;
  with M3_ITEMS_TO_MARKER_NO_WINDOW it also returns the REAPER part.

  Needs ReaImGui 0.10+ and _Lib/ (the shared M3 look).
--]]

local M = {}

----------------------------------------------------------------------
-- 1. Core: pure Lua, no reaper.* calls (tested offline)
----------------------------------------------------------------------

M.ALIGN = { "start", "snap" }      -- segmented: Item start | Snap offset
M.TRACKS = { "same", "selected" }  -- segmented: Same tracks | Selected track

local function lower(s) return tostring(s or ""):lower() end
local function trim(s) return (tostring(s or ""):match("^%s*(.-)%s*$")) end

--- Marker name for display: "(unnamed)" for an empty one.
function M.marker_label(m)
  local name = trim(m.name)
  return name ~= "" and name or "(unnamed)"
end

--- "Marker 4" / "Region 2", for the button and the undo point.
function M.marker_ref(m)
  return ("%s %d"):format(m.region and "Region" or "Marker", m.number or 0)
end

--- A stable key for remembering the picked marker between refreshes: its
--- GUID (REAPER 7.62+), else type + number (numbers can repeat across lanes).
function M.marker_key(m)
  if m.guid and m.guid ~= "" then return m.guid end
  return (m.region and "R" or "M") .. tostring(m.number or 0)
end

--- A ruler lane's name for display: its own name, else "Lane N" (N = index + 1).
function M.lane_label(lane)
  local name = trim(lane and lane.name)
  if name ~= "" then return name end
  return ("Lane %d"):format(((lane and lane.index) or 0) + 1)
end

--- Gives each marker the name of its lane (m.lane_name), from lanes =
--- { {index=, name=}, ... }. Markers in a lane that isn't listed get "Lane N".
function M.attach_lanes(markers, lanes)
  local by_index = {}
  for _, l in ipairs(lanes or {}) do by_index[l.index] = l end
  for _, m in ipairs(markers or {}) do
    if m.lane then
      m.lane_name = M.lane_label(by_index[m.lane] or { index = m.lane })
    end
  end
  return markers
end

--- The markers to show: regions only when include_regions, only ruler lane
--- `lane` when it's a number (nil = every lane), sorted by position, filtered
--- by query. The query matches the name or the lane name (case-insensitive,
--- plain text), or the number when it's "12" or "#12".
function M.filter_markers(markers, query, include_regions, lane)
  local q = lower(trim(query))
  local qnum = tonumber((q:gsub("^#", "")))
  local out = {}
  for _, m in ipairs(markers or {}) do
    if (include_regions or not m.region) and (lane == nil or m.lane == lane) then
      local hit = q == ""
        or lower(m.name):find(q, 1, true) ~= nil
        or (m.lane_name ~= nil and lower(m.lane_name):find(q, 1, true) ~= nil)
        or (qnum ~= nil and m.number == qnum)
      if hit then out[#out + 1] = m end
    end
  end
  table.sort(out, function(a, b)
    if a.pos ~= b.pos then return a.pos < b.pos end
    if (a.lane or 0) ~= (b.lane or 0) then return (a.lane or 0) < (b.lane or 0) end
    if a.region ~= b.region then return not a.region end
    return (a.number or 0) < (b.number or 0)
  end)
  return out
end

--- The index in `list` of the marker with `key`, or nil.
function M.find_key(list, key)
  for i, m in ipairs(list) do
    if M.marker_key(m) == key then return i end
  end
  return nil
end

-- Picked markers (Copy mode can pick several) ---------------------------
-- picks is a set { [marker_key] = true }. The anchor is the row a Shift-click
-- range starts from; the primary is the one marker Move uses.

local function copy_set(s)
  local out = {}
  for k in pairs(s or {}) do out[k] = true end
  return out
end

--- The first of shown_keys that's in picks, else any pick, else "".
function M.first_pick(picks, shown_keys)
  for _, k in ipairs(shown_keys or {}) do
    if picks[k] then return k end
  end
  local k = next(picks or {})
  return k or ""
end

--- A click on the row with `key`. how: nil (pick only this one), "toggle"
--- (Cmd/Ctrl-click: add or remove it) or "range" (Shift-click: add every row
--- from the anchor to it, in shown_keys order; without a visible anchor it
--- picks only this one). Returns picks, anchor, primary.
function M.click_pick(picks, anchor, primary, shown_keys, key, how)
  if how == "toggle" then
    local p = copy_set(picks)
    if p[key] then
      p[key] = nil
      if primary == key then primary = M.first_pick(p, shown_keys) end
    else
      p[key] = true
      primary = key
    end
    return p, key, primary or ""
  elseif how == "range" and anchor then
    local a, b
    for i, k in ipairs(shown_keys or {}) do
      if k == anchor then a = i end
      if k == key then b = i end
    end
    if a and b then
      local p = copy_set(picks)
      for i = math.min(a, b), math.max(a, b) do p[shown_keys[i]] = true end
      return p, anchor, key
    end
  end
  return { [key] = true }, key, key
end

--- picks plus every key in shown_keys.
function M.pick_all(picks, shown_keys)
  local p = copy_set(picks)
  for _, k in ipairs(shown_keys or {}) do p[k] = true end
  return p
end

--- The markers of `list` (already sorted) that are picked, in list order.
function M.picked_markers(list, picks)
  local out = {}
  for _, m in ipairs(list or {}) do
    if picks[M.marker_key(m)] then out[#out + 1] = m end
  end
  return out
end

--- picks <-> "key|key|..." for ExtState (keys are GUIDs or "M4"/"R2").
function M.picks_to_string(picks)
  local keys = {}
  for k in pairs(picks or {}) do keys[#keys + 1] = k end
  table.sort(keys)
  return table.concat(keys, "|")
end
function M.picks_from_string(s)
  local p = {}
  for k in tostring(s or ""):gmatch("[^|]+") do p[k] = true end
  return p
end

--- "+12.500 s", "-3.250 s", "0 s".
function M.format_delta(sec)
  if math.abs(sec) < 0.0005 then return "0 s" end
  return ("%s%.3f s"):format(sec > 0 and "+" or "-", math.abs(sec))
end

--- Fallback time format ("1:23.456", "1:02:03.000") when REAPER's isn't available.
function M.format_time(sec)
  sec = math.max(0, sec or 0)
  local h = math.floor(sec / 3600)
  local m = math.floor(sec / 60) % 60
  local s = sec - h * 3600 - m * 60
  if h > 0 then return ("%d:%02d:%06.3f"):format(h, m, s) end
  return ("%d:%06.3f"):format(m, s)
end

local function plural(n, w) return ("%d %s%s"):format(n, w, n == 1 and "" or "s") end
M.plural = plural
local function copies_text(n) return n == 1 and "1 copy" or (n .. " copies") end
M.copies_text = copies_text

M.BEFORE_ZERO = "Some items would start before the project start"

--- The top-most child track of the selected track's folder (1-based), or nil
--- and why. depths: each track's I_FOLDERDEPTH, in track order. A folder
--- track that's selected uses its own first child; any other track uses the
--- first child of the folder it's in.
function M.top_child(depths, sel)
  if not sel then return nil, "Select a track in the destination folder" end
  if (depths[sel] or 0) == 1 then return sel + 1 end
  local level = {}
  local l = 0
  for i = 1, sel do
    level[i] = l
    l = l + (depths[i] or 0)
  end
  for j = sel - 1, 1, -1 do
    if level[j] < level[sel] then return j + 1 end
  end
  return nil, "The selected track isn't in a folder"
end

--- Plans a move or copy.
--- items:  { {pos=, len=, snap=, track= (1-based index), locked=}, ... }
--- target: the marker's position (seconds)
--- o:      align ("start" | "snap"), tracks ("same" | "selected"),
---         sel_track (1-based index of the first selected track, or nil),
---         sel_problem (what to say when sel_track is nil), track_count,
---         mode ("move" | "copy")
--- Returns { delta=, track_shift=, moves = { {pos=, track=}, ... } (same
--- order as items), track_count = distinct destination tracks }, problem.
--- The plan is returned even when there's a problem (to show the summary).
function M.plan(items, target, o)
  o = o or {}
  local plan = { delta = 0, track_shift = 0, moves = {}, track_count = 0 }
  if not items or #items == 0 then return plan, "Select the items to " .. (o.mode or "move") end
  if not target then return plan, "Pick a marker" end

  local first, top = nil, nil
  for _, it in ipairs(items) do
    if not first or it.pos < first.pos then first = it end
    if not top or it.track < top then top = it.track end
  end
  local anchor = first.pos
  if o.align == "snap" then anchor = first.pos + (first.snap or 0) end
  plan.delta = target - anchor

  local problem
  if o.tracks == "selected" then
    if not o.sel_track then
      problem = o.sel_problem or "Select the destination track"
    else
      plan.track_shift = o.sel_track - top
    end
  end

  local seen, locked, before_zero, past_end = {}, 0, false, false
  for i, it in ipairs(items) do
    local pos = it.pos + plan.delta
    local tr = it.track + plan.track_shift
    plan.moves[i] = { pos = pos, track = tr }
    if not seen[tr] then seen[tr] = true; plan.track_count = plan.track_count + 1 end
    if it.locked then locked = locked + 1 end
    if pos < -0.0000001 then before_zero = true end
    if o.track_count and tr > o.track_count then past_end = true end
  end

  if problem then return plan, problem end
  if locked > 0 and (o.mode or "move") == "move" then
    return plan, ("%s locked; unlock %s to move"):format(
      locked == 1 and "1 selected item is" or (locked .. " selected items are"),
      locked == 1 and "it" or "them")
  end
  if before_zero then return plan, M.BEFORE_ZERO end
  if past_end then
    return plan, ("Needs %s below the selected track"):format(
      plural(plan.track_count, "track"))
  end
  if (o.mode or "move") == "move" and math.abs(plan.delta) < 0.0000001
    and plan.track_shift == 0 then
    return plan, "The items are already at this marker"
  end
  return plan, nil
end

--- Plans a copy to every marker in `markers` (a move uses only one).
--- Returns targets = { {marker=, plan=}, ... } (markers order), problem,
--- totals = { copies = items x markers, track_count = distinct destination
--- tracks over all plans }. With no markers: no targets, and the same
--- problem M.plan gives ("Select the items..." or "Pick a marker").
function M.plan_multi(items, markers, o)
  local targets, totals = {}, { copies = 0, track_count = 0 }
  if not markers or #markers == 0 then
    local _, problem = M.plan(items, nil, o)
    return targets, problem, totals
  end
  local problem, seen = nil, {}
  for _, m in ipairs(markers) do
    local plan, p = M.plan(items, m.pos, o)
    targets[#targets + 1] = { marker = m, plan = plan }
    for _, mv in ipairs(plan.moves) do
      if not seen[mv.track] then seen[mv.track] = true; totals.track_count = totals.track_count + 1 end
    end
    if p and not problem then
      -- Only "before the project start" depends on the marker: say which.
      problem = (#markers > 1 and p == M.BEFORE_ZERO) and (M.marker_ref(m) .. ": " .. p) or p
    end
  end
  totals.copies = #(items or {}) * #targets
  return targets, problem, totals
end

--- The items already on the destination tracks that the plans would overlap.
--- items:    the moving items (same order as plan.moves), with len
--- plans:    one plan per destination marker (a move has one)
--- existing: { [track] = { {pos=, len=}, ... } }: the items that stay put on
---           each destination track (for a move, without the moving items)
--- Edges that only touch don't count. Returns { count = existing items hit,
--- moving = moved or copied items that hit one of them, between = copies
--- that overlap a copy made for an earlier marker, tracks = sorted track
--- numbers of the existing items hit }.
function M.find_overlaps_multi(items, plans, existing)
  local EPS = 1e-6
  local res = { count = 0, moving = 0, between = 0, tracks = {} }
  local hit_existing, hit_track, placed = {}, {}, {}
  local function hits(s, e, ex) return s < ex.pos + ex.len - EPS and e > ex.pos + EPS end
  for _, plan in ipairs(plans or {}) do
    local mine = {}
    for i, it in ipairs(items or {}) do
      local mv = plan.moves[i]
      if mv then
        local s, e = mv.pos, mv.pos + (it.len or 0)
        local any, other = false, false
        for _, ex in ipairs((existing or {})[mv.track] or {}) do
          if hits(s, e, ex) then
            any = true
            if not hit_existing[ex] then
              hit_existing[ex] = true
              res.count = res.count + 1
            end
            hit_track[mv.track] = true
          end
        end
        for _, c in ipairs(placed[mv.track] or {}) do
          if hits(s, e, c) then other = true; break end
        end
        if any then res.moving = res.moving + 1 end
        if other then res.between = res.between + 1 end
        mine[#mine + 1] = { track = mv.track, pos = s, len = it.len or 0 }
      end
    end
    -- This marker's copies count for the next markers only (the items keep
    -- their own spacing, so they don't overlap each other).
    for _, c in ipairs(mine) do
      placed[c.track] = placed[c.track] or {}
      table.insert(placed[c.track], c)
    end
  end
  for t in pairs(hit_track) do res.tracks[#res.tracks + 1] = t end
  table.sort(res.tracks)
  return res
end

--- One plan (one marker): M.find_overlaps_multi with a single plan.
function M.find_overlaps(items, plan, existing)
  return M.find_overlaps_multi(items, { plan }, existing)
end

--- True when the check found anything to warn about.
function M.has_overlaps(ov)
  return ov ~= nil and ((ov.count or 0) > 0 or (ov.between or 0) > 0)
end

--- "Track 3 \"Gtr\", Track 5 and 2 more tracks". names: { [track] = name }.
function M.tracks_text(tracks, names, max)
  max = max or 3
  local parts = {}
  for i, t in ipairs(tracks) do
    if i > max then break end
    local name = trim((names or {})[t])
    parts[#parts + 1] = ("Track %d"):format(t) .. (name ~= "" and (" \"" .. name .. "\"") or "")
  end
  local extra = #tracks - #parts
  if extra > 0 then
    return table.concat(parts, ", ") .. " and " .. plural(extra, "more track")
  end
  if #parts <= 1 then return parts[1] or "" end
  return table.concat(parts, ", ", 1, #parts - 1) .. " and " .. parts[#parts]
end

--- The warning text: "2 of the 3 items you're moving would overlap 4 items
--- already on Track 2 and Track 5." With n_markers > 1 (a copy to several
--- markers) it counts copies, and adds a sentence when copies overlap each other.
function M.overlap_message(ov, total, mode, names, n_markers)
  n_markers = n_markers or 1
  if n_markers <= 1 then
    local verb = mode == "copy" and "copying" or "moving"
    local who
    if ov.moving >= total then
      who = total == 1 and "The item" or ("All " .. total .. " items")
    else
      who = ("%d of the %d items"):format(ov.moving, total)
    end
    return ("%s you're %s would overlap %s already on %s."):format(
      who, verb, plural(ov.count, "item"), M.tracks_text(ov.tracks, names))
  end
  local made = total * n_markers
  local parts = {}
  if ov.count > 0 then
    local who = ov.moving >= made and ("All " .. made .. " copies")
      or ("%d of the %d copies"):format(ov.moving, made)
    parts[#parts + 1] = ("%s would overlap %s already on %s."):format(
      who, plural(ov.count, "item"), M.tracks_text(ov.tracks, names))
  end
  if (ov.between or 0) > 0 then
    parts[#parts + 1] = ("%s would overlap the copies at another marker: some of the markers are closer together than the items are long."):format(
      copies_text(ov.between))
  end
  return table.concat(parts, " ")
end

--- The one-line warning at the bottom right: "Overlaps 2 items on Track 3"
--- (compact: "Overlaps 2 items"), and/or "copies overlap each other".
function M.overlap_short(ov, names, compact)
  local parts = {}
  if ov.count > 0 then
    parts[#parts + 1] = compact and ("Overlaps " .. plural(ov.count, "item"))
      or ("Overlaps %s on %s"):format(plural(ov.count, "item"), M.tracks_text(ov.tracks, names, 2))
  end
  if (ov.between or 0) > 0 then
    parts[#parts + 1] = (#parts > 0 and "copies" or "Copies") .. " overlap each other"
  end
  return table.concat(parts, "; ")
end

--- "4 Markers", "2 Regions", "3 Markers and 1 Region" (lowercase unless title).
function M.targets_text(ms, title)
  local nm, nr = 0, 0
  for _, m in ipairs(ms or {}) do
    if m.region then nr = nr + 1 else nm = nm + 1 end
  end
  local function w(n, word)
    local s = plural(n, word)
    return title and s or s:lower()
  end
  if nr == 0 then return w(nm, "Marker") end
  if nm == 0 then return w(nr, "Region") end
  return w(nm, "Marker") .. " and " .. w(nr, "Region")
end

--- A copy of an item chunk with fresh IDs: the item's and takes' GUIDs,
--- take FX IDs and pooled MIDI (so the copy isn't pooled with the original).
--- gen() -> "{...}".
M.ID_KEYS = { GUID = true, IGUID = true, FXID = true, POOLEDEVTS = true }
function M.fresh_guids(chunk, gen)
  return (chunk:gsub("([\r\n]%s*)(%u+) ({[%x%-]+})", function(pre, key, id)
    if M.ID_KEYS[key] then return pre .. key .. " " .. gen() end
    return pre .. key .. " " .. id
  end))
end

--- "Move 3 Items to Marker 4", "Copy 1 Item to Region 2", "Copy 3 Items to
--- 4 Markers". ms: nil, one marker, or a list of markers.
function M.action_label(mode, n, ms)
  local verb = mode == "copy" and "Copy" or "Move"
  local what = n == 1 and "1 Item" or (n .. " Items")
  if ms and ms[1] == nil and ms.number ~= nil then ms = { ms } end   -- one marker
  if not ms or #ms == 0 then return ("%s %s to Marker"):format(verb, what) end
  if #ms == 1 then return ("%s %s to %s"):format(verb, what, M.marker_ref(ms[1])) end
  return ("%s %s to %s"):format(verb, what, M.targets_text(ms, true))
end

--- Where it went, for the done message and the undo point: "Marker 4" /
--- "marker 4 \"Chorus\"" (undo) for one, "4 markers" for several.
function M.dest_text(ms, for_undo)
  if #ms == 1 then
    local m = ms[1]
    if not for_undo then return M.marker_ref(m) end
    local name = trim(m.name)
    return M.marker_ref(m):lower() .. (name ~= "" and (" \"" .. name .. "\"") or "")
  end
  return M.targets_text(ms)
end

if rawget(_G, "M3_ITEMS_TO_MARKER_CORE") then return M end

----------------------------------------------------------------------
-- 2. REAPER: read markers and items, move or copy
----------------------------------------------------------------------

--- True when this REAPER has ruler lanes (7.62+: GetRegionOrMarker & co).
function M.has_lanes()
  return reaper.GetNumRegionsOrMarkers ~= nil and reaper.GetRegionOrMarker ~= nil
end

--- The project's ruler lanes: { {index (0-based), name, hidden}, ... }, or {}
--- before REAPER 7.62.
function M.read_lanes(proj)
  local lanes = {}
  if not M.has_lanes() then return lanes end
  local n = math.floor(reaper.GetSetProjectInfo(proj, "RULER_LANE_COUNT", 0, false))
  for i = 0, n - 1 do
    local _, name = reaper.GetSetProjectInfo_String(proj, "RULER_LANE_NAME:" .. i, "", false)
    lanes[#lanes + 1] = { index = i, name = name,
      hidden = reaper.GetSetProjectInfo(proj, "RULER_LANE_HIDDEN:" .. i, 0, false) == 1 }
  end
  return lanes
end

--- All markers and regions of proj, in every ruler lane:
--- { {idx, region, pos, rgnend, name, number, color, lane, guid}, ... }.
--- Before REAPER 7.62 (no lanes) it falls back to EnumProjectMarkers3.
function M.read_markers(proj)
  if M.has_lanes() then
    local out = {}
    for i = 0, reaper.GetNumRegionsOrMarkers(proj) - 1 do
      local mk = reaper.GetRegionOrMarker(proj, i, "")
      if mk then
        local function v(k) return reaper.GetRegionOrMarkerInfo_Value(proj, mk, k) end
        local _, name = reaper.GetSetRegionOrMarkerInfo_String(proj, mk, "P_NAME", "", false)
        local _, guid = reaper.GetSetRegionOrMarkerInfo_String(proj, mk, "GUID", "", false)
        out[#out + 1] = {
          idx = i, region = v("B_ISREGION") == 1,
          pos = v("D_STARTPOS"), rgnend = v("D_ENDPOS"),
          name = name, number = math.floor(v("I_NUMBER")),
          color = math.floor(v("I_CUSTOMCOLOR")), lane = math.floor(v("I_LANENUMBER")),
          guid = guid,
        }
      end
    end
    return out
  end
  local out, i = {}, 0
  while true do
    local ok, isrgn, pos, rgnend, name, number, color = reaper.EnumProjectMarkers3(proj, i)
    if ok == 0 then break end
    out[#out + 1] = { idx = i, region = isrgn, pos = pos, rgnend = rgnend,
      name = name, number = number, color = color }
    i = i + 1
  end
  return out
end

--- The selected items: { {item=, pos=, len=, snap=, track=, locked=}, ... }.
function M.read_items(proj)
  local out = {}
  for i = 0, reaper.CountSelectedMediaItems(proj) - 1 do
    local item = reaper.GetSelectedMediaItem(proj, i)
    local tr = reaper.GetMediaItem_Track(item)
    out[#out + 1] = {
      item = item,
      pos = reaper.GetMediaItemInfo_Value(item, "D_POSITION"),
      len = reaper.GetMediaItemInfo_Value(item, "D_LENGTH"),
      snap = reaper.GetMediaItemInfo_Value(item, "D_SNAPOFFSET"),
      track = math.floor(reaper.GetMediaTrackInfo_Value(tr, "IP_TRACKNUMBER")),
      locked = (math.floor(reaper.GetMediaItemInfo_Value(item, "C_LOCK")) & 1) == 1,
    }
  end
  return out
end

--- 1-based index of the first selected track, or nil.
function M.first_selected_track(proj)
  local tr = reaper.GetSelectedTrack(proj, 0)
  if not tr then return nil end
  return math.floor(reaper.GetMediaTrackInfo_Value(tr, "IP_TRACKNUMBER"))
end

--- Every track's I_FOLDERDEPTH, for M.top_child.
function M.read_depths(proj)
  local depths = {}
  for i = 0, reaper.CountTracks(proj) - 1 do
    depths[i + 1] = math.floor(reaper.GetMediaTrackInfo_Value(reaper.GetTrack(proj, i), "I_FOLDERDEPTH"))
  end
  return depths
end

--- What M.find_overlaps_multi needs: the items that stay put on each
--- destination track of the plans (a move leaves its own items' old places
--- free), and those tracks' names. Returns existing, names.
function M.read_existing(proj, items, plans, mode)
  local moving = {}
  if mode ~= "copy" then
    for _, it in ipairs(items) do moving[it.item] = true end
  end
  local existing, names = {}, {}
  local dest = {}
  for _, plan in ipairs(plans) do
    for _, mv in ipairs(plan.moves) do dest[#dest + 1] = mv.track end
  end
  for _, t in ipairs(dest) do
    if not existing[t] then
      existing[t] = {}
      local tr = reaper.GetTrack(proj, t - 1)
      if tr then
        local _, name = reaper.GetSetMediaTrackInfo_String(tr, "P_NAME", "", false)
        names[t] = name
        for j = 0, reaper.CountTrackMediaItems(tr) - 1 do
          local item = reaper.GetTrackMediaItem(tr, j)
          if not moving[item] then
            local list = existing[t]
            list[#list + 1] = {
              pos = reaper.GetMediaItemInfo_Value(item, "D_POSITION"),
              len = reaper.GetMediaItemInfo_Value(item, "D_LENGTH"),
            }
          end
        end
      end
    end
  end
  return existing, names
end

local function max_group_id(proj)
  local g = 0
  for i = 0, reaper.CountMediaItems(proj) - 1 do
    local id = reaper.GetMediaItemInfo_Value(reaper.GetMediaItem(proj, i), "I_GROUPID")
    if id > g then g = id end
  end
  return math.floor(g)
end

--- Copies one item to track at pos. Returns the new item.
local function copy_item(item, track, pos)
  local _, chunk = reaper.GetItemStateChunk(item, "", false)
  chunk = M.fresh_guids(chunk, function() return reaper.genGuid("") end)
  local new = reaper.AddMediaItemToTrack(track)
  reaper.SetItemStateChunk(new, chunk, false)
  reaper.SetMediaItemInfo_Value(new, "D_POSITION", pos)
  return new
end

--- Moves or copies `items` (from M.read_items) by `targets` (from
--- M.plan_multi): a copy goes to every target, a move to the first one only.
--- Each target's copies get their own item groups. One undo point.
--- Returns the number of items, and the number of copies made.
function M.apply(proj, items, targets, mode, select_copies)
  reaper.Undo_BeginBlock2(proj)
  reaper.PreventUIRefresh(1)
  local copies, next_group = {}, nil
  local done = {}
  for _, t in ipairs(targets) do
    done[#done + 1] = t.marker
    local groups = {}
    for i, it in ipairs(items) do
      local mv = t.plan.moves[i]
      local track = reaper.GetTrack(proj, mv.track - 1)
      if mode == "copy" then
        local new = copy_item(it.item, track, mv.pos)
        local g = math.floor(reaper.GetMediaItemInfo_Value(it.item, "I_GROUPID"))
        if g > 0 then
          if not groups[g] then
            next_group = (next_group or max_group_id(proj)) + 1
            groups[g] = next_group
          end
          reaper.SetMediaItemInfo_Value(new, "I_GROUPID", groups[g])
        end
        copies[#copies + 1] = new
      else
        if reaper.GetMediaItem_Track(it.item) ~= track then
          reaper.MoveMediaItemToTrack(it.item, track)
        end
        reaper.SetMediaItemInfo_Value(it.item, "D_POSITION", mv.pos)
      end
    end
    if mode ~= "copy" then break end
  end
  if mode == "copy" then
    for _, it in ipairs(items) do
      reaper.SetMediaItemSelected(it.item, not select_copies)
    end
    for _, new in ipairs(copies) do reaper.SetMediaItemSelected(new, select_copies) end
  end
  reaper.PreventUIRefresh(-1)
  reaper.UpdateArrange()
  reaper.Undo_EndBlock2(proj, ("M3: %s %s to %s"):format(mode == "copy" and "Copy" or "Move",
    plural(#items, "item"), M.dest_text(done, true)), -1)
  return #items, #copies
end

--- The active project, its name (without .RPP) and its tab number.
function M.target_project()
  local proj = reaper.EnumProjects(-1)
  local name = reaper.GetProjectName(proj)
  name = name == "" and "Unsaved project" or (name:gsub("%.[Rr][Pp][Pp]$", ""))
  local i = 0
  while true do
    local p = reaper.EnumProjects(i)
    if not p then break end
    if p == proj then return proj, name, i + 1 end
    i = i + 1
  end
  return proj, name, nil
end

if rawget(_G, "M3_ITEMS_TO_MARKER_NO_WINDOW") then return M end

----------------------------------------------------------------------
-- 3. Window (ReaImGui + the shared M3 look, _Lib/M3_UI.lua)
----------------------------------------------------------------------
-- The ImGui context keeps its old name so the saved window size and position carry over.
local SCRIPT_TITLE = "M3 Items to Marker"
local SCRIPT_NAME = "Move or Copy Items to Markers"

if not reaper.ImGui_GetBuiltinPath then
  reaper.ShowMessageBox("M3 " .. SCRIPT_NAME .. " needs the ReaImGui extension (0.10 or newer).\n\n"
    .. "Install it with ReaPack:\n  Extensions > ReaPack > Browse packages > search 'ReaImGui'",
    "Missing ReaImGui", 0)
  return
end
package.path = reaper.ImGui_GetBuiltinPath() .. "/?.lua"
local ImGui = require "imgui" "0.10"

-- Load the suite library from its module layout, flat installs, or development.
local SCRIPT_DIR = debug.getinfo(1, "S").source:match("@(.+[/\\])")
package.path = SCRIPT_DIR .. "../_Lib/?.lua;" .. SCRIPT_DIR .. "_Lib/?.lua;" .. SCRIPT_DIR .. "../M3 Scripts/_Lib/?.lua;" .. package.path
local UI = require "M3_UI"
local T = UI.tokens

local EXT_SECTION = "M3_ItemsToMarker"
local MODAL_ID = "###m3_items_to_marker_modal"
local function ext_get(key, default)
  local v = reaper.GetExtState(EXT_SECTION, key)
  return v ~= "" and v or default
end

local ctx = ImGui.CreateContext(SCRIPT_TITLE)
UI.attach(ctx, ImGui)
local update_monitor = UI.update_monitor(debug.getinfo(1, "S").source:sub(2))

local st = {
  mode = ext_get("mode", "move"),           -- "move" | "copy"
  align = ext_get("align", "start"),        -- "start" | "snap"
  tracks = ext_get("tracks", "same"),       -- "same" | "selected"
  regions = ext_get("regions", "0") == "1",
  top_child = ext_get("top_child", "0") == "1",   -- top-most child of the selected track's folder
  select_copies = ext_get("select_copies", "1") == "1",
  picked = ext_get("picked", ""),           -- M.marker_key of the marker Move uses
  picks = M.picks_from_string(ext_get("picks", "")),   -- Copy: every picked marker
  lane = tonumber(ext_get("lane", "")),     -- ruler lane index to list, nil = all
}
if st.picked ~= "" then st.picks[st.picked] = true end   -- settings from v1.0

local IS_MAC = (reaper.GetOS() or ""):find("OSX") ~= nil or (reaper.GetOS() or ""):find("mac") ~= nil
local MULTI_HINT = (IS_MAC and "Cmd" or "Ctrl") .. "-click to add markers, Shift-click for a range"

local ui = {
  query = "",
  proj = nil, change = -1,   -- cache key for the marker list
  markers = {},
  lanes = {},                -- M.read_lanes
  run = false,               -- apply at the start of the next frame
  toast = nil, toast_kind = "ok", toast_until = 0,
  focus_search = true,
  popup = nil, popup_pending = false,
  confirmed = false,         -- the next run was OK'd in the overlap warning
  ov_key = nil, ov = nil,    -- cached overlap check
  anchor = st.picked ~= "" and st.picked or nil,   -- where a Shift-click range starts
  rest_h = {},               -- [mode] = height of everything but the list (last frame)
}
local MIN_LIST_H = 96        -- about 3 rows

local function save()
  reaper.SetExtState(EXT_SECTION, "mode", st.mode, true)
  reaper.SetExtState(EXT_SECTION, "align", st.align, true)
  reaper.SetExtState(EXT_SECTION, "tracks", st.tracks, true)
  reaper.SetExtState(EXT_SECTION, "regions", st.regions and "1" or "0", true)
  reaper.SetExtState(EXT_SECTION, "top_child", st.top_child and "1" or "0", true)
  reaper.SetExtState(EXT_SECTION, "select_copies", st.select_copies and "1" or "0", true)
  reaper.SetExtState(EXT_SECTION, "picked", st.picked, true)
  reaper.SetExtState(EXT_SECTION, "picks", M.picks_to_string(st.picks), true)
  reaper.SetExtState(EXT_SECTION, "lane", st.lane and tostring(st.lane) or "", true)
end

local function toast(text, kind)
  ui.toast, ui.toast_kind, ui.toast_until = text, kind or "ok", reaper.time_precise() + 2.5
end

local function index_of(list, v)
  for i, x in ipairs(list) do if x == v then return i end end
  return 1
end

local function refresh_markers(proj)
  local change = reaper.GetProjectStateChangeCount(proj)
  if proj ~= ui.proj or change ~= ui.change then
    ui.proj, ui.change = proj, change
    ui.lanes = M.read_lanes(proj)
    ui.markers = M.attach_lanes(M.read_markers(proj), ui.lanes)
    if st.lane and st.lane >= #ui.lanes then st.lane = nil end   -- lane was deleted
  end
end

local function time_str(proj, pos)
  if reaper.format_timestr_pos then
    return reaper.format_timestr_pos(pos, "", -1)
  end
  return M.format_time(pos)
end

local function marker_rgba(native)
  if not native or native == 0 then return nil end
  local r, g, b = reaper.ColorFromNative(native & 0xFFFFFF)
  return UI.rgba(r, g, b, 255)
end

--- Everything the footer and the action need for this frame: items, the
--- destination markers (Move: the one picked marker; Copy: every picked
--- marker, in position order), their targets (M.plan_multi), problem, totals.
--- Picked markers stay picked while the search hides them.
local function current(proj)
  local items = M.read_items(proj)
  local all = M.filter_markers(ui.markers, "", st.regions, st.lane)
  local ms
  if st.mode == "copy" then
    ms = M.picked_markers(all, st.picks)
  else
    local i = M.find_key(all, st.picked)
    ms = i and { all[i] } or {}
  end
  local tracks, sel_track, sel_problem = st.tracks, M.first_selected_track(proj), nil
  if st.top_child then
    tracks = "selected"
    sel_track, sel_problem = M.top_child(M.read_depths(proj), sel_track)
  end
  local targets, problem, totals = M.plan_multi(items, ms, {
    align = st.align, tracks = tracks, mode = st.mode,
    sel_track = sel_track, sel_problem = sel_problem,
    track_count = reaper.CountTracks(proj),
  })
  return items, ms, targets, problem, totals
end

local function show_popup(p) ui.popup, ui.popup_pending = p, true end

--- The items already on the destination tracks that this move or copy would
--- overlap, and copies that would overlap each other (M.find_overlaps_multi
--- + track names), or nil when it can't run anyway. Cached until the
--- project, the markers or an option changes.
local function overlaps(proj, items, targets, problem)
  if problem or #targets == 0 then return nil end
  local dest, plans = {}, {}
  for _, t in ipairs(targets) do
    dest[#dest + 1] = M.marker_key(t.marker) .. ("@%.9f"):format(t.plan.delta)
    plans[#plans + 1] = t.plan
  end
  local key = table.concat({ tostring(proj), reaper.GetProjectStateChangeCount(proj),
    st.mode, targets[1].plan.track_shift, #items, table.concat(dest, ",") }, "|")
  if key ~= ui.ov_key then
    local existing, names = M.read_existing(proj, items, plans, st.mode)
    ui.ov = M.find_overlaps_multi(items, plans, existing)
    ui.ov.names = names
    ui.ov_key = key
  end
  return ui.ov
end

local function do_apply(confirmed)
  local proj = reaper.EnumProjects(-1)
  refresh_markers(proj)
  local items, ms, targets, problem = current(proj)
  if problem or #targets == 0 then
    toast(problem or "Pick a marker", "warn")
    return
  end
  local ov = overlaps(proj, items, targets, problem)
  if ov and M.has_overlaps(ov) and not confirmed then
    local verb = st.mode == "copy" and "Copy" or "Move"
    show_popup({
      title = "Items Would Overlap",
      message = M.overlap_message(ov, #items, st.mode, ov.names, #targets)
        .. "\n\nItems usually shouldn't overlap. " .. verb .. " them anyway?",
      confirm = verb .. " Anyway",
    })
    return
  end
  local n, made = M.apply(proj, items, targets, st.mode, st.select_copies)
  local msg = ("%s %s to %s"):format(st.mode == "copy" and "Copied" or "Moved",
    plural(n, "item"), M.dest_text(ms))
  if #ms > 1 then msg = msg .. " (" .. copies_text(made) .. ")" end
  toast(msg, "ok")
end

-- Drawing -------------------------------------------------------------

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
  ImGui.PushTextWrapPos(ctx, ImGui.GetCursorPosX(ctx) + 420)
  ImGui.Text(ctx, p.message)
  ImGui.PopTextWrapPos(ctx)
  ImGui.Dummy(ctx, 0, 8)
  local close = false
  if UI.button(ctx, p.confirm, nil, 30, "primary") then
    close = true
    ui.run, ui.confirmed = true, true
  end
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Cancel", 90, 30, "ghost") then close = true end
  if not close and ImGui.IsKeyPressed(ctx, ImGui.Key_Escape, false) then close = true end
  if close then
    ImGui.CloseCurrentPopup(ctx)
    ui.popup = nil
  end
  ImGui.EndPopup(ctx)
end

local function draw_options()
  local col = 72
  UI.section(ctx, "Action")
  local r = UI.segmented(ctx, "mode", { "Move", "Copy" }, st.mode == "copy" and 2 or 1, 180, {
    "Move the selected items to one marker.",
    "Copy the selected items to one or more markers. The originals stay where they are." })
  if r then st.mode = r == 2 and "copy" or "move"; save() end
  if st.mode == "copy" then
    ImGui.SameLine(ctx, nil, 16)
    local ch, v = UI.checkbox(ctx, "Select the copies", st.select_copies)
    UI.tip(ctx, "After copying, select the copies instead of the originals, so you can copy again from them.")
    if ch then st.select_copies = v; save() end
  end

  UI.section(ctx, "Options")
  UI.label(ctx, "Align", col)
  r = UI.segmented(ctx, "align", { "Item start", "Snap offset" }, index_of(M.ALIGN, st.align), 240, {
    "The earliest item's start lands on the marker.",
    "The earliest item's snap offset lands on the marker." })
  if r then st.align = M.ALIGN[r]; save() end
  UI.label(ctx, "Tracks", col)
  -- The checkbox below picks the track itself, so Same/Selected is greyed out.
  if st.top_child then ImGui.BeginDisabled(ctx) end
  r = UI.segmented(ctx, "tracks", { "Same tracks", "Selected track" }, index_of(M.TRACKS, st.tracks), 240, {
    "Each item stays on its own track.",
    "The top item goes to the first selected track; the others keep their distance below it." })
  if st.top_child then ImGui.EndDisabled(ctx) end
  if r and not st.top_child then st.tracks = M.TRACKS[r]; save() end
  UI.label(ctx, "", col)
  local ch, v = UI.checkbox(ctx, "Top of folder", st.top_child)
  UI.tip(ctx, "Put the top item on the first track in the selected track's folder.\n"
    .. "If the selected track is a folder, its own first track. The other items keep their spacing.")
  if ch then st.top_child = v; save() end
end

local function draw_marker_list(proj, shown, shown_keys, list_h)
  local total_m, total_r = 0, 0
  for _, m in ipairs(ui.markers) do
    if st.lane == nil or m.lane == st.lane then
      if m.region then total_r = total_r + 1 else total_m = total_m + 1 end
    end
  end
  local multi_lane = #ui.lanes > 1
  local right = plural(total_m, "marker")
  if st.regions then right = right .. " · " .. plural(total_r, "region") end
  UI.section(ctx, "Destination", right)

  -- Search, ruler lane (when there's more than one) and regions on one line.
  local avail = ImGui.GetContentRegionAvail(ctx)
  local cb_w = UI.text_size(ctx, "Regions", "regular", UI.size.font) + ImGui.GetFrameHeight(ctx) + 14
  local lane_w = multi_lane and 150 or 0
  if ui.focus_search then ImGui.SetKeyboardFocusHere(ctx); ui.focus_search = false end
  ImGui.SetNextItemWidth(ctx, avail - cb_w - (multi_lane and (lane_w + 8) or 0))
  local ch, q = ImGui.InputTextWithHint(ctx, "##search", "Search by name, number or lane", ui.query)
  if ch then ui.query = q end
  if multi_lane then
    ImGui.SameLine(ctx, nil, 8)
    ImGui.SetNextItemWidth(ctx, lane_w)
    local shown_lane = st.lane and M.lane_label(ui.lanes[st.lane + 1]) or "All lanes"
    if ImGui.BeginCombo(ctx, "##lane", shown_lane, ImGui.ComboFlags_HeightLarge) then
      if ImGui.Selectable(ctx, "All lanes", st.lane == nil) then st.lane = nil; save() end
      for _, l in ipairs(ui.lanes) do
        ImGui.PushID(ctx, tostring(l.index))
        local label = M.lane_label(l) .. (l.hidden and "  (hidden)" or "")
        if ImGui.Selectable(ctx, label, st.lane == l.index) then st.lane = l.index; save() end
        ImGui.PopID(ctx)
      end
      ImGui.EndCombo(ctx)
    end
  end
  ImGui.SameLine(ctx, nil, 10)
  local chr, v = UI.checkbox(ctx, "Regions", st.regions)
  UI.tip(ctx, "List regions too, not just markers.")
  if chr then st.regions = v; save() end

  ImGui.Dummy(ctx, 0, 2)
  if UI.begin_panel(ctx, "##markers", 0, list_h, { padding = false }) then
    if #ui.markers == 0 then
      UI.empty_state(ctx, "No markers in this project",
        "Add a marker (M) where the items should go, and it shows up here.")
    elseif #shown == 0 and ui.query == "" and st.lane and total_m + total_r == 0 then
      UI.empty_state(ctx, "This lane is empty",
        "No markers or regions in " .. M.lane_label(ui.lanes[st.lane + 1])
        .. ". Pick another lane, or All lanes.", { icon = "info" })
    elseif #shown == 0 then
      UI.empty_state(ctx, "Nothing matches",
        ui.query ~= "" and ("No marker names or numbers match \"" .. ui.query .. "\".")
        or "This project only has regions. Turn on Regions to list them.",
        { icon = "info" })
    else
      local prefix_w = UI.text_size(ctx, "#000", "regular", UI.size.font)
      local copy = st.mode == "copy"
      UI.virtual_list(ctx, #shown, UI.size.row_h, function(i)
        local m = shown[i]
        local key = M.marker_key(m)
        local clicked, hovered = UI.list_row(ctx, "##m" .. key, {
          prefix = (m.region and "R" or "#") .. m.number, prefix_w = prefix_w,
          text = M.marker_label(m),
          text_col = trim(m.name) == "" and T.text_faint or nil,
          swatches = { marker_rgba(m.color) }, swatch_count = 1,
          right = time_str(proj, m.pos),
          tag = multi_lane and m.lane_name or (m.region and "Region" or nil),
          selected = copy and st.picks[key] == true or (not copy and key == st.picked),
        })
        local mods = ImGui.GetKeyMods(ctx)
        local plain = mods & (ImGui.Mod_Shift | ImGui.Mod_Ctrl | ImGui.Mod_Super) == 0
        if clicked then
          local how
          if copy and mods & ImGui.Mod_Shift ~= 0 then how = "range"
          elseif copy and mods & (ImGui.Mod_Ctrl | ImGui.Mod_Super) ~= 0 then how = "toggle" end
          st.picks, ui.anchor, st.picked = M.click_pick(st.picks, ui.anchor, st.picked,
            shown_keys, key, how)
          save()
        end
        if plain and hovered and ImGui.IsMouseDoubleClicked(ctx, ImGui.MouseButton_Left) then
          st.picks, ui.anchor, st.picked = { [key] = true }, key, key
          save()
          ui.run = true
        end
      end)
    end
    UI.end_panel(ctx)
  end
end

--- Copy mode, under the list: how to pick several (or how many are picked)
--- on the left, "Pick all shown" and "Clear" on the right.
local function draw_pick_line(shown_keys, ms)
  ImGui.Dummy(ctx, 0, 1)
  local x0 = ImGui.GetCursorPosX(ctx)
  local avail = ImGui.GetContentRegionAvail(ctx)
  UI.push_font(ctx, "regular", UI.size.small)
  if #ms > 1 then
    ImGui.TextColored(ctx, T.text_dim, M.targets_text(ms) .. " picked")
  else
    ImGui.TextColored(ctx, T.text_faint, MULTI_HINT)
  end
  UI.pop_font(ctx)
  local links = {}
  for _, k in ipairs(shown_keys) do
    if not st.picks[k] then links[#links + 1] = "Pick all shown"; break end
  end
  if #ms > 1 then links[#links + 1] = "Clear" end
  if #links == 0 then return end
  local gap, w = 14, 0
  for i, l in ipairs(links) do
    w = w + UI.text_size(ctx, l, "regular", UI.size.small + 1) + (i > 1 and gap or 0)
  end
  ImGui.SameLine(ctx)
  ImGui.SetCursorPosX(ctx, math.max(ImGui.GetCursorPosX(ctx) + gap, x0 + avail - w))
  for i, l in ipairs(links) do
    if i > 1 then ImGui.SameLine(ctx, nil, gap) end
    if UI.footer_link(ctx, l) then
      if l == "Clear" then
        st.picks, st.picked, ui.anchor = {}, "", nil
      else
        st.picks = M.pick_all(st.picks, shown_keys)
        if st.picked == "" then st.picked = M.first_pick(st.picks, shown_keys) end
      end
      save()
    end
  end
end

--- One status line under the button: the done message on the left, the
--- overlap warning on the right (shortened when both don't fit).
local function draw_status(ov)
  local left = (ui.toast and reaper.time_precise() < ui.toast_until) and ui.toast or nil
  local right, right_short
  if ov and M.has_overlaps(ov) then
    right = M.overlap_short(ov, ov.names)
    right_short = M.overlap_short(ov, ov.names, true)
  end
  local x0 = ImGui.GetCursorPosX(ctx)
  local avail = ImGui.GetContentRegionAvail(ctx)
  local gap = 16
  local lw = left and ImGui.CalcTextSize(ctx, left) or 0
  if right and lw + ImGui.CalcTextSize(ctx, right) + gap > avail then right = right_short end
  if left then
    UI.text_status(ctx, left, ui.toast_kind)
  else
    ImGui.Dummy(ctx, 1, ImGui.GetTextLineHeight(ctx))
  end
  if right then
    ImGui.SameLine(ctx)
    ImGui.SetCursorPosX(ctx, math.max(ImGui.GetCursorPosX(ctx) + (left and gap or 0),
      x0 + avail - ImGui.CalcTextSize(ctx, right)))
    UI.text_status(ctx, right, "warn")
  end
end

local function draw_footer(proj, items, ms, targets, problem, totals)
  ImGui.Dummy(ctx, 0, 6)
  local label = M.action_label(st.mode, #items, ms)
  local summary
  if problem then
    summary = problem
  elseif #targets > 1 then
    summary = UI.summary_line({
      plural(#items, "item"),
      M.targets_text(ms),
      copies_text(totals.copies),
      plural(totals.track_count, "track"),
      targets[1].plan.track_shift ~= 0 and (("%+d track%s"):format(targets[1].plan.track_shift,
        math.abs(targets[1].plan.track_shift) == 1 and "" or "s")) or nil,
    })
  else
    local m, plan = ms[1], targets[1].plan
    summary = UI.summary_line({
      plural(#items, "item"),
      plural(plan.track_count, "track"),
      M.format_delta(plan.delta),
      plan.track_shift ~= 0 and (("%+d track%s"):format(plan.track_shift,
        math.abs(plan.track_shift) == 1 and "" or "s")) or nil,
      time_str(proj, m.pos) .. "  " .. M.marker_label(m),
    })
  end
  if UI.primary_action(ctx, label, problem == nil, summary) then ui.run = true end
  draw_status(overlaps(proj, items, targets, problem))
end

local function loop()
  if ui.run then
    local confirmed = ui.confirmed
    ui.run, ui.confirmed = false, false
    do_apply(confirmed)
  end
  local proj, name, tab = M.target_project()
  refresh_markers(proj)
  local shown = M.filter_markers(ui.markers, ui.query, st.regions, st.lane)
  local shown_keys = {}
  for i, m in ipairs(shown) do shown_keys[i] = M.marker_key(m) end
  local items, ms, targets, problem, totals = current(proj)

  UI.push_theme(ctx)
  local visible, open = UI.begin_window(ctx, {
    update_monitor = update_monitor,
    title = SCRIPT_NAME, id = SCRIPT_TITLE, tips = true,
    context = tab and ("%s (tab %d)"):format(name, tab) or name,
    w = 520, h = 640, min_w = 440, min_h = 520, fixed = true,
  })
  if visible then
    draw_options()
    -- Only the marker list scrolls: it gets whatever height the rest of the
    -- window leaves, measured on the previous frame (the search row above
    -- it, and the pick line and footer below it).
    local _, avail_h = ImGui.GetContentRegionAvail(ctx)
    local list_h = math.max(MIN_LIST_H, math.floor(avail_h - (ui.rest_h[st.mode] or 230)))
    local y0 = ImGui.GetCursorPosY(ctx)
    draw_marker_list(proj, shown, shown_keys, list_h)
    if st.mode == "copy" then draw_pick_line(shown_keys, ms) end
    draw_footer(proj, items, ms, targets, problem, totals)
    local _, spacing_y = ImGui.GetStyleVar(ctx, ImGui.StyleVar_ItemSpacing)
    ui.rest_h[st.mode] = math.ceil(ImGui.GetCursorPosY(ctx) - spacing_y - y0 - list_h)
    draw_popup()
    UI.end_window(ctx)
  end
  UI.pop_theme(ctx)
  if open then reaper.defer(loop) end
end

reaper.atexit(save)
reaper.defer(loop)
