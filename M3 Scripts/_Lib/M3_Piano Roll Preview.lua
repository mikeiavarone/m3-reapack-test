-- Route short, self-contained MIDI previews through the item's track.
local M = {}

function M.available(api)
  return api.CF_CreatePreview and api.CF_Preview_SetOutputTrack
    and api.CF_Preview_Play and api.CF_Preview_Stop
end

function M.stop(api, session)
  if not session then return end
  api.CF_Preview_Stop(session.preview)
  os.remove(session.path)
end

function M.play(api, project, track, note, held)
  -- Format 0, 96 ticks per beat, 120 BPM. The file contains one note and its release.
  local path = os.tmpname()
  os.remove(path)
  path = path .. ".mid"
  local file = io.open(path, "wb")
  if not file then return end
  local events = string.char(0, 0x90 | note.channel, note.pitch, note.velocity)
    .. (held and string.char(0x87, 0x40) or string.char(32))
    .. string.char(0x80 | note.channel, note.pitch, 0, 0, 0xFF, 0x2F, 0)
  local written = file:write("MThd", string.pack(">I4I2I2I2", 6, 0, 1, 96),
    "MTrk", string.pack(">I4", #events), events)
  local closed = file:close()
  local source = written and closed and api.PCM_Source_CreateFromFileEx(path, true)
  if source then
    local preview = api.CF_CreatePreview(source)
    -- SWS duplicates the input source inside CF_CreatePreview.
    api.PCM_Source_Destroy(source)
    if preview and api.CF_Preview_SetOutputTrack(preview, project, track) and api.CF_Preview_Play(preview) then
      return { preview = preview, path = path, deadline = api.time_precise() + (held and 5.1 or .25) }
    end
    if preview then api.CF_Preview_Stop(preview) end
  end
  os.remove(path)
end

return M
