--[[
  M3_Track Hierarchy.lua: shared core for the track folder actions in M3 Organize.

  local H = dofile(lib .. "M3_Track Hierarchy.lua")
  H.run("add_child")  -- Add Child Track to Selected Track
  H.run("add_child", { parent_color = true }) -- ... with Parent Color
  H.run("outdent")    -- Move Selected Tracks Up a Folder Level - Below Parent
  H.run("outdent_above") -- Move Selected Tracks Up a Folder Level - Above Parent
  H.run("indent")     -- Move Selected Tracks Down a Folder Level

  The track list is handled as levels (how deep each track is nested: 0 = top),
  not REAPER's I_FOLDERDEPTH values (the change in level to the next track).
  Every operation edits levels (and, for outdent, the order), then each track's
  I_FOLDERDEPTH is written from the levels: depth[i] = level[i+1] - level[i],
  and the last track closes everything (-level).

  Rules:
  - add_child: a new track goes in as the LAST child of the selected track. A
    track that isn't a folder becomes one, with the new track as its only child.
    The new tracks end up selected. With parent_color, the new track takes the
    parent's color (a parent with no color of its own leaves REAPER's default).
  - indent: the track (with its children) becomes the last child of the nearest
    track above it at the same level, which becomes a folder if it wasn't. No
    track moves. The first track in a folder, or in the project, stays put.
  - outdent_above: the track (with its children) leaves its folder and lands
    right above that folder's track, at the folder's level. With several
    tracks selected they keep their order.
  - outdent: the track (with its children) leaves its folder and lands right
    after that folder, at the folder's level. If it was already the last child it
    doesn't move. Top-level tracks stay put.
  - With several tracks selected, a selected track inside another selected
    track's folder moves with it and isn't handled on its own.

  Everything above run() makes no reaper.* calls (tests: _Tests/M3_Track Hierarchy Tests.lua).
]]

local M = {}

-- Levels are 1-indexed arrays of whole numbers.
function M.levels_from_depths(depths)
  local levels, level = {}, 0
  for i, d in ipairs(depths) do
    levels[i] = level
    level = level + d
    if level < 0 then level = 0 end
  end
  return levels
end

function M.depths_from_levels(levels)
  local depths, n = {}, #levels
  for i = 1, n do
    local next_level = levels[i + 1] or 0
    depths[i] = next_level - levels[i]
  end
  return depths
end

-- Repairs levels so no track is more than one level below the track above it
-- (the first track is always level 0). Only matters for odd input.
function M.normalize(levels)
  local out, prev = {}, -1
  for i, l in ipairs(levels) do
    if l < 0 then l = 0 end
    if l > prev + 1 then l = prev + 1 end
    out[i] = l
    prev = l
  end
  return out
end

-- Last index of track i's folder contents (i itself when it has no children).
function M.subtree_end(levels, i)
  local j = i
  while levels[j + 1] and levels[j + 1] > levels[i] do j = j + 1 end
  return j
end

function M.parent_of(levels, i)
  for j = i - 1, 1, -1 do
    if levels[j] < levels[i] then return j end
  end
  return nil
end

-- The nearest track above i at the same level, inside the same folder.
function M.prev_sibling(levels, i)
  for j = i - 1, 1, -1 do
    if levels[j] == levels[i] then return j end
    if levels[j] < levels[i] then return nil end
  end
  return nil
end

