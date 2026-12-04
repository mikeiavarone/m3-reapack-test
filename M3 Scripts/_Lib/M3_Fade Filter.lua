-- M3 Fade Filter: shared core for the three "Toggle Low Pass Filter" scripts in M3 Edit.
-- REAPER stores an item's low-pass fade in its state chunk as "FADELPF <flags>":
-- 1 = fade-in, 2 = fade-out, 3 = both. The line is left out when neither is on.
-- The first selected item decides the direction, so a mixed selection ends up in one state.
local M = {}

M.FADE_IN, M.FADE_OUT, M.BOTH = 1, 2, 3

--- The FADELPF flags in a chunk (0 when the line is missing).
function M.flags(chunk)
  return tonumber(chunk:match("\nFADELPF (%d+)")) or 0
end

--- True when every bit in `mask` is on.
function M.is_on(flags, mask)
  return flags & mask == mask
end

--- The chunk with its FADELPF flags set to `flags`, or nil if it can't be changed.
function M.set_flags(chunk, flags)
  if chunk:find("\nFADELPF %d+") then
    if flags == 0 then return (chunk:gsub("\nFADELPF %d+[^\n]*", "", 1)) end
    return (chunk:gsub("\nFADELPF %d+", "\nFADELPF " .. flags, 1))
  end
  if flags == 0 then return chunk end
  -- New line goes after FADEOUT, where REAPER writes it.
  local updated, count = chunk:gsub("(\nFADEOUT[^\n]*)", "%1\nFADELPF " .. flags, 1)
  if count == 0 then return nil end
  return updated
end

--- Turns `mask` on for every chunk if it's off on the first one, otherwise off for every chunk.
--- Returns the new chunks (nil where a chunk couldn't be changed) and whether it turned on.
function M.toggle(chunks, mask)
  if #chunks == 0 then return {}, false end
  local turn_on = not M.is_on(M.flags(chunks[1]), mask)
  local out = {}
  for i, chunk in ipairs(chunks) do
    local flags = M.flags(chunk)
    out[i] = M.set_flags(chunk, turn_on and (flags | mask) or (flags & ~mask))
  end
  return out, turn_on
end

--- Runs a toggle on the selected items in REAPER, as one undo point.
function M.run(mask, undo_name)
  local r = reaper
  local count = r.CountSelectedMediaItems(0)
  if count == 0 then
    r.ShowMessageBox("Please select at least one item", "No Items Selected", 0)
    return
  end
  local items, chunks = {}, {}
  for i = 0, count - 1 do
    local item = r.GetSelectedMediaItem(0, i)
    local ok, chunk = r.GetItemStateChunk(item, "", false)
    if ok then
      items[#items + 1] = item
      chunks[#chunks + 1] = chunk
    end
  end
  local updated = M.toggle(chunks, mask)
  r.PreventUIRefresh(1)
  r.Undo_BeginBlock()
  for i, item in ipairs(items) do
    if updated[i] and updated[i] ~= chunks[i] then r.SetItemStateChunk(item, updated[i], false) end
  end
  r.Undo_EndBlock(undo_name, 4)
  r.PreventUIRefresh(-1)
  r.UpdateArrange()
end

return M
