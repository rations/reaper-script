-- Throws over a baseline: a send with a bed of effect under the whole track (here -20 dB) keeps that level on both
-- sides of every throw. Writing, re-editing, deleting, Undo all and a throw lower than the baseline (a dip) are
-- checked; fades and tails follow their shapes from / back to the baseline. Runs ONLY in a project whose file name
-- contains "vocalfx test"; temporary tracks, deleted afterwards. Output: Data/ThrowEditor/baseline_test.txt
local dir = debug.getinfo(1, "S").source:match("^@?(.*[/\\])tests[/\\]") or ""
package.path = dir .. "lib/?.lua;" .. package.path
local S, Th, Fd = require("sends"), require("throws"), require("fades")
local out = io.open(reaper.GetResourcePath() .. "/Data/ThrowEditor/baseline_test.txt", "w")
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
reaper.Undo_EndBlock("Throw Editor: baseline test setup (temporary tracks)", -1)
local T0 = reaper.GetProjectLength(0) + 60
local ramp = 0.0005
local BASE_DB = -20
local BASE = 10 ^ (BASE_DB / 20)

local function env() return S.peek_env(src, i1) end
local function mode() return reaper.GetEnvelopeScalingMode(env()) end
local function raw_at(t) local _, v = reaper.Envelope_Evaluate(env(), t, 48000, 1) return v end
local function val(t) return reaper.ScaleFromEnvelopeMode(mode(), raw_at(t)) end
local function db(g) return g > 0 and 20 * math.log(g, 10) or -999 end
local function near_db(g, want_db, tol) return math.abs(db(g) - want_db) < (tol or 0.01) end
local function write(d, clear)
  S.apply(src, i1, "d1", { { t0 = d.a, t1 = d.c, fade_in = d.b - d.a, fade_out = d.d - d.c, in_shape = d.in_shape,
    out_shape = d.out_shape, pts = d.pts, clear = clear } }, "pulse", 10 ^ (d.level_db / 20), ramp, "test write")
  Th.record(src, d1, env(), { d })
end
-- the envelope is at the baseline everywhere in t0..t1 (checked every 10 ms)
local function flat(t0, t1)
  local worst = 0
  for t = t0, t1, 0.01 do worst = math.max(worst, math.abs(db(val(t)) - BASE_DB)) end
  return worst < 0.01, worst
end

-- the user's baseline: the send envelope (activated by Throw Editor, closed) set to -20 dB with one point, as
-- dragging the envelope lane's fader does
reaper.Undo_BeginBlock()
local e = S.get_env(src, i1)
reaper.DeleteEnvelopePointRange(e, -1, math.huge)
reaper.InsertEnvelopePoint(e, 0, reaper.ScaleToEnvelopeMode(reaper.GetEnvelopeScalingMode(e), BASE), 0, 0, false, true)
reaper.Envelope_SortPoints(e)
reaper.Undo_EndBlock("Throw Editor: baseline test: baseline -20 dB", -1)
check(near_db(val(T0), BASE_DB), "baseline set: -20 dB")

-- throw A: -6 dB, fade-in type 2 (0.2 s), tail type 3 (0.5 s)
local A = { a = T0, b = T0 + 0.2, c = T0 + 0.8, d = T0 + 1.3, level_db = -6, in_shape = 2, out_shape = 3, pts = {},
  sel = { T0, T0 + 0.6 } }
write(A)
check(near_db(val(A.a - 0.5), BASE_DB) and near_db(val(A.a), BASE_DB), "A: baseline kept before the throw and at A")
check(near_db(val(A.d), BASE_DB) and near_db(val(A.d + 0.5), BASE_DB) and near_db(val(T0 + 100), BASE_DB),
  "A: baseline kept at D, after the throw and to the end of the song")
check(near_db(val(T0 - 10), BASE_DB) and near_db(val(0), BASE_DB), "A: baseline kept long before the throw")
check(near_db(val((A.b + A.c) / 2), -6), "A: hold at -6 dB")
local lo_in, lo_out = S.levels_around(env(), A.a, A.d, { { A.a - ramp, A.d + ramp } })
check(near_db(lo_in, BASE_DB) and near_db(lo_out, BASE_DB), "levels_around skips the throw's own span: -20 / -20")
-- the lane follows the shape pictures, stretched from the baseline to the level
local rlo, rtop = reaper.ScaleToEnvelopeMode(mode(), BASE), reaper.ScaleToEnvelopeMode(mode(), 10 ^ (-6 / 20))
local worst_in, worst_out = 0, 0
for k = 0, 200 do
  local x = k / 200
  worst_in = math.max(worst_in, math.abs(raw_at(A.a + (A.b - A.a) * x) - (rlo + Fd.fade_in(2, x) * (rtop - rlo))) / rtop)
  worst_out = math.max(worst_out, math.abs(raw_at(A.c + (A.d - A.c) * x) - (rlo + Fd.fade_out(3, x) * (rtop - rlo))) / rtop)
