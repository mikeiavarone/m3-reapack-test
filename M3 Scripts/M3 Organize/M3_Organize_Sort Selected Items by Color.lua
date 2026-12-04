-- Sort Selected Items by Color
-- Maintains item timing but reorganizes tracks by color groups starting from topmost selected item track
-- Each color group gets its own tracks with single track spacing between color groups
-- Items within the same color that overlap in time are placed on separate sub-tracks

function main()
    -- Check if any items are selected
    local num_selected = reaper.CountSelectedMediaItems(0)
    if num_selected == 0 then
        reaper.ShowMessageBox("No items selected", "Error", 0)
        return
    end
    
    -- Start undo block
    reaper.Undo_BeginBlock()
    
    -- Collect all selected items with their properties
    local items = {}
    local colors = {}
    local tracks = {}
    
    for i = 0, num_selected - 1 do
        local item = reaper.GetSelectedMediaItem(0, i)
        local track = reaper.GetMediaItemTrack(item)
        local color = reaper.GetMediaItemInfo_Value(item, "I_CUSTOMCOLOR")
        local position = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
        local length = reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
        
        table.insert(items, {
            item = item,
            track = track,
            color = color,
            position = position,
            length = length,
            original_track_idx = reaper.GetMediaTrackInfo_Value(track, "IP_TRACKNUMBER") - 1
        })
        
        -- Collect unique colors
        if not colors[color] then
            colors[color] = {}
        end
        table.insert(colors[color], #items)
        
        -- Collect unique tracks for folder detection
        tracks[track] = true
    end
    
    -- Sort colors (convert to sorted array)
    local sorted_colors = {}
    for color, _ in pairs(colors) do
        table.insert(sorted_colors, color)
    end
    table.sort(sorted_colors)
    
    -- Find the topmost track among selected items
    local topmost_track_idx = math.huge
    for _, item_data in ipairs(items) do
        local track_idx = reaper.GetMediaTrackInfo_Value(item_data.track, "IP_TRACKNUMBER") - 1
        topmost_track_idx = math.min(topmost_track_idx, track_idx)
    end
    
    local total_tracks = reaper.CountTracks(0)
    
    -- Function to check if two items overlap in time
    local function items_overlap(item1, item2)
        local start1 = item1.position
        local end1 = item1.position + item1.length
        local start2 = item2.position  
        local end2 = item2.position + item2.length
        return not (end1 <= start2 or end2 <= start1)
    end
    
    -- Calculate track assignments for each color to avoid overlaps
    local color_track_assignments = {}
    local total_tracks_needed = 0
    
    for color_idx, color in ipairs(sorted_colors) do
        local color_items = {}
        for _, item_idx in ipairs(colors[color]) do
            table.insert(color_items, items[item_idx])
        end
        
        -- Sort items by start position
        table.sort(color_items, function(a, b) return a.position < b.position end)
        
        -- Assign items to sub-tracks within this color group
        local sub_tracks = {}
        for _, item_data in ipairs(color_items) do
            local assigned = false
            -- Try to find an existing sub-track where this item doesn't overlap
            for sub_track_idx, sub_track in ipairs(sub_tracks) do
                local can_fit = true
                for _, existing_item in ipairs(sub_track) do
                    if items_overlap(item_data, existing_item) then
                        can_fit = false
                        break
                    end
                end
                if can_fit then
                    table.insert(sub_track, item_data)
                    assigned = true
                    break
                end
            end
            
            -- If no existing sub-track works, create a new one
            if not assigned then
                table.insert(sub_tracks, {item_data})
            end
        end
        
        color_track_assignments[color] = sub_tracks
        total_tracks_needed = total_tracks_needed + #sub_tracks
        
        -- Add spacing track after this color group (except for last color)
        if color_idx < #sorted_colors then
            total_tracks_needed = total_tracks_needed + 1
        end
    end
    
    -- Create additional tracks if needed
    local tracks_available_from_top = total_tracks - topmost_track_idx
    if total_tracks_needed > tracks_available_from_top then
        local tracks_to_create = total_tracks_needed - tracks_available_from_top
        for i = 1, tracks_to_create do
            reaper.InsertTrackAtIndex(total_tracks, false)
        end
    end
    
    -- Assign items to tracks by color starting from topmost track
    local current_track_idx = topmost_track_idx
    
    for color_idx, color in ipairs(sorted_colors) do
        local sub_tracks = color_track_assignments[color]
        
        -- Place each sub-track of this color
        for sub_track_idx, sub_track in ipairs(sub_tracks) do
            local target_track = reaper.GetTrack(0, current_track_idx)
            
            -- Move all items in this sub-track to the target track
            for _, item_data in ipairs(sub_track) do
                reaper.MoveMediaItemToTrack(item_data.item, target_track)
            end
            
            current_track_idx = current_track_idx + 1
        end
        
        -- Add spacing track after this color group (except for last color)
        if color_idx < #sorted_colors then
            current_track_idx = current_track_idx + 1
        end
    end
    
    -- Update arrangement
    reaper.UpdateArrange()
    
    -- End undo block
    reaper.Undo_EndBlock("Sort Selected Items by Color", -1)
end

-- Execute main function
main()
