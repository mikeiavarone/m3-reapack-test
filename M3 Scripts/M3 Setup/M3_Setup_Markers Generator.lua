-- M3_Setup_Markers Generator.lua
--
-- Reaper Markers Generator V2, rebuilt inside REAPER. Paste the asset names and
-- counts from a client spreadsheet; the script adds the markers straight into the
-- active project tab (one undo step) instead of exporting a CSV.
--
--   Names:   count 1 keeps the name; count N adds _01 .. _N (at least two digits).
--   Markers: M1 at 00:10:00:00, then one every minute, REAPER's default color,
--            followed by any blank markers (empty names).
--
-- Research and design: docs/research/Markers Generator.md
-- Ported from V2/Sources/MarkerCore/*.swift (Reaper-Marker-Generator-Beta).
-- Tests: "_Tests/M3_Setup_Markers Generator Tests.lua" (runs with plain Lua 5.4, no REAPER).
-- Run them after any change to this file.
-- Needs ReaImGui 0.10 or newer (ReaPack), and _Lib/ (the shared M3 look) at the suite root.
-- v3 (2026-11-25): the M3 Tools look (_Lib/M3_UI.lua): our top bar with the
-- "Adds to" project, Quick Start Guide behind its (i) icon, Esc closes. Only the
-- window changed. v2 is in _Archive/.
-- v3.1 (2026-12-10): remembers its setup per project. Adding markers saves what
-- was typed in that project; opening the window there brings it back.
-- v3.2 (2026-12-10): Delete & Replace Current Markers deletes every marker in
-- the project (regions stay), then adds the new ones, as one undo step.
--
-- Layout of this file:
--   1. Core: pure Lua, no reaper.* calls (tested offline).
--   2. REAPER helpers: target project, conflict check, adding markers.
--   3. Window (ReaImGui + _Lib/M3_UI.lua).
-- With the global M3_MARKERS_GENERATOR_CORE set, the file returns 1 and 2 as a
-- table and doesn't open a window.

local M = {}

M.FIRST_MINUTE      = 10    -- M1 at 00:10:00:00, then one marker per minute
M.MAX_BLANK_MARKERS = 9999  -- as in the app
M.MAX_COUNT         = 9999  -- REAPER only: V2 has no limit, and a huge count would freeze REAPER

----------------------------------------------------------------------
-- 1. Core
----------------------------------------------------------------------

-- Whitespace trimmed from the ends of names and counts. Swift trims every Unicode
-- whitespace character (CharacterSet.whitespacesAndNewlines); Lua's %s is ASCII
-- only, so the Unicode ones are listed here as UTF-8 byte sequences.
local UNICODE_SPACES = {
  "\u{85}", "\u{A0}", "\u{1680}",
  "\u{2000}", "\u{2001}", "\u{2002}", "\u{2003}", "\u{2004}", "\u{2005}",
  "\u{2006}", "\u{2007}", "\u{2008}", "\u{2009}", "\u{200A}",
  "\u{2028}", "\u{2029}", "\u{202F}", "\u{205F}", "\u{3000}",
}

local function is_ascii_space(byte)
  return byte == 32 or (byte >= 9 and byte <= 13)
end

local function unicode_space_at(s, i)
  for _, w in ipairs(UNICODE_SPACES) do
    if s:sub(i, i + #w - 1) == w then return #w end
  end
  return nil
end

local function unicode_space_before(s, j)
  for _, w in ipairs(UNICODE_SPACES) do
    if j - #w + 1 >= 1 and s:sub(j - #w + 1, j) == w then return #w end
  end
  return nil
end

--- Trims whitespace (ASCII and Unicode) from both ends.
function M.trim(s)
  local i, j = 1, #s
  while i <= j do
    if is_ascii_space(s:byte(i)) then
      i = i + 1
    else
      local n = unicode_space_at(s, i)
      if not n then break end
      i = i + n
    end
  end
  while j >= i do
    if is_ascii_space(s:byte(j)) then
      j = j - 1
    else
      local n = unicode_space_before(s, j)
      if not n then break end
      j = j - n
    end
  end
  return s:sub(i, j)
end

local function is_blank(s)
  return M.trim(s) == ""
end

--- CRLF and lone CR become LF.
function M.normalize(text)
  if not text:find("\r", 1, true) then return text end
  return (text:gsub("\r\n", "\n"):gsub("\r", "\n"))
end

--- Lines as the text box shows them. Empty text is one empty line.
function M.split_lines(text)
  text = M.normalize(text)
  local lines, start = {}, 1
  while true do
    local i = text:find("\n", start, true)
    if not i then
      lines[#lines + 1] = text:sub(start)
      return lines
    end
    lines[#lines + 1] = text:sub(start, i - 1)
    start = i + 1
  end
end

-- Counts -------------------------------------------------------------

-- The decimal forms Python's float() reads, which V1 used: 3, 3.0, 5., .5, +2,
-- 1e2. Swift's regex: ^[+-]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$
-- Lua patterns have no optional groups, so it's checked in parts. This also keeps
-- out hex ("0x10"), which tonumber would read.
local function is_decimal(s)
  local body = s:match("^[+-]?(.*)$")
  local mantissa, exponent = body:match("^([%d%.]+)(.*)$")
  if not mantissa then return false end
  if not (mantissa:match("^%d+%.?%d*$") or mantissa:match("^%.%d+$")) then
    return false
  end
  return exponent == "" or exponent:match("^[eE][+-]?%d+$") ~= nil
end

--- The count as a whole number of 1 or more, or nil (blank is nil too).
--- No upper limit here; parse_columns applies M.MAX_COUNT.
function M.parse_count(text)
  local s = M.trim(text)
  if not is_decimal(s) then return nil end
  local value = tonumber(s)
  if not value then return nil end
  -- Whole, finite and fits an integer: inf, 1e300 and 0.5 all give nil.
  local whole = math.tointeger(value)
  if not whole or whole < 1 then return nil end
  return whole
end

--- True when the text is filled in but isn't a whole number of 1 or more.
--- Blank isn't invalid: a blank count is a missing count.
function M.is_invalid_count(text)
  local s = M.trim(text)
  return s ~= "" and M.parse_count(s) == nil
end

--- A valid count above M.MAX_COUNT.
function M.is_count_too_high(text)
  local n = M.parse_count(text)
  return n ~= nil and n > M.MAX_COUNT
end

-- Columns ------------------------------------------------------------

--- The two columns line by line, the shorter one padded with blank lines.
--- Returns a list of { asset = <raw line>, count = <raw line> }.
function M.pair_rows(assets, counts)
  local a, c = M.split_lines(assets), M.split_lines(counts)
  local rows = {}
  for i = 1, math.max(#a, #c) do
    rows[i] = { asset = a[i] or "", count = c[i] or "" }
  end
  return rows
end

local function invalid_list(entries)
  local lines = {}
  for i, e in ipairs(entries) do
    lines[i] = ("  %s  \u{2192}  \"%s\""):format(e.asset, e.value)
  end
  return table.concat(lines, "\n")
end

-- Titles and messages are V1's, word for word (InputParser.swift ParseError),
-- except "invalid": V1 offered to set those counts to 1 (Convert Time to Count,
-- removed 2026-11-25: a time like "10sec" doesn't say how many markers it needs).
-- "too_high" is new in the REAPER version.
local function parse_error(kind, data)
  if kind == "no_assets" then
    return { kind = kind, title = "No Assets",
      message = "Please paste asset names into the Assets column." }
  elseif kind == "no_counts" then
    return { kind = kind, title = "No Count Data",
      message = "No count information was found in the Count (Right) column.\n\n"
        .. "Please copy and paste the count data from the client's spreadsheet." }
  elseif kind == "incomplete" then
    local nums = {}
    for i, n in ipairs(data) do nums[i] = tostring(n) end
    return { kind = kind, title = "Incomplete Rows", lines = data,
      message = ("Row(s) %s have data in one column but not the other.\n\n"):format(table.concat(nums, ", "))
        .. "Please ensure each asset has a matching count." }
  elseif kind == "invalid" then
    local list = invalid_list(data)
    return { kind = kind, title = "Count Error", invalid = data,
      message = "The following asset(s) have invalid count values:\n\n"
        .. list .. "\n\n"
        .. "Counts must be whole numbers (1 or more). If a row lists a time "
        .. "(like \"10sec\") instead of a count, check the asset sheet for how many "
        .. "markers it needs and type that number into the Count column.\n\n"
        .. "The Row Check table shows these rows in red." }
  elseif kind == "too_high" then
    return { kind = kind, title = "Count Too High", invalid = data,
      message = ("The following asset(s) have a count above %d:\n\n"):format(M.MAX_COUNT)
        .. invalid_list(data) .. "\n\n"
        .. ("Each asset can have at most %d markers. Please check these counts."):format(M.MAX_COUNT) }
  end
  error("unknown parse error: " .. tostring(kind))
end

--- Pairs the columns and validates them. Lines are paired by their position in
--- the text box; only rows blank on both sides are skipped (V2 fix 2).
--- Returns rows ({ name, count } list), or nil and an error table
--- { kind, title, message, lines?, invalid? }.
function M.parse_columns(assets, counts)
  if is_blank(assets) then return nil, parse_error("no_assets") end
  if is_blank(counts) then return nil, parse_error("no_counts") end

  local pairs_, incomplete = {}, {}
  for i, row in ipairs(M.pair_rows(assets, counts)) do
    local a, c = M.trim(row.asset), M.trim(row.count)
    if a ~= "" or c ~= "" then
      if a == "" or c == "" then
        incomplete[#incomplete + 1] = i
      else
        pairs_[#pairs_ + 1] = { asset = a, count = c }
      end
    end
  end
  if #incomplete > 0 then return nil, parse_error("incomplete", incomplete) end

  local rows, invalid, too_high = {}, {}, {}
  for _, p in ipairs(pairs_) do
    local n = M.parse_count(p.count)
    if not n then
      invalid[#invalid + 1] = { asset = p.asset, value = p.count }
    elseif n > M.MAX_COUNT then
      too_high[#too_high + 1] = { asset = p.asset, value = p.count }
    else
      rows[#rows + 1] = { name = p.asset, count = n }
    end
  end
  if #invalid > 0 then return nil, parse_error("invalid", invalid) end
  if #too_high > 0 then return nil, parse_error("too_high", too_high) end
  return rows
end

--- "Clear Blanks": drops rows blank on both sides, keeping each side's text as typed.
function M.clear_blank_lines(assets, counts)
  local a, c = {}, {}
  for _, row in ipairs(M.pair_rows(assets, counts)) do
    if not is_blank(row.asset) or not is_blank(row.count) then
      a[#a + 1] = row.asset
      c[#c + 1] = row.count
    end
  end
  return table.concat(a, "\n"), table.concat(c, "\n")
end

--- The live problems, by 1-based line number (V2's red rows, V2 fix 3).
--- A filled-in count that isn't valid marks the count and its asset. When both
--- columns have content, a row filled in on one side only marks the filled side.
--- Returns { asset = {[line]=true}, count = {[line]=true}, problem = {[line]=text}, n = rows with problems }.
function M.row_errors(assets, counts)
  local errors = { asset = {}, count = {}, problem = {}, n = 0 }
  local both_filled = not is_blank(assets) and not is_blank(counts)
  for i, row in ipairs(M.pair_rows(assets, counts)) do
    local has_asset, has_count = not is_blank(row.asset), not is_blank(row.count)
    local problem
    if has_count and M.is_invalid_count(row.count) then
      errors.count[i] = true
      if has_asset then errors.asset[i] = true end
      problem = "Count isn't a whole number of 1 or more"
    elseif has_count and M.is_count_too_high(row.count) then
      errors.count[i] = true
      if has_asset then errors.asset[i] = true end
      problem = ("Count is above %d"):format(M.MAX_COUNT)
    elseif both_filled and has_asset ~= has_count then
      if has_asset then
        errors.asset[i] = true
        problem = "No count"
      else
        errors.count[i] = true
        problem = "No asset"
      end
    end
    if problem then
      errors.problem[i] = problem
      errors.n = errors.n + 1
    end
  end
  return errors
end

-- Paste cleanup -------------------------------------------------------

-- Strict tab-separated parse with spreadsheet quoting (PasteCleaner.parseQuoted):
-- a quoted field starts with ", doubles any " inside, and its closing quote must
-- be followed by a tab, a line break or the end. Returns nil otherwise.
-- A byte-wise scan is safe: ", tab and LF never occur inside multi-byte UTF-8.
local function parse_quoted(text)
  local rows, row = {}, {}
  local field = { parts = {}, quoted = false }
  local at_start, in_quotes = true, false
  local i, n = 1, #text
  while i <= n do
    local ch = text:sub(i, i)
    if in_quotes then
      if ch == '"' then
        if text:sub(i + 1, i + 1) == '"' then
          field.parts[#field.parts + 1] = '"'
          i = i + 1
        else
          in_quotes = false
          local after = text:sub(i + 1, i + 1)
          if not (after == "" or after == "\t" or after == "\n") then return nil end
        end
      else
        field.parts[#field.parts + 1] = ch
      end
    elseif ch == '"' and at_start then
      in_quotes, field.quoted, at_start = true, true, false
    elseif ch == "\t" then
      row[#row + 1] = field
      field, at_start = { parts = {}, quoted = false }, true
    elseif ch == "\n" then
      row[#row + 1] = field
      rows[#rows + 1] = row
      row, field, at_start = {}, { parts = {}, quoted = false }, true
    else
      field.parts[#field.parts + 1] = ch
      at_start = false
    end
    i = i + 1
  end
  if in_quotes then return nil end
  row[#row + 1] = field
  rows[#rows + 1] = row
  for _, r in ipairs(rows) do
    for _, f in ipairs(r) do f.value = table.concat(f.parts) end
  end
  return rows
end

-- A quoted cell's text on one line: breaks at the ends trimmed, inner ones a space.
local function unwrap(value)
  local parts = {}
  for line in (value .. "\n"):gmatch("(.-)\n") do
    local t = M.trim(line)
    if t ~= "" then parts[#parts + 1] = t end
  end
  return table.concat(parts, " ")
end

--- Tidies pasted text (V2 fix 4). Line endings become LF. If the text is
--- spreadsheet output with at least one quoted multi-line cell, each quoted cell
--- is unwrapped onto one line. Anything else only has its line endings changed,
--- so a name that just happens to contain quotes is left alone.
function M.clean_paste(pasted)
  local text = M.normalize(pasted)
  if not text:find('"', 1, true) then return text end
  local rows = parse_quoted(text)
  if not rows then return text end
  local multiline = false
  for _, r in ipairs(rows) do
    for _, f in ipairs(r) do
      if f.quoted and f.value:find("\n", 1, true) then multiline = true end
    end
  end
  if not multiline then return text end
  local out = {}
  for i, r in ipairs(rows) do
    local fields = {}
    for j, f in ipairs(r) do fields[j] = f.quoted and unwrap(f.value) or f.value end
    out[i] = table.concat(fields, "\t")
  end
  return table.concat(out, "\n")
end

-- Markers ------------------------------------------------------------

--- Marker names from the loaded rows. Names are never otherwise changed.
function M.make_names(rows)
  local names = {}
  for _, row in ipairs(rows) do
    if row.count == 1 then
      names[#names + 1] = row.name
    else
      for i = 1, row.count do names[#names + 1] = ("%s_%02d"):format(row.name, i) end
    end
  end
  return names
end

--- Project Details: total_assets (every name), primaries (one per row), variations.
function M.stats(rows)
  local total = 0
  for _, row in ipairs(rows) do total = total + row.count end
  return { total_assets = total, primaries = #rows, variations = total - #rows }
end

--- Marker k's position as the CSV wrote it: "HH:MM:00:00" (hours keep counting past 23).
function M.timecode(k)
  local minutes = M.FIRST_MINUTE + k - 1
  return ("%02d:%02d:00:00"):format(minutes // 60, minutes % 60)
end

--- Marker k's position in seconds.
function M.position(k)
  return (M.FIRST_MINUTE + k - 1) * 60
end

--- Every marker to add: the names, then `blanks` markers with empty names.
--- Returns a list of { number, name, pos, timecode }.
function M.plan_markers(names, blanks)
  local plan = {}
  for k = 1, #names + math.max(0, blanks or 0) do
    plan[k] = { number = k, name = names[k] or "", pos = M.position(k), timecode = M.timecode(k) }
  end
  return plan
end

local function csv_field(v)
  if v:find('[,"\r\n]') then return '"' .. (v:gsub('"', '""')) .. '"' end
  return v
end

--- The CSV the app writes, byte for byte (CRLF, quoted only when needed). The
--- script doesn't save it; it's here for the V1 parity tests and a possible
--- "also save the CSV" option.
function M.csv(names, blanks)
  local lines = { "#,Name,Start,Color\r\n" }
  for _, m in ipairs(M.plan_markers(names, blanks)) do
    lines[#lines + 1] = ("M%d,%s,%s,\r\n"):format(m.number, csv_field(m.name), m.timecode)
  end
  return table.concat(lines)
end

-- Form ---------------------------------------------------------------

-- Everything typed into the window plus the loaded preview (FormState.swift).
local Form = {}
Form.__index = Form

function M.new_form()
  return setmetatable({
    assets = "", counts = "", blank_text = "",
    loaded = nil,        -- { rows, names, stats, plan } after a successful load
    needs_reload = false,
    _errors_key = nil, _errors = nil,
  }, Form)
end

-- Editing either column clears the loaded preview (V2 fix 1).
function Form:_invalidate()
  if self.loaded then
    self.loaded = nil
    self.needs_reload = true
  end
end

function Form:set_assets(text)
  if text ~= self.assets then self.assets = text; self:_invalidate() end
end

function Form:set_counts(text)
  if text ~= self.counts then self.counts = text; self:_invalidate() end
end

--- Digits only, at most 4. Doesn't clear the preview.
function Form:set_blank_text(text)
  self.blank_text = text:gsub("%D", ""):sub(1, 4)
end

function Form:blank_markers()
  return math.min(tonumber(self.blank_text) or 0, M.MAX_BLANK_MARKERS)
end

function Form:can_load() return not is_blank(self.assets) end
function Form:can_add() return self.loaded ~= nil end

--- Cleans pasted spreadsheet text in both columns (on deactivate and before loading).
function Form:clean_columns()
  self:set_assets(M.clean_paste(self.assets))
  self:set_counts(M.clean_paste(self.counts))
end

--- Create Markers Preview. Returns nil once loaded, or the error to show.
function Form:load()
  self:clean_columns()
  local rows, err = M.parse_columns(self.assets, self.counts)
  if not rows then return err end
  local names = M.make_names(rows)
  -- plan: the preview's rows (names only, no blank markers), built once per load.
  self.loaded = { rows = rows, names = names, stats = M.stats(rows), plan = M.plan_markers(names, 0) }
  self.needs_reload = false
  return nil
end

function Form:clear_blanks()
  local a, c = M.clear_blank_lines(self.assets, self.counts)
  self:set_assets(a)
  self:set_counts(c)
end

function Form:clear_assets() self:set_assets("") end
function Form:clear_counts() self:set_counts("") end

function Form:stats()
  return self.loaded and self.loaded.stats or M.stats({})
end

function Form:names()
  return self.loaded and self.loaded.names or {}
end

--- Live row problems, on the cleaned text, recomputed only when a column changes.
function Form:row_errors()
  local key = self.assets .. "\0" .. self.counts
  if key ~= self._errors_key then
    local a, c = M.clean_paste(self.assets), M.clean_paste(self.counts)
    self._errors = M.row_errors(a, c)
    self._errors.rows = M.pair_rows(a, c)
    self._errors_key = key
  end
  return self._errors
end

-- Saved setup -----------------------------------------------------------

-- What was typed when markers were last added, saved in that project so the
-- window can bring it back. One line: "v1", the time, the Assets and Count
-- columns and the blank-marker count,
-- separated by tabs, with backslash escapes for backslash, newline, CR and tab.

local function esc(s)
  return (s:gsub("\\", "\\\\"):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t"))
end

local UNESC = { n = "\n", r = "\r", t = "\t", ["\\"] = "\\" }
local function unesc(s)
  return (s:gsub("\\(.)", UNESC))
end

--- The form's setup as one saved line; `when` is shown when it's brought back.
function M.encode_setup(form, when)
  return "v1\t" .. esc(when or "") .. "\t" .. esc(form.assets) .. "\t" .. esc(form.counts)
    .. "\t" .. form.blank_text
end

--- A saved line back as { when, assets, counts, blank_text }, or nil.
function M.decode_setup(s)
  if type(s) ~= "string" or s:sub(1, 3) ~= "v1\t" then return nil end
  local f = {}
  for field in (s .. "\t"):gmatch("(.-)\t") do f[#f + 1] = field end
  if #f < 5 then return nil end
  return { when = unesc(f[2]), assets = unesc(f[3]), counts = unesc(f[4]),
    blank_text = f[5]:gsub("%D", ""):sub(1, 4), }
end

--- Fills the form with a saved setup (the preview has to be created again).
function Form:apply_setup(setup)
  self:set_assets(setup.assets)
  self:set_counts(setup.counts)
  self:set_blank_text(setup.blank_text)
end

--- Changes whenever anything that's saved changes.
function Form:setup_key()
  return self.assets .. "\0" .. self.counts .. "\0" .. self.blank_text
end

----------------------------------------------------------------------
-- 2. REAPER helpers
----------------------------------------------------------------------

--- A project's file name, or "(unsaved project)".
function M.project_name(proj)
  local name = reaper.GetProjectName(proj)
  return name ~= "" and name or "(unsaved project)"
end

--- The active project tab: handle, display name and 1-based tab number.
function M.target_project()
  local proj = reaper.EnumProjects(-1)
  local name = M.project_name(proj)
  local tab, i = nil, 0
  while true do
    local p = reaper.EnumProjects(i)
    if not p then break end
    if p == proj then tab = i + 1; break end
    i = i + 1
  end
  return proj, name, tab
end

--- Existing markers (not regions) the new ones would sit among: between marker 1's
--- and marker `total`'s positions, or using one of the numbers 1..total.
function M.find_conflicts(proj, total)
  local first, last = M.position(1), M.position(total)
  local result = { in_range = 0, same_number = 0, any = 0 }
  local i = 0
  while true do
    local retval, isrgn, pos, _, _, number = reaper.EnumProjectMarkers3(proj, i)
    if retval == 0 then break end
    if not isrgn then
      local hit = false
      if pos >= first - 1e-9 and pos <= last + 1e-9 then
        result.in_range = result.in_range + 1; hit = true
      end
      if number >= 1 and number <= total then
        result.same_number = result.same_number + 1; hit = true
      end
      if hit then result.any = result.any + 1 end
    end
    i = i + 1
  end
  return result
end

--- Adds the planned markers to `proj` as one undo step. Color 0 is REAPER's
--- default marker color, like the app's blank Color column.
--- Returns added, renumbered (REAPER gave another number), failed.
--- How many markers (not regions) the project has.
function M.count_markers(proj)
  local n, i = 0, 0
  while true do
    local retval, isrgn = reaper.EnumProjectMarkers3(proj, i)
    if retval == 0 then break end
    if not isrgn then n = n + 1 end
    i = i + 1
  end
  return n
end

--- Deletes every marker in the project; regions stay. Returns how many.
local function delete_all_markers(proj)
  local total, _, _ = reaper.CountProjectMarkers(proj)
  local deleted = 0
  for i = total - 1, 0, -1 do
    local retval, isrgn = reaper.EnumProjectMarkers3(proj, i)
    if retval ~= 0 and not isrgn and reaper.DeleteProjectMarkerByIndex(proj, i) then
      deleted = deleted + 1
    end
  end
  return deleted
end

function M.add_markers(proj, plan, replace)
  local added, renumbered, failed, deleted = 0, 0, 0, 0
  reaper.Undo_BeginBlock2(proj)
  reaper.PreventUIRefresh(1)
  local ok, err = pcall(function()
    if replace then deleted = delete_all_markers(proj) end
    for _, m in ipairs(plan) do
      local got = reaper.AddProjectMarker2(proj, false, m.pos, 0, m.name, m.number, 0)
      if got < 0 then
        failed = failed + 1
      else
        added = added + 1
        if got ~= m.number then renumbered = renumbered + 1 end
      end
    end
  end)
  reaper.PreventUIRefresh(-1)
  local what = replace and ("M3: Replace %d markers with %d"):format(deleted, added)
    or ("M3: Add %d markers"):format(added)
  reaper.Undo_EndBlock2(proj, what .. " (Markers Generator)", -1)
  reaper.UpdateTimeline()
  if not ok then error(err, 0) end
  return added, renumbered, failed, deleted
end

if rawget(_G, "M3_MARKERS_GENERATOR_CORE") then return M end

----------------------------------------------------------------------
-- 3. Window (ReaImGui + the shared M3 look, _Lib/M3_UI.lua)
----------------------------------------------------------------------

local SCRIPT_TITLE = "M3 Markers Generator"

if not reaper.ImGui_GetBuiltinPath then
  reaper.ShowMessageBox(
    "M3 Markers Generator needs the ReaImGui extension.\n\n"
      .. "Install it with ReaPack:\n"
      .. "  Extensions > ReaPack > Browse packages > search 'ReaImGui'\n\n"
      .. "Then restart REAPER and run this script again.",
    "Missing ReaImGui", 0)
  return
end

package.path = reaper.ImGui_GetBuiltinPath() .. "/?.lua"
local ImGui = require "imgui" "0.10"

local SCRIPT_DIR = debug.getinfo(1, "S").source:match("@(.+[/\\])")
package.path = SCRIPT_DIR .. "../_Lib/?.lua;" .. SCRIPT_DIR .. "_Lib/?.lua;" .. package.path
local UI = require "M3_UI"
local T = UI.tokens

local MODAL_ID = "###m3_markers_generator_modal"

local ctx = ImGui.CreateContext(SCRIPT_TITLE)
UI.attach(ctx, ImGui)
local update_monitor = UI.update_monitor(debug.getinfo(1, "S").source:sub(2))
local clipper = ImGui.CreateListClipper(ctx)
ImGui.Attach(ctx, clipper)

-- Digits only in the blank-markers box.
local digits_only = ImGui.CreateFunctionFromEEL([[
  EventChar < '0' || EventChar > '9' ? EventChar = 0;
]])
ImGui.Attach(ctx, digits_only)

local form = M.new_form()
local ui = {
  preview_shown = false,
  toast = nil, toast_until = 0,
  popup = nil, popup_pending = false,
  pending_add = nil,   -- { proj, plan } while the overlap warning is open
  setup_proj = nil,    -- the project whose saved setup the form started from
  setup_key = nil,     -- form:setup_key() then; a change means it was edited
  restored = nil,      -- when the shown setup was saved, while it's unedited
}

-- The setup is saved in each project when markers are added (M.encode_setup),
-- in ProjExtState "M3_MarkersGenerator" / "setup".
local SETUP_SECTION = "M3_MarkersGenerator"

local function save_setup(proj)
  reaper.SetProjExtState(proj, SETUP_SECTION, "setup", M.encode_setup(form, os.date("%Y-%m-%d %H:%M")))
  ui.setup_proj, ui.setup_key, ui.restored = proj, form:setup_key(), nil
end

--- Shows a project's saved setup when the window opens, and when the active
--- tab changes while the form still holds what was brought back (nothing typed
--- since). Typed text is never replaced; a tab with nothing saved keeps the form.
local function follow_project()
  local proj = reaper.EnumProjects(-1)
  if proj == ui.setup_proj then return end
  if ui.setup_proj and form:setup_key() ~= ui.setup_key then return end
  ui.setup_proj = proj
  local _, saved = reaper.GetProjExtState(proj, SETUP_SECTION, "setup")
  local setup = M.decode_setup(saved)
  if setup then
    form:apply_setup(setup)
    form.needs_reload = false
    ui.restored = setup.when
  else
    ui.restored = nil   -- the form (if anything) isn't from this project
  end
  ui.setup_key = form:setup_key()
end

local function show_toast(text)
  ui.toast, ui.toast_until = text, reaper.time_precise() + 1.5
end

local function show_popup(popup)
  ui.popup, ui.popup_pending = popup, true
end

--- "Adds to: Song (tab 2)": the project the Add button adds to.
local function adds_to_text()
  local _, name, tab = M.target_project()
  return tab and ("Adds to: %s (tab %d)"):format(name, tab) or ("Adds to: " .. name)
end

-- Actions -------------------------------------------------------------

local function create_preview()
  local err = form:load()
  if not err then
    show_toast("Asset Data Successfully Uploaded")
  else
    show_popup({ kind = "problem", title = err.title, message = err.message })
  end
end

local function plural(n, word)
  return ("%d %s%s"):format(n, word, n == 1 and "" or "s")
end

local function do_add(proj, plan, replace)
  local ok, added, renumbered, failed, deleted = pcall(M.add_markers, proj, plan, replace)
  if not ok then
    show_popup({ kind = "problem", title = "Couldn't Add Markers",
      message = "REAPER reported an error while adding the markers:\n\n" .. tostring(added)
        .. "\n\nAny markers already added can be removed with one Undo." })
    return
  end
  if added > 0 then save_setup(proj) end
  local name = M.project_name(proj)
  local stats = form:stats()
  local blanks = #plan - #form:names()
  local lines = {
    (replace and ("Deleted %s and added %s to %s."):format(plural(deleted, "old marker"), plural(added, "marker"), name)
      or ("Added %s to %s."):format(plural(added, "marker"), name)), "",
    ("Asset markers: %d    Blank markers: %d"):format(#plan - blanks, blanks),
    ("From %s to %s"):format(plan[1].timecode, plan[#plan].timecode), "",
    ("Total Assets: %d\nPrimaries: %d"):format(stats.total_assets, stats.primaries),
  }
  if renumbered > 0 then
    lines[#lines + 1] = ""
    lines[#lines + 1] = ("REAPER gave %s a different number, because those numbers were already taken.")
      :format(plural(renumbered, "marker"))
  end
  if failed > 0 then
    lines[#lines + 1] = ""
    lines[#lines + 1] = ("REAPER couldn't add %s."):format(plural(failed, "marker"))
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "One Undo removes them all."
  show_popup({ kind = "added", title = "Markers Added", message = table.concat(lines, "\n"), proj = proj })
end

local function add_markers_clicked()
  if not form:can_add() then return end
  local proj = M.target_project()
  local plan = M.plan_markers(form:names(), form:blank_markers())
  if #plan == 0 then return end
  local c = M.find_conflicts(proj, #plan)
  if c.any == 0 then
    do_add(proj, plan)
    return
  end
  local lines = { "The active project already has:", "" }
  if c.in_range > 0 then
    lines[#lines + 1] = ("  \u{2022} %s between %s and %s"):format(
      plural(c.in_range, "marker"), plan[1].timecode, plan[#plan].timecode)
  end
  if c.same_number > 0 then
    -- REAPER keeps duplicate marker numbers (checked 2026-11-24); it doesn't renumber.
    lines[#lines + 1] = ("  \u{2022} %s numbered %s. REAPER keeps both, so those numbers will appear twice."):format(
      plural(c.same_number, "marker"), #plan == 1 and "1" or ("1\u{2013}" .. #plan))
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "Add the new markers anyway? Existing markers aren't changed or removed."
  ui.pending_add = { proj = proj, plan = plan }
  show_popup({ kind = "conflicts", title = "Markers Already There", message = table.concat(lines, "\n") })
end

local function add_anyway()
  local pending = ui.pending_add
  ui.pending_add = nil
  if not pending then return end
  if pending.proj ~= reaper.EnumProjects(-1) then
    show_popup({ kind = "problem", title = "Project Changed",
      message = "The active project tab changed since the warning.\n\n"
        .. "Check the \"Adds to\" line, then click the button again." })
    return
  end
  do_add(pending.proj, pending.plan, pending.replace)
end

--- Delete & Replace Current Markers: asks first when the project has markers.
local function replace_clicked()
  if not form:can_add() then return end
  local proj = M.target_project()
  local plan = M.plan_markers(form:names(), form:blank_markers())
  if #plan == 0 then return end
  local n = M.count_markers(proj)
  if n == 0 then
    do_add(proj, plan, true)
    return
  end
  ui.pending_add = { proj = proj, plan = plan, replace = true }
  show_popup({ kind = "replace", title = "Delete & Replace Markers?",
    message = ("Delete all %s in %s and add %s?\n\nRegions aren't touched. One Undo brings the old markers back.")
      :format(plural(n, "marker"), M.project_name(proj), plural(#plan, "new marker")) })
end

-- Help ------------------------------------------------------------------

-- The Quick Start Guide from the app (HelpSheet.swift), with the filename step
-- removed and the last step written for adding markers to the project.
local HELP = {
  { "1. Import Client Spreadsheet Info", {
    "Copy the asset name column (often labeled \"Filename\") from the client's spreadsheet and paste it into the Assets column of the Markers Generator (one per line).",
    "Copy the asset count column (often labeled \"Samples\") from the client's spreadsheet and paste it into the Count column of the Markers Generator (one per line).",
  } },
  { "2. Load Data", {
    "Click the Create Markers Preview button to load your data.",
    "Note: Both columns must have the same number of rows, and counts must be whole numbers (1 or higher). If an asset lists a time or length instead of a count (for example, a pose listed as \"10sec\"), check the asset sheet for how many markers it needs and type that number. The Markers Generator won't guess it.",
    "The Row Check table under the columns shows how the rows pair up. Rows with a problem are red.",
  } },
  { "3. Preview Your Markers (Optional)", {
    "Toggle Show Preview to see all generated Markers with the asset names and their numbered suffixes (e.g. SoundEffect_01) before you add them.",
  } },
  { "4. Add Markers to Project", {
    "Click Add Markers to Project to add them to the active project tab, or Delete & Replace Current Markers to delete every marker already there first (regions stay). Either way they go into the active project tab, shown on the \"Adds to\" line (in the top bar and under the button). The first marker goes at 10:00, then one every minute. One Undo removes them all.",
    "The window remembers what you typed for each project: after you add markers, open it again in the same project and the columns and options are back, ready to fix. Then click Delete & Replace Current Markers to swap the old markers for the corrected ones.",
  } },
}

-- Drawing ---------------------------------------------------------------

local function draw_wrapped(text, width)
  ImGui.PushTextWrapPos(ctx, ImGui.GetCursorPosX(ctx) + width)
  ImGui.Text(ctx, text)
  ImGui.PopTextWrapPos(ctx)
end

local function draw_popup()
  if ui.popup_pending then
    ImGui.OpenPopup(ctx, MODAL_ID)
    ui.popup_pending = false
  end
  local p = ui.popup
  if not p then return end

  local cx, cy = ImGui.Viewport_GetCenter(ImGui.GetWindowViewport(ctx))
  ImGui.SetNextWindowPos(ctx, cx, cy, ImGui.Cond_Appearing, 0.5, 0.5)
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_WindowPadding, 18, 14)
  local open = ImGui.BeginPopupModal(ctx, p.title .. MODAL_ID, nil, ImGui.WindowFlags_AlwaysAutoResize)
  ImGui.PopStyleVar(ctx)
  if not open then
    if p == ui.popup and not ui.popup_pending then ui.popup = nil end
    return
  end

  local close, after = false, nil
  if p.kind == "help" then
    for i, step in ipairs(HELP) do
      if i > 1 then ImGui.Dummy(ctx, 0, 6) end
      UI.push_font(ctx, "bold", UI.size.font + 1)
      ImGui.Text(ctx, step[1])
      UI.pop_font(ctx)
      for _, paragraph in ipairs(step[2]) do draw_wrapped(paragraph, 520) end
    end
    ImGui.Dummy(ctx, 0, 8)
    if UI.button(ctx, "Got it", 120, 30, "primary") then close = true end
  else
    draw_wrapped(p.message, 480)
    ImGui.Dummy(ctx, 0, 8)
    if p.kind == "conflicts" or p.kind == "replace" then
      local label = p.kind == "replace" and "Delete & Replace" or "Add Anyway"
      if UI.button(ctx, label, nil, 30, "primary") then close, after = true, add_anyway end
      ImGui.SameLine(ctx)
      if UI.button(ctx, "Cancel", 90, 30, "ghost") then close, ui.pending_add = true, nil end
    elseif p.kind == "added" then
      if UI.button(ctx, "Go to First Marker", nil, 30) then
        close = true
        after = function()
          if reaper.ValidatePtr(p.proj, "ReaProject*") then
            reaper.SetEditCurPos2(p.proj, M.position(1), true, false)
          end
        end
      end
      ImGui.SameLine(ctx)
      if UI.button(ctx, "OK", 120, 30, "primary") then close = true end
    else
      if UI.button(ctx, "OK", 120, 30, "primary") then close = true end
    end
  end
  -- Esc closes the popup (for the overlap warning it means Cancel).
  if not close and ImGui.IsKeyPressed(ctx, ImGui.Key_Escape, false) then
    close = true
    if p.kind == "conflicts" or p.kind == "replace" then ui.pending_add = nil end
  end

  if close then
    ImGui.CloseCurrentPopup(ctx)
    ui.popup = nil
  end
  ImGui.EndPopup(ctx)
  if after then after() end
end

local function draw_column(label, id, text, width, height, hint)
  ImGui.BeginGroup(ctx)
  UI.text_dim(ctx, label)
  local changed, new_text = ImGui.InputTextMultiline(ctx, id, text, width, height)
  -- The box keeps its own copy while it's being typed in, so pasted spreadsheet
  -- text is cleaned when the box loses focus; the cleaned text then shows.
  local done = ImGui.IsItemDeactivatedAfterEdit(ctx)
  if text == "" and not ImGui.IsItemActive(ctx) then
    local x, y = ImGui.GetItemRectMin(ctx)
    local px, py = ImGui.GetStyleVar(ctx, ImGui.StyleVar_FramePadding)
    ImGui.DrawList_AddText(ImGui.GetWindowDrawList(ctx), x + px, y + py, T.text_faint, hint)
  end
  ImGui.EndGroup(ctx)
  return new_text, done, changed
end

local function draw_asset_data()
  UI.section(ctx, "Asset data")
  local avail = ImGui.GetContentRegionAvail(ctx)
  local count_w, gap, height = 150, 8, 140
  local assets, assets_done = draw_column("Assets", "##assets", form.assets, avail - count_w - gap, height,
    "Hero_AutoAttack_Cast\nHero_AutoAttack_Hit\nHero_Skill_A_Cast\nHero_Skill_A_Hit")
  ImGui.SameLine(ctx, 0, gap)
  local counts, counts_done = draw_column("Count", "##counts", form.counts, count_w, height, "5\n3\n1\n2")
  form:set_assets(assets)
  form:set_counts(counts)
  if assets_done or counts_done then form:clean_columns() end

  ImGui.Dummy(ctx, 0, 2)
  ImGui.BeginDisabled(ctx, not form:can_load())
  if UI.button(ctx, "Create Markers Preview") then create_preview() end
  ImGui.EndDisabled(ctx)
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Clear Blanks", nil, nil, "ghost") then form:clear_blanks() end
  ImGui.SameLine(ctx, nil, 2)
  if UI.button(ctx, "Clear Assets", nil, nil, "ghost") then form:clear_assets() end
  ImGui.SameLine(ctx, nil, 2)
  if UI.button(ctx, "Clear Count", nil, nil, "ghost") then form:clear_counts() end
  if ui.restored and form:setup_key() == ui.setup_key then
    UI.text_faint(ctx, ("Brought back from the last time markers were added to this project%s.")
      :format(ui.restored ~= "" and (" (" .. ui.restored .. ")") or ""))
  end
end

--- Text in a table cell: red when `bad`, else `col` (default text).
local function cell(text, bad, col)
  ImGui.TableNextColumn(ctx)
  ImGui.TextColored(ctx, bad and T.error or col or T.text, text)
end

local function draw_row_check()
  if form.assets == "" and form.counts == "" then return end
  local errors = form:row_errors()
  local rows = errors.rows
  if errors.n == 0 then
    UI.section(ctx, "Row check", ("%s, no problems"):format(plural(#rows, "line")))
  else
    UI.section(ctx, "Row check", ("%s need attention"):format(plural(errors.n, "row")), T.error)
  end
  if UI.begin_table(ctx, "##rowcheck", 4, 120) then
    ImGui.TableSetupScrollFreeze(ctx, 0, 1)
    ImGui.TableSetupColumn(ctx, "Line", ImGui.TableColumnFlags_WidthFixed, 40)
    ImGui.TableSetupColumn(ctx, "Asset", ImGui.TableColumnFlags_WidthStretch)
    ImGui.TableSetupColumn(ctx, "Count", ImGui.TableColumnFlags_WidthFixed, 90)
    ImGui.TableSetupColumn(ctx, "Problem", ImGui.TableColumnFlags_WidthFixed, 250)
    UI.table_headers(ctx)
    ImGui.ListClipper_Begin(clipper, #rows)
    while ImGui.ListClipper_Step(clipper) do
      local first, last = ImGui.ListClipper_GetDisplayRange(clipper)
      for i = first + 1, last do
        local row, problem = rows[i], errors.problem[i]
        ImGui.TableNextRow(ctx)
        cell(tostring(i), problem, T.text_faint)
        cell(row.asset, errors.asset[i])
        cell(row.count, errors.count[i])
        cell(problem or "", problem)
      end
    end
    UI.end_table(ctx)
  end
end

local function draw_preview()
  local plan = form.loaded and form.loaded.plan or {}
  UI.section(ctx, "Markers preview",
    form:can_add() and plural(#plan, "marker") or "create the preview first")
  if UI.button(ctx, ui.preview_shown and "Hide Preview" or "Show Preview") then
    ui.preview_shown = not ui.preview_shown
  end
  if not ui.preview_shown then return end
  if UI.begin_table(ctx, "##preview", 3, 130) then
    ImGui.TableSetupScrollFreeze(ctx, 0, 1)
    ImGui.TableSetupColumn(ctx, "Marker", ImGui.TableColumnFlags_WidthFixed, 60)
    ImGui.TableSetupColumn(ctx, "Asset Name", ImGui.TableColumnFlags_WidthStretch)
    ImGui.TableSetupColumn(ctx, "Position", ImGui.TableColumnFlags_WidthFixed, 100)
    UI.table_headers(ctx)
    ImGui.ListClipper_Begin(clipper, #plan)
    while ImGui.ListClipper_Step(clipper) do
      local first, last = ImGui.ListClipper_GetDisplayRange(clipper)
      for i = first + 1, last do
        local m = plan[i]
        ImGui.TableNextRow(ctx)
        cell("M" .. m.number, false, T.text_faint)
        cell(m.name)
        cell(m.timecode, false, T.text_dim)
      end
    end
    UI.end_table(ctx)
  end
end

local function draw_details()
  local s = form:stats()
  UI.section(ctx, "Project details")
  UI.stats(ctx, {
    { "Total assets", s.total_assets }, { "Primaries", s.primaries }, { "Variations", s.variations },
  })
end

local function draw_options()
  UI.section(ctx, "Options")
  UI.label(ctx, "Insert blank markers (optional)")
  ImGui.SameLine(ctx)
  ImGui.SetNextItemWidth(ctx, 80)
  local _, text = ImGui.InputTextWithHint(ctx, "##blanks", "e.g. 10", form.blank_text,
    ImGui.InputTextFlags_CallbackCharFilter, digits_only)
  form:set_blank_text(text)
end

local function draw_add_button()
  ImGui.Dummy(ctx, 0, 8)
  local summary
  if form:can_add() then
    local n = #form:names() + form:blank_markers()
    summary = UI.summary_line({ adds_to_text(), plural(n, "marker"),
      n > 0 and (M.timecode(1) .. " \u{2013} " .. M.timecode(n)) or nil })
  else
    summary = UI.summary_line({ adds_to_text(), "Create Markers Preview first" })
  end
  -- Two buttons side by side; the summary line goes under both.
  local avail = ImGui.GetContentRegionAvail(ctx)
  local gap = 8
  local add_w = math.floor((avail - gap) / 2)
  local x = ImGui.GetCursorScreenPos(ctx)
  if UI.primary_action(ctx, "Add Markers to Project", form:can_add(), nil, { w = add_w }) then
    add_markers_clicked()
  end
  ImGui.SameLine(ctx, 0, gap)
  ImGui.BeginDisabled(ctx, not form:can_add())
  UI.push_font(ctx, "bold", UI.size.font + 1)
  ImGui.PushStyleVar(ctx, ImGui.StyleVar_FrameRounding, 6)
  local replace = UI.button(ctx, "Delete & Replace Current Markers", avail - add_w - gap, 40)
  ImGui.PopStyleVar(ctx)
  UI.pop_font(ctx)
  ImGui.EndDisabled(ctx)
  if replace and form:can_add() then replace_clicked() end
  UI.push_font(ctx, "regular", UI.size.small)
  local tw = ImGui.CalcTextSize(ctx, summary)
  local _, y = ImGui.GetCursorScreenPos(ctx)
  ImGui.SetCursorScreenPos(ctx, x + math.max(0, (avail - tw) / 2), y)
  ImGui.TextColored(ctx, T.text_dim, summary)
  UI.pop_font(ctx)
  if form.needs_reload and form:can_load() then
    UI.text_status(ctx, "The columns changed since the last preview. Click Create Markers Preview again to update it.", "warn")
  end
  if ui.toast and reaper.time_precise() < ui.toast_until then
    UI.text_status(ctx, ui.toast, "ok")
  else
    ui.toast = nil
  end
end

local function loop()
  follow_project()
  UI.push_theme(ctx)
  local visible, open, clicked = UI.begin_window(ctx, {
    update_monitor = update_monitor,
    title = "Markers Generator", id = SCRIPT_TITLE, context = adds_to_text(),
    w = 800, h = 780, min_w = 620, min_h = 480,
    icons = { { id = "help", icon = "info", tip = "Quick Start Guide" } },
  })
  if clicked == "help" then show_popup({ kind = "help", title = "Quick Start Guide" }) end
  if visible then
    draw_asset_data()
    draw_row_check()
    draw_preview()
    draw_details()
    draw_options()
    draw_add_button()
    draw_popup()
    UI.end_window(ctx)
  end
  UI.pop_theme(ctx)
  if open then reaper.defer(loop) end
end

reaper.defer(loop)
