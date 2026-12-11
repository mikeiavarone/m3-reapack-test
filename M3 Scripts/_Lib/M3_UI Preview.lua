--[[
  M3_UI Preview.lua: a sample of every M3_UI widget, drawn with whatever theme
  is active (shared library, not an action). Used by M3 Hub > Script Window Themes and by
  "M3 Scripts In Development/M3_UI Gallery.lua". It never touches the project.

    local Preview = dofile(lib .. "M3_UI Preview.lua")
    local preview = Preview.new(UI, ImGui)
    preview.draw(ctx)             -- inside a window or child
--]]

local Preview = {}

function Preview.new(UI, ImGui)
  local T = UI.tokens
  local state = {
    preset = 1, presets = { "Default", "Client A", "Preset 1" },
    mode = 1, row = 2, gain = 230, amount = 0.39, tail = true, add = false,
    text = "Bounced Files", show_empty = false, clicks = 0,
  }
  local KINDS = { "HEADER", "PRIMARY", "VARIATION", "DEMO", "SPACER" }
  local COLS = { UI.hex("81000C"), UI.hex("FFFFFF"), UI.hex("0F80FF"), UI.hex("408002"), UI.hex("000000") }
  local ROWS = {}
  for i = 1, 60 do
    local k = (i - 1) % 5 + 1
    ROWS[i] = { name = ("Fireball_%02d"):format(i), tag = KINDS[k], col = COLS[k], cur = (i % 3 == 0) and COLS[k] or nil }
  end

  local p = { state = state }

  function p.draw(ctx)
    local ev = UI.preset_tabs(ctx, "##pv_presets", state.presets, state.preset)
    if ev and ev.select then state.preset = ev.select end

    UI.label(ctx, "Mode", 70)
    local m = UI.segmented(ctx, "##pv_mode", { "Move", "Copy", "Both" }, state.mode)
    if m then state.mode = m end
    ImGui.SameLine(ctx)
    UI.footer_link(ctx, "Reset all defaults", true)

    UI.section(ctx, "Sliders and fields", "right-aligned note")
    local c1, v1 = UI.slider_int(ctx, "Brightness threshold", state.gain, 0, 255)
    if c1 then state.gain = v1 end
    local c2, v2 = UI.slider_float(ctx, "Attack", state.amount, -1, 1)
    if c2 then state.amount = v2 end
    ImGui.SetNextItemWidth(ctx, 220)
    local c3, v3 = ImGui.InputText(ctx, "Directory##pv", state.text)
    if c3 then state.text = v3 end
    ImGui.SetNextItemWidth(ctx, 160)
    if ImGui.BeginCombo(ctx, "Format##pv", "WAV") then
      for _, f in ipairs({ "WAV", "FLAC", "MP3" }) do ImGui.Selectable(ctx, f, f == "WAV") end
      ImGui.EndCombo(ctx)
    end

    UI.section(ctx, "Checkboxes and buttons")
    local c4, v4 = UI.checkbox(ctx, "Tail##pv", state.tail)
    if c4 then state.tail = v4 end
    ImGui.SameLine(ctx)
    local c5, v5 = UI.checkbox(ctx, "Add to project##pv", state.add)
    if c5 then state.add = v5 end
    for i, b in ipairs({ { "Default" }, { "Primary", "primary" }, { "Success", "success" },
        { "Danger", "danger" }, { "Ghost", "ghost" } }) do
      if i > 1 then ImGui.SameLine(ctx) end
      if UI.button(ctx, b[1] .. "##pv", nil, nil, b[2]) then state.clicks = state.clicks + 1 end
    end
    ImGui.SameLine(ctx)
    if UI.button(ctx, "Popup…##pv") then ImGui.OpenPopup(ctx, "Sample popup##pv") end
    if ImGui.BeginPopupModal(ctx, "Sample popup##pv", nil, ImGui.WindowFlags_AlwaysAutoResize) then
      ImGui.Text(ctx, "Replace 12 existing files?")
      UI.text_dim(ctx, "This is how popups and their buttons look.")
      if UI.button(ctx, "Replace", 100, nil, "primary") then ImGui.CloseCurrentPopup(ctx) end
      ImGui.SameLine(ctx)
      if UI.button(ctx, "Cancel", 100) then ImGui.CloseCurrentPopup(ctx) end
      ImGui.EndPopup(ctx)
    end

    for _, icon in ipairs({ "close", "plus", "minus", "gear", "info", "check", "dots",
        "chevron_up", "chevron_down", "copy", "trash", "pencil" }) do
      UI.icon_button(ctx, "##pv_ic_" .. icon, icon, { tip = icon })
      ImGui.SameLine(ctx)
    end
    UI.icon_button(ctx, "##pv_ic_danger", "close", { kind = "danger", tip = "danger" })
    ImGui.SameLine(ctx)
    UI.icon_button(ctx, "##pv_ic_off", "trash", { disabled = true, tip = "disabled" })

    UI.tag(ctx, "VST3"); ImGui.SameLine(ctx)
    UI.tag(ctx, "Header", T.danger); ImGui.SameLine(ctx)
    UI.text_status(ctx, "Done! Changed 12 markers", "ok"); ImGui.SameLine(ctx)
    UI.text_status(ctx, "Check the name", "warn"); ImGui.SameLine(ctx)
    UI.text_status(ctx, "Unknown color", "error")

    UI.section(ctx, "Stats")
    UI.stats(ctx, { { "Total assets", 128 }, { "Primaries", 96 }, { "Variations", 32 }, { "Groups", 7 } })

    UI.section(ctx, "Table")
    if UI.begin_table(ctx, "##pv_table", 3, 96) then
      ImGui.TableSetupColumn(ctx, "Asset")
      ImGui.TableSetupColumn(ctx, "Length")
      ImGui.TableSetupColumn(ctx, "Status")
      UI.table_headers(ctx)
      for _, row in ipairs({ { "Fireball_01", "2.0 s", "Ready", "ok" }, { "Fireball_02", "1.6 s", "Short tail", "warn" },
          { "Ice_Shard_01", "0.8 s", "Missing", "error" } }) do
        ImGui.TableNextRow(ctx)
        ImGui.TableNextColumn(ctx); ImGui.Text(ctx, row[1])
        ImGui.TableNextColumn(ctx); UI.text_dim(ctx, row[2])
        ImGui.TableNextColumn(ctx); UI.text_status(ctx, row[3], row[4])
      end
      UI.end_table(ctx)
    end

    local cb, vb = UI.checkbox(ctx, "Show the empty state##pv", state.show_empty)
    if cb then state.show_empty = vb end
    UI.section(ctx, "List", ("%d rows"):format(#ROWS))
    if UI.begin_panel(ctx, "##pv_list", 0, 190, { padding = false }) then
      if state.show_empty then
        UI.empty_state(ctx, "Nothing to show yet",
          "No markers match these settings. Change the mode or the match text to see markers here.")
      else
        UI.virtual_list(ctx, #ROWS, UI.size.row_h, function(i)
          local r = ROWS[i]
          if UI.list_row(ctx, "##pv_row" .. i, {
            prefix = "#" .. i, prefix_w = 34, text = r.name,
            swatches = { r.cur, r.col }, swatch_count = 2, arrow = true,
            right = "rule " .. ((i - 1) % 5 + 1), tag = r.tag, selected = state.row == i,
          }) then state.row = i end
        end)
      end
      UI.end_panel(ctx)
    end

    UI.primary_action(ctx, "Render", true, UI.summary_line({ "3 items", "WAV", "24 bit", "48 kHz" }))
  end

  return p
end

return Preview