end
check(worst_in < 0.005, string.format("A: fade-in in the lane follows type 2 from the baseline (%.4f)", worst_in))
check(worst_out < 0.005, string.format("A: tail in the lane follows type 3 back to the baseline (%.4f)", worst_out))
check(Th.find(src, d1, env(), T0, T0 + 0.6) ~= nil, "A: found for its word")

-- throw B: natural tail, starting inside A's tail (overlap) - never below the baseline, ends on it
local B = { a = T0 + 1.1, b = T0 + 1.15, c = T0 + 1.6, d = T0 + 2.4, level_db = -3, in_shape = 1, out_shape = 0,
  pts = {}, sel = { T0 + 1.1, T0 + 1.6 } }
write(B)
local lowest = math.huge
for t = A.a, B.d + 0.2, 0.002 do lowest = math.min(lowest, db(val(t))) end
check(lowest > BASE_DB - 0.01, string.format("A + B: never below the baseline (lowest %.2f dB)", lowest))
local tail_ok = true
for k = 1, Fd.TAIL_STEPS - 1 do
  local want = BASE + (10 ^ (-3 / 20) - BASE) * 10 ^ (-(Fd.TAIL_DB * k / Fd.TAIL_STEPS) / 20)
  if math.abs(val(B.c + (B.d - B.c) * k / Fd.TAIL_STEPS) - want) > 1e-4 then tail_ok = false end
end
check(tail_ok and near_db(val(B.d), BASE_DB) and near_db(val(B.d + 1), BASE_DB),
  "B: natural tail falls evenly in dB onto the baseline")

-- throw C with a user point in the hold, 5 s later
local C = { a = T0 + 5, b = T0 + 5.1, c = T0 + 6, d = T0 + 6.4, level_db = -6, in_shape = 1, out_shape = 1,
  pts = { { sec = "hold", x = 0.5, r = 0.5 } }, sel = { T0 + 5, T0 + 6 } }
write(C)
check(math.abs(val(C.b + (C.c - C.b) * 0.5) - 0.5 * 10 ^ (-6 / 20)) < 1e-4, "C: passes through the user's point")
check(select(1, flat(B.d + 0.01, C.a - 0.01)), "between B and C: baseline untouched")

-- re-edit C (as ui.lua commit: the old version cleared first): later start, lower level
local C2 = { a = T0 + 5.3, b = T0 + 5.4, c = T0 + 6, d = T0 + 6.2, level_db = -10, in_shape = 1, out_shape = 1,
  pts = {}, sel = { T0 + 5, T0 + 6 } }
write(C2, { C.a, C.d })
check(select(1, flat(B.d + 0.01, C2.a)), "C re-edited: baseline back where the old start was")
check(select(1, flat(C2.d, C.d + 1)), "C re-edited: baseline back where the old tail was")
check(near_db(val((C2.b + C2.c) / 2), -10), "C re-edited: hold at -10 dB")

-- dip D: a throw below the baseline (-40 dB), 10 s later
local D = { a = T0 + 10, b = T0 + 10.1, c = T0 + 10.6, d = T0 + 10.8, level_db = -40, in_shape = 1, out_shape = 0,
  pts = {}, sel = { T0 + 10, T0 + 10.6 } }
write(D)
check(near_db(val((D.b + D.c) / 2), -40) and near_db(val(D.a - 0.01), BASE_DB) and near_db(val(D.d + 0.01), BASE_DB),
  "D (dip): -40 dB in the hold, baseline on both sides")
local highest = -math.huge
for t = D.a, D.d, 0.002 do highest = math.max(highest, db(val(t))) end
check(highest < BASE_DB + 0.01, string.format("D (dip): never above the baseline (highest %.2f dB)", highest))

-- delete C (as ui.lua delete_throw: its A..D)
local c = Th.find(src, d1, env(), T0 + 5, T0 + 6)
S.apply(src, i1, "d1", { { t0 = c.a, t1 = c.d } }, "remove", 1, ramp, "test delete")
local ok_c, worst_c = flat(B.d + 0.01, D.a - 0.01)
check(ok_c, string.format("Delete C: baseline from B to D (worst %.3f dB)", worst_c))
check(near_db(val((D.b + D.c) / 2), -40), "Delete C: D untouched")

-- Undo all (as ui.lua undo_all: every recorded span)
S.remove_many(src, { { idx = i1, spans = Th.spans(src, d1) } }, ramp, "test undo all")
local ok_all, worst_all = flat(T0 - 1, T0 + 12)
check(ok_all, string.format("Undo all: baseline everywhere (worst %.3f dB)", worst_all))
reaper.Undo_DoUndo2(0)
check(near_db(val((D.b + D.c) / 2), -40) and near_db(val((B.b + B.c) / 2), -3), "Cmd+Z after Undo all: throws back")

reaper.Undo_BeginBlock()
reaper.DeleteTrack(d1) reaper.DeleteTrack(src)
reaper.Undo_EndBlock("Throw Editor: baseline test (temporary tracks removed)", -1)
reaper.UpdateArrange()
w("%s", fails == 0 and "ALL OK" or (fails .. " FAILED"))
w("done")
out:close()
