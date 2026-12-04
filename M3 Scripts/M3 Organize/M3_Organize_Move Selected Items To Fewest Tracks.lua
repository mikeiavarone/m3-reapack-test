--[[
  M3_Organize_Move Selected Items To Fewest Tracks.lua  (v3)

  Packs the selected items onto as few tracks as possible, with no overlaps.
  - Items keep their exact timeline positions; they only move between tracks,
    so their left-to-right order never changes.
  - Items keep their top-to-bottom order: if two items overlap in time, the
    one that was higher stays higher. Items that don't overlap anything above
    them move up into free space. (v2 restacked overlapping items by start
    time, like the "Sort By Starting Position" scripts.)
  - Packing starts at the topmost track that holds a selected item and fills
    downward, so the items end up on a tight block of tracks.
  - It never drops an item on top of an unselected item.
  - If the tracks in the selection's range run out (selected items that
    overlap each other need more lanes than exist), it inserts new tracks
    just below that range instead of leaving overlaps.
  - Locked items stay where they are, and the others pack around them.
  - Tracks hidden in the arrange view are skipped as destinations.
  - If no items are selected, it uses every item on the selected tracks.

  v1 (in _Archive/) left items that didn't fit where they were, which could
  leave them overlapping. v2 is in _Archive/ too.

  Tests: "_Tests/M3_Organize_Move Selected Items To Fewest Tracks Tests.lua". Run them
  after any change to this file. With the global M3_PACK_FEWEST_TRACKS_CORE
  set, the file returns its core (no reaper.* calls) and does nothing else.
]]

----------------------------------------------------------------------
-- 1. Core (pure Lua, no reaper.* calls)
----------------------------------------------------------------------

local M = {}

M.EPS = 0.0001 -- items that only touch edge to edge don't count as overlapping

function M.overlaps(s1, e1, s2, e2)
  return s1 < e2 - M.EPS and s2 < e1 - M.EPS
end

local function fits(lane, s, e)
  for _, iv in ipairs(lane.intervals) do
    if M.overlaps(s, e, iv[1], iv[2]) then return false end
  end
  return true
end

