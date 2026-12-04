-- Move Selected Color Items to Same Color Track Folder
-- by Assistant
-- Moves selected items to tracks grouped by color, avoiding overlaps

function Msg(str)
    reaper.ShowConsoleMsg(tostring(str) .. "\n")
end

function GetItemColor(item)
    local color = reaper.GetDisplayedMediaItemColor(item)
    if color == 0 then
        -- If no custom color, use default/track color
        local track = reaper.GetMediaItem_Track(item)
        color = reaper.GetTrackColor(track)
        if color == 0 then
            color = 0x808080 -- Default gray if no color set
        end
    end
    return color
end

function GetItemTimeRange(item)
    local pos = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
    local length = reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
    return pos, pos + length
end

function ItemsOverlap(item1, item2)
    local start1, end1 = GetItemTimeRange(item1)
    local start2, end2 = GetItemTimeRange(item2)
    return not (end1 <= start2 or end2 <= start1)
end

function FindTrackFolder(track)
    -- Find the parent folder for a track
    local folder_depth = reaper.GetMediaTrackInfo_Value(track, "I_FOLDERDEPTH")
    local current_track = track
    local track_idx = reaper.CSurf_TrackToID(track, false) - 1
    
    -- If this track is a folder, return it
    if folder_depth == 1 then
        return current_track
    end
    
    -- Look backwards for parent folder
    for i = track_idx - 1, 0, -1 do
        local test_track = reaper.GetTrack(0, i)
        local test_depth = reaper.GetMediaTrackInfo_Value(test_track, "I_FOLDERDEPTH")
        if test_depth == 1 then
            return test_track
        end
    end
    
    return nil -- No parent folder found
end

function GetTracksInFolder(folder_track)
    local tracks = {}
    local folder_idx = reaper.CSurf_TrackToID(folder_track, false) - 1
    local num_tracks = reaper.CountTracks(0)
    
    -- Add the folder track itself
    table.insert(tracks, folder_track)
    
    -- Find all tracks in this folder
    local depth = 0
    for i = folder_idx + 1, num_tracks - 1 do
        local track = reaper.GetTrack(0, i)
        local track_depth = reaper.GetMediaTrackInfo_Value(track, "I_FOLDERDEPTH")
        
        depth = depth + track_depth
        table.insert(tracks, track)
        
        if depth <= 0 then
            break
        end
    end
    
    return tracks
end