-- The selected indexes (sorted) that aren't inside another selected track's folder.
function M.top_selected(levels, selected)
  local sorted = {}
  for _, i in ipairs(selected) do sorted[#sorted + 1] = i end
  table.sort(sorted)
  local out, covered_to = {}, 0
  for _, i in ipairs(sorted) do
    if i > covered_to then
      out[#out + 1] = i
      covered_to = M.subtree_end(levels, i)
    end
  end
  return out
end

local function copy(t) local c = {} for i, v in ipairs(t) do c[i] = v end return c end

-- Add child: returns the index the new track takes and the new levels (with it in).
function M.plan_add_child(levels, i)
  local at = M.subtree_end(levels, i) + 1
  local out = copy(levels)
  table.insert(out, at, levels[i] + 1)
  return at, out
end

-- Indent: new levels, or nil when there's no track above at the same level.
function M.plan_indent(levels, i)
  if not M.prev_sibling(levels, i) then return nil end
  local out = copy(levels)
  for j = i, M.subtree_end(levels, i) do out[j] = out[j] + 1 end
  return out
end

-- Outdent: returns { order = old indexes in their new order, levels = new levels,
-- from = i, to = index the block starts at afterwards, moved = bool,
-- before = 0-based index to pass to ReorderSelectedTracks }, or nil at the top
-- level. above = true puts the block right above its parent track; otherwise
-- it goes right after the parent's folder.
function M.plan_outdent(levels, i, above)
  local parent = M.parent_of(levels, i)
  if not parent then return nil end
  local last = M.subtree_end(levels, i)
  local parent_last = M.subtree_end(levels, parent)
  local order, to, before, moved = {}, nil, nil, true
  if above then
    for j = 1, parent - 1 do order[#order + 1] = j end
    to = #order + 1
    for j = i, last do order[#order + 1] = j end
    for j = parent, i - 1 do order[#order + 1] = j end
    for j = last + 1, #levels do order[#order + 1] = j end
    before = parent - 1           -- the parent track's 0-based index
  else
    for j = 1, i - 1 do order[#order + 1] = j end
    for j = last + 1, parent_last do order[#order + 1] = j end
    to = #order + 1
    for j = i, last do order[#order + 1] = j end
    for j = parent_last + 1, #levels do order[#order + 1] = j end
    before = parent_last          -- the track after the parent's folder, 0-based
    moved = last ~= parent_last
  end
  local out = {}
  for k, j in ipairs(order) do
    out[k] = levels[j] - ((j >= i and j <= last) and 1 or 0)
  end
  return { order = order, levels = out, from = i, to = to, moved = moved, before = before }
end

-- Applies a whole run to a plain model, for tests and for planning in REAPER.
-- tracks: array of ids; levels: matching levels; selected: indexes.
-- Returns new ids, new levels, the ids selected afterwards (indent and outdent
-- keep the selection; add_child selects the new tracks), and how many tracks
-- changed (0 = nothing to do). New tracks from add_child get ids "new1", "new2", ...
function M.simulate(op, ids, levels, selected)
  ids, levels = copy(ids), M.normalize(levels)
  local tops = M.top_selected(levels, selected)
  local sel_ids, all_sel = {}, {}
  for _, i in ipairs(tops) do sel_ids[#sel_ids + 1] = ids[i] end
  local sorted = copy(selected)
  table.sort(sorted)
  for _, i in ipairs(sorted) do all_sel[#all_sel + 1] = ids[i] end
  local function index_of(id)
    for k, v in ipairs(ids) do if v == id then return k end end
  end
  local done, select_after = 0, {}
  if op == "add_child" then
    for n, id in ipairs(sel_ids) do
      local at, new_levels = M.plan_add_child(levels, index_of(id))
      levels = new_levels
      table.insert(ids, at, "new" .. n)
      select_after[#select_after + 1] = "new" .. n
      done = done + 1
    end
  elseif op == "indent" then
    for _, id in ipairs(sel_ids) do
      local new_levels = M.plan_indent(levels, index_of(id))
      if new_levels then levels = new_levels; done = done + 1 end
    end
    select_after = all_sel
  elseif op == "outdent" or op == "outdent_above" then
    -- Below: bottom to top; above: top to bottom. Either way they keep their order.
    local above = op == "outdent_above"
    for n = 1, #sel_ids do
      local k = above and n or (#sel_ids + 1 - n)
      local plan = M.plan_outdent(levels, index_of(sel_ids[k]), above)
      if plan then
        local new_ids = {}
        for p, j in ipairs(plan.order) do new_ids[p] = ids[j] end
        ids, levels = new_ids, plan.levels
        done = done + 1
      end
    end
    select_after = all_sel
  else
    error("unknown operation: " .. tostring(op))
  end
  return ids, levels, select_after, done
end

if rawget(_G, "M3_TRACK_HIERARCHY_CORE") or not reaper then return M end

-- REAPER part -----------------------------------------------------------------

local UNDO = {
  add_child = "M3: Add child track",
  indent = "M3: Move tracks down a folder level",
  outdent = "M3: Move tracks up a folder level (below parent)",
  outdent_above = "M3: Move tracks up a folder level (above parent)",
}

local function read_levels()
  local depths, tracks = {}, {}
  for i = 1, reaper.CountTracks(0) do
    local t = reaper.GetTrack(0, i - 1)
    tracks[i] = t
    depths[i] = math.floor(reaper.GetMediaTrackInfo_Value(t, "I_FOLDERDEPTH"))
  end
  return tracks, M.normalize(M.levels_from_depths(depths))
end

local function index_of(track)
  return math.floor(reaper.GetMediaTrackInfo_Value(track, "IP_TRACKNUMBER"))
end

-- Writes I_FOLDERDEPTH from levels for the tracks as they are now ordered.
local function write_levels(levels)
  local depths = M.depths_from_levels(levels)
  for i = 1, #depths do
    local t = reaper.GetTrack(0, i - 1)
    if math.floor(reaper.GetMediaTrackInfo_Value(t, "I_FOLDERDEPTH")) ~= depths[i] then
      reaper.SetMediaTrackInfo_Value(t, "I_FOLDERDEPTH", depths[i])
    end
  end
end

local function select_only(list)
  for i = 0, reaper.CountTracks(0) - 1 do reaper.SetTrackSelected(reaper.GetTrack(0, i), false) end
  for _, t in ipairs(list) do reaper.SetTrackSelected(t, true) end
end

function M.run(op, opts)
  opts = opts or {}
  if not UNDO[op] then error("unknown operation: " .. tostring(op)) end
  local tracks, levels = read_levels()
  local selected = {}
  for s = 0, reaper.CountSelectedTracks(0) - 1 do
    selected[#selected + 1] = index_of(reaper.GetSelectedTrack(0, s))
  end
  if #selected == 0 then return end
  local tops = M.top_selected(levels, selected)
  local chosen = {}
  for k, i in ipairs(tops) do chosen[k] = tracks[i] end

  -- Find out first whether anything will change, so a no-op leaves no undo point.
  local _, _, _, count = M.simulate(op, (function()
    local ids = {} for i = 1, #tracks do ids[i] = i end return ids end)(), levels, selected)
  if count == 0 then return end

  reaper.Undo_BeginBlock()
  reaper.PreventUIRefresh(1)
  if op == "add_child" then
    local added = {}
    for _, t in ipairs(chosen) do
      local _, cur = read_levels()
      local at, new_levels = M.plan_add_child(cur, index_of(t))
      reaper.InsertTrackInProject(0, at - 1, 1)
      local new_track = reaper.GetTrack(0, at - 1)
      added[#added + 1] = new_track
      if opts.parent_color then
        local color = reaper.GetMediaTrackInfo_Value(t, "I_CUSTOMCOLOR")
        if color ~= 0 then reaper.SetMediaTrackInfo_Value(new_track, "I_CUSTOMCOLOR", color) end
      end
      write_levels(new_levels)
    end
    select_only(added)
  elseif op == "indent" then
    for _, t in ipairs(chosen) do
      local _, cur = read_levels()
      local new_levels = M.plan_indent(cur, index_of(t))
      if new_levels then write_levels(new_levels) end
    end
  else
    local user_sel = {}
    for s = 0, reaper.CountSelectedTracks(0) - 1 do user_sel[#user_sel + 1] = reaper.GetSelectedTrack(0, s) end
    local above = op == "outdent_above"
    for n = 1, #chosen do
      local k = above and n or (#chosen + 1 - n)
      local _, cur = read_levels()
      local plan = M.plan_outdent(cur, index_of(chosen[k]), above)
      if plan then
        if plan.moved then
          -- Moving a folder track brings its children along.
          select_only({ chosen[k] })
          reaper.ReorderSelectedTracks(plan.before, 0)
        end
        write_levels(plan.levels)
      end
    end
    select_only(user_sel)
  end
  reaper.PreventUIRefresh(-1)
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateArrange()
  reaper.Undo_EndBlock(UNDO[op], 1) -- 1 = track configurations
end

return M
