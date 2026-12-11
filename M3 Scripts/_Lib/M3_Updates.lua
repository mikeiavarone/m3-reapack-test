-- Shared M3 Workflow update check and per-profile notification preferences.
local M = {}
local section = "M3ToolsUpdates"
local bundle_name = "M3 Workflow.lua"
local bundle_category = "M3 Scripts"
local timeout_seconds = 5
-- ReaPack's "Synchronize packages": downloads every enabled repository's list
-- and installs the updates (pinned packages stay). ReaPack has no supported way
-- to sync one repository only.
M.SYNC_COMMAND = "_REAPACK_SYNC"

function M.version_url(index_url)
  if type(index_url) ~= "string" then return nil end
  local directory = index_url:match("^(https://[%w.%-]+/[^%s?#]*)index%.xml$")
    or index_url:match("^(http://127%.0%.0%.1:%d+/[^%s?#]*)index%.xml$")
  if directory and directory:sub(-1) == "/" then return directory .. "latest-version.txt" end
end

function M.release_version(body)
  local major, minor, patch = body:match("^%s*(%d+)%.(%d+)%.(%d+)%s*$")
  if major and tonumber(major) <= 65535 and tonumber(minor) <= 65535 and tonumber(patch) <= 65535 then
    return major .. "." .. minor .. "." .. patch
  end
end

function M.set_notifications(r, enabled)
  r.SetExtState(section, "notifications_disabled", enabled and "0" or "1", true)
  r.DeleteExtState(section, "snooze_until", true)
end

function M.snooze(r, now)
  r.SetExtState(section, "snooze_until", tostring(now + 86400), true)
end

function M.preferences(r)
  return r.GetExtState(section, "notifications_disabled") ~= "1",
    tonumber(r.GetExtState(section, "snooze_until")) or 0
end

function M.installed_bundle(r, path)
  if not (r.ReaPack_GetOwner and r.ReaPack_GetEntryInfo and r.ReaPack_FreeEntry
      and r.ReaPack_GetRepositoryInfo and r.ReaPack_CompareVersions and r.ReaPack_BrowsePackages) then
    return nil, "Install or update ReaPack to check for M3 Workflow updates."
  end
  local entry = r.ReaPack_GetOwner(path)
  if not entry then
    return nil, "ReaPack does not manage this copy. If you installed it from the Git repository, update your clone with Git."
  end
  local ok, repository, category, package_name, _, _, version, _, flags = r.ReaPack_GetEntryInfo(entry)
  r.ReaPack_FreeEntry(entry)
  if not ok or category ~= bundle_category or package_name ~= bundle_name then
    return nil, "This action needs to be installed with the M3 Workflow ReaPack bundle."
  end
  local configured, index_url, enabled = r.ReaPack_GetRepositoryInfo(repository)
  local bundle = { repository = repository, version = version, pinned = flags & 1 ~= 0 }
  if not configured or not enabled then
    return bundle, "Enable the M3 Workflow repository in ReaPack’s Manage repositories window, then check again."
  end
  bundle.version_url = M.version_url(index_url)
  if not bundle.version_url then
    return bundle, "The M3 Workflow repository does not have a supported update URL."
  end
  return bundle
end

local function quote(value)
  return "'" .. value:gsub("'", "'\\''") .. "'"
end

function M.dispose(request)
  if not request then return end
  os.remove(request.base)
  os.remove(request.base .. ".body")
  os.remove(request.base .. ".status")
end

local function supported(r)
  return not r.GetOS():match("^Win")
end