function CreateTrackInFolder(folder_track, name)
    -- Find the last track in the folder
    local folder_tracks = GetTracksInFolder(folder_track)
    local last_track = folder_tracks[#folder_tracks]
    local last_track_idx = reaper.CSurf_TrackToID(last_track, false) - 1
    
    -- Insert new track after the last track in folder
    reaper.InsertTrackAtIndex(last_track_idx + 1, false)
    local new_track = reaper.GetTrack(0, last_track_idx + 1)
    
    -- Set track name
    reaper.GetSetMediaTrackInfo_String(new_track, "P_NAME", name, true)
    
    return new_track
end

function FindBestTrackForItems(items, available_tracks)
    -- Find a track where all items can fit without overlapping existing items
    for _, track in ipairs(available_tracks) do
        local can_fit_all = true
        local track_items = {}
        
        -- Get all items on this track
        local num_items = reaper.CountTrackMediaItems(track)
        for i = 0, num_items - 1 do
            table.insert(track_items, reaper.GetTrackMediaItem(track, i))
        end
        
        -- Check if each item can fit
        for _, item in ipairs(items) do
            local can_fit = true
            -- Check against existing items on track
            for _, track_item in ipairs(track_items) do
                if ItemsOverlap(item, track_item) then
                    can_fit = false
                    break
                end
            end
            -- Check against other items we're trying to place
            if can_fit then
                for _, other_item in ipairs(items) do
                    if item ~= other_item and ItemsOverlap(item, other_item) then
                        can_fit = false
                        break
                    end
                end
            end
            
            if not can_fit then
                can_fit_all = false
                break
            end
        end
        
        if can_fit_all then
            return track
        end
    end
    
    return nil
end

function DistributeItemsToTracks(items, available_tracks, folder_track, color_name)
    local distributed_items = {}
    local remaining_items = {}
    
    -- Copy items to remaining list
    for _, item in ipairs(items) do
        table.insert(remaining_items, item)
    end
    
    -- Sort items by start time for better distribution
    table.sort(remaining_items, function(a, b)
        local pos_a = reaper.GetMediaItemInfo_Value(a, "D_POSITION")
        local pos_b = reaper.GetMediaItemInfo_Value(b, "D_POSITION")
        return pos_a < pos_b
    end)
    
    local track_assignments = {}
    
    -- Try to assign items to existing tracks
    for _, track in ipairs(available_tracks) do
        track_assignments[track] = {}
    end
    
    -- Assign items to tracks
    while #remaining_items > 0 do
        local item = table.remove(remaining_items, 1)
        local assigned = false
        
        -- Try existing tracks first
        for _, track in ipairs(available_tracks) do
            local can_place = true
            
            -- Check against items already assigned to this track
            for _, assigned_item in ipairs(track_assignments[track]) do
                if ItemsOverlap(item, assigned_item) then
                    can_place = false
                    break
                end
            end
            
            -- Check against existing items on the track
            if can_place then
                local num_items = reaper.CountTrackMediaItems(track)
                for i = 0, num_items - 1 do
                    local track_item = reaper.GetTrackMediaItem(track, i)
                    if ItemsOverlap(item, track_item) then
                        can_place = false
                        break
                    end
                end
            end
            
            if can_place then
                table.insert(track_assignments[track], item)
                assigned = true
                break
            end
        end
        
        -- If couldn't assign to existing track, create new one
        if not assigned then
            local new_track = CreateTrackInFolder(folder_track, color_name .. " Items")
            table.insert(available_tracks, new_track)
            track_assignments[new_track] = {item}
        end
    end
    
    return track_assignments
end

function ColorToName(color)
    -- Convert color to a readable name
    local r = (color & 0xFF0000) >> 16
    local g = (color & 0x00FF00) >> 8
    local b = (color & 0x0000FF)
    
    if color == 0x808080 then return "Default" end
    if r > g and r > b then return "Red" end
    if g > r and g > b then return "Green" end
    if b > r and b > g then return "Blue" end
    if r > 200 and g > 200 and b < 100 then return "Yellow" end
    if r > 200 and g < 100 and b > 200 then return "Magenta" end
    if r < 100 and g > 200 and b > 200 then return "Cyan" end
    if r > 150 and g > 150 and b > 150 then return "White" end
    if r < 100 and g < 100 and b < 100 then return "Black" end
    
    return string.format("Color_%02X%02X%02X", r, g, b)
end

function Main()
    local num_selected = reaper.CountSelectedMediaItems(0)
    if num_selected == 0 then
        reaper.ShowMessageBox("No items selected.", "Error", 0)
        return
    end
    
    reaper.Undo_BeginBlock()
    reaper.PreventUIRefresh(1)
    
    -- Group selected items by color
    local color_groups = {}
    
    for i = 0, num_selected - 1 do
        local item = reaper.GetSelectedMediaItem(0, i)
        local color = GetItemColor(item)
        
        if not color_groups[color] then
            color_groups[color] = {}
        end
        table.insert(color_groups[color], item)
    end
    
    -- Process each color group
    for color, items in pairs(color_groups) do
        if #items > 0 then
            local color_name = ColorToName(color)
            
            -- Find the folder for the first item (assume all items should go to same folder)
            local first_item_track = reaper.GetMediaItem_Track(items[1])
            local folder_track = FindTrackFolder(first_item_track)
            
            if not folder_track then
                -- Create a new folder if none exists
                local first_track_idx = reaper.CSurf_TrackToID(first_item_track, false) - 1
                reaper.InsertTrackAtIndex(first_track_idx, false)
                folder_track = reaper.GetTrack(0, first_track_idx)
                reaper.GetSetMediaTrackInfo_String(folder_track, "P_NAME", color_name .. " Folder", true)
                reaper.SetMediaTrackInfo_Value(folder_track, "I_FOLDERDEPTH", 1)
                
                -- Create first track in folder
                local color_track = CreateTrackInFolder(folder_track, color_name .. " Items")
            end
            
            -- Get available tracks in the folder
            local folder_tracks = GetTracksInFolder(folder_track)
            
            -- Remove folder track itself from available tracks (can't put items on folder track)
            local available_tracks = {}
            for _, track in ipairs(folder_tracks) do
                local folder_depth = reaper.GetMediaTrackInfo_Value(track, "I_FOLDERDEPTH")
                if folder_depth ~= 1 then  -- Not a folder track
                    table.insert(available_tracks, track)
                end
            end
            
            -- If no available tracks, create one
            if #available_tracks == 0 then
                local new_track = CreateTrackInFolder(folder_track, color_name .. " Items")
                table.insert(available_tracks, new_track)
            end
            
            -- Distribute items to tracks
            local track_assignments = DistributeItemsToTracks(items, available_tracks, folder_track, color_name)
            
            -- Move items to their assigned tracks
            for track, track_items in pairs(track_assignments) do
                for _, item in ipairs(track_items) do
                    reaper.MoveMediaItemToTrack(item, track)
                end
            end
        end
    end
    
    reaper.PreventUIRefresh(-1)
    reaper.UpdateArrange()
    reaper.Undo_EndBlock("Move Selected Color Items to Same Color Track Folder", -1)
end

-- Run the script
Main()
