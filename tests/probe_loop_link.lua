-- Probe (test project only): does setting the time selection by API move the loop points too, and which action is
-- "loop points linked to time selection" (and its state)? Restores time selection and loop points afterwards.
-- Output: Data/VocalFX/probe_loop_link.txt
local out = io.open(reaper.GetResourcePath() .. "/Data/VocalFX/probe_loop_link.txt", "w")
local function w(...) out:write(string.format(...), "\n") out:flush() end
local _, projfn = reaper.EnumProjects(-1)
if not projfn:find("vocalfx test", 1, true) then w("ABORT: not a test project: %s", projfn) out:close() return end

local main = reaper.SectionFromUniqueID(0)
local link_id
for id = 40000, 42999 do
  local txt = reaper.kbd_getTextFromCmd(id, main)
  if txt and txt:lower():find("loop points linked to time selection", 1, true) then
    w("action %d: %s  (toggle state %d)", id, txt, reaper.GetToggleCommandState(id))
    if txt:lower():find("toggle", 1, true) then link_id = id end
  end
end

local ts0, ts1 = reaper.GetSet_LoopTimeRange2(0, false, false, 0, 0, false)
local lp0, lp1 = reaper.GetSet_LoopTimeRange2(0, false, true, 0, 0, false)
w("before: time selection %.3f-%.3f, loop %.3f-%.3f", ts0, ts1, lp0, lp1)
local T = reaper.GetProjectLength(0) + 30
reaper.GetSet_LoopTimeRange2(0, true, false, T, T + 1, false)
local a, b = reaper.GetSet_LoopTimeRange2(0, false, true, 0, 0, false)
w("after setting the time selection only: loop %.3f-%.3f -> %s", a, b,
  (math.abs(a - T) < 1e-6 and math.abs(b - T - 1) < 1e-6) and "loop FOLLOWED" or "loop did NOT follow")
reaper.GetSet_LoopTimeRange2(0, true, true, T + 2, T + 3, false)
a, b = reaper.GetSet_LoopTimeRange2(0, false, false, 0, 0, false)
w("after setting the loop only: time selection %.3f-%.3f -> %s", a, b,
  (math.abs(a - T - 2) < 1e-6) and "time selection FOLLOWED" or "time selection did NOT follow")
-- restore
reaper.GetSet_LoopTimeRange2(0, true, true, lp0, lp1, false)
reaper.GetSet_LoopTimeRange2(0, true, false, ts0, ts1, false)
local r0, r1 = reaper.GetSet_LoopTimeRange2(0, false, false, 0, 0, false)
local q0, q1 = reaper.GetSet_LoopTimeRange2(0, false, true, 0, 0, false)
w("restored: time selection %.3f-%.3f, loop %.3f-%.3f", r0, r1, q0, q1)
w("link action id: %s", tostring(link_id))
w("done")
out:close()