function M.start(r, url)
  if not supported(r) then
    return nil, "The update check is available on macOS and Linux. Use ReaPack to check for updates on Windows."
  end
  local created, base = pcall(os.tmpname)
  if not created or not base then
    return nil, "Could not create a temporary file for the update check."
  end
  local request = { base = base, deadline = r.time_precise() + timeout_seconds + 1 }
  local body, result = quote(base .. ".body"), quote(base .. ".status")
  local command = "curl --disable --silent --fail --location --max-redirs 3 --proto-redir =https --max-time "
    .. timeout_seconds .. " --max-filesize 64 --globoff --output " .. body .. " -- " .. quote(url)
    .. '; printf "%s\\n" "$?" > ' .. result
    .. "; if [ -f " .. quote(base) .. " ]; then sleep 8; fi"
    .. "; rm -f -- " .. quote(base) .. " " .. body .. " " .. result
  local worker = io.open(base, "w")
  local written
  if worker then
    written = worker:write(command, "\n")
    written = worker:close() and written
  end
  local launched = written and r.ExecProcess('/bin/sh "' .. base .. '"', -1)
  if not launched then
    M.dispose(request)
    return nil, "Could not start the update check. Try again or check in ReaPack."
  end
  return request
end

function M.poll(r, request)
  local latest
  local result = io.open(request.base .. ".status", "r")
  local exit_code
  if result then
    exit_code = tonumber(result:read("*l"))
    result:close()
  end
  if not exit_code and r.time_precise() < request.deadline then return end
  local body = exit_code == 0 and io.open(request.base .. ".body", "r")
  if body then
    local text = body:read(65) or ""
    if #text <= 64 then latest = M.release_version(text) end
    body:close()
  end
  M.dispose(request)
  return true, latest
end

-- Starts ReaPack's Synchronize packages. Returns false when that action is missing.
function M.synchronize(r)
  local command = r.NamedCommandLookup(M.SYNC_COMMAND)
  if not command or command == 0 then return false end
  r.Main_OnCommand(command, 0)
  return true
end

-- ReaScripts have separate Lua states. Session ExtState shares results and in-flight checks.
function M.cached_version(r, bundle)
  local expires, version = r.GetExtState(section, "latest:" .. bundle.version_url):match("^(%d+):(.+)$")
  if expires and tonumber(expires) > os.time() then return version ~= "-" and version end
end

function M.cache_result(r, bundle, version)
  local expires = os.time() + (version and 900 or 60)
  r.SetExtState(section, "latest:" .. bundle.version_url, expires .. ":" .. (version or "-"), false)
end

function M.monitor(r, path)
  if not supported(r) then return end
  local bundle, problem = M.installed_bundle(r, path)
  if not bundle then return end
  local directory = path:match("^(.*[/\\])")
  if not directory then return end
  -- Tools sit in group folders beside M3 Hub; a tool at the root finds it one level down.
  local name = "M3 Hub/M3_Hub_Check for Updates.lua"
  local parent = directory:match("^(.*[/\\])[^/\\]+[/\\]$")
  local updater
  for _, base in ipairs({ parent, directory }) do
    if base and r.file_exists(base .. name) then
      updater = base .. name
      break
    end
  end
  if not updater then return end

  local request
  local next_check, available = 0, false
  return function()
    local enabled, snoozed_until = M.preferences(r)
    if not enabled or snoozed_until > os.time() then
      next_check, available = 0, false
      return
    end
    local now = r.time_precise()
    if now >= next_check then
      next_check = now + 2
      bundle, problem = M.installed_bundle(r, path)
      available = false
      if not bundle or problem or bundle.pinned then return end
      local latest = M.cached_version(r, bundle)
      available = latest and r.ReaPack_CompareVersions(latest, bundle.version) > 0
      if latest == nil and not request then
        local key = "checking:" .. bundle.version_url
        if (tonumber(r.GetExtState(section, key)) or 0) <= now then
          local checking = bundle
          request = M.start(r, checking.version_url)
          if request then
            -- Let the lock expire if the host action is stopped during a request.
            local lock = tostring(request.deadline)
            r.SetExtState(section, key, lock, false)
            local function poll()
              local done, version = M.poll(r, request)
              if not done then
                r.defer(poll)
              else
                request = nil
                if r.GetExtState(section, key) == lock then
                  r.DeleteExtState(section, key, false)
                  M.cache_result(r, checking, version)
                end
              end
            end
            r.defer(poll)
          else
            M.cache_result(r, checking, nil)
          end
        end
      end
    end
    if available then return updater end
  end
end

return M
