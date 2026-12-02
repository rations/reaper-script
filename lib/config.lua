-- VocalFX: per-machine settings (stored with SetExtState, so each computer keeps its own paths).

local P = require("platform")

local M = {}
local SECTION = "VocalFX"

-- Default values. Times are in milliseconds, level in dB.
M.defaults = {
  whisper_path = P.join(reaper.GetResourcePath(), "Data", "VocalFX", "whisper-cli" .. P.exe_suffix),
  model_path = P.join(reaper.GetResourcePath(), "Data", "VocalFX", "ggml-large-v3-turbo.bin"),
  language = "en",     -- whisper -l value; "auto" lets whisper detect it
  threads = P.default_threads(),
  end_ms = 150,        -- "End" = the last N ms of a word
  hold_ms = 0,         -- keep the send open this long after the word ends
  level_db = -3.4,     -- send-envelope level inside a pulse (hand-drawn reference pulse: gain 0.676 = -3.4 dB)
  ramp_ms = 0.5,       -- edge length when there is no fade (hand-drawn reference pulse: 0.5 ms)
  fade_in_ms = 0,      -- throw rises over this time (0 = hard edge)
  fade_out_ms = 0,     -- tail: throw falls to silence over this time after the word (+ hold)
  refine = true,       -- snap word starts/ends to the audio after transcription
  refine_db = 24,      -- a word ends where the level falls this many dB below the word's peak
  end_note = "ms",     -- "ms" or a note value (see timing.lua), for each length below
  hold_note = "ms",
  fade_in_note = "ms",
  fade_out_note = "ms",
  fade_in_shape = 1,   -- REAPER fade type 1..7 for the rise (1 = linear); see fades.lua
  fade_out_shape = 0,  -- REAPER fade type 1..7 for the tail, or 0 = natural tail (even fall in dB)
  snap = false,        -- throw editor: snap handles to REAPER's grid
  autoscroll = true,   -- throw editor: follow playback (page jumps) and the edit cursor
  live_preview = true, -- throw editor: hear the throw while shaping it, before Apply (preview.lua)
  audition = true,     -- after Whole/End, play from shortly before the new throw
  preroll_ms = 1000,   -- how far before the throw playback starts
}

local NUMERIC = { threads = true, end_ms = true, hold_ms = true, level_db = true, ramp_ms = true, refine_db = true,
  preroll_ms = true, fade_in_ms = true, fade_out_ms = true, fade_in_shape = true, fade_out_shape = true }
local BOOLEAN = { refine = true, audition = true, snap = true, live_preview = true, autoscroll = true }

function M.get(key)
  local v = reaper.GetExtState(SECTION, key)
  if v == nil or v == "" then return M.defaults[key] end
  if NUMERIC[key] then return tonumber(v) or M.defaults[key] end
  if BOOLEAN[key] then return v == "1" end
  return v
end

function M.set(key, value)
  if BOOLEAN[key] then value = value and "1" or "0" end
  -- persist=true: written to reaper-extstate.ini; values never contain newlines.
  reaper.SetExtState(SECTION, key, tostring(value), true)
end

function M.reset(key)
  reaper.DeleteExtState(SECTION, key, true)
end

-- whisper.cpp's -dtw preset name for a model file, or nil if unknown (then DTW word timing is not used).
-- Preset names from `whisper-cli --help` / whisper.cpp source (v1.9.6).
local DTW = {
  ["tiny"] = "tiny", ["tiny.en"] = "tiny.en", ["base"] = "base", ["base.en"] = "base.en",
  ["small"] = "small", ["small.en"] = "small.en", ["medium"] = "medium", ["medium.en"] = "medium.en",
  ["large-v1"] = "large.v1", ["large-v2"] = "large.v2", ["large-v3"] = "large.v3",
  ["large-v3-turbo"] = "large.v3.turbo",
}

function M.dtw_preset(model_path)
  local name = P.basename(model_path or ""):match("^ggml%-(.-)%.bin$")
  if not name then return nil end
  name = name:gsub("%-q%d.*$", "") -- quantized models (e.g. -q5_0) keep the same alignment heads
  return DTW[name]
end

return M
