-- Throw Editor: OS-specific helpers (paths, quoting, background processes).
-- Everything OS-dependent lives here so the rest of the script is identical on Linux, macOS and Windows.

local M = {}

local os_name = reaper.GetOS() -- "Win32"/"Win64"/"OSX32"/"OSX64"/"macOS-arm64"/"Other" (Linux)
M.os_name = os_name
M.is_windows = os_name:find("^Win") ~= nil
M.is_mac = os_name:find("^OSX") ~= nil or os_name:find("^macOS") ~= nil
M.is_linux = not M.is_windows and not M.is_mac
M.sep = M.is_windows and "\\" or "/"
M.exe_suffix = M.is_windows and ".exe" or ""

-- Join path parts with the OS separator, without doubling separators.
function M.join(...)
  local out = nil
  for _, part in ipairs({ ... }) do
    if part and part ~= "" then
      if not out then
        out = part
      else
        out = out:gsub("[/\\]+$", "") .. M.sep .. part:gsub("^[/\\]+", "")
      end
    end
  end
  return out or ""
end

function M.dirname(path)
  return path:match("^(.*)[/\\][^/\\]*$") or "."
end

function M.basename(path)
  return path:match("([^/\\]+)$") or path
end

function M.file_exists(path)
  return path ~= nil and path ~= "" and reaper.file_exists(path)
end

function M.read_file(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local s = f:read("a")
  f:close()
  return s
end

function M.write_file(path, data)
  local f, err = io.open(path, "wb")
  if not f then return false, err end
  f:write(data)
  f:close()
  return true
end

function M.mkdir(path)
  -- Doc: "returns positive value on success, 0 on failure". An existing folder is fine either way:
  -- we only care that it exists afterwards.
  reaper.RecursiveCreateDirectory(path, 0)
  return true
end

-- Quote one argument for the shell that runs our job script.
-- POSIX sh: single quotes, with embedded ' written as '\''. Windows cmd: double quotes ("" not allowed in paths).
function M.shell_quote(s)
  s = tostring(s)
  if M.is_windows then
    return '"' .. s:gsub('"', '') .. '"'
  end
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

-- Folder for temporary job files (WAV export, whisper output). Per machine, inside REAPER's resource path.
function M.work_dir()
  local dir = M.join(reaper.GetResourcePath(), "Data", "ThrowEditor", "work")
  M.mkdir(dir)
  return dir
end

--[[ Run a list of commands in the background.
  cmds: array of argument arrays, e.g. { {"/path/whisper-cli", "-m", model, ...} }
  log_path: stdout+stderr of every command are appended here.
  done_path: written when the last command finishes, containing its exit code.
  Returns true, or false + message if the process could not be started.
  Verified on macOS (7.61) and Linux (7.59): ExecProcess(cmd, -1) returns immediately (non-nil),
  double-quoted arguments with spaces/apostrophes are passed intact. ]]
function M.run_background(cmds, job_base, log_path, done_path)
  local lines = {}
  if M.is_windows then
    -- Windows support is designed in but not tested yet (later phase).
    lines[#lines + 1] = "@echo off"
    for _, argv in ipairs(cmds) do
      local q = {}
      for i, a in ipairs(argv) do q[i] = M.shell_quote(a) end
      lines[#lines + 1] = table.concat(q, " ") .. " >> " .. M.shell_quote(log_path) .. " 2>&1"
    end
    lines[#lines + 1] = "echo %errorlevel% > " .. M.shell_quote(done_path)
    local script = job_base .. ".cmd"
    local ok, err = M.write_file(script, table.concat(lines, "\r\n") .. "\r\n")
    if not ok then return false, err end
    local r = reaper.ExecProcess('cmd.exe /C "' .. script .. '"', -2)
    if r == nil then return false, "could not start cmd.exe" end
    return true
  end
  lines[#lines + 1] = "#!/bin/sh"
  lines[#lines + 1] = "rc=0"
  for _, argv in ipairs(cmds) do
    local q = {}
    for i, a in ipairs(argv) do q[i] = M.shell_quote(a) end
    lines[#lines + 1] = table.concat(q, " ") .. " >> " .. M.shell_quote(log_path) .. " 2>&1 || rc=$?"
  end
  lines[#lines + 1] = "echo $rc > " .. M.shell_quote(done_path)
  local script = job_base .. ".sh"
  local ok, err = M.write_file(script, table.concat(lines, "\n") .. "\n")
  if not ok then return false, err end
  if script:find('"', 1, true) then return false, "job path contains a double quote: " .. script end
  local r = reaper.ExecProcess('/bin/sh "' .. script .. '"', -1)
  if r == nil then return false, "could not start /bin/sh" end
  return true
end

-- Number of CPU threads to give whisper (leave some for REAPER's audio).
function M.default_threads()
  return 4
end

return M
