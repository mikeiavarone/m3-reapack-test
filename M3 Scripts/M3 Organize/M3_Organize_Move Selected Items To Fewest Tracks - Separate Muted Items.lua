--[[
  M3_Organize_Move Selected Items To Fewest Tracks - Separate Muted Items.lua  (v1)

  Same packing as "M3_Move Selected Items To Fewest Tracks" (v3), done twice:
  - Unmuted items pack first, starting at the topmost track that holds a
    selected item.
  - One empty track is left below them (no selected items on it).
  - Muted items pack below that, the same way.
  Within each group, items keep their exact timeline positions and their
  top-to-bottom order (of two overlapping items, the higher one stays higher),
  and they never land on an unselected item. When the two groups and the gap
  need more tracks than the selection spans, they use the existing tracks
  below it; tracks are added (at the end of the project) only if the project
  runs out. Locked items stay put
  and the others pack around them. Tracks hidden in the arrange view are
  skipped. If no items are selected, it uses every item on the selected tracks.

  The packing itself comes from the core of
  "M3 Scripts/M3 Organize/M3_Organize_Move Selected Items To Fewest Tracks.lua".

  Tests: "_Tests/M3_Move Selected Items To Fewest Tracks - Separate Muted
  Items Tests.lua". With the global M3_PACK_FEWEST_MUTED_CORE set, the file
  returns its core (no reaper.* calls) and does nothing else.
]]

----------------------------------------------------------------------
-- 0. Load the base packing core
----------------------------------------------------------------------

local BASE_NAME = "M3_Organize_Move Selected Items To Fewest Tracks.lua"
local here = debug.getinfo(1, "S").source:match("^@(.*[/\\])") or "./"

local function exists(path)
  local f = io.open(path, "r")
  if f then f:close() end
  return f ~= nil
end

local base_path
for _, dir in ipairs({
  here,                                   -- promoted next to the base script
  here .. "../M3 Organize/",                -- in another module folder
  here .. "../M3 Scripts/M3 Organize/",     -- in M3 Scripts In Development
  here .. "../../M3 Scripts/M3 Organize/",  -- in a _Tests folder
}) do
  if exists(dir .. BASE_NAME) then base_path = dir .. BASE_NAME break end
end
if not base_path then
  error("Can't find " .. BASE_NAME .. " (needed for its packing core)")
end

rawset(_G, "M3_PACK_FEWEST_TRACKS_CORE", true)
local ok, Base = pcall(dofile, base_path)
rawset(_G, "M3_PACK_FEWEST_TRACKS_CORE", nil)
if not ok then error(Base) end

----------------------------------------------------------------------
-- 1. Core (pure Lua, no reaper.* calls)
----------------------------------------------------------------------

local M = { Base = Base }

local function copy_lanes(lanes, from, to)
  local out = {}
  for i = from, to do
    local ivs = {}
    for k, iv in ipairs(lanes[i].intervals) do ivs[k] = { iv[1], iv[2] } end
    out[#out + 1] = { intervals = ivs }
  end
  return out
end

-- items: list of { start=, finish=, src=<lane 1..n>, fixed=bool, muted=bool }
-- lanes: as in Base.plan (top to bottom; intervals = unselected items).
-- Returns dest (lane per item; past #lanes = new tracks below the last lane)
-- and how many new tracks are needed.
--
-- Locked items stay on their lane and are obstacles for both groups. The
-- muted group starts two lanes below the lowest lane the unmuted group uses,
-- leaving one lane with no selected items between them.
function M.plan(items, lanes)
  local work = copy_lanes(lanes, 1, #lanes)
  local dest = {}

  for i, it in ipairs(items) do
    if it.fixed then
      dest[i] = it.src
      local l = work[it.src].intervals
      l[#l + 1] = { it.start, it.finish }
    end
  end

  local function pack(group_flag, first_lane)
    local sub, map = {}, {}
    for i, it in ipairs(items) do
      if not it.fixed and (it.muted and true or false) == group_flag then
        sub[#sub + 1] = {
          start = it.start, finish = it.finish,
          src = it.src - first_lane + 1, -- only used for ordering
        }
        map[#sub] = i
      end
    end
    if #sub == 0 then return nil end

    -- Make sure the work list reaches first_lane (new empty lanes if not).
    while #work < first_lane - 1 do work[#work + 1] = { intervals = {} } end
    local sub_lanes = copy_lanes(work, first_lane, #work)
    local sub_dest, sub_new = Base.plan(sub, sub_lanes)

    for _ = 1, sub_new do work[#work + 1] = { intervals = {} } end
    local lowest = 0
    for k, d in ipairs(sub_dest) do
      local lane = first_lane + d - 1
      dest[map[k]] = lane
      local it = items[map[k]]
      local l = work[lane].intervals
      l[#l + 1] = { it.start, it.finish }
      if lane > lowest then lowest = lane end
    end
    return lowest
  end

  local lowest_unmuted = pack(false, 1)
  pack(true, lowest_unmuted and (lowest_unmuted + 2) or 1)

  return dest, #work - #lanes
end

if rawget(_G, "M3_PACK_FEWEST_MUTED_CORE") then return M end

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
  local min_idx
  for _, item in ipairs(media) do
    is_target[item] = true
    local idx = track_index(reaper.GetMediaItem_Track(item))
    src_idx[item] = idx
    if not min_idx or idx < min_idx then min_idx = idx end
  end

  local holds_target = {}
  for _, idx in pairs(src_idx) do holds_target[idx] = true end

  -- Destination lanes: every visible track from the topmost selected item's
  -- track to the end of the project, plus any hidden one that already holds a
  -- selected item. Packing fills from the top, so tracks below the selection
  -- are used only when the two groups and the gap between them need them.
  local lanes, lane_of_idx, lane_track = {}, {}, {}
  for idx = min_idx, reaper.CountTracks(0) - 1 do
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

  local items, n_muted = {}, 0
  for i, item in ipairs(media) do
    local s, e = item_bounds(item)
    local muted = reaper.GetMediaItemInfo_Value(item, "B_MUTE") ~= 0
    if muted then n_muted = n_muted + 1 end
    items[i] = {
      start = s, finish = e, src = lane_of_idx[src_idx[item]],
      fixed = reaper.GetMediaItemInfo_Value(item, "C_LOCK") ~= 0,
      muted = muted,
    }
  end

  local dest, new_lanes = M.plan(items, lanes)

  reaper.Undo_BeginBlock()
  reaper.PreventUIRefresh(1)

  -- Only when the project runs out of tracks: add them at the very end.
  for k = 1, new_lanes do
    local at = reaper.CountTracks(0)
    reaper.InsertTrackAtIndex(at, true)
    lane_track[#lanes + k] = reaper.GetTrack(0, at)
  end

  local moved = 0
  for i, item in ipairs(media) do
    if dest[i] ~= items[i].src then
      reaper.MoveMediaItemToTrack(item, lane_track[dest[i]])
      moved = moved + 1
    end
  end

  reaper.PreventUIRefresh(-1)
  reaper.Undo_EndBlock("M3: Pack selected items to fewest tracks (muted separate)", -1)
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateArrange()

  local msg = string.format("%d items (%d muted), %d moved", #media, n_muted, moved)
  if new_lanes > 0 then msg = msg .. string.format(", %d tracks added", new_lanes) end
  return msg
end

return main()
