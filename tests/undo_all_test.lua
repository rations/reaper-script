-- "Undo all" (ui.lua undo_all: Th.spans + S.remove_many): every throw Throw Editor wrote on the source track's returns
-- is cleared in one undo step, including a throw whose tail a later throw wrote over and the earlier versions of an
-- edited throw; envelope points outside Throw Editor's throws stay; one Undo brings everything back.
-- Runs ONLY in a project whose file name contains "vocalfx test"; temporary tracks, deleted afterwards.
-- Output: Data/ThrowEditor/undo_all_test.txt
local dir = debug.getinfo(1, "S").source:match("^@?(.*[/\\])tests[/\\]") or ""
package.path = dir .. "lib/?.lua;" .. package.path
local S, Th = require("sends"), require("throws")
local out = io.open(reaper.GetResourcePath() .. "/Data/ThrowEditor/undo_all_test.txt", "w")
local fails = 0
local function w(...) out:write(string.format(...), "\n") out:flush() end
local function check(ok, what) if not ok then fails = fails + 1 end w("%s  %s", ok and "ok  " or "FAIL", what) end
local _, projfn = reaper.EnumProjects(-1)
if not projfn:find("vocalfx test", 1, true) then w("ABORT: not a test project: %s", projfn) out:close() return end

reaper.Undo_BeginBlock()
local n = reaper.CountTracks(0)
for k = 0, 2 do reaper.InsertTrackAtIndex(n + k, false) end
local src, r1, r2 = reaper.GetTrack(0, n), reaper.GetTrack(0, n + 1), reaper.GetTrack(0, n + 2)
local i1, i2 = reaper.CreateTrackSend(src, r1), reaper.CreateTrackSend(src, r2)
reaper.Undo_EndBlock("Throw Editor: undo all test setup (temporary tracks)", -1)
local T0 = reaper.GetProjectLength(0) + 60
local ramp = 0.0005
local function env(i) return S.peek_env(src, i) end
local function val(i, t)
  local e = env(i)
  local _, v = reaper.Envelope_Evaluate(e, t, 48000, 1)
  return reaper.ScaleFromEnvelopeMode(reaper.GetEnvelopeScalingMode(e), v)
end
local function throw(t, tail) return { a = t, b = t + 0.05, c = t + 0.6, d = t + 0.6 + (tail or 1), level_db = -6,
  in_shape = 1, out_shape = 1, pts = {}, sel = { t, t + 0.6 } } end
local function write(i, dest, d, clear)
  S.apply(src, i, "r", { { t0 = d.a, t1 = d.c, fade_in = d.b - d.a, fade_out = d.d - d.c, in_shape = d.in_shape,
    out_shape = d.out_shape, pts = d.pts, clear = clear } }, "pulse", 10 ^ (d.level_db / 20), ramp, "test write")
  Th.record(src, dest, env(i), { d })
end

-- return 1: A with a 3 s tail, then B written inside A's tail (A's fingerprint changes: no longer "in the
-- envelope" as written), and C edited once (its first version superseded)
local A, B, C = throw(T0, 3), throw(T0 + 2), throw(T0 + 6)
write(i1, r1, A) write(i1, r1, B) write(i1, r1, C)
local C2 = Th.copy(C) C2.d = C.d + 1
write(i1, r1, C2, { C.a, C.d })
-- return 2: one throw, and a point drawn by hand far away from it (not Throw Editor's)
local D = throw(T0 + 10)
write(i2, r2, D)
local e2 = env(i2)
reaper.InsertEnvelopePoint(e2, T0 + 20, reaper.ScaleToEnvelopeMode(reaper.GetEnvelopeScalingMode(e2), 0.5), 0, 0, false, true)
reaper.Envelope_SortPoints(e2)
check(val(i1, T0 + 0.3) > 0.01 and val(i1, T0 + 1.5) > 0.01 and val(i1, T0 + 2.3) > 0.01 and val(i1, T0 + 7.2) > 0.01
  and val(i2, T0 + 10.3) > 0.01, "throws written on both returns")

-- as ui.lua undo_all()
local jobs = {}
for _, x in ipairs({ { i1, r1 }, { i2, r2 } }) do
  local sp = Th.spans(src, x[2])
  if #sp > 0 then jobs[#jobs + 1] = { idx = x[1], spans = sp } end
end
check(#jobs == 2, "both returns have throws to clear")
local cnt0 = reaper.GetProjectStateChangeCount(0)
local cleared = S.remove_many(src, jobs, ramp, "test undo all")
check(cleared > 0, "spans cleared: " .. cleared)
local open = false
for k = 0, 120 do
  local t = T0 - 0.5 + k * 0.1
  if t < T0 + 19 and (val(i1, t) > 1e-6 or val(i2, t) > 1e-6) then open = true end
end
check(not open, "every throw gone on both returns (incl. A's tail under B and C's longer edit)")
check(#Th.list(src, r1, env(i1), T0 - 1, T0 + 30) == 0 and #Th.list(src, r2, env(i2), T0 - 1, T0 + 30) == 0,
  "no throws left to click in the throw editor")
check(math.abs(val(i2, T0 + 20) - 0.5) < 1e-3, "the hand-drawn point outside the throws is untouched")

reaper.Undo_DoUndo2(0)
check(val(i1, T0 + 0.3) > 0.01 and val(i1, T0 + 2.3) > 0.01 and val(i1, T0 + 7.2) > 0.01 and val(i2, T0 + 10.3) > 0.01,
  "one Undo: all throws back on both returns")
check(Th.find(src, r1, env(i1), T0 + 6, T0 + 6.6) ~= nil and Th.find(src, r2, env(i2), T0 + 10, T0 + 10.6) ~= nil,
  "after Undo the throw editor finds them again")
w("(project state changes during Undo all: %d)", reaper.GetProjectStateChangeCount(0) - cnt0)

reaper.Undo_BeginBlock()
reaper.DeleteTrack(r2) reaper.DeleteTrack(r1) reaper.DeleteTrack(src)
reaper.Undo_EndBlock("Throw Editor: undo all test (temporary tracks removed)", -1)
reaper.UpdateArrange()
w("%s", fails == 0 and "ALL OK" or (fails .. " FAILED"))
w("done")
out:close()
