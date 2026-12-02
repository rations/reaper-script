-- Deleting a throw (word menu > Remove throw, or right-click > Delete throw in the throw editor) clears its whole
-- span as it is in the envelope, also when it was stretched past the default length; it is then no longer found
-- for its word, a neighbouring throw is untouched, and Undo brings it back. Runs ONLY in a project whose file name
-- contains "vocalfx test"; temporary tracks, deleted afterwards. Output: Data/ThrowEditor/delete_throw_test.txt
local dir = debug.getinfo(1, "S").source:match("^@?(.*[/\\])tests[/\\]") or ""
package.path = dir .. "lib/?.lua;" .. package.path
local S, Th = require("sends"), require("throws")
local out = io.open(reaper.GetResourcePath() .. "/Data/ThrowEditor/delete_throw_test.txt", "w")
local fails = 0
local function w(...) out:write(string.format(...), "\n") out:flush() end
local function check(ok, what) if not ok then fails = fails + 1 end w("%s  %s", ok and "ok  " or "FAIL", what) end
local _, projfn = reaper.EnumProjects(-1)
if not projfn:find("vocalfx test", 1, true) then w("ABORT: not a test project: %s", projfn) out:close() return end

reaper.Undo_BeginBlock()
local n = reaper.CountTracks(0)
reaper.InsertTrackAtIndex(n, false) reaper.InsertTrackAtIndex(n + 1, false)
local src, d1 = reaper.GetTrack(0, n), reaper.GetTrack(0, n + 1)
local i1 = reaper.CreateTrackSend(src, d1)
reaper.Undo_EndBlock("Throw Editor: delete test setup (temporary tracks)", -1)
local T0 = reaper.GetProjectLength(0) + 60
local ramp = 0.0005
local function env() return S.peek_env(src, i1) end
local function val(t)
  local e = env()
  local _, v = reaper.Envelope_Evaluate(e, t, 48000, 1)
  return reaper.ScaleFromEnvelopeMode(reaper.GetEnvelopeScalingMode(e), v)
end
local function write(d)
  S.apply(src, i1, "d1", { { t0 = d.a, t1 = d.c, fade_in = d.b - d.a, fade_out = d.d - d.c, in_shape = d.in_shape,
    out_shape = d.out_shape, pts = d.pts } }, "pulse", 10 ^ (d.level_db / 20), ramp, "test write")
  Th.record(src, d1, env(), { d })
end

-- word 1 at T0..T0+0.6: its throw starts 0.3 s early and has a 3 s tail (much longer than a default tail)
local A = { a = T0 - 0.3, b = T0 - 0.25, c = T0 + 0.6, d = T0 + 3.6, level_db = -6, in_shape = 1, out_shape = 1,
  pts = {}, sel = { T0, T0 + 0.6 } }
-- word 2, 5 s later, with its own throw
local B = { a = T0 + 5, b = T0 + 5.05, c = T0 + 5.6, d = T0 + 6.6, level_db = -6, in_shape = 1, out_shape = 1,
  pts = {}, sel = { T0 + 5, T0 + 5.6 } }
write(A) write(B)
check(val(T0 + 2.0) > 0.01 and val(T0 - 0.1) > 0.01, "throw A written (early start, long tail)")

-- as ui.lua do_remove(): the word's throw as it is now, and at least the default length after the word
local def_end = T0 + 0.6 -- the default hold and tail (both 0 ms by default)
local rec = Th.find(src, d1, env(), T0, T0 + 0.6)
check(rec ~= nil, "throw A found for its word")
local t0, t1 = T0, def_end
if rec then t0, t1 = math.min(t0, rec.a), math.max(t1, rec.d) end
S.apply(src, i1, "d1", { { t0 = t0, t1 = t1 } }, "remove", 1, ramp, "test remove")
check(val(T0 - 0.1) < 1e-6 and val(T0 + 0.3) < 1e-6 and val(T0 + 2.0) < 1e-6 and val(T0 + 3.5) < 1e-6,
  "after Remove: nothing left of throw A (early start and long tail gone too)")
check(Th.find(src, d1, env(), T0, T0 + 0.6) == nil, "after Remove: no throw found for word 1")
check(math.abs(val(T0 + 5.3) - 10 ^ (-6 / 20)) < 1e-3 and Th.find(src, d1, env(), T0 + 5, T0 + 5.6) ~= nil,
  "throw B (next word) untouched")
local listed = Th.list(src, d1, env(), T0 - 1, T0 + 10)
check(#listed == 1, "only throw B can still be clicked in the waveform (" .. #listed .. " listed)")

reaper.Undo_DoUndo2(0)
local back = Th.find(src, d1, env(), T0, T0 + 0.6)
check(back ~= nil and math.abs(back.d - (T0 + 3.6)) < 1e-9 and val(T0 + 2.0) > 0.01, "after Undo: throw A is back")

-- as ui.lua delete_throw() on another throw (B, from the waveform list): its A..D
local b = Th.list(src, d1, env(), T0 + 4, T0 + 7)[1]
S.apply(src, i1, "d1", { { t0 = b.a, t1 = b.d } }, "remove", 1, ramp, "test delete")
check(val(T0 + 5.3) < 1e-6 and Th.find(src, d1, env(), T0 + 5, T0 + 5.6) == nil, "Delete throw: B gone")
check(Th.find(src, d1, env(), T0, T0 + 0.6) ~= nil, "Delete throw: A untouched")

reaper.Undo_BeginBlock()
reaper.DeleteTrack(d1) reaper.DeleteTrack(src)
reaper.Undo_EndBlock("Throw Editor: delete test (temporary tracks removed)", -1)
reaper.UpdateArrange()
w("%s", fails == 0 and "ALL OK" or (fails .. " FAILED"))
w("done")
out:close()
