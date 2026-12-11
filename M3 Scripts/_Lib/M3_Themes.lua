--[[
  M3_Themes.lua: the built-in themes for M3 Hub > Script Window Themes (shared library, not an action).

  Each theme is plain data in the format of UI.DEFAULT_THEME in M3_UI.lua.
  Anything a theme leaves out comes from M3 Default (base colors, sizes, style
  vars) or is worked out from its own base colors (hover, pressed and soft
  variants, popups, scrollbars). Copy as Lua in Script Window Themes produces a
  block that can be pasted into this list.

  These are original palettes in the spirit of a native Mac app and of modern
  plugin interfaces. Nothing is taken from any product.
]]

return {
  {
    id = "mac_light", name = "Mac-style Light", font = "system",
    colors = {
      bg = "ECECEC", topbar = "E3E3E3", panel = "F6F6F6", frame = "FFFFFF",
      raised = "FFFFFF", border = "CFCFD4", divider = "E0E0E4",
      text = "1D1D1F", text_dim = "6E6E73", text_faint = "A1A1A6",
      accent = "007AFF", on_accent = "FFFFFF", danger = "E5443A",
      ok = "28A745", on_ok = "FFFFFF", warn = "C77700", error = "D93025",
      frame_hover = "F2F2F4", frame_active = "E6E6EA", popup = "FFFFFF", track = "E1E1E6",
      scroll = "C4C4C9", scroll_hover = "AEAEB3", scroll_active = "98989D",
      row_alt = "00000008", swatch_edge = "00000026", modal_dim = "00000040",
    },
    sizes = { font = 13, small = 11, tiny = 10, title = 13, topbar_h = 40, row_h = 28, rounding = 6 },
    vars = {
      WindowPadding = { 14, 12 }, FramePadding = { 9, 5 }, ItemSpacing = { 8, 8 },
      WindowRounding = 10, ChildRounding = 10, FrameRounding = 6, PopupRounding = 8,
      GrabRounding = 8, TabRounding = 6, ScrollbarRounding = 6, ScrollbarSize = 9,
      GrabMinSize = 14, FrameBorderSize = 1, PopupBorderSize = 1,
    },
  },
  {
    id = "mac_dark", name = "Mac-style Dark", font = "system",
    colors = {
      bg = "1E1E1E", topbar = "2B2B2B", panel = "262626", frame = "3A3A3C",
      raised = "5A5A5E", border = "48484A", divider = "333335",
      text = "F5F5F7", text_dim = "A1A1A6", text_faint = "6C6C70",
      accent = "0A84FF", on_accent = "FFFFFF", danger = "FF453A",
      ok = "30D158", on_ok = "06260F", warn = "FF9F0A", error = "FF6961",
      popup = "2C2C2E", scroll = "4A4A4D", scroll_hover = "5E5E62", scroll_active = "737377",
    },
    sizes = { font = 13, small = 11, tiny = 10, title = 13, topbar_h = 40, row_h = 28, rounding = 6 },
    vars = {
      WindowPadding = { 14, 12 }, FramePadding = { 9, 5 }, ItemSpacing = { 8, 8 },
      WindowRounding = 10, ChildRounding = 10, FrameRounding = 6, PopupRounding = 8,
      GrabRounding = 8, TabRounding = 6, ScrollbarRounding = 6, ScrollbarSize = 9,
      GrabMinSize = 14,
    },
  },
  {
    id = "plugin", name = "Plugin-style", font = "inter",
    colors = {
      bg = "121217", topbar = "0C0C10", panel = "1A1A21", frame = "25252F",
      raised = "363645", border = "2C2C38", divider = "20202A",
      text = "EEEEF4", text_dim = "9A9AAE", text_faint = "5E5E72",
      accent = "8B5CF6", on_accent = "FFFFFF", danger = "F43F5E",
      ok = "2DD4BF", on_ok = "052520", warn = "FBBF24", error = "FB7185",
      popup = "1E1E27", scroll = "34343F",
    },
    sizes = { font = 13, small = 11, tiny = 10, title = 15, topbar_h = 46, row_h = 32, rounding = 10 },
    vars = {
      WindowPadding = { 16, 14 }, FramePadding = { 11, 7 }, ItemSpacing = { 10, 9 },
      ItemInnerSpacing = { 8, 5 }, WindowRounding = 14, ChildRounding = 14,
      FrameRounding = 10, PopupRounding = 12, GrabRounding = 12, TabRounding = 10,
      ScrollbarRounding = 6, ScrollbarSize = 6, GrabMinSize = 16,
    },
  },
  {
    id = "high_contrast", name = "High Contrast", font = "inter",
    colors = {
      bg = "000000", topbar = "000000", panel = "0B0B0B", frame = "1C1C1C",
      raised = "3A3A3A", border = "9A9A9A", divider = "4A4A4A",
      text = "FFFFFF", text_dim = "D6D6D6", text_faint = "A6A6A6",
      accent = "FFD60A", on_accent = "000000", danger = "FF4D4D",
      ok = "00E676", on_ok = "000000", warn = "FFB300", error = "FF6E6E",
      popup = "111111", scroll = "6A6A6A", row_alt = "FFFFFF0D",
      swatch_edge = "FFFFFF80", modal_dim = "000000B3",
    },
    sizes = { font = 14, small = 12, tiny = 11, title = 15, topbar_h = 40, row_h = 30, rounding = 3 },
    vars = {
      FrameRounding = 3, GrabRounding = 2, WindowRounding = 4, ChildRounding = 4,
      PopupRounding = 4, FrameBorderSize = 1, ChildBorderSize = 1, PopupBorderSize = 1,
      ScrollbarSize = 12,
    },
  },
}
