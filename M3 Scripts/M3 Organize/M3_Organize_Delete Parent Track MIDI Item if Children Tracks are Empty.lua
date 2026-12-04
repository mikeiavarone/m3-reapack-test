-- M3_Organize_Delete Parent Track MIDI Item if Children Tracks are Empty.lua
-- For each selected folder/parent track, checks each item's time range.
-- If no children/sub-tracks have any overlapping items within that range,
-- deletes the parent item.

reaper.Undo_BeginBlock()
reaper.PreventUIRefresh(1)

local deleted_count = 0
local scanned_parents = 0
local num_tracks = reaper.CountTracks(0)

-- Helper: get folder depth of a track
local function get_folder_depth(track)
  return reaper.GetMediaTrackInfo_Value(track, "I_FOLDERDEPTH")
end

-- Helper: get all children tracks for a folder track at 0-based index parent_idx
local function get_children_tracks(parent_idx)
  local children = {}
  local depth = 1
  for i = parent_idx + 1, num_tracks - 1 do
    local track = reaper.GetTrack(0, i)
    local fd = get_folder_depth(track)
    children[#children + 1] = track
    depth = depth + fd
    if depth <= 0 then break end
  end
  return children
end

-- Helper: check if any child track has an item overlapping [pos, pos+len)
local function children_have_overlap(children, pos, len)
  local item_end = pos + len
  for _, child in ipairs(children) do
    local child_items = reaper.CountTrackMediaItems(child)
    for j = 0, child_items - 1 do
      local ci = reaper.GetTrackMediaItem(child, j)
      local ci_pos = reaper.GetMediaItemInfo_Value(ci, "D_POSITION")
      local ci_len = reaper.GetMediaItemInfo_Value(ci, "D_LENGTH")
      -- Overlap: child item starts before parent ends AND child item ends after parent starts
      if ci_pos < item_end and (ci_pos + ci_len) > pos then
        return true
      end
    end
  end
  return false
end

-- Main loop: iterate selected tracks only
local sel_count = reaper.CountSelectedTracks(0)
local skipped_non_folder = 0

for s = 0, sel_count - 1 do
  local track = reaper.GetSelectedTrack(0, s)
  local idx = math.floor(reaper.GetMediaTrackInfo_Value(track, "IP_TRACKNUMBER") - 1)  -- 0-based
  local fd = get_folder_depth(track)

  if fd < 1 then
    skipped_non_folder = skipped_non_folder + 1
  else
    scanned_parents = scanned_parents + 1
    local children = get_children_tracks(idx)
    local item_count = reaper.CountTrackMediaItems(track)

    -- Iterate items in reverse for safe deletion
    for i = item_count - 1, 0, -1 do
      local item = reaper.GetTrackMediaItem(track, i)
      local pos = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
      local len = reaper.GetMediaItemInfo_Value(item, "D_LENGTH")

      if not children_have_overlap(children, pos, len) then
        reaper.DeleteTrackMediaItem(track, item)
        deleted_count = deleted_count + 1
      end
    end
  end
end

reaper.PreventUIRefresh(-1)
reaper.UpdateArrange()
reaper.Undo_EndBlock("Delete parent items with no child overlap", -1)

local summary
if sel_count == 0 then
  summary = "No tracks selected."
else
  summary = string.format(
    "Scanned %d parent track(s), deleted %d item(s).", scanned_parents, deleted_count)
  if skipped_non_folder > 0 then
    summary = summary .. string.format(
      " Skipped %d selected track(s) that weren't folder/parent tracks.", skipped_non_folder)
  end
end

reaper.ShowMessageBox(summary, "Delete Parent Track MIDI Item if Children Tracks are Empty", 0)
