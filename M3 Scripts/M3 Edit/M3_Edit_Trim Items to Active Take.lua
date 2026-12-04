-- Auto-Trim Selected Items to -30dB Threshold
-- Removes silence from beginning and end of selected audio items
-- (measured on each item's active take, any channel).
-- The item keeps its position: the trimmed sound now starts where the item started.
-- Threshold: -30 dB
-- No confirmation dialog

local THRESHOLD_DB = -30
local BLOCK = 4096 -- samples per channel read at a time

function dBToVal(dB)
    return 10^(dB/20)
end

-- Reads n samples per channel starting t seconds into the item.
-- Returns the first and last sample index (0-based, within the block) at or
-- above the threshold, or nil if the block is quieter than that.
local function loudSamplesInBlock(accessor, buf, samplerate, numChannels, t, n, threshold)
    buf.clear()
    if reaper.GetAudioAccessorSamples(accessor, samplerate, numChannels, t, n, buf) < 1 then
        return nil
    end
    local first, last
    for i = 1, n * numChannels do
        if math.abs(buf[i]) >= threshold then
            local sampleIndex = (i - 1) // numChannels
            if not first then first = sampleIndex end
            last = sampleIndex
        end
    end
    return first, last
end

-- Returns where the audio above the threshold starts and ends, in seconds from
-- the item's start, or nil if the whole item is below the threshold.
function findAudioBounds(item, take, threshold)
    local source = reaper.GetMediaItemTake_Source(take)
    local samplerate = reaper.GetMediaSourceSampleRate(source)
    local numChannels = math.floor(reaper.GetMediaSourceNumChannels(source))
    if samplerate <= 0 or numChannels < 1 then return nil end

    local itemLen = reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
    local blockTime = BLOCK / samplerate
    local accessor = reaper.CreateTakeAudioAccessor(take)
    local buf = reaper.new_array(BLOCK * numChannels)

    -- Search forward from the item start for the first loud sample
    local audioStart
    local t = 0
    while t < itemLen do
        local n = math.min(BLOCK, math.ceil((itemLen - t) * samplerate))
        local first = loudSamplesInBlock(accessor, buf, samplerate, numChannels, t, n, threshold)
        if first then
            audioStart = t + first / samplerate
            break
        end
        t = t + blockTime
    end

    -- Search backward from the item end for the last loud sample
    local audioEnd
    if audioStart then
        local blockEnd = itemLen
        while blockEnd > audioStart do
            local blockStart = math.max(audioStart, blockEnd - blockTime)
            local n = math.min(BLOCK, math.ceil((blockEnd - blockStart) * samplerate))
            local _, last = loudSamplesInBlock(accessor, buf, samplerate, numChannels, blockStart, n, threshold)
            if last then
                audioEnd = math.min(itemLen, blockStart + (last + 1) / samplerate)
                break
            end
            blockEnd = blockStart
        end
    end

    reaper.DestroyAudioAccessor(accessor)
    return audioStart, audioEnd
end

function trimItem(item)
    local take = reaper.GetActiveTake(item)
    if not take or reaper.TakeIsMIDI(take) then
        return false
    end

    local audioStart, audioEnd = findAudioBounds(item, take, dBToVal(THRESHOLD_DB))
    if not audioStart or not audioEnd or audioStart >= audioEnd then
        return false
    end

    -- Item times are project seconds; the take's start offset is in source
    -- seconds, so scale by the take's playback rate.
    local playrate = reaper.GetMediaItemTakeInfo_Value(take, "D_PLAYRATE")
    local startOffset = reaper.GetMediaItemTakeInfo_Value(take, "D_STARTOFFS")

    -- The item keeps its position; only its length and start offset change
    reaper.SetMediaItemInfo_Value(item, "D_LENGTH", audioEnd - audioStart)
    reaper.SetMediaItemTakeInfo_Value(take, "D_STARTOFFS", startOffset + audioStart * playrate)

    return true
end

function main()
    local numSelectedItems = reaper.CountSelectedMediaItems(0)

    if numSelectedItems == 0 then
        reaper.ShowMessageBox("No items selected.", "Auto-Trim", 0)
        return
    end

    reaper.Undo_BeginBlock()

    local successCount = 0
    local failCount = 0

    for i = 0, numSelectedItems - 1 do
        local item = reaper.GetSelectedMediaItem(0, i)
        if trimItem(item) then
            successCount = successCount + 1
        else
            failCount = failCount + 1
        end
    end

    reaper.UpdateArrange()
    reaper.Undo_EndBlock("Auto-trim selected items to -30dB threshold", -1)

    if failCount > 0 then
        reaper.ShowMessageBox(string.format(
            "Trimmed %d item(s) successfully, %d failed (MIDI or no audio above threshold).",
            successCount, failCount), "Auto-Trim", 0)
    else
        reaper.ShowMessageBox(string.format(
            "Successfully trimmed %d item(s).", successCount), "Auto-Trim", 0)
    end
end

-- Run the script
reaper.PreventUIRefresh(1)
main()
reaper.PreventUIRefresh(-1)
