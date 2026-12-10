-- M3_Setup_Markers Generator with Headers and Spacers.lua
--
-- M3_Markers Generator plus group lines: lays out the whole session, not just the
-- assets. Paste the asset names and counts from a client spreadsheet, then type
-- group lines into the Assets column: a symbol, then the name. !, @ and # start
-- a group, and set what follows the group's assets:
--
--   !NAME   --- NAME ---  ->  its assets  ->  _DEMO_<Name> + one empty minute  ->  spacer
--   @NAME   --- NAME ---  ->  its assets  ->  spacer
--   #NAME   --- NAME ---  ->  its assets
--
--   $NAME   ----- NAME -----  a section header, standing alone: it ends the group
--                             above it and starts none.
--   %NAME   - NAME -          a subheader inside the current group; the group
--                             carries on (its demo and spacer come after all of it).
--
-- The "Add demo markers" / "Add spacers" checkboxes turn those off for every group.
-- Group lines take no count: counts pair with the other Assets lines in order.
-- With no group lines it works exactly like M3_Markers Generator.
--
--   Names:   count 1 keeps the name; count N adds _01 .. _N (at least two digits).
--   Markers: M1 at 00:10:00:00, then one every minute, REAPER's default color
--            (Batch Color Markers colors them afterwards), then any blank markers.
--
-- Research and design: docs/research/Markers Generator.md ("group lines").
-- Based on M3_Setup_Markers Generator.lua (ported from Reaper Markers Generator V2).
-- Tests: "M3_Setup_Markers Generator with Headers and Spacers Tests.lua" (plain Lua 5.4).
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

-- Group lines ---------------------------------------------------------

--- What each group-line symbol does. The header marker is the name between
--- `dashes`. `level`:
---   "group":   starts a group; `demo` and `spacer` say what follows its assets.
---   "section": a standalone header. It ends the group above it and starts none,
---              so assets below it (up to the next group line) get nothing after them.
---   "sub":     a subheader inside the current group. The group carries on: its
---              demo and spacer still come after all its assets.
--- `label` is what Row Check shows for the line.
M.GROUP_SYMBOLS = {
  ["!"] = { level = "group",   dashes = "---",   demo = true,  spacer = true,  label = "Group (!: demo + spacer)" },
  ["@"] = { level = "group",   dashes = "---",   demo = false, spacer = true,  label = "Group (@: spacer)" },
  ["#"] = { level = "group",   dashes = "---",   demo = false, spacer = false, label = "Group (#: header only)" },
  ["$"] = { level = "section", dashes = "-----", demo = false, spacer = false, label = "Section header ($)" },
  ["%"] = { level = "sub",     dashes = "-",     demo = false, spacer = false, label = "Subheader (%)" },
}

--- A group line in the Assets column, after trimming: a symbol from
--- M.GROUP_SYMBOLS, then the name. Everything after the symbol is the name, as
--- typed; the header marker is the name between the symbol's dashes
--- (!NAME -> "--- NAME ---", $NAME -> "----- NAME -----", %NAME -> "- NAME -").
--- Returns the header, whether the group gets a demo marker and a spacer (the
--- checkboxes can still turn those off), and the symbol; or nil for any other
--- line: a lone symbol, or a line starting with dashes, is an asset.
function M.parse_group_line(line)
  local t = M.trim(line)
  local char = t:sub(1, 1)
  local symbol = M.GROUP_SYMBOLS[char]
  if not symbol then return nil end
  local name = M.trim(t:sub(2))
  if name == "" then return nil end
  return symbol.dashes .. " " .. name .. " " .. symbol.dashes, symbol.demo, symbol.spacer, char
end

function M.is_group_line(line)
  return M.parse_group_line(line) ~= nil
end

--- The name inside a header, whatever its dashes: "--- SKILL 01 ---" -> "SKILL 01".
function M.group_title(header)
  local t = M.trim(header)
  return M.trim(t:match("^%-+ (.*) %-+$") or t)
end