-- items: list of { start=, finish=, src=<candidate position 1..n>, fixed=bool }
-- lanes: list of { intervals = { {start, finish}, ... } } in top-to-bottom
--        order; intervals are the unselected items already on that track.
--        Each item's src lane must be in this list.
-- Returns:
--   dest      list parallel to items: lane position for each item (lanes past
--             #lanes are new tracks to insert below the last lane)
--   new_lanes how many new tracks are needed
-- Fixed items stay on their src lane and are obstacles for the rest.
--
-- Order: if two items overlap in time, the one from the higher src lane ends
-- up on a higher lane (same src: the earlier start goes higher). Items are
-- placed top track first; each goes on the first free lane below every
-- already-placed item it overlaps. Without obstacles this uses the fewest
-- lanes that keep that order (the longest chain of overlapping items).
function M.plan(items, lanes)
  local work = {}
  for i, l in ipairs(lanes) do
    local copy = {}
    for k, iv in ipairs(l.intervals) do copy[k] = { iv[1], iv[2] } end
    work[i] = { intervals = copy }
  end

  local dest = {}
  local order = {}
  local placed_list = {} -- { item index } of items already on a lane
  for i, it in ipairs(items) do
    if it.fixed then
      dest[i] = it.src
      local l = work[it.src].intervals
      l[#l + 1] = { it.start, it.finish }
      placed_list[#placed_list + 1] = i
    else
      order[#order + 1] = i
    end
  end

  -- Original lane top to bottom, then start time, longer first, input order.
  table.sort(order, function(a, b)
    local A, B = items[a], items[b]
    if A.src ~= B.src then return A.src < B.src end
    if A.start ~= B.start then return A.start < B.start end
    local la, lb = A.finish - A.start, B.finish - B.start
    if la ~= lb then return la > lb end
    return a < b
  end)

  for _, i in ipairs(order) do
    local it = items[i]
    -- Stay below every placed item from the same or a higher track that
    -- overlaps this one. (Locked items lower down don't push it.)
    local floor = 1
    for _, j in ipairs(placed_list) do
      local o = items[j]
      if o.src <= it.src and dest[j] >= floor
        and M.overlaps(it.start, it.finish, o.start, o.finish) then
        floor = dest[j] + 1
      end
    end
    local placed
    for pos = floor, #work do
      if fits(work[pos], it.start, it.finish) then placed = pos break end
    end
    if not placed then
      work[#work + 1] = { intervals = {} }
      placed = #work
    end
    local l = work[placed].intervals
    l[#l + 1] = { it.start, it.finish }
    dest[i] = placed
    placed_list[#placed_list + 1] = i
  end

  return dest, #work - #lanes
end

if rawget(_G, "M3_PACK_FEWEST_TRACKS_CORE") then return M end

----------------------------------------------------------------------
-- 2. REAPER
----------------------------------------------------------------------

local function track_index(track)
  return math.floor(reaper.GetMediaTrackInfo_Value(track, "IP_TRACKNUMBER") - 1)
end

local function item_bounds(item)
  local pos = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
  return pos, pos + reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
end

local function collect_items()
  local list = {}
  local n = reaper.CountSelectedMediaItems(0)
  if n > 0 then
    for i = 0, n - 1 do list[#list + 1] = reaper.GetSelectedMediaItem(0, i) end
  else
    for t = 0, reaper.CountSelectedTracks(0) - 1 do
      local track = reaper.GetSelectedTrack(0, t)
      for i = 0, reaper.CountTrackMediaItems(track) - 1 do
        list[#list + 1] = reaper.GetTrackMediaItem(track, i)
      end
    end
  end
  return list
end

local function main()
  local media = collect_items()
  if #media == 0 then return "Nothing selected" end

  local is_target, src_idx = {}, {}
  local min_idx, max_idx
  for _, item in ipairs(media) do
    is_target[item] = true
    local idx = track_index(reaper.GetMediaItem_Track(item))
    src_idx[item] = idx
    if not min_idx or idx < min_idx then min_idx = idx end
    if not max_idx or idx > max_idx then max_idx = idx end
  end

  local holds_target = {}
  for _, idx in pairs(src_idx) do holds_target[idx] = true end

  -- Destination lanes: every visible track in the selection's range, plus any
  -- hidden one that already holds a selected item.
  local lanes, lane_of_idx, lane_track = {}, {}, {}
  for idx = min_idx, max_idx do
    local track = reaper.GetTrack(0, idx)
    local visible = reaper.GetMediaTrackInfo_Value(track, "B_SHOWINTCP") ~= 0
    if visible or holds_target[idx] then
      local intervals = {}
      for i = 0, reaper.CountTrackMediaItems(track) - 1 do
        local other = reaper.GetTrackMediaItem(track, i)
        if not is_target[other] then
          local s, e = item_bounds(other)
          intervals[#intervals + 1] = { s, e }
        end
      end
      lanes[#lanes + 1] = { intervals = intervals }
      lane_of_idx[idx] = #lanes
      lane_track[#lanes] = track
    end
  end

  local items = {}
  for i, item in ipairs(media) do
    local s, e = item_bounds(item)
    items[i] = {
      start = s, finish = e, src = lane_of_idx[src_idx[item]],
      fixed = reaper.GetMediaItemInfo_Value(item, "C_LOCK") ~= 0,
    }
  end

  local dest, new_lanes = M.plan(items, lanes)

  reaper.Undo_BeginBlock()
  reaper.PreventUIRefresh(1)

  for k = 1, new_lanes do
    reaper.InsertTrackAtIndex(max_idx + k, true)
    lane_track[#lanes + k] = reaper.GetTrack(0, max_idx + k)
  end

  local moved, used = 0, {}
  for i, item in ipairs(media) do
    used[dest[i]] = true
    if dest[i] ~= items[i].src then
      reaper.MoveMediaItemToTrack(item, lane_track[dest[i]])
      moved = moved + 1
    end
  end

  local before = {}
  for _, it in ipairs(items) do before[it.src] = true end
  local function count(t) local c = 0 for _ in pairs(t) do c = c + 1 end return c end

  reaper.PreventUIRefresh(-1)
  reaper.Undo_EndBlock("M3: Pack selected items to fewest tracks", -1)
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateArrange()

  local msg = string.format("%d items on %d tracks -> %d tracks, %d moved",
    #media, count(before), count(used), moved)
  if new_lanes > 0 then msg = msg .. string.format(", %d tracks added", new_lanes) end
  return msg
end

return main()
