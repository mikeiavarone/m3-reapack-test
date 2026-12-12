--[[
  M3_Multiple Preset Render v2.3
  Renders the project several times in a row, each job with its own render
  preset (the ones saved in REAPER's Render window) and its own folder.
  Example: job 1 video -> Bounced Files/Video, job 2 stereo WAV -> Bounced Files/Audio.

  How it works:
    - Reads the presets straight from reaper-render.ini (re-read every 2 s, so
      presets saved in the Render window show up while the window is open).
    - Each job: an "all settings" preset (format + output in one), or a format
      preset (format, rate, channels, bit depth, normalize...) plus optionally
      an output preset (what to render and the file names, e.g. selected items
      via master as $item). Without one, the project's own bounds and file
      name pattern are used.
    - Before rendering it lists the exact files each job will write, and warns
      if any already exist.
    - Jobs render top to bottom with REAPER's own renderer; afterwards the
      project's render settings are put back exactly as they were, and the
      window lists the files each job wrote.

  v2.3 (2026-12-09): the Directory is saved in each project (it was one for
  all of REAPER); the file lists fold up; "Close this window when done" and
  "Open render folder when done" options (under the jobs, above the file list).
  v2.2.1 (2026-11-25): a clear message, instead of a Lua error, when the _Lib
  folder isn't next to the script (e.g. a coworker got only the .lua file).
  v2.2 (2026-11-25): Jobs presets: named job lists in a dropdown; picking one
  replaces all the jobs (Save, Save As, Rename, Delete). v2.1 is in _Archive/.
  v2.1 (2026-11-25): "all settings" presets (format + output saved together)
  can be picked on their own; the output preset then says "Included in preset".
  v2.0 (same day, in _Archive/): rebuilt. v1.1 (in _Archive/) didn't read the preset file
  (it ran "Apply render preset" helper actions found by name), rescanned the
  Action List every frame, restored only the output path, and renamed every
  file "<subfolder>_render".

  The preset file format is documented in "docs/research/Multiple Preset Render.md".
  Tests: "_Tests/M3_Render_Multiple Preset Render Tests.lua" (plain Lua 5.4). With the
  global M3_MULTIPLE_PRESET_RENDER_CORE set, the file returns its core and
  opens no window.

  Needs ReaImGui 0.10+, SWS (render speed / resample settings) and _Lib/ (the
  shared M3 look). js_ReaScriptAPI gives a real folder picker (optional).
--]]

local M = {}

----------------------------------------------------------------------
-- 1. Core: pure Lua, no reaper.* calls (tested offline)
----------------------------------------------------------------------

-- RENDER_SETTINGS bits owned by output presets (source: master, stems,
-- selected items via master...) and by format presets (options).
M.SOURCE_MASK  = 0x10EB
M.OPTIONS_MASK = 0x6F14

--- Splits a preset line into tokens. Strings may be quoted with " ' or `.
function M.tokenize(line)
  local out, i, n = {}, 1, #line
  while i <= n do
    local c = line:sub(i, i)
    if c:match("%s") then
      i = i + 1
    elseif c == '"' or c == "'" or c == "`" then
      local j = line:find(c, i + 1, true) or (n + 1)
      out[#out + 1] = line:sub(i + 1, j - 1)
      i = j + 1
    else
      local j = line:find("%s", i) or (n + 1)
      out[#out + 1] = line:sub(i, j - 1)
      i = j
    end
  end
  return out
end

local function num(s) return tonumber(s) end
local function trim(s) return (tostring(s or ""):match("^%s*(.-)%s*$")) end
M.trim = trim

--- Parses reaper-render.ini. Returns { list = {names, file order},
--- by_name = {[name] = preset} }. A preset may have a format part
--- (has_format), an output part (has_output) and post-processing (has_ext).
function M.parse_presets(text)
  local list, by_name = {}, {}
  local function get(name)
    local p = by_name[name]
    if not p then
      p = { name = name }
      by_name[name] = p
      list[#list + 1] = name
    end
    return p
  end

  local lines = {}
  for line in (tostring(text or "") .. "\n"):gmatch("([^\r\n]*)\r?\n") do lines[#lines + 1] = line end

  local i = 1
  while i <= #lines do
    local t = M.tokenize(trim(lines[i]))
    local kind = t[1]
    if kind == "<RENDERPRESET" or kind == "<RENDERPRESET2" then
      local p = get(t[2] or "")
      local body = {}
      i = i + 1
      while i <= #lines and not lines[i]:match("^%s*>") do
        body[#body + 1] = trim(lines[i])
        i = i + 1
      end
      if kind == "<RENDERPRESET" then
        p.has_format = true
        p.srate, p.channels = num(t[3]), num(t[4])
        p.speed, p.useprojrate, p.resample, p.dither = num(t[5]), num(t[6]), num(t[7]), num(t[8])
        p.options = num(t[9])
        p.format = table.concat(body)
      else
        p.format2 = table.concat(body)
      end
    elseif kind and kind:sub(1, 1) == "<" then
      -- Another block (metadata...): skip to its end.
      local depth = 1
      while i < #lines and depth > 0 do
        i = i + 1
        local l = trim(lines[i])
        if l:sub(1, 1) == "<" then depth = depth + 1 elseif l:sub(1, 1) == ">" then depth = depth - 1 end
      end
    elseif kind == "RENDERPRESET_OUTPUT" then
      local p = get(t[2] or "")
      p.has_output = true
      p.bounds, p.startpos, p.endpos, p.source = num(t[3]), num(t[4]), num(t[5]), num(t[6])
      p.pattern = t[8] or ""
      p.tailflag = (num(t[9]) or 0) ~= 0
      p.tailms = num(t[11])
    elseif kind == "RENDERPRESET_EXT" then
      local p = get(t[2] or "")
      p.has_ext = true
      p.normalize, p.normalize_target, p.brickwall = num(t[3]), num(t[4]), num(t[5])
      p.fadein, p.fadeout, p.fadeinshape, p.fadeoutshape = num(t[6]), num(t[7]), num(t[8]), num(t[9])
      p.trimstart, p.trimend, p.padstart, p.padend = num(t[10]), num(t[11]), num(t[12]), num(t[13])
    end
    i = i + 1
  end
  return { list = list, by_name = by_name }
end

--- The first n bytes of base64 text, as a string.
function M.decode_b64(b64, n)
  local chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  local out = {}
  local k = 1
  while #out < n and k <= #(b64 or "") do
    local v = {}
    for j = 0, 3 do
      local c = b64:sub(k + j, k + j)
      local p = c ~= "" and chars:find(c, 1, true) or nil
      v[j + 1] = p and (p - 1) or nil
    end
    if not v[1] or not v[2] then break end
    local x = (v[1] << 18) | (v[2] << 12) | ((v[3] or 0) << 6) | (v[4] or 0)
    out[#out + 1] = string.char((x >> 16) & 255)
    if v[3] then out[#out + 1] = string.char((x >> 8) & 255) end
    if v[4] then out[#out + 1] = string.char(x & 255) end
    k = k + 4
  end
  return table.concat(out):sub(1, n)
end

M.FORMAT_NAMES = {
  wave = "WAV", aiff = "AIFF", flac = "FLAC", mp3l = "MP3", vorb = "OGG Vorbis",
  OggS = "Opus", wvpk = "WavPack", caff = "CAF", FFMP = "Video (FFmpeg)",
  XAVF = "Video", GIF = "GIF", LCF = "LCF", ddp = "DDP", raw = "Raw PCM",
}

--- { id = "wave", name = "WAV", bits = "24 bit" or nil } for a format preset.
function M.format_info(p)
  local head = M.decode_b64(p and p.format or "", 8)
  if #head < 4 then return { id = nil, name = "?" } end
  local id = head:sub(1, 4):reverse()
  local info = { id = id, name = M.FORMAT_NAMES[id] or M.FORMAT_NAMES[trim(id)] or id }
  if id == "wave" or id == "aiff" or id == "caff" then
    local b = head:byte(5) or 0
    if b == 33 then info.bits = "32 bit FP"
    elseif b == 65 then info.bits = "64 bit FP"
    elseif b > 0 then info.bits = b .. " bit" end
  end
  return info
end

function M.channels_label(n)
  if n == 1 then return "mono" elseif n == 2 then return "stereo" end
  return n and (n .. " ch") or nil
end

local function join(parts, sep)
  local out = {}
  for k = 1, #parts do if parts[k] and parts[k] ~= "" then out[#out + 1] = parts[k] end end
  return table.concat(out, sep or " \u{00B7} ")
end

--- "WAV · 48 kHz · 24 bit · stereo · normalize" for a format preset.
function M.describe_format(p)
  if not p or not p.has_format then return "" end
  local info = M.format_info(p)
  local rate = p.srate and p.srate > 0 and (("%g kHz"):format(p.srate / 1000)) or nil
  local norm = p.has_ext and p.normalize and (p.normalize & 1) ~= 0 and "normalize" or nil
  return join({ info.name, rate, info.bits, M.channels_label(p.channels), norm })
end

M.BOUNDS_LABELS = {
  [0] = "custom time range", [1] = "entire project", [2] = "time selection",
  [3] = "project regions", [4] = "selected items", [5] = "selected regions",
  [6] = "razor edit areas", [7] = "all project markers", [8] = "selected markers",
}

--- "selected items, via master · files named $item" for an output preset.
function M.describe_output(p)
  if not p or not p.has_output then return "" end
  local what = M.BOUNDS_LABELS[p.bounds or -1] or ("bounds " .. tostring(p.bounds))
  if p.source and (p.source & 64) ~= 0 then what = what .. ", via master" end
  local name = (p.pattern and p.pattern ~= "") and ("files named " .. p.pattern) or nil
  return join({ what, name })
end

--- What a preset holds: "all" (format + output, saved with "Save all
--- settings"), "format", "output", or nil.
function M.preset_kind(p)
  if not p then return nil end
  if p.has_format and p.has_output then return "all" end
  if p.has_format then return "format" end
  if p.has_output then return "output" end
  return nil
end

--- Names of the presets of one kind, in file order.
function M.names_of_kind(P, kind)
  local out = {}
  for _, n in ipairs(P.list) do if M.preset_kind(P.by_name[n]) == kind then out[#out + 1] = n end end
  return out
end

--- Presets a job can use as its main preset (all settings and format), and
--- as its output preset (output only; an all-settings preset brings its own).
function M.format_names(P)
  local out = {}
  for _, n in ipairs(P.list) do if P.by_name[n].has_format then out[#out + 1] = n end end
  return out
end

function M.output_names(P) return M.names_of_kind(P, "output") end

--- True when the job's preset was saved with all settings, so it brings its
--- own output settings and the job's output preset is ignored.
function M.has_own_output(P, job)
  return M.preset_kind(P.by_name[job.format]) == "all"
end

--- A one-line description of any preset.
function M.describe_preset(p)
  local kind = M.preset_kind(p)
  if kind == "all" then return M.describe_format(p) .. "   |   " .. M.describe_output(p) end
  if kind == "format" then return M.describe_format(p) end
  if kind == "output" then return M.describe_output(p) end
  return ""
end

--- base + "/" + sub, without doubled slashes. An absolute sub is used as is.
function M.join_path(base, sub)
  base, sub = trim(base), trim(sub)
  if sub:match("^/") or sub:match("^%a:[/\\]") or sub:match("^\\\\") then return sub end
  if base == "" then return sub end
  if sub == "" then return (base:gsub("[/\\]+$", "")) end
  return base:gsub("[/\\]+$", "") .. "/" .. sub:gsub("^[/\\]+", "")
end

function M.new_job(folder)
  return { on = true, format = "", output = "", folder = folder or "" }
end

function M.default_jobs()
  return { M.new_job("Video"), M.new_job("Audio"), M.new_job("Audio Mono") }
end

-- Saved jobs: "v1" then one line per job, fields separated by tabs, with
-- \ tab and newline escaped.
local function esc(s)
  return (tostring(s or ""):gsub("\\", "\\\\"):gsub("\t", "\\t"):gsub("\n", "\\n"):gsub("\r", "\\r"))
end

local function unesc(s)
  return (s:gsub("\\(.)", { t = "\t", n = "\n", r = "\r", ["\\"] = "\\" }))
end

-- ExtState persists only a single line per key. Escape the whole record
-- and still accept v1 records from older versions in a running session.
local function serialize_records(lines)
  return "v2:" .. esc(table.concat(lines, "\n"))
end

local function read_records(s)
  if type(s) ~= "string" then return nil end
  if s:sub(1, 3) == "v2:" then return unesc(s:sub(4)) end
  if s == "v1" then return "" end
  if s:sub(1, 3) == "v1\n" then return s:sub(4) end
  return nil
end

local function job_line(j)
  return table.concat({ j.on and "1" or "0", esc(j.format), esc(j.output), esc(j.folder) }, "\t")
end

local function parse_job_line(line)
  local f = {}
  for field in (line .. "\t"):gmatch("([^\t]*)\t") do f[#f + 1] = unesc(field) end
  return { on = f[1] == "1", format = f[2] or "", output = f[3] or "", folder = f[4] or "" }
end

function M.serialize_jobs(jobs)
  local out = {}
  for _, j in ipairs(jobs) do out[#out + 1] = job_line(j) end
  return serialize_records(out)
end

function M.parse_jobs(s)
  local records = read_records(s)
  if not records then return nil end
  local jobs = {}
  for line in (records .. "\n"):gmatch("([^\n]+)\n") do
    jobs[#jobs + 1] = parse_job_line(line)
  end
  return jobs
end

function M.copy_jobs(jobs)
  local out = {}
  for i, j in ipairs(jobs) do
    out[i] = { on = j.on, format = j.format, output = j.output, folder = j.folder }
  end
  return out
end

function M.jobs_equal(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do
    local x, y = a[i], b[i]
    if x.on ~= y.on or x.format ~= y.format or x.output ~= y.output or x.folder ~= y.folder then
      return false
    end
  end
  return true
end

-- Job presets: named job lists. Each "=<name>" record precedes its job records.
function M.serialize_sets(sets)
  local out = {}
  for _, set in ipairs(sets) do
    out[#out + 1] = "=" .. esc(set.name)
    for _, j in ipairs(set.jobs) do out[#out + 1] = job_line(j) end
  end
  return serialize_records(out)
end

function M.parse_sets(s)
  local records = read_records(s)
  if not records then return nil end
  local sets, cur = {}, nil
  for line in (records .. "\n"):gmatch("([^\n]+)\n") do
    if line:sub(1, 1) == "=" then
      cur = { name = unesc(line:sub(2)), jobs = {} }
      if cur.name ~= "" and not M.find_set(sets, cur.name) then sets[#sets + 1] = cur else cur = nil end
    elseif cur then
      cur.jobs[#cur.jobs + 1] = parse_job_line(line)
    end
  end
  return sets
end

function M.find_set(sets, name)
  for i, set in ipairs(sets) do if set.name == name then return i end end
  return nil
end

--- Why `name` can't name a job preset (ignoring the one at index `except`), or nil.
function M.set_name_problem(sets, name, except)
  name = trim(name)
  if name == "" then return "A preset needs a name." end
  local i = M.find_set(sets, name)
  if i and i ~= except then return "Another preset has that name." end
  return nil
end

local function job_requested(job)
  return job.on and trim(job.format) ~= ""
end

function M.preset_problem(job, P)
  if trim(job.format) == "" then return "No preset selected." end
  if not (P.by_name[job.format] and P.by_name[job.format].has_format) then
    return ("No format or all-settings preset named \"%s\" in REAPER's Render window."):format(job.format)
  end
  if not M.has_own_output(P, job) and trim(job.output) ~= ""
    and not (P.by_name[job.output] and P.by_name[job.output].has_output) then
    return ("No output preset named \"%s\"."):format(job.output)
  end
end

--- Why a job can't render yet, or nil.
function M.job_problem(job, P, dest)
  local problem = M.preset_problem(job, P)
  if problem then return problem end
  if M.join_path(dest, job.folder) == "" then return "Save the project or set a Directory." end
  return nil
end

--- The enabled jobs with a selected preset, and the first problem among them ("Job 2: ...") or nil.
function M.check_jobs(jobs, P, dest)
  local on, problem = {}, nil
  for i, j in ipairs(jobs) do
    if job_requested(j) then
      on[#on + 1] = i
      local p = M.job_problem(j, P, dest)
      if p and not problem then problem = ("Job %d: %s"):format(i, p) end
    end
  end
  if #on == 0 and not problem then problem = "No enabled jobs have a preset." end
  return on, problem
end

--- RENDER_TARGETS ("a.wav;b.wav") -> list of paths.
function M.split_targets(s)
  local out = {}
  for t in (tostring(s or "") .. ";"):gmatch("([^;]*);") do
    t = trim(t)
    if t ~= "" then out[#out + 1] = t end
  end
  return out
end

local function target_key(path, os)
  if os:find("Win") then path = path:gsub("\\", "/") end
  local root = path:match("^%a:/") or path:match("^//[^/]+/[^/]+/") or path:match("^/") or ""
  local parts = {}
  for part in path:sub(#root + 1):gmatch("[^/]+") do
    if part == ".." and #parts > 0 and parts[#parts] ~= ".." then
      table.remove(parts)
    elseif part ~= "." and (part ~= ".." or root == "") then
      parts[#parts + 1] = part
    end
  end
  local key = root .. table.concat(parts, "/")
  return os:find("Linux") and key or key:lower()
end

function M.mark_target_conflicts(plan, os)
  local by_path, ordered, conflicts = {}, {}, {}
  for _, job in ipairs(plan) do
    for _, file in ipairs(job.files) do
      local key = target_key(file.path, os)
      local group = by_path[key]
      if not group then
        group = { path = file.path, jobs = {}, files = {} }
        by_path[key] = group
        ordered[#ordered + 1] = group
      end
      group.files[#group.files + 1] = file
      file.conflict = nil
      if group.jobs[#group.jobs] ~= job.index then group.jobs[#group.jobs + 1] = job.index end
    end
  end
  for _, group in ipairs(ordered) do
    if #group.jobs > 1 then
      conflicts[#conflicts + 1] = group
      for _, file in ipairs(group.files) do file.conflict = true end
    end
  end
  return conflicts
end

function M.file_name(path) return (tostring(path):match("([^/\\]+)$")) or path end
function M.folder_of(path) return (tostring(path):match("^(.*)[/\\][^/\\]*$")) or "" end

--- The folder to open after a render: the one folder every written file is
--- in, else the destination.
function M.results_folder(results, dest)
  local folder
  for _, r in ipairs(results or {}) do
    for _, f in ipairs(r.files) do
      if f.exists then
        local dir = M.folder_of(f.path)
        if folder and dir ~= folder then return dest end
        folder = dir
      end
    end
  end
  return folder or dest
end

if rawget(_G, "M3_MULTIPLE_PRESET_RENDER_CORE") then return M end

----------------------------------------------------------------------
-- 2. REAPER: presets, render settings, rendering
----------------------------------------------------------------------
M.NUM_KEYS = {
  "RENDER_SETTINGS", "RENDER_BOUNDSFLAG", "RENDER_STARTPOS", "RENDER_ENDPOS",
  "RENDER_SRATE", "RENDER_CHANNELS", "RENDER_DITHER", "RENDER_TAILFLAG", "RENDER_TAILMS",
  "RENDER_ADDTOPROJ", "RENDER_NORMALIZE", "RENDER_NORMALIZE_TARGET", "RENDER_BRICKWALL",
  "RENDER_FADEIN", "RENDER_FADEOUT", "RENDER_FADEINSHAPE", "RENDER_FADEOUTSHAPE",
  "RENDER_TRIMSTART", "RENDER_TRIMEND", "RENDER_PADSTART", "RENDER_PADEND",
}
M.STR_KEYS = { "RENDER_FILE", "RENDER_PATTERN", "RENDER_FORMAT", "RENDER_FORMAT2" }
M.CONFIG_VARS = { "projrenderlimit", "projrenderrateinternal", "projrenderresample" }

function M.read_preset_file()
  local f = io.open(reaper.GetResourcePath() .. "/reaper-render.ini", "r")
  if not f then return "" end
  local text = f:read("a")
  f:close()
  return text
end

--- Every render setting of proj, to put back with M.restore.
function M.snapshot(proj)
  local s = { num = {}, str = {}, cfg = {} }
  for _, k in ipairs(M.NUM_KEYS) do s.num[k] = reaper.GetSetProjectInfo(proj, k, 0, false) end
  for _, k in ipairs(M.STR_KEYS) do
    local _, v = reaper.GetSetProjectInfo_String(proj, k, "", false)
    s.str[k] = v
  end
  if reaper.SNM_GetIntConfigVar then
    for _, k in ipairs(M.CONFIG_VARS) do s.cfg[k] = reaper.SNM_GetIntConfigVar(k, -1) end
  end
  return s
end

function M.restore(proj, s)
  if proj then
    for k, v in pairs(s.num) do reaper.GetSetProjectInfo(proj, k, v, true) end
    for k, v in pairs(s.str) do reaper.GetSetProjectInfo_String(proj, k, v, true) end
  end
  if reaper.SNM_SetIntConfigVar then
    for k, v in pairs(s.cfg) do if v ~= -1 then reaper.SNM_SetIntConfigVar(k, v) end end
  end
end

local function set(proj, k, v) if v ~= nil then reaper.GetSetProjectInfo(proj, k, v, true) end end
local function set_masked(proj, k, v, mask)
  if v == nil then return end
  local cur = math.floor(reaper.GetSetProjectInfo(proj, k, 0, false))
  reaper.GetSetProjectInfo(proj, k, (v & mask) | (cur & ~mask), true)
end

--- An output preset: bounds, source, file name pattern, tail.
function M.apply_output(proj, p)
  set(proj, "RENDER_BOUNDSFLAG", p.bounds)
  set(proj, "RENDER_STARTPOS", p.startpos)
  set(proj, "RENDER_ENDPOS", p.endpos)
  set_masked(proj, "RENDER_SETTINGS", p.source, M.SOURCE_MASK)
  reaper.GetSetProjectInfo_String(proj, "RENDER_PATTERN", p.pattern or "", true)
  set(proj, "RENDER_TAILFLAG", p.tailflag and 0xFF or 0)
  set(proj, "RENDER_TAILMS", p.tailms)
end

--- A format preset and its post-processing.
function M.apply_format(proj, p)
  set(proj, "RENDER_SRATE", p.srate)
  set(proj, "RENDER_CHANNELS", p.channels)
  set(proj, "RENDER_DITHER", p.dither)
  set_masked(proj, "RENDER_SETTINGS", p.options, M.OPTIONS_MASK)
  reaper.GetSetProjectInfo_String(proj, "RENDER_FORMAT", p.format or "", true)
  reaper.GetSetProjectInfo_String(proj, "RENDER_FORMAT2", p.format2 or "", true)
  if reaper.SNM_SetIntConfigVar then
    if p.speed then reaper.SNM_SetIntConfigVar("projrenderlimit", p.speed) end
    if p.useprojrate then reaper.SNM_SetIntConfigVar("projrenderrateinternal", p.useprojrate) end
    if p.resample then reaper.SNM_SetIntConfigVar("projrenderresample", p.resample) end
  end
  if p.has_ext then
    set(proj, "RENDER_NORMALIZE", p.normalize)
    set(proj, "RENDER_NORMALIZE_TARGET", p.normalize_target)
    set(proj, "RENDER_BRICKWALL", p.brickwall)
    set(proj, "RENDER_FADEIN", p.fadein)
    set(proj, "RENDER_FADEOUT", p.fadeout)
    set(proj, "RENDER_FADEINSHAPE", p.fadeinshape)
    set(proj, "RENDER_FADEOUTSHAPE", p.fadeoutshape)
    set(proj, "RENDER_TRIMSTART", p.trimstart)
    set(proj, "RENDER_TRIMEND", p.trimend)
    set(proj, "RENDER_PADSTART", p.padstart)
    set(proj, "RENDER_PADEND", p.padend)
  end
end

--- Sets proj up for one job: output settings first (from an all-settings
--- preset, or the job's output preset), then the format.
function M.apply_job_presets(proj, P, job)
  local main = P.by_name[job.format]
  if M.has_own_output(P, job) then
    M.apply_output(proj, main)
  elseif trim(job.output) ~= "" then
    M.apply_output(proj, P.by_name[job.output])
  end
  M.apply_format(proj, main)
end

function M.apply_job(proj, P, job, dest)
  M.apply_job_presets(proj, P, job)
  reaper.GetSetProjectInfo_String(proj, "RENDER_FILE", M.join_path(dest, job.folder), true)
end

local function exists(path)
  local f = io.open(path, "rb")
  if f then f:close() return true end
  return false
end
M.exists = exists

--- The files each enabled job would write, without rendering:
--- { {index, job, files = { {path, exists} }} }. Settings are restored.
function M.plan_targets(proj, P, jobs, dest)
  local snap = M.snapshot(proj)
  local out = {}
  local ok, err = pcall(function()
    for i, job in ipairs(jobs) do
      if job_requested(job) then
        M.apply_job(proj, P, job, dest)
        local _, t = reaper.GetSetProjectInfo_String(proj, "RENDER_TARGETS", "", false)
        local files = {}
        for _, path in ipairs(M.split_targets(t)) do files[#files + 1] = { path = path, exists = exists(path) } end
        out[#out + 1] = { index = i, job = job, files = files }
      end
    end
  end)
  M.restore(proj, snap)
  if not ok then error(err, 0) end
  return out, M.mark_target_conflicts(out, reaper.GetOS())
end

--- Renders the enabled jobs top to bottom. Returns, per job, the files it
--- was to write and whether each now exists. Settings are restored, also on error.
function M.render_jobs(proj, P, jobs, dest)
  local snap = M.snapshot(proj)
  local out = {}
  local ok, err = pcall(function()
    for i, job in ipairs(jobs) do
      if job_requested(job) then
        M.apply_job(proj, P, job, dest)
        reaper.RecursiveCreateDirectory(M.join_path(dest, job.folder), 0)
        local _, t = reaper.GetSetProjectInfo_String(proj, "RENDER_TARGETS", "", false)
        reaper.Main_OnCommand(42230, 0) -- Render project, most recent settings, auto-close
        local files = {}
        for _, path in ipairs(M.split_targets(t)) do files[#files + 1] = { path = path, exists = exists(path) } end
        out[#out + 1] = { index = i, job = job, files = files }
      end
    end
  end)
  M.restore(proj, snap)
  if not ok then error(err, 0) end
  return out
end

--- "<project folder>/Bounced Files", or "" for an unsaved project.
function M.default_dest(proj)
  local _, path = reaper.EnumProjects(-1)
  if proj then
    for i = 0, 999 do
      local p, fn = reaper.EnumProjects(i)
      if not p then break end
      if p == proj then path = fn break end
    end
  end
  local dir = M.folder_of(path or "")
  return dir ~= "" and (dir .. "/Bounced Files") or ""
end

function M.open_folder(path)
  if reaper.CF_ShellExecute then
    reaper.CF_ShellExecute(path)
  elseif reaper.GetOS():find("Win") then
    os.execute('start "" "' .. path .. '"')
  else
    os.execute('open "' .. path .. '"')
  end
end

-- For tests through the bridge: parts 1 and 2, no window.
if rawget(_G, "M3_MULTIPLE_PRESET_RENDER_NO_WINDOW") then return M end

----------------------------------------------------------------------
-- 3. Window (ReaImGui + the shared M3 look, _Lib/M3_UI.lua)
----------------------------------------------------------------------
local SCRIPT_TITLE = "M3 Multiple Preset Render"

if not reaper.ImGui_GetBuiltinPath then
  reaper.ShowMessageBox(SCRIPT_TITLE .. " needs the ReaImGui extension (0.10 or newer).\n\n"
    .. "Install it with ReaPack:\n  Extensions > ReaPack > Browse packages > search 'ReaImGui'",
    "Missing ReaImGui", 0)
  return
end
package.path = reaper.ImGui_GetBuiltinPath() .. "/?.lua"
local ImGui = require "imgui" "0.10"

local SCRIPT_DIR = debug.getinfo(1, "S").source:match("@(.+[/\\])")
local lib_dir = SCRIPT_DIR .. "../_Lib/"
local lib_file = io.open(lib_dir .. "M3_UI.lua", "r")
if not lib_file then
  lib_dir = SCRIPT_DIR .. "_Lib/"
  lib_file = io.open(lib_dir .. "M3_UI.lua", "r")
end
if not lib_file then
  reaper.ShowMessageBox(SCRIPT_TITLE .. " can't find its _Lib folder, which holds the M3 Workflow look.\n\n"
    .. "Keep the shared _Lib folder at the M3 Scripts root, one level above M3 Render.",
    "Missing _Lib folder", 0)
  return
end
lib_file:close()
package.path = lib_dir .. "?.lua;" .. package.path
local UI = require "M3_UI"
local T = UI.tokens

local EXT_SECTION = "M3_MultiplePresetRender"
local MODAL_ID = "###m3_multi_render_modal"

local ctx = ImGui.CreateContext(SCRIPT_TITLE)
UI.attach(ctx, ImGui)
local update_monitor = UI.update_monitor(debug.getinfo(1, "S").source:sub(2))

local P = { list = {}, by_name = {} }
local preset_text, preset_checked = nil, -1
local all_list, format_list, output_list = {}, {}, {}

local saved_jobs = reaper.GetExtState(EXT_SECTION, "jobs")
-- A bare v1 header on disk can be the remains of a truncated job list.
local jobs = saved_jobs ~= "v1" and M.parse_jobs(saved_jobs) or M.default_jobs()
-- The Directory is saved in each project (ProjExtState), read every frame so
-- it follows the active project tab.
local dest = ""
local ui
local options = {
  files_open = reaper.GetExtState(EXT_SECTION, "files_open") ~= "0",
  close_when_done = reaper.GetExtState(EXT_SECTION, "close_when_done") == "1",
  open_when_done = reaper.GetExtState(EXT_SECTION, "open_when_done") == "1",
}
local function save_options()
  reaper.SetExtState(EXT_SECTION, "files_open", options.files_open and "1" or "0", true)
  reaper.SetExtState(EXT_SECTION, "close_when_done", options.close_when_done and "1" or "0", true)
  reaper.SetExtState(EXT_SECTION, "open_when_done", options.open_when_done and "1" or "0", true)
end
local function read_dest(proj)
  local _, d = reaper.GetProjExtState(proj, EXT_SECTION, "dest")
  dest = d or ""
end
local function set_dest(proj, d)
  dest = d
  reaper.SetProjExtState(proj, EXT_SECTION, "dest", d)   -- marks the project as changed
  if ui then ui.targets = nil end
end
local sets = M.parse_sets(reaper.GetExtState(EXT_SECTION, "sets")) or {}
local set_sel = reaper.GetExtState(EXT_SECTION, "set_selected")   -- job preset name, or ""
if not M.find_set(sets, set_sel) then set_sel = "" end

ui = {
  popup = nil, popup_pending = false,
  results = nil,         -- after a render: M.render_jobs' result
  targets = nil,         -- "Check output files": M.plan_targets' result
  run = false,           -- render at the start of the next frame
  toast = nil, toast_until = 0,
  name_buf = "",         -- the name field in Save As / Rename
  close = false,         -- close the window after this frame (Close this window when done)
}

local function save()
  reaper.SetExtState(EXT_SECTION, "jobs", M.serialize_jobs(jobs), true)
  reaper.SetExtState(EXT_SECTION, "set_selected", set_sel, true)
  ui.targets = nil
end

local function save_sets()
  reaper.SetExtState(EXT_SECTION, "sets", M.serialize_sets(sets), true)
  save()
end

--- True when the jobs differ from the selected job preset (or none is selected).
local function jobs_unsaved()
  local i = M.find_set(sets, set_sel)
  return not i or not M.jobs_equal(jobs, sets[i].jobs)
end

local function load_set(name)
  local i = M.find_set(sets, name)
  if not i then return end
  jobs = M.copy_jobs(sets[i].jobs)
  if #jobs == 0 then jobs = { M.new_job("Render 1") } end
  set_sel = name
  ui.results = nil
  save()
end

local function reload_presets(force)
  local now = reaper.time_precise()
  if not force and now - preset_checked < 2 then return end
  preset_checked = now
  local text = M.read_preset_file()
  if text == preset_text then return end
  preset_text = text
  P = M.parse_presets(text)
  all_list, format_list, output_list = M.names_of_kind(P, "all"), M.names_of_kind(P, "format"), M.output_names(P)
end

local function show_popup(p) ui.popup, ui.popup_pending = p, true end
local can_track_render_window = reaper.JS_Window_Find and reaper.JS_Window_IsWindow
local render_title = reaper.JS_Localize and reaper.JS_Localize("Render to File", "common")
  or "Render to File"
local preset_editor

local function finish_preset_edit()
  local edit = preset_editor
  if not edit then return end
  preset_editor = nil
  local i = 0
  local proj = reaper.EnumProjects(i)
  while proj and proj ~= edit.proj do
    i = i + 1
    proj = reaper.EnumProjects(i)
  end
  M.restore(proj, edit.snapshot)
end

local function open_preset_editor(proj, job)
  if reaper.JS_Window_Find(render_title, true) then
    show_popup({ title = "Render Window Already Open", message = "Close REAPER’s Render to File window and try again." })
    return
  end
  reload_presets(true)
  local problem = M.preset_problem(job, P)
  if problem then
    show_popup({ title = "Can’t Edit Preset", message = problem })
    return
  end
  preset_editor = { proj = proj, snapshot = M.snapshot(proj) }
  local ok, err = pcall(function()
    M.apply_job_presets(proj, P, job)
    reaper.Main_OnCommand(40015, 0)
  end)
  if not ok then
    finish_preset_edit()
    show_popup({ title = "Can’t Open Render Window", message = tostring(err) })
    return
  end
  preset_editor.window = reaper.JS_Window_Find(render_title, true)
  preset_editor.deadline = reaper.time_precise() + 1
end

local function poll_preset_editor()
  local edit = preset_editor
  if not edit then return end
  if not edit.window then
    edit.window = reaper.JS_Window_Find(render_title, true)
    if edit.window or reaper.time_precise() < edit.deadline then return end
    show_popup({ title = "Can’t Find Render Window", message = "REAPER’s render settings were restored." })
  elseif reaper.JS_Window_IsWindow(edit.window) then
    return
  end
  finish_preset_edit()
  reload_presets(true)
end

local function plural(n, w) return ("%d %s%s"):format(n, w, n == 1 and "" or "s") end

local function active_dest(proj)
  return M.trim(dest) ~= "" and M.trim(dest) or M.default_dest(proj)
end

-- Actions -------------------------------------------------------------

local function conflict_message(conflict)
  return ("Jobs %s target the same file:\n%s"):format(table.concat(conflict.jobs, ", "), conflict.path)
end

local function show_conflicts(plan, conflicts)
  ui.results, ui.targets, ui.conflicts = nil, plan, conflicts
  show_popup({ title = "Jobs Share an Output File",
    message = conflict_message(conflicts[1]) .. "\n\nChange a job’s folder or filename before rendering." })
end

local function do_render()
  local proj = reaper.EnumProjects(-1)
  local checked, plan, conflicts = pcall(M.plan_targets, proj, P, jobs, active_dest(proj))
  if not checked then
    show_popup({ title = "Can't Render", message = tostring(plan) })
    return
  end
  if #conflicts > 0 then show_conflicts(plan, conflicts); return end
  local ok, res = pcall(M.render_jobs, proj, P, jobs, active_dest(proj))
  if not ok then
    show_popup({ title = "Render Stopped", message = "REAPER reported an error:\n\n" .. tostring(res)
      .. "\n\nThe project's render settings were put back as they were." })
    return
  end
  ui.results = res
  ui.targets = nil
  local written, missing = 0, 0
  for _, r in ipairs(res) do
    for _, f in ipairs(r.files) do if f.exists then written = written + 1 else missing = missing + 1 end end
  end
  ui.toast = missing == 0 and ("Done: %s written."):format(plural(written, "file"))
    or ("%s written, %d missing (canceled?)."):format(plural(written, "file"), missing)
  ui.toast_until = reaper.time_precise() + (missing == 0 and 6 or 12)
  if options.open_when_done and written > 0 then
    M.open_folder(M.results_folder(res, active_dest(proj)))
  end
  if options.close_when_done and missing == 0 then ui.close = true end
end

local function render_clicked()
  local proj = reaper.EnumProjects(-1)
  local ok, plan, conflicts = pcall(M.plan_targets, proj, P, jobs, active_dest(proj))
  if not ok then
    show_popup({ title = "Can't Render", message = tostring(plan) })
    return
  end
  if #conflicts > 0 then show_conflicts(plan, conflicts); return end
  local existing, none = {}, {}
  for _, r in ipairs(plan) do
    if #r.files == 0 then none[#none + 1] = ("Job %d"):format(r.index) end
    for _, f in ipairs(r.files) do if f.exists then existing[#existing + 1] = f.path end end
  end
  if #none > 0 then
    show_popup({ title = "Nothing to Render", message = table.concat(none, ", ")
      .. " would write no files. Check what it renders (for example, selected items with nothing selected)." })
    return
  end
  if #existing > 0 then
    local list = {}
    for k = 1, math.min(#existing, 8) do list[k] = "  \u{2022} " .. existing[k] end
    if #existing > 8 then list[#list + 1] = ("  \u{2026} and %d more"):format(#existing - 8) end
    show_popup({ kind = "overwrite", title = "Files Already There",
      message = ("%s already exist%s and will be replaced:\n\n%s\n\nREAPER may also ask before replacing each one.")
        :format(plural(#existing, "file"), #existing == 1 and "s" or "", table.concat(list, "\n")) })
    return
  end
  ui.run = true
end

local function browse_dest(proj)
  local start = active_dest(proj)
  if reaper.JS_Dialog_BrowseForFolder then
    local rv, folder = reaper.JS_Dialog_BrowseForFolder("Choose the destination folder", start)
    if rv == 1 and folder and folder ~= "" then set_dest(proj, folder) end
  else
    local rv, file = reaper.GetUserFileNameForRead(start, "Pick any file inside the destination folder", "")
    if rv then set_dest(proj, M.folder_of(file)) end
  end
end

-- Drawing ---------------------------------------------------------------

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
  if p.message then
    ImGui.PushTextWrapPos(ctx, ImGui.GetCursorPosX(ctx) + 520)
    ImGui.Text(ctx, p.message)
    ImGui.PopTextWrapPos(ctx)
  end
  local close = false
  if p.kind == "save_as" or p.kind == "rename" then
    if ImGui.IsWindowAppearing(ctx) then ImGui.SetKeyboardFocusHere(ctx) end
    ImGui.SetNextItemWidth(ctx, 320)
    local changed, v = ImGui.InputTextWithHint(ctx, "##set_name", "Preset name", ui.name_buf)
    if changed then ui.name_buf = v end
    local except = p.kind == "rename" and M.find_set(sets, set_sel) or nil
    local problem = M.set_name_problem(sets, ui.name_buf, except)
    if problem and M.trim(ui.name_buf) ~= "" then UI.text_status(ctx, problem, "error") end
    ImGui.Dummy(ctx, 0, 8)
    local enter = ImGui.IsKeyPressed(ctx, ImGui.Key_Enter, false) or ImGui.IsKeyPressed(ctx, ImGui.Key_KeypadEnter, false)
    ImGui.BeginDisabled(ctx, problem ~= nil)
    if (UI.button(ctx, p.kind == "rename" and "Rename" or "Save", 120, 30, "primary") or enter) and not problem then
      local name = M.trim(ui.name_buf)
      if p.kind == "rename" then
        sets[except].name = name
      else
        sets[#sets + 1] = { name = name, jobs = M.copy_jobs(jobs) }
      end
      set_sel = name
      save_sets()
      close = true
    end
    ImGui.EndDisabled(ctx)
    ImGui.SameLine(ctx)
    if UI.button(ctx, "Cancel", 90, 30, "ghost") then close = true end
  else
    ImGui.Dummy(ctx, 0, 8)
  end
  if p.kind == "save_as" or p.kind == "rename" then
    -- handled above
  elseif p.kind == "load" then
    if UI.button(ctx, "Load Preset", nil, 30, "primary") then close = true; load_set(p.load_name) end
    ImGui.SameLine(ctx)
    if UI.button(ctx, "Cancel", 90, 30, "ghost") then close = true end
  elseif p.kind == "delete_set" then
    if UI.button(ctx, "Delete Preset", nil, 30, "danger") then
      close = true
      local i = M.find_set(sets, set_sel)
      if i then table.remove(sets, i) end
      set_sel = ""
      save_sets()
    end
    ImGui.SameLine(ctx)
    if UI.button(ctx, "Cancel", 90, 30, "ghost") then close = true end
  elseif p.kind == "overwrite" then
    if UI.button(ctx, "Replace and Render", nil, 30, "danger") then close = true; ui.run = true end
    ImGui.SameLine(ctx)
    if UI.button(ctx, "Cancel", 90, 30, "ghost") then close = true end
  else
    if UI.button(ctx, "OK", 120, 30, "primary") then close = true end
  end
  if not close and ImGui.IsKeyPressed(ctx, ImGui.Key_Escape, false) then close = true end
  if close then
    ImGui.CloseCurrentPopup(ctx)
    ui.popup = nil
  end
  ImGui.EndPopup(ctx)
end

local function section_heading(label, right, right_col)
  UI.section(ctx, label, right, right_col, true)
end

local function draw_destination(proj)
  section_heading("Directory")
  local avail = ImGui.GetContentRegionAvail(ctx)
  local bh = ImGui.GetFrameHeight(ctx)
  ImGui.SetNextItemWidth(ctx, avail - 90 - bh - 16)
  local changed, v = ImGui.InputTextWithHint(ctx, "##dest", "Defaults to Bounced Files if left blank", dest)
  if changed then set_dest(proj, v) end
  UI.tip(ctx, "Where the jobs render to. Saved in this project, so each project keeps its own.")
  ImGui.SameLine(ctx)
  if UI.button(ctx, "Browse\u{2026}", 90) then browse_dest(proj) end
  ImGui.SameLine(ctx)
  local d = active_dest(proj)
  if UI.icon_button(ctx, "##open_dest", "folder", { tip = "Open the destination folder",
      disabled = d == "" }) then
    reaper.RecursiveCreateDirectory(d, 0)
    M.open_folder(d)
  end
end

--- A preset combo. groups: { {title = "ALL SETTINGS" or nil, names = {...}} };
--- each preset's description is dimmed beside its name. none_label: a first
--- item meaning "no preset" (selecting it returns "").
local function preset_combo(id, current, groups, width, placeholder, none_label)
  local changed_to = nil
  ImGui.SetNextItemWidth(ctx, width)
  local shown = current ~= "" and current or (none_label or placeholder)
  if ImGui.BeginCombo(ctx, id, shown, ImGui.ComboFlags_HeightLarge) then
    if none_label then
      if ImGui.Selectable(ctx, none_label, current == "") then changed_to = "" end
    end
    local k, any = 0, false
    for _, g in ipairs(groups) do
      if #g.names > 0 then
        any = true
        if g.title then
          if k > 0 or none_label then ImGui.Dummy(ctx, 0, 2) end
          UI.push_font(ctx, "regular", UI.size.small)
          ImGui.TextColored(ctx, T.text_faint, g.title)
          UI.pop_font(ctx)
        end
        for _, name in ipairs(g.names) do
          k = k + 1
          local sel = name == current
          ImGui.PushID(ctx, tostring(k))   -- one ID per item (names may repeat or contain "#")
          if ImGui.Selectable(ctx, name, sel) then changed_to = name end
          ImGui.PopID(ctx)
          local desc = M.describe_preset(P.by_name[name])
          if desc ~= "" then
            ImGui.SameLine(ctx, math.max(ImGui.CalcTextSize(ctx, name) + 24, 260))
            UI.text_faint(ctx, desc)
          end
          if sel then ImGui.SetItemDefaultFocus(ctx) end
        end
      end
    end
    if not any then UI.text_faint(ctx, "No presets of this kind saved in REAPER's Render window yet.") end
    ImGui.EndCombo(ctx)
  end
  return changed_to
end

local function draw_job(i, job, proj)
  local action = nil
  ImGui.PushID(ctx, "job" .. i)
  if UI.begin_panel(ctx, "##card", 0, 0, { auto_height = true, measure_offscreen = true }) then
    local avail = ImGui.GetContentRegionAvail(ctx)
    local c_on, v_on = UI.checkbox(ctx, "##on", job.on)
    if c_on then job.on = v_on; save() end
    ImGui.SameLine(ctx)
    ImGui.AlignTextToFramePadding(ctx)
    UI.push_font(ctx, "bold", UI.size.font)
    ImGui.TextColored(ctx, job.on and T.text or T.text_faint, ("Job %d"):format(i))
    UI.pop_font(ctx)

    ImGui.BeginDisabled(ctx, not job.on)
    local icons_w = 3 * ImGui.GetFrameHeight(ctx) + 4
    local out_w = 190
    local fmt_w = math.max(160, avail - 90 - out_w - icons_w - 24)
    ImGui.SameLine(ctx, 90)
    local f = preset_combo("##format", job.format,
      { { title = "ALL SETTINGS", names = all_list }, { title = "FORMAT", names = format_list } },
      fmt_w, "Preset\u{2026}")
    if f then
      job.format = f
      if M.has_own_output(P, job) then job.output = "" end   -- it brings its own
      save()
    end
    ImGui.SetItemTooltip(ctx, "All settings: format and output in one preset.\n"
      .. "Format: format, sample rate, channels, normalize; pick the output beside it.")
    ImGui.SameLine(ctx)
    if M.has_own_output(P, job) then
      ImGui.BeginDisabled(ctx, true)
      ImGui.SetNextItemWidth(ctx, out_w)
      if ImGui.BeginCombo(ctx, "##output_included", "Included in preset") then ImGui.EndCombo(ctx) end
      ImGui.EndDisabled(ctx)
    else
      local o = preset_combo("##output", job.output, { { names = output_list } }, out_w,
        "Project bounds & names", "Project bounds & names")
      if o then job.output = o; save() end
      ImGui.SetItemTooltip(ctx, "Output preset: what to render and how files are named.\n"
        .. "\"Project bounds & names\" uses the project's own render settings.")
    end
    ImGui.EndDisabled(ctx)

    ImGui.SameLine(ctx, nil, 4)
    if UI.icon_button(ctx, "##up", "chevron_up", { disabled = i == 1, tip = "Move up" }) then action = "up" end
    ImGui.SameLine(ctx, nil, 0)
    if UI.icon_button(ctx, "##down", "chevron_down", { disabled = i == #jobs, tip = "Move down" }) then action = "down" end
    ImGui.SameLine(ctx, nil, 0)
    if UI.icon_button(ctx, "##del", "close", { disabled = #jobs <= 1, tip = "Remove job" }) then action = "delete" end

    ImGui.BeginDisabled(ctx, not job.on)
    ImGui.SetCursorPosX(ctx, 90)
    ImGui.AlignTextToFramePadding(ctx)
    UI.text_dim(ctx, "Folder")
    ImGui.SameLine(ctx)
    ImGui.SetNextItemWidth(ctx, 180)
    local c_f, v_f = ImGui.InputTextWithHint(ctx, "##folder", "(the destination itself)", job.folder)
    if c_f then job.folder = v_f; save() end
    ImGui.SameLine(ctx)
    ImGui.AlignTextToFramePadding(ctx)
    local full = M.join_path(active_dest(proj), job.folder)
    UI.text_faint(ctx, full ~= "" and ("\u{2192} " .. full) or "")

    ImGui.SetCursorPosX(ctx, 90)
    local problem = job_requested(job) and M.preset_problem(job, P) or nil
    if problem then
      UI.text_status(ctx, problem, "error")
    elseif trim(job.format) ~= "" then
      local main = P.by_name[job.format]
      if M.has_own_output(P, job) then
        UI.text_faint(ctx, "All settings: " .. M.describe_preset(main))
      else
        local outd = job.output ~= "" and M.describe_output(P.by_name[job.output]) or "project bounds & file names"
        UI.text_faint(ctx, M.describe_format(main) .. "   |   " .. outd)
      end
    end
    ImGui.EndDisabled(ctx)
    ImGui.SetCursorPosX(ctx, 90)
    local edit_problem = not can_track_render_window and "Requires js_ReaScriptAPI to track the Render window."
      or M.preset_problem(job, P)
    ImGui.BeginDisabled(ctx, edit_problem ~= nil)
    if UI.button(ctx, "Edit Selected Preset\u{2026}", nil, nil, "ghost") then
      ui.edit_preset = job
    end
    ImGui.EndDisabled(ctx)
    if ImGui.IsItemHovered(ctx, ImGui.HoveredFlags_AllowWhenDisabled) then
      ImGui.SetTooltip(ctx, edit_problem or "Open REAPER’s Render window with this job’s presets loaded")
    end
    UI.end_panel(ctx)
  end
  ImGui.PopID(ctx)
  return action
end

--- The Jobs preset dropdown: named job lists. Picking one replaces the jobs.
local function draw_set_bar()
  local unsaved = jobs_unsaved()
  UI.label(ctx, "Jobs preset", 90)
  ImGui.SetNextItemWidth(ctx, 280)
  local shown = set_sel ~= "" and (set_sel .. (unsaved and "  (changed)" or "")) or "No preset (unsaved jobs)"
  if ImGui.BeginCombo(ctx, "##sets", shown, ImGui.ComboFlags_HeightLarge) then
    for k, set in ipairs(sets) do
      ImGui.PushID(ctx, tostring(k))
      if ImGui.Selectable(ctx, set.name, set.name == set_sel) then
        if set.name == set_sel and not unsaved then
          -- already loaded
        elseif not unsaved then
          load_set(set.name)
        else
          show_popup({ kind = "load", load_name = set.name, title = "Replace the Jobs?",
            message = set_sel ~= ""
              and ("Your changes to \"%s\" aren't saved. Load \"%s\" anyway?"):format(set_sel, set.name)
              or ("The current jobs aren't saved in a preset. Load \"%s\" anyway?"):format(set.name) })
        end
      end
      if set.name == set_sel then ImGui.SetItemDefaultFocus(ctx) end
      ImGui.PopID(ctx)
      ImGui.SameLine(ctx, math.max(ImGui.CalcTextSize(ctx, set.name) + 24, 200))
      UI.text_faint(ctx, plural(#set.jobs, "job"))
    end
    if #sets == 0 then UI.text_faint(ctx, "No job presets yet. Set up the jobs, then click Save As\u{2026}") end
    ImGui.EndCombo(ctx)
  end
  ImGui.SameLine(ctx)
  ImGui.BeginDisabled(ctx, set_sel == "" or not unsaved)
  if UI.button(ctx, "Save", nil, nil, "ghost") then
    sets[M.find_set(sets, set_sel)].jobs = M.copy_jobs(jobs)
    save_sets()
  end
  ImGui.EndDisabled(ctx)
  ImGui.SetItemTooltip(ctx, "Save the jobs into the selected preset")
  ImGui.SameLine(ctx, nil, 2)
  if UI.button(ctx, "Save As\u{2026}", nil, nil, "ghost") then
    ui.name_buf = set_sel ~= "" and (set_sel .. " copy") or ""
    show_popup({ kind = "save_as", title = "Save Jobs as Preset" })
  end
  ImGui.SameLine(ctx, nil, 2)
  ImGui.BeginDisabled(ctx, set_sel == "")
  if UI.button(ctx, "Rename\u{2026}", nil, nil, "ghost") then
    ui.name_buf = set_sel
    show_popup({ kind = "rename", title = "Rename Jobs Preset" })
  end
  ImGui.SameLine(ctx, nil, 2)
  if UI.button(ctx, "Delete", nil, nil, "ghost") then
    show_popup({ kind = "delete_set", title = "Delete Jobs Preset",
      message = ("Delete the jobs preset \"%s\"? The jobs below stay as they are."):format(set_sel) })
  end
  ImGui.EndDisabled(ctx)
  ImGui.Dummy(ctx, 0, 2)
end

local function draw_jobs(proj)
  section_heading("Render jobs")
  draw_set_bar()
  local action, at
  for i, job in ipairs(jobs) do
    local a = draw_job(i, job, proj)
    if a then action, at = a, i end
  end
  if action == "up" then jobs[at], jobs[at - 1] = jobs[at - 1], jobs[at]
  elseif action == "down" then jobs[at], jobs[at + 1] = jobs[at + 1], jobs[at]
  elseif action == "delete" then table.remove(jobs, at) end
  if action then save() end
  if UI.button(ctx, "+  Add job", nil, nil, "ghost") then
    jobs[#jobs + 1] = M.new_job("Render " .. (#jobs + 1))
    save()
  end
end

--- A section heading with a chevron that folds the file list under it.
--- Clicking the chevron or the label toggles it.
local function files_heading(label, right, right_col)
  ImGui.Dummy(ctx, 0, 4)
  local x0, y0 = ImGui.GetCursorScreenPos(ctx)
  local avail = ImGui.GetContentRegionAvail(ctx)
  local text = tostring(label):upper()
  local tw, th = UI.text_size(ctx, text, "bold", UI.size.title)
  local icon = th + 2
  if ImGui.InvisibleButton(ctx, "##fold_files", icon + 6 + tw, th) then
    options.files_open = not options.files_open
    save_options()
  end
  local hovered = ImGui.IsItemHovered(ctx)
  UI.tip(ctx, options.files_open and "Hide the file list." or "Show the file list.")
  local dl = ImGui.GetWindowDrawList(ctx)
  local col = hovered and T.text or T.text_dim
  UI.draw_icon(dl, options.files_open and "chevron_down" or "chevron_right", x0 + icon / 2, y0 + th / 2,
    icon * 0.6, col)
  UI.draw_text(ctx, dl, "bold", UI.size.title, x0 + icon + 6, y0, col, text)
  if right and right ~= "" then
    local rw, rh = UI.text_size(ctx, right, "regular", UI.size.small)
    UI.draw_text(ctx, dl, "regular", UI.size.small, x0 + avail - rw, y0 + (th - rh) / 2,
      right_col or T.text_faint, right)
  end
end

--- One list row per file: the file name, its job's folder, and a tag.
local function draw_file_rows(id, groups, tag_for)
  if not options.files_open then return end
  local rows = {}
  for _, r in ipairs(groups) do
    for _, f in ipairs(r.files) do rows[#rows + 1] = { r = r, f = f } end
  end
  local h = math.min(#rows, 8) * UI.size.row_h + 2
  if #rows == 0 then return end
  if UI.begin_panel(ctx, id, 0, h, { padding = false }) then
    UI.virtual_list(ctx, #rows, UI.size.row_h, function(k)
      local row = rows[k]
      local tag, col = tag_for(row.f)
      if UI.list_row(ctx, "##f" .. k, {
        prefix = ("Job %d"):format(row.r.index), prefix_w = 44, text = M.file_name(row.f.path),
        right = M.folder_of(row.f.path), tag = tag, tag_col = col,
      }) then M.open_folder(M.folder_of(row.f.path)) end
      if ImGui.IsItemHovered(ctx) then ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_Hand) end
    end)
    UI.end_panel(ctx)
  end
end

local function draw_files(proj)
  if ui.results then
    local written, total = 0, 0
    for _, r in ipairs(ui.results) do
      for _, f in ipairs(r.files) do total = total + 1; if f.exists then written = written + 1 end end
    end
    files_heading("Last render", ("%d of %s written%s"):format(written, plural(total, "file"),
      options.files_open and " \u{00B7} click a file to open its folder" or ""),
      written < total and T.error or nil)
    draw_file_rows("##results", ui.results, function(f)
      if f.exists then return "written", T.ok end
      return "missing", T.error
    end)
    if UI.footer_link(ctx, "Clear", true) then ui.results = nil end
    return
  end

  if not ui.targets then
    section_heading("Output files")
    if UI.button(ctx, "Check Output Files") then
      local directory = active_dest(proj)
      local _, problem = M.check_jobs(jobs, P, directory)
      if problem then
        show_popup({ title = "Set Up Render Jobs", message = problem })
      else
        local ok, plan, conflicts = pcall(M.plan_targets, proj, P, jobs, directory)
        if ok then
          ui.targets, ui.conflicts = plan, conflicts
        else
          show_popup({ title = "Couldn’t Check Output Files",
            message = "Check the presets and directory for your enabled jobs, then try again." })
        end
      end
    end
    ImGui.SameLine(ctx)
    ImGui.AlignTextToFramePadding(ctx)
    UI.text_faint(ctx, "lists every file the jobs will write, before you render")
    return
  end
  local n, ex = 0, 0
  for _, r in ipairs(ui.targets) do
    for _, f in ipairs(r.files) do n = n + 1; if f.exists and not f.conflict then ex = ex + 1 end end
  end
  files_heading("Output files")
  if n == 0 then
    UI.text_faint(ctx, "No files would be created. Check what your jobs are set to render.")
    UI.text_faint(ctx, "For jobs that render selected items or tracks, make a selection in REAPER and check again.")
    if UI.footer_link(ctx, "Check again", true) then ui.targets = nil end
    return
  end
  for _, conflict in ipairs(ui.conflicts) do
    UI.text_status(ctx, conflict_message(conflict), "error")
  end
  UI.text_faint(ctx, ex > 0 and ("%s \u{00B7} %d already there (will be replaced)"):format(plural(n, "file"), ex)
    or plural(n, "file"))
  draw_file_rows("##targets", ui.targets, function(f)
    if f.conflict then return "conflict", T.error end
    if f.exists then return "replaces", T.warn end
    return "new", nil
  end)
  if UI.footer_link(ctx, "Hide", true) then ui.targets = nil end
end

--- After-render options, under the jobs and above the file list.
local function draw_when_done()
  ImGui.Dummy(ctx, 0, 2)
  local c1, v1 = UI.checkbox(ctx, "Close this window when done", options.close_when_done)
  if c1 then options.close_when_done = v1; save_options() end
  UI.tip(ctx, "Close this window after a render that wrote every file.")
  ImGui.SameLine(ctx, 0, 18)
  local c2, v2 = UI.checkbox(ctx, "Open render folder when done", options.open_when_done)
  if c2 then options.open_when_done = v2; save_options() end
  UI.tip(ctx, "Open the folder the files went to after a render.\n"
    .. "When jobs use different folders, opens the Directory.")
end

local function draw_footer(proj)
  ImGui.Dummy(ctx, 0, 6)
  local d = active_dest(proj)
  local on, problem = M.check_jobs(jobs, P, d)
  local label = #on == 1 and "Render 1 Job" or ("Render %d Jobs"):format(#on)
  if UI.primary_action(ctx, label, problem == nil) then render_clicked() end
  if ui.toast and reaper.time_precise() < ui.toast_until then
    UI.text_status(ctx, ui.toast, ui.toast:find("missing") and "warn" or "ok")
  end
end

local function project_label(proj)
  local name = reaper.GetProjectName(proj)
  if name == "" then return "Unsaved project" end
  return (name:gsub("%.[Rr][Pp][Pp]$", ""))
end

-- The file list at the bottom (Output files / Last export) is hidden to keep the
-- window small; the status line under the buttons reports the result. Set to
-- true to bring it back.
local SHOW_FILE_LIST = false

local fit_width, fit_height

local function loop()
  poll_preset_editor()
  if ui.run and not preset_editor then
    ui.run = false
    do_render()   -- outside the ImGui frame: REAPER renders synchronously
  end
  reload_presets(false)
  local proj = reaper.EnumProjects(-1)
  read_dest(proj)

  UI.push_theme(ctx)
  local visible, open = UI.begin_window(ctx, {
    update_monitor = update_monitor,
    title = "Multiple Preset Render", id = SCRIPT_TITLE, context = project_label(proj), tips = true,
    w = 820, h = 760, min_w = 680, min_h = 240, fixed = true,
    fit_w = fit_width, fit_h = fit_height,
  })
  if visible then
    -- Submit the M3 window every frame while the native editor owns the settings.
    ImGui.BeginDisabled(ctx, preset_editor ~= nil)
    ImGui.BeginGroup(ctx)
    draw_destination(proj)
    draw_jobs(proj)
    draw_when_done()
    if SHOW_FILE_LIST then draw_files(proj) end
    draw_footer(proj)
    ImGui.EndGroup(ctx)
    local _, body_height = ImGui.GetItemRectSize(ctx)
    local _, padding_y = ImGui.GetStyleVar(ctx, ImGui.StyleVar_WindowPadding)
    fit_height = math.ceil(UI.size.topbar_h + body_height + 2 * padding_y)
    -- The body fills the parent width, whose outer padding is zero.
    fit_width = ImGui.GetWindowWidth(ctx)
    ImGui.EndDisabled(ctx)
    draw_popup()
    UI.end_window(ctx)
  end
  UI.pop_theme(ctx)
  if ui.edit_preset then
    local job = ui.edit_preset
    ui.edit_preset = nil
    if reaper.EnumProjects(-1) == proj then open_preset_editor(proj, job) end
  end
  if (open and not ui.close) or preset_editor then reaper.defer(loop) end
end

reaper.atexit(function()
  finish_preset_edit()
  save()
end)
reload_presets(true)
reaper.defer(loop)