local function title_case(s)
  return (s:gsub("(%S)(%S*)", function(first, rest) return first:upper() .. rest:lower() end))
end

--- The demo marker for a group: "--- SKILL 01 ---" -> "_DEMO_Skill 01".
function M.demo_name(header)
  return "_DEMO_" .. title_case(M.group_title(header))
end

-- Columns ------------------------------------------------------------

--- The Assets lines in order, each with its count. Group lines take no count:
--- counts pair with the other Assets lines in order. Counts left over after
--- the last Assets line become rows with no asset. With no group lines this is
--- the same as pairing by line position (V2).
--- Returns a list of entries:
---   { kind = "group", line = n, text = <header>, level = "group"|"section"|"sub",
---     demo = bool, spacer = bool, symbol = "!", raw = <line as typed> }
---   (level, demo, spacer: what the line's symbol does; see M.GROUP_SYMBOLS)
---   { kind = "row",   line = n, asset = <raw line>, count = <raw line> }
--- `line` is the row's number in the Row Check table: its line in the Assets box,
--- or, for leftover counts, the numbers after the last Assets line.
function M.layout_rows(assets, counts)
  local a, c = M.split_lines(assets), M.split_lines(counts)
  local entries, k = {}, 0
  for i, line in ipairs(a) do
    local text, demo, spacer, symbol = M.parse_group_line(line)
    if text then
      entries[#entries + 1] = { kind = "group", line = i, text = text, level = M.GROUP_SYMBOLS[symbol].level,
                                demo = demo, spacer = spacer, symbol = symbol, raw = line }
    else
      k = k + 1
      entries[#entries + 1] = { kind = "row", line = i, asset = line, count = c[k] or "" }
    end
  end
  for j = k + 1, #c do
    entries[#entries + 1] = { kind = "row", line = #a + (j - k), asset = "", count = c[j] }
  end
  return entries
end

local function has_group_lines(assets)
  for _, line in ipairs(M.split_lines(assets)) do
    if M.is_group_line(line) then return true end
  end
  return false
end

--- The Count box as shown: an empty line beside each group line, so every count
--- sits beside its asset. `counts` holds the counts only (group lines take none).
--- Stops where the counts run out, so no empty lines are added after the last one.
function M.align_counts(counts, assets)
  if counts == "" or not has_group_lines(assets) then return counts end
  local a, c = M.split_lines(assets), M.split_lines(counts)
  local out, k = {}, 0
  for _, line in ipairs(a) do
    if k >= #c then break end
    if M.is_group_line(line) then
      out[#out + 1] = ""
    else
      k = k + 1
      out[#out + 1] = c[k]
    end
  end
  for j = k + 1, #c do out[#out + 1] = c[j] end
  return table.concat(out, "\n")
end

--- Back from the Count box as shown to the counts only: drops the empty lines
--- beside group lines. A count typed beside a group line is kept, so it moves
--- down to the next asset (a header can't have a count).
function M.unalign_counts(shown, assets)
  if not has_group_lines(assets) then return shown end
  local a, s = M.split_lines(assets), M.split_lines(shown)
  local out = {}
  for i, line in ipairs(s) do
    if not (i <= #a and M.is_group_line(a[i]) and is_blank(line)) then out[#out + 1] = line end
  end
  return table.concat(out, "\n")
end

local function invalid_list(entries)
  local lines = {}
  for i, e in ipairs(entries) do
    lines[i] = ("  %s  \u{2192}  \"%s\""):format(e.asset, e.value)
  end
  return table.concat(lines, "\n")
end

local GROUP_HINT = "\n\nGroup lines (starting with !, @, #, $ or %) don't take a count; the Count column "
  .. "keeps their line empty. The Row Check table shows which count goes with which asset."

-- Titles and messages are V1's, word for word (InputParser.swift ParseError),
-- except "invalid": V1 offered to set those counts to 1 (Convert Time to Count,
-- removed 2026-11-25: a time like "10sec" doesn't say how many markers it needs).
-- "too_high" and the group-line hint are new in the REAPER version.
local function parse_error(kind, data, with_group_hint)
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
        .. "Please ensure each asset has a matching count."
        .. (with_group_hint and GROUP_HINT or "") }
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

--- Pairs the columns and validates them. Rows blank on both sides are skipped
--- (V2 fix 2). Returns rows ({ name, count } list, assets only) plus, as the third
--- value, items: the group lines and assets in order
--- ({ kind = "group", text } / { kind = "asset", name, count }).
--- On a problem returns nil and an error table { kind, title, message, lines?, invalid? }.
function M.parse_columns(assets, counts)
  if is_blank(assets) then return nil, parse_error("no_assets") end
  if is_blank(counts) then return nil, parse_error("no_counts") end

  local entries, incomplete = {}, {}
  for _, e in ipairs(M.layout_rows(assets, counts)) do
    if e.kind == "group" then
      entries[#entries + 1] = e
    else
      local a, c = M.trim(e.asset), M.trim(e.count)
      if a ~= "" or c ~= "" then
        if a == "" or c == "" then
          incomplete[#incomplete + 1] = e.line
        else
          entries[#entries + 1] = { kind = "row", asset = a, count = c }
        end
      end
    end
  end
  if #incomplete > 0 then
    return nil, parse_error("incomplete", incomplete, has_group_lines(assets))
  end

  local rows, items, invalid, too_high = {}, {}, {}, {}
  for _, e in ipairs(entries) do
    if e.kind == "group" then
      items[#items + 1] = { kind = "group", text = e.text, level = e.level, demo = e.demo, spacer = e.spacer }
    else
      local n = M.parse_count(e.count)
      if not n then
        invalid[#invalid + 1] = { asset = e.asset, value = e.count }
      elseif n > M.MAX_COUNT then
        too_high[#too_high + 1] = { asset = e.asset, value = e.count }
      else
        rows[#rows + 1] = { name = e.asset, count = n }
        items[#items + 1] = { kind = "asset", name = e.asset, count = n }
      end
    end
  end
  if #invalid > 0 then return nil, parse_error("invalid", invalid) end
  if #too_high > 0 then return nil, parse_error("too_high", too_high) end
  return rows, nil, items
end

--- "Clear Blanks": drops rows blank on both sides, keeping each side's text as
--- typed. Group lines are always kept.
function M.clear_blank_lines(assets, counts)
  local a, c = {}, {}
  for _, e in ipairs(M.layout_rows(assets, counts)) do
    if e.kind == "group" then
      a[#a + 1] = e.raw
    elseif not is_blank(e.asset) or not is_blank(e.count) then
      a[#a + 1] = e.asset
      c[#c + 1] = e.count
    end
  end
  return table.concat(a, "\n"), table.concat(c, "\n")
end

--- The live problems, by Row Check line number (V2's red rows, V2 fix 3).
--- A filled-in count that isn't valid marks the count and its asset. When both
--- columns have content, a row filled in on one side only marks the filled side.
--- Group lines are never problems.
--- Returns { asset = {[line]=true}, count = {[line]=true}, problem = {[line]=text},
---           n = rows with problems, groups = group lines, rows = layout entries }.
function M.row_errors(assets, counts)
  local errors = { asset = {}, count = {}, problem = {}, n = 0, groups = 0 }
  local both_filled = not is_blank(assets) and not is_blank(counts)
  local entries = M.layout_rows(assets, counts)
  for _, e in ipairs(entries) do
    if e.kind == "group" then
      errors.groups = errors.groups + 1
    else
      local i = e.line
      local has_asset, has_count = not is_blank(e.asset), not is_blank(e.count)
      local problem
      if has_count and M.is_invalid_count(e.count) then
        errors.count[i] = true
        if has_asset then errors.asset[i] = true end
        problem = "Count isn't a whole number of 1 or more"
      elseif has_count and M.is_count_too_high(e.count) then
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
  end
  errors.rows = entries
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

--- The time of minute slot k as the CSV wrote it: "HH:MM:00:00" (hours keep
--- counting past 23). Slot 1 is 00:10:00:00.
function M.timecode(k)
  local minutes = M.FIRST_MINUTE + k - 1
  return ("%02d:%02d:00:00"):format(minutes // 60, minutes % 60)
end

--- Minute slot k's position in seconds.
function M.position(k)
  return (M.FIRST_MINUTE + k - 1) * 60
end

--- Markers Generator's plan: the names, then `blanks` markers with empty names,
--- one per minute. Kept for the V1 parity tests (plan_layout matches it when
--- there are no group lines). Returns a list of { number, name, pos, timecode }.
function M.plan_markers(names, blanks)
  local plan = {}
  for k = 1, #names + math.max(0, blanks or 0) do
    plan[k] = { number = k, name = names[k] or "", pos = M.position(k), timecode = M.timecode(k) }
  end
  return plan
end

--- Every marker to add, in order, one minute apart from 10:00:
---   for each group line: its header; its assets; if add_demos and the group
---   takes a demo (item.demo), _DEMO_<Name> followed by one empty minute; then,
---   unless add_spacers is false or the group takes no spacer (item.spacer), a
---   spacer (empty name). Without the spacer, the next header follows straight on.
--- A missing item.demo / item.spacer counts as true, and a missing item.level
--- as "group" (a ! group).
--- A section header (level "section", $) ends the group above it, like a group
--- line, but starts none: assets below it get nothing after them until the next
--- group line. A subheader (level "sub", %) is added where it stands and changes
--- nothing else: the current group carries on, and its demo and spacer come after
--- all its assets.
--- A group with no assets is just its header. Assets above the first group
--- line, or a list with no group lines, are laid out as in Markers Generator.
--- Then `blanks` blank markers.
--- Returns a list of { number, name, kind, slot, pos, timecode }, kind being
--- "header", "asset", "demo", "spacer" or "blank". Demo entries also have
--- gap_timecode, the empty minute after them.
function M.plan_layout(items, blanks, add_demos, add_spacers)
  local plan, slot = {}, 0
  local function add(name, kind)
    slot = slot + 1
    local m = { number = #plan + 1, name = name, kind = kind, slot = slot,
                pos = M.position(slot), timecode = M.timecode(slot) }
    plan[#plan + 1] = m
    return m
  end
  local group, group_assets = nil, 0
  local function close_group()
    if group and group_assets > 0 then
      if add_demos and group.demo ~= false then
        local demo = add(M.demo_name(group.text), "demo")
        slot = slot + 1   -- one empty minute for the demo
        demo.gap_timecode = M.timecode(slot)
      end
      if add_spacers ~= false and group.spacer ~= false then add("", "spacer") end
    end
  end
  for _, item in ipairs(items) do
    if item.kind == "group" and item.level == "sub" then
      add(item.text, "header")
    elseif item.kind == "group" then
      close_group()
      add(item.text, "header")
      if item.level == "section" then group = nil else group = item end
      group_assets = 0
    else
      for _, name in ipairs(M.make_names({ item })) do add(name, "asset") end
      group_assets = group_assets + 1
    end
  end
  close_group()
  for _ = 1, math.max(0, blanks or 0) do add("", "blank") end
  return plan
end

--- How many of each kind a plan has: { header=, asset=, demo=, spacer=, blank= }.
function M.plan_counts(plan)
  local counts = { header = 0, asset = 0, demo = 0, spacer = 0, blank = 0 }
  for _, m in ipairs(plan) do counts[m.kind] = counts[m.kind] + 1 end
  return counts
end

local function csv_field(v)
  if v:find('[,"\r\n]') then return '"' .. (v:gsub('"', '""')) .. '"' end
  return v
end

--- The CSV the app writes, byte for byte (CRLF, quoted only when needed). The
--- script doesn't save it; it's here for the V1 parity tests.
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
    add_demos = true,
    add_spacers = true,
    loaded = nil,        -- { rows, items, names, stats, groups, plans } after a successful load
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

--- The Count box's text: the counts with an empty line beside each group line.
function Form:counts_shown()
  return M.align_counts(self.counts, self.assets)
end

--- An edit in the Count box: store the counts without the empty lines.
function Form:set_counts_shown(text)
  self:set_counts(M.unalign_counts(text, self.assets))
end

--- Digits only, at most 4. Doesn't clear the preview.
function Form:set_blank_text(text)
  self.blank_text = text:gsub("%D", ""):sub(1, 4)
end

function Form:blank_markers()
  return math.min(tonumber(self.blank_text) or 0, M.MAX_BLANK_MARKERS)
end

--- "Add demo markers". Doesn't clear the preview; the plan follows it.
function Form:set_add_demos(on)
  self.add_demos = on and true or false
end

--- "Add spacers". Doesn't clear the preview; the plan follows it.
function Form:set_add_spacers(on)
  self.add_spacers = on and true or false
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
  local rows, err, items = M.parse_columns(self.assets, self.counts)
  if not rows then return err end
  items = items or {}
  local groups = 0
  for _, item in ipairs(items) do
    if item.kind == "group" then groups = groups + 1 end
  end
  self.loaded = { rows = rows, items = items, names = M.make_names(rows), stats = M.stats(rows),
                  groups = groups, plans = {} }
  self.needs_reload = false
  return nil
end

--- The markers to add, for the current "Add demo markers" and "Add spacers"
--- settings. With include_blanks, the blank markers from the field go at the end.
--- Cached per setting until the next load.
function Form:plan(include_blanks)
  if not self.loaded then return {} end
  local blanks = include_blanks and self:blank_markers() or 0
  local key = ("%s:%s:%d"):format(tostring(self.add_demos), tostring(self.add_spacers), blanks)
  local plans = self.loaded.plans
  if not plans[key] then
    plans[key] = M.plan_layout(self.loaded.items, blanks, self.add_demos, self.add_spacers)
  end
  return plans[key]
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

function Form:groups()
  return self.loaded and self.loaded.groups or 0
end

function Form:names()
  return self.loaded and self.loaded.names or {}
end

--- Live row problems, on the cleaned text, recomputed only when a column changes.
function Form:row_errors()
  local key = self.assets .. "\0" .. self.counts
  if key ~= self._errors_key then
    self._errors = M.row_errors(M.clean_paste(self.assets), M.clean_paste(self.counts))
    self._errors_key = key
  end
  return self._errors
end

-- Saved setup -----------------------------------------------------------

-- What was typed when markers were last added, saved in that project so the
-- window can bring it back. One line: "v1", the time, the Assets and Count
-- columns and the blank-marker count, demo markers and spacers (1 or 0),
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
    .. "\t" .. (form.add_demos and "1" or "0") .. "\t" .. (form.add_spacers and "1" or "0")
end

--- A saved line back as { when, assets, counts, blank_text, add_demos, add_spacers }, or nil.
function M.decode_setup(s)
  if type(s) ~= "string" or s:sub(1, 3) ~= "v1\t" then return nil end
  local f = {}
  for field in (s .. "\t"):gmatch("(.-)\t") do f[#f + 1] = field end
  if #f < 5 then return nil end
  return { when = unesc(f[2]), assets = unesc(f[3]), counts = unesc(f[4]),
    blank_text = f[5]:gsub("%D", ""):sub(1, 4),
    add_demos = f[6] ~= "0", add_spacers = f[7] ~= "0", }
end

--- Fills the form with a saved setup (the preview has to be created again).
function Form:apply_setup(setup)
  self:set_assets(setup.assets)
  self:set_counts(setup.counts)
  self:set_blank_text(setup.blank_text)
  self:set_add_demos(setup.add_demos ~= false)
  self:set_add_spacers(setup.add_spacers ~= false)
end

--- Changes whenever anything that's saved changes.
function Form:setup_key()
  return self.assets .. "\0" .. self.counts .. "\0" .. self.blank_text
    .. "\0" .. tostring(self.add_demos) .. tostring(self.add_spacers)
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

--- Existing markers (not regions) the planned ones would sit among: between the
--- first and last planned positions, or using one of the numbers 1..#plan.
function M.find_conflicts(proj, plan)
  local first, last, total = plan[1].pos, plan[#plan].pos, #plan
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
--- default marker color; Batch Color Markers colors them afterwards.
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
  reaper.Undo_EndBlock2(proj, what .. " (Markers Generator with Headers and Spacers)", -1)
  reaper.UpdateTimeline()
  if not ok then error(err, 0) end
  return added, renumbered, failed, deleted
end

if rawget(_G, "M3_MARKERS_GENERATOR_CORE") then return M end

----------------------------------------------------------------------
-- 3. Window (ReaImGui + the shared M3 look, _Lib/M3_UI.lua)
----------------------------------------------------------------------

local SCRIPT_TITLE = "M3 Markers Generator with Headers and Spacers"
local EXT_SECTION  = "M3_MarkersGeneratorHeadersSpacers"

if not reaper.ImGui_GetBuiltinPath then
  reaper.ShowMessageBox(
    SCRIPT_TITLE .. " needs the ReaImGui extension.\n\n"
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

local MODAL_ID = "###m3_markers_generator_hs_modal"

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
do
  local demos = reaper.GetExtState(EXT_SECTION, "add_demos")
  if demos ~= "" then form:set_add_demos(demos == "1") end
  local spacers = reaper.GetExtState(EXT_SECTION, "add_spacers")
  if spacers ~= "" then form:set_add_spacers(spacers == "1") end
end
local ui = {
  preview_shown = false,
  toast = nil, toast_until = 0,
  popup = nil, popup_pending = false,
  pending_add = nil,   -- { proj, plan } while the overlap warning is open
  setup_proj = nil,    -- the project whose saved setup the form started from
  setup_key = nil,     -- form:setup_key() then; a change means it was edited
  restored = nil,      -- when the shown setup was saved, while it's unedited
  preview_src = nil, preview_rows = {},
}

-- The setup is saved in each project when markers are added (M.encode_setup),
-- in ProjExtState EXT_SECTION / "setup".
local SETUP_SECTION = EXT_SECTION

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
  local k = M.plan_counts(plan)
  local lines = {
    (replace and ("Deleted %s and added %s to %s."):format(plural(deleted, "old marker"), plural(added, "marker"), name)
      or ("Added %s to %s."):format(plural(added, "marker"), name)), "",
    ("Headers: %d    Asset markers: %d    Demo markers: %d"):format(k.header, k.asset, k.demo),
    ("Spacers: %d    Blank markers: %d"):format(k.spacer, k.blank),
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
  lines[#lines + 1] = "One Undo removes them all. Run Batch Color Markers to color them."
  show_popup({ kind = "added", title = "Markers Added", message = table.concat(lines, "\n"), proj = proj })
end

local function add_markers_clicked()
  if not form:can_add() then return end
  local proj = M.target_project()
  local plan = form:plan(true)
  if #plan == 0 then return end
  local c = M.find_conflicts(proj, plan)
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
  local plan = form:plan(true)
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
-- removed, a step for group lines, and the last step written for adding markers.
local HELP = {
  { "1. Import Client Spreadsheet Info", {
    "Copy the asset name column (often labeled \"Filename\") from the client's spreadsheet and paste it into the Assets column of the Markers Generator (one per line).",
    "Copy the asset count column (often labeled \"Samples\") from the client's spreadsheet and paste it into the Count column of the Markers Generator (one per line).",
  } },
  { "2. Add Group Lines", {
    "In the Assets column, type a group line wherever a new group starts: a symbol, then the name. The header marker is the name between three dashes, so !SKILL 01 becomes --- SKILL 01 ---. The symbol sets what the group gets after its assets:",
    "!NAME: a demo marker with one empty minute after it, then a spacer.",
    "@NAME: a spacer only (no demo marker).",
    "#NAME: nothing; just the header and its assets.",
    "Two more header lines don't start a group:",
    "$NAME: a section header, ----- NAME -----, standing alone. It ends the group above it (that group's demo marker and spacer come first) and adds nothing after itself.",
    "%NAME: a subheader, - NAME -, inside the current group. The group carries on: its demo marker and spacer still come after all its assets, under every subheader.",
    "Group lines don't take a count. The Count column shows an empty line beside each group line, so every count stays beside its asset. Paste the counts as they are: the empty lines are added for you, and the counts below shift down as you type a group line.",
    "Unchecking Add demo markers or Add spacers turns those off for every group. The demo marker is named from the header: !SKILL 01 gives _DEMO_Skill 01.",
    "A group line with no assets under it is just a header.",
    "Markers keep REAPER's default color. Run Batch Color Markers afterwards to color them.",
  } },
  { "3. Load Data", {
    "Click the Create Markers Preview button to load your data.",
    "Note: Each asset needs a matching count, and counts must be whole numbers (1 or higher). If an asset lists a time or length instead of a count (for example, a pose listed as \"10sec\"), check the asset sheet for how many markers it needs and type that number. The Markers Generator won't guess it.",
    "The Row Check table under the columns shows how the rows pair up. Rows with a problem are red.",
  } },
  { "4. Preview Your Markers (Optional)", {
    "Toggle Show Preview to see every marker that will be added: headers, assets with their numbered suffixes (e.g. SoundEffect_01), demo markers and spacers.",
  } },
  { "5. Add Markers to Project", {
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
      for _, paragraph in ipairs(step[2]) do draw_wrapped(paragraph, 540) end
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

local function draw_column(label, id, text, width, height, hint, legend)
  ImGui.BeginGroup(ctx)
  UI.text_dim(ctx, label)
  if legend then
    ImGui.SameLine(ctx, nil, 10)
    UI.text_faint(ctx, legend)
  end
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
  local count_w, gap, height = 150, 8, 160
  local assets, assets_done = draw_column("Assets", "##assets", form.assets,
    avail - count_w - gap, height,
    "!AUTO ATTACKS\nHero_AutoAttack_Cast\nHero_AutoAttack_Hit\n!SKILL 01\nHero_Skill_A_Cast",
    "! demo + spacer   @ spacer   # header only   $ section   % subheader")
  form:set_assets(assets)
  ImGui.SameLine(ctx, 0, gap)
  -- The Count box shows an empty line beside each group line (align_counts), so
  -- every count sits beside its asset. While you type a group line into Assets,
  -- the counts below it shift down live. An edit here is stored without them.
  local counts, counts_done, counts_changed = draw_column("Count", "##counts", form:counts_shown(),
    count_w, height, "\n\n5\n3\n\n1")
  if counts_changed then form:set_counts_shown(counts) end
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
  local groups = errors.groups > 0 and (", %s"):format(plural(errors.groups, "group line")) or ""
  if errors.n == 0 then
    UI.section(ctx, "Row check",
      ("%s%s, no problems"):format(plural(#rows - errors.groups, "line"), groups))
  else
    UI.section(ctx, "Row check",
      ("%s need attention%s"):format(plural(errors.n, "row"), groups), T.error)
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
      for r = first + 1, last do
        local row = rows[r]
        local i = row.line
        ImGui.TableNextRow(ctx)
        if row.kind == "group" then
          cell(tostring(i), false, T.text_faint)
          cell(row.text, false, T.accent_hover)
          cell("\u{2014}", false, T.text_faint)
          cell(M.GROUP_SYMBOLS[row.symbol].label, false, T.text_dim)
        else
          local problem = errors.problem[i]
          cell(tostring(i), problem, T.text_faint)
          cell(row.asset, errors.asset[i])
          cell(row.count, errors.count[i])
          cell(problem or "", problem)
        end
      end
    end
    UI.end_table(ctx)
  end
end

-- Preview rows: every planned marker, plus a row for each demo's empty minute.
local function preview_rows(plan)
  if ui.preview_src ~= plan then
    local rows = {}
    for _, m in ipairs(plan) do
      rows[#rows + 1] = m
      if m.gap_timecode then rows[#rows + 1] = { gap = true, timecode = m.gap_timecode } end
    end
    ui.preview_src, ui.preview_rows = plan, rows
  end
  return ui.preview_rows
end

local function draw_preview()
  local plan = form:plan(false)
  local rows = preview_rows(plan)
  UI.section(ctx, "Markers preview",
    form:can_add() and plural(#plan, "marker") or "create the preview first")
  if UI.button(ctx, ui.preview_shown and "Hide Preview" or "Show Preview") then
    ui.preview_shown = not ui.preview_shown
  end
  if not ui.preview_shown then return end
  if UI.begin_table(ctx, "##preview", 3, 150) then
    ImGui.TableSetupScrollFreeze(ctx, 0, 1)
    ImGui.TableSetupColumn(ctx, "Marker", ImGui.TableColumnFlags_WidthFixed, 60)
    ImGui.TableSetupColumn(ctx, "Name", ImGui.TableColumnFlags_WidthStretch)
    ImGui.TableSetupColumn(ctx, "Position", ImGui.TableColumnFlags_WidthFixed, 100)
    UI.table_headers(ctx)
    ImGui.ListClipper_Begin(clipper, #rows)
    while ImGui.ListClipper_Step(clipper) do
      local first, last = ImGui.ListClipper_GetDisplayRange(clipper)
      for i = first + 1, last do
        local m = rows[i]
        ImGui.TableNextRow(ctx)
        if m.gap then
          cell("", false)
          cell("(empty minute for the demo)", false, T.text_faint)
          cell(m.timecode, false, T.text_faint)
        else
          cell("M" .. m.number, false, T.text_faint)
          if m.kind == "spacer" then
            cell("(spacer)", false, T.text_faint)
          else
            cell(m.name, false, m.kind == "header" and T.accent_hover or nil)
          end
          cell(m.timecode, false, T.text_dim)
        end
      end
    end
    UI.end_table(ctx)
  end
  local blanks = form:blank_markers()
  if blanks > 0 then
    UI.text_faint(ctx, ("Then %s after these."):format(plural(blanks, "blank marker")))
  end
end

local function draw_details()
  local s = form:stats()
  UI.section(ctx, "Project details")
  UI.stats(ctx, {
    { "Total assets", s.total_assets }, { "Primaries", s.primaries }, { "Variations", s.variations },
    { "Groups", form:groups() },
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
  ImGui.SameLine(ctx, 0, 30)
  local changed, on = UI.checkbox(ctx, "Add demo markers", form.add_demos)
  if changed then
    form:set_add_demos(on)
    reaper.SetExtState(EXT_SECTION, "add_demos", on and "1" or "0", true)
  end
  ImGui.SameLine(ctx, 0, 20)
  local spacers_changed, spacers_on = UI.checkbox(ctx, "Add spacers", form.add_spacers)
  if spacers_changed then
    form:set_add_spacers(spacers_on)
    reaper.SetExtState(EXT_SECTION, "add_spacers", spacers_on and "1" or "0", true)
  end
end

local function draw_add_button()
  ImGui.Dummy(ctx, 0, 8)
  local summary
  if form:can_add() then
    local plan = form:plan(true)
    local n = #plan
    summary = UI.summary_line({ adds_to_text(), plural(n, "marker"),
      n > 0 and (plan[1].timecode .. " \u{2013} " .. plan[n].timecode) or nil })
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
    title = "Markers Generator with Headers and Spacers", id = SCRIPT_TITLE, context = adds_to_text(),
    w = 840, h = 840, min_w = 660, min_h = 520,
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
