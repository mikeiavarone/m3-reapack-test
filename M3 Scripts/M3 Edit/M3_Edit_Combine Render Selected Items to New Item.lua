-- M3_Edit_Combine Render Selected Items to New Item
-- Glues a copy of the selected items into one new item on the topmost selected track,
-- 0.25 s after the latest item ends. The originals are untouched and stay selected.
-- Items on several tracks are mixed into the one item. Glue includes item volume and
-- take FX, but not track volume, pan or track FX. A time selection is ignored.

local GAP = 0.25
local DUPLICATE = 41295 -- Item: Duplicate items
local GLUE = 40362 -- Item: Glue items, ignoring time selection

local function main()
  local count = reaper.CountSelectedMediaItems(0)
  if count == 0 then
    reaper.ShowMessageBox("No items selected!", "Combine Render", 0)
    return
  end

  local originals, top_track, top_index, latest_end = {}, nil, math.huge, 0
  for i = 0, count - 1 do
    local item = reaper.GetSelectedMediaItem(0, i)
    originals[#originals + 1] = item
    local track = reaper.GetMediaItem_Track(item)
    local index = reaper.GetMediaTrackInfo_Value(track, "IP_TRACKNUMBER")
    if index < top_index then top_index, top_track = index, track end
    local item_end = reaper.GetMediaItemInfo_Value(item, "D_POSITION") + reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
    if item_end > latest_end then latest_end = item_end end
  end

  reaper.Undo_BeginBlock()
  reaper.PreventUIRefresh(1)

  -- The copies come out selected. Gather them on the top track so glue makes one item.
  reaper.Main_OnCommand(DUPLICATE, 0)
  local copies = {}
  for i = 0, reaper.CountSelectedMediaItems(0) - 1 do copies[#copies + 1] = reaper.GetSelectedMediaItem(0, i) end
  for _, copy in ipairs(copies) do
    if reaper.GetMediaItem_Track(copy) ~= top_track then reaper.MoveMediaItemToTrack(copy, top_track) end
  end
  reaper.Main_OnCommand(GLUE, 0)

  local glued = reaper.CountSelectedMediaItems(0) == 1 and reaper.GetSelectedMediaItem(0, 0)
  if glued then
    reaper.SetMediaItemInfo_Value(glued, "D_POSITION", latest_end + GAP)
  end

  reaper.SelectAllMediaItems(0, false)
  for _, item in ipairs(originals) do reaper.SetMediaItemSelected(item, true) end

  reaper.PreventUIRefresh(-1)
  reaper.UpdateArrange()
  reaper.Undo_EndBlock("Combine render selected items to new item", -1)
end

main()
