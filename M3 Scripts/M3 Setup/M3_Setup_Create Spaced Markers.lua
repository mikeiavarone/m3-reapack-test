--[[
  Create Spaced Markers

  Prompts user for number of markers and spacing (in seconds),
  then creates markers starting from the current cursor position.
--]]

-- Get user input
local retval, user_input = reaper.GetUserInputs(
  "Create Spaced Markers",  -- title
  2,                        -- number of inputs
  "Number of markers:,Spacing (seconds):",  -- captions
  "5,30"                    -- default values
)

-- User cancelled
if not retval then return end

-- Parse input
local marker_count, spacing = user_input:match("([^,]+),([^,]+)")
marker_count = tonumber(marker_count)
spacing = tonumber(spacing)

-- Validate input
if not marker_count or marker_count < 1 then
  reaper.ShowMessageBox("Please enter a valid number of markers (1 or more)", "Error", 0)
  return
end

if not spacing or spacing <= 0 then
  reaper.ShowMessageBox("Please enter a valid spacing (greater than 0)", "Error", 0)
  return
end

-- Get cursor position as starting point
local start_pos = reaper.GetCursorPosition()

-- Begin undo block
reaper.Undo_BeginBlock()

-- Create markers
for i = 1, marker_count do
  local position = start_pos + (i - 1) * spacing
  local marker_name = "Marker " .. i
  reaper.AddProjectMarker(0, false, position, 0, marker_name, -1)
end

-- End undo block
reaper.Undo_EndBlock("Create " .. marker_count .. " spaced markers", -1)
reaper.UpdateArrange()
