-- Append Track Name to Selected Media Items
-- This script appends the track name to selected media item names in the format "_Track Name"

-- Start undo block
reaper.Undo_BeginBlock()

-- Get the number of selected media items
local num_items = reaper.CountSelectedMediaItems(0)

if num_items == 0 then
    -- No items selected, exit silently
    return
end

-- Process each selected media item
for i = 0, num_items - 1 do
    -- Get the selected media item
    local item = reaper.GetSelectedMediaItem(0, i)
    
    if item then
        -- Get the track that contains this media item
        local track = reaper.GetMediaItem_Track(item)
        
        if track then
            -- Get the track name
            local retval, track_name = reaper.GetSetMediaTrackInfo_String(track, "P_NAME", "", false)
            
            -- Only proceed if track has a name
            if track_name ~= "" then
                -- Get the active take of the media item
                local take = reaper.GetActiveTake(item)
                
                if take then
                    -- Get the current take name
                    local retval, current_name = reaper.GetSetMediaItemTakeInfo_String(take, "P_NAME", "", false)
                    
                    -- Create the new name by appending "_Track Name"
                    local new_name = current_name .. "_" .. track_name
                    
                    -- Set the new take name
                    reaper.GetSetMediaItemTakeInfo_String(take, "P_NAME", new_name, true)
                end
            end
        end
    end
end

-- End undo block
reaper.Undo_EndBlock("Append track name to selected media items", -1)

-- Update the arrange view
reaper.UpdateArrange()
