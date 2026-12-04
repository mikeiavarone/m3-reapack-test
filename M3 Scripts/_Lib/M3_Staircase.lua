--[[
  M3_Staircase.lua: shared core for the "Sort Selected Items By Starting
  Position Across Tracks" scripts in M3 Organize.

  local S = dofile(lib .. "M3_Staircase.lua")
  S.run({ mode = "down" })                     -- Continuous Downward
  S.run({ mode = "down", split_muted = true }) -- Separate Muted Items Continuous Downward
  S.run({ mode = "loop" })                     -- Loop Within First and Last Item

  Rules shared by every mode:
  - Steps follow start-time order. Equal starts keep the original track order.
  - Crossfade groups: items on the same track that overlap each other (including
    chains, A over B over C) move together as one step, so their crossfades are
    kept. Items that only touch edge to edge are separate steps. Items on
    different tracks are never grouped.
  - It never creates an overlap. A step that would land on another item skips to
    the next free track.
  - Locked items, and any group containing one, stay where they are.

  "down": each step goes one track lower than the last, starting at the topmost
  track that holds a selected item. Folder parent tracks and tracks hidden in the
  arrange view are skipped. New tracks are added at the end of the project.
  With split_muted, unmuted groups come first, then one empty track, then the
  muted groups. A group with any unmuted item counts as unmuted.

  "loop": steps are dealt out across the tracks the selected items already use,
  wrapping back to the top one. A step that fits on none of them goes on a new
  track inserted just below the last of them, which then joins the loop.

  plan() and groups() make no reaper.* calls; run() does the REAPER work.
  Tests: "_Tests/M3_Staircase Tests.lua".
]]

local S = {}

S.EPS = 0.0001 -- items that only touch edge to edge don't count as overlapping

function S.overlaps(s1, e1, s2, e2)
  return s1 < e2 - S.EPS and s2 < e1 - S.EPS
end

