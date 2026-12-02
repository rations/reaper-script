-- Throw Editor: lengths as note values that follow the project's tempo map (handles tempo changes).

local M = {}

-- label -> length in quarter notes
M.NOTES = {
  { "ms", nil },
  { "1/64", 1 / 16 },
  { "1/32", 1 / 8 },
  { "1/16T", 1 / 6 }, { "1/16", 1 / 4 }, { "1/16.", 3 / 8 },
  { "1/8T", 1 / 3 }, { "1/8", 1 / 2 }, { "1/8.", 3 / 4 },
  { "1/4T", 2 / 3 }, { "1/4", 1 }, { "1/4.", 3 / 2 },
  { "1/2", 2 }, { "1/2.", 3 },
  { "1/1", 4 }, { "2/1", 8 },
}
local QN = {}
for _, n in ipairs(M.NOTES) do if n[2] then QN[n[1]] = n[2] end end

-- Length in seconds of `note` starting at time t (forward), or ending at time t (backward = true).
-- note == "ms" (or unknown) -> ms / 1000.
function M.length(note, ms, t, backward)
  local qn = QN[note or "ms"]
  if not qn then return (ms or 0) / 1000 end
  local q = reaper.TimeMap2_timeToQN(0, t)
  if backward then return t - reaper.TimeMap2_QNToTime(0, q - qn) end
  return reaper.TimeMap2_QNToTime(0, q + qn) - t
end

-- Duration in quarter notes between t0 and t1 (for display).
function M.qn_between(t0, t1)
  return reaper.TimeMap2_timeToQN(0, t1) - reaper.TimeMap2_timeToQN(0, t0)
end

-- Tempo (BPM, quarter-note based) and time signature at t, for display.
function M.tempo_at(t)
  local num, den, bpm = reaper.TimeMap_GetTimeSigAtTime(0, t)
  return bpm, num, den
end

return M
