-- @description Throw Editor: send-effect throws on words (words, phrases or time ranges)
-- @version 0.1.0
-- @author Throw Editor
-- @about
--   Lyrics of the source track (transcribed with whisper.cpp, cached in the project) on the left,
--   the track's FX returns on the right. Select words and shape the throw in the throw editor below them: it
--   is written on the send's volume envelope as you edit it; Remove clears it. Works on audio (transcription), MIDI (notes/lyrics)
--   and any track via REAPER's time selection.
--   Requires REAPER 5.95+ and ReaImGui 0.10+ (ReaPack: ReaTeam Extensions). whisper-cli and a ggml model
--   go in <REAPER resource path>/Data/ThrowEditor/ (or locate them in Settings).
-- @provides
--   [nomain] lib/*.lua
--   [nomain] lib/json.LICENSE

local SCRIPT_NAME = "Throw Editor"
local MIN_REAPER = 5.95

local function fail(msg)
  reaper.ShowMessageBox(msg, SCRIPT_NAME, 0)
end

-- REAPER version (e.g. "7.61/macOS-arm64" -> 7.61)
local ver = tonumber(reaper.GetAppVersion():match("^(%d+%.%d+)")) or 0
if ver < MIN_REAPER then
  fail(string.format("%s needs REAPER %.2f or newer (this is %s).", SCRIPT_NAME, MIN_REAPER, reaper.GetAppVersion()))
  return
end

-- ReaImGui (Lua API pinned to 0.10, so later ReaImGui versions keep working)
if not reaper.ImGui_GetBuiltinPath then
  fail(SCRIPT_NAME .. " needs the ReaImGui extension.\n\n" ..
    "Install it: Extensions → ReaPack → Browse packages → search “ReaImGui” → right-click → Install → Apply,\n" ..
    "then restart REAPER.")
  return
end
local script_dir = debug.getinfo(1, "S").source:match("^@?(.*[/\\])") or "./"
package.path = script_dir .. "lib/?.lua;" .. reaper.ImGui_GetBuiltinPath() .. "/?.lua;" .. package.path
local ok, ImGui = pcall(function() return require("imgui")("0.10") end)
if not ok then
  fail(SCRIPT_NAME .. " needs ReaImGui 0.10 or newer (update it with Extensions → ReaPack → Synchronize packages).\n\n" .. tostring(ImGui))
  return
end

-- Re-running the action closes the window (toggle). Built-in since REAPER 7.03; optional.
if reaper.set_action_options then reaper.set_action_options(1) end

local UI = require("ui")
UI.init(ImGui)
-- When the script ends (window closed, action run again, or an error): take away a live preview and undo a
-- return Solo (other sends unmuted) and the source track's Solo (if "Solo source" set it).
reaper.atexit(function() UI.shutdown() end)

local function loop()
  local ok2, open = pcall(UI.frame)
  if not ok2 then
    local msg = "Throw Editor error: " .. tostring(open) .. "\n"
    reaper.ShowConsoleMsg(msg)
    -- also keep it in a file (useful when testing remotely)
    local f = io.open(reaper.GetResourcePath() .. "/Data/ThrowEditor/error.log", "a")
    if f then f:write(os.date("%Y-%m-%d %H:%M:%S "), msg) f:close() end
    return
  end
  if open then reaper.defer(loop) end
end
reaper.defer(loop)