-- items: { start, finish, src (track index from 0), muted, fixed }
-- Returns groups: { members = {item indexes}, start, finish, src, muted, fixed }
function S.groups(items)
  local by_track, srcs = {}, {}
  for i, it in ipairs(items) do
    if not by_track[it.src] then by_track[it.src] = {} srcs[#srcs + 1] = it.src end
    table.insert(by_track[it.src], i)
  end
  table.sort(srcs)
  local groups = {}
  for _, src in ipairs(srcs) do
    local list = by_track[src]
    table.sort(list, function(a, b)
      if items[a].start ~= items[b].start then return items[a].start < items[b].start end
      return a < b
    end)
    local g
    for _, i in ipairs(list) do
      local it = items[i]
      if g and it.start < g.finish - S.EPS then
        table.insert(g.members, i)
        if it.finish > g.finish then g.finish = it.finish end
      else
        g = { members = { i }, start = it.start, finish = it.finish, src = src, muted = true, fixed = false }
        groups[#groups + 1] = g
      end
      if not it.muted then g.muted = false end
      if it.fixed then g.fixed = true end
    end
  end
  return groups
end

local function by_start(a, b)
  if a.start ~= b.start then return a.start < b.start end
  if a.src ~= b.src then return a.src < b.src end
  return a.members[1] < b.members[1]
end

--[[
  items: see S.groups.
  tracks[idx] (idx from 0) = { skip = bool, intervals = { {s, e}, ... } } for each
  existing track from the topmost selected one down; intervals are the unselected
  items on it.
  ntracks: the project's track count.
  opts: { mode = "down" | "loop", split_muted = bool }

  Returns plan = {
    dest      = track index per item. Indexes >= ntracks are new tracks: the k-th
                new track is ntracks + k - 1,
    new       = how many new tracks to insert,
    new_after = insert them after this existing track index,
    groups    = the groups (steps),
  }
]]
function S.plan(items, tracks, ntracks, opts)
  opts = opts or {}
  local groups = S.groups(items)
  local first
  for _, it in ipairs(items) do
    if not first or it.src < first then first = it.src end
  end

  local blocked = {}
  local function block(idx, s, e)
    blocked[idx] = blocked[idx] or {}
    table.insert(blocked[idx], { s, e })
  end
  for idx = 0, ntracks - 1 do
    for _, iv in ipairs((tracks[idx] or {}).intervals or {}) do block(idx, iv[1], iv[2]) end
  end

  local dest, moving, muted = {}, {}, {}
  for _, g in ipairs(groups) do
    if g.fixed then
      for _, i in ipairs(g.members) do dest[i] = g.src end
      block(g.src, g.start, g.finish)
    elseif opts.split_muted and g.muted then
      table.insert(muted, g)
    else
      table.insert(moving, g)
    end
  end
  table.sort(moving, by_start)
  table.sort(muted, by_start)

  local function fits(idx, g)
    for _, iv in ipairs(blocked[idx] or {}) do
      if S.overlaps(g.start, g.finish, iv[1], iv[2]) then return false end
    end
    return true
  end
  local function put(g, idx)
    for _, i in ipairs(g.members) do dest[i] = idx end
    block(idx, g.start, g.finish)
  end

  local new, new_after = 0, ntracks - 1

  if opts.mode == "loop" then
    local loop, seen = {}, {}
    for _, g in ipairs(groups) do
      if not seen[g.src] then seen[g.src] = true loop[#loop + 1] = g.src end
    end
    table.sort(loop)
    new_after = loop[#loop]
    local pos = 1
    for _, g in ipairs(moving) do
      local placed
      for k = 0, #loop - 1 do
        local p = (pos - 1 + k) % #loop + 1
        if fits(loop[p], g) then placed = p break end
      end
      if not placed then
        new = new + 1
        loop[#loop + 1] = ntracks + new - 1
        placed = #loop
      end
      put(g, loop[placed])
      pos = placed % #loop + 1
    end
  else
    local cursor, last = first, -1
    local function place(g)
      while cursor < ntracks and ((tracks[cursor] or {}).skip or not fits(cursor, g)) do
        cursor = cursor + 1
      end
      put(g, cursor)
      if cursor > last then last = cursor end
      cursor = cursor + 1
    end
    for _, g in ipairs(moving) do place(g) end
    if #moving > 0 and #muted > 0 then cursor = cursor + 1 end
    for _, g in ipairs(muted) do place(g) end
    new = math.max(0, last - ntracks + 1)
  end

  return { dest = dest, new = new, new_after = new_after, groups = groups }
end

----------------------------------------------------------------------
-- REAPER
----------------------------------------------------------------------

function S.run(opts)
  local r = reaper
  local n = r.CountSelectedMediaItems(0)
  if n == 0 then
    r.ShowMessageBox("No items selected!", "Error", 0)
    return "Nothing selected"
  end

  local function index_of(track) return math.floor(r.GetMediaTrackInfo_Value(track, "IP_TRACKNUMBER") - 1) end
  local media, items, selected = {}, {}, {}
  local first
  for i = 0, n - 1 do
    local item = r.GetSelectedMediaItem(0, i)
    local pos = r.GetMediaItemInfo_Value(item, "D_POSITION")
    local src = index_of(r.GetMediaItem_Track(item))
    media[#media + 1] = item
    selected[item] = true
    items[#items + 1] = {
      start = pos,
      finish = pos + r.GetMediaItemInfo_Value(item, "D_LENGTH"),
      src = src,
      muted = r.GetMediaItemInfo_Value(item, "B_MUTE") ~= 0,
      fixed = math.floor(r.GetMediaItemInfo_Value(item, "C_LOCK")) & 1 == 1,
    }
    if not first or src < first then first = src end
  end

  local ntracks = r.CountTracks(0)
  local tracks, ptr = {}, {}
  for idx = first, ntracks - 1 do
    local track = r.GetTrack(0, idx)
    ptr[idx] = track
    local intervals = {}
    for i = 0, r.CountTrackMediaItems(track) - 1 do
      local other = r.GetTrackMediaItem(track, i)
      if not selected[other] then
        local s = r.GetMediaItemInfo_Value(other, "D_POSITION")
        intervals[#intervals + 1] = { s, s + r.GetMediaItemInfo_Value(other, "D_LENGTH") }
      end
    end
    tracks[idx] = {
      skip = r.GetMediaTrackInfo_Value(track, "B_SHOWINTCP") == 0
        or r.GetMediaTrackInfo_Value(track, "I_FOLDERDEPTH") == 1,
      intervals = intervals,
    }
  end

  local plan = S.plan(items, tracks, ntracks, opts)

  r.Undo_BeginBlock()
  r.PreventUIRefresh(1)
  for k = 1, plan.new do
    r.InsertTrackAtIndex(plan.new_after + k, false)
    ptr[ntracks + k - 1] = r.GetTrack(0, plan.new_after + k)
  end
  local moved = 0
  for i, item in ipairs(media) do
    if plan.dest[i] ~= items[i].src then
      r.MoveMediaItemToTrack(item, ptr[plan.dest[i]])
      moved = moved + 1
    end
  end
  r.PreventUIRefresh(-1)
  r.Undo_EndBlock(opts.undo or "M3: Sort selected items across tracks", -1)
  r.TrackList_AdjustWindows(false)
  r.UpdateArrange()

  local msg = ("%d items in %d steps, %d moved"):format(#media, #plan.groups, moved)
  if plan.new > 0 then msg = msg .. (", %d track%s added"):format(plan.new, plan.new == 1 and "" or "s") end
  return msg
end

return S
