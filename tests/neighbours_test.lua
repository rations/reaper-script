-- Throws next to each other on one return, over a baseline (-20 dB): a throw written into another one's tail keeps
-- that throw whole and findable (it can be clicked and edited as it was left), the baseline stays the baseline
-- (never another throw's level), re-editing or deleting one redraws the other from its own settings, Undo brings
-- the earlier state back with both throws found, and the live preview keeps the neighbour too. Runs ONLY in a project
-- whose file name contains "vocalfx test"; temporary tracks, deleted afterwards. Output: Data/ThrowEditor/neighbours_test.txt
local dir = debug.getinfo(1, "S").source:match("^@?(.*[/\\])tests[/\\]") or ""
package.path = dir .. "lib/?.lua;" .. package.path
local S, Th, Pv = require("sends"), require("throws"), require("preview")
local out = io.open(reaper.GetResourcePath() .. "/Data/ThrowEditor/neighbours_test.txt", "w")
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
reaper.Undo_EndBlock("Throw Editor: neighbours test setup (temporary tracks)", -1)
local T0 = reaper.GetProjectLength(0) + 60
local ramp = 0.0039
local BASE_DB = -20

local function env() return S.peek_env(src, i1) end
local function val(t)
  local e = env()
  local _, v = reaper.Envelope_Evaluate(e, t, 48000, 1)
  return reaper.ScaleFromEnvelopeMode(reaper.GetEnvelopeScalingMode(e), v)
end
local function db(g) return g > 0 and 20 * math.log(g, 10) or -999 end
local function near_db(g, want, tol) return math.abs(db(g) - want) < (tol or 0.01) end

-- as ui.lua: version_of, keep_on, commit, delete_throw
local function version_of(r, t)
  if r.sel and t.sel and math.abs(r.sel[1] - t.sel[1]) < 1e-6 and math.abs(r.sel[2] - t.sel[2]) < 1e-6 then return true end
  local a, d = t.a, t.d
  if t.applied then a, d = t.applied.a, t.applied.d end
  return math.abs(r.a - a) < 1e-6 and math.abs(r.d - d) < 1e-6
end
local function keep_on(e, skip)
  local o = {}
  if not e then return o end
  for _, r in ipairs(Th.list(src, d1, e, -math.huge, math.huge)) do if not skip(r) then o[#o + 1] = r end end
  return o
end
local function commit(d)
  local keep = keep_on(env(), function(r) return version_of(r, d) end)
  local _, rewritten = S.apply(src, i1, "d1", { { t0 = d.a, t1 = d.c, fade_in = d.b - d.a, fade_out = d.d - d.c,
    in_shape = d.in_shape, out_shape = d.out_shape, pts = d.pts, clear = d.applied and { d.applied.a, d.applied.d } or nil } },
    "pulse", 10 ^ (d.level_db / 20), ramp, "test write", keep)
  local recs = {}
  for _, r in ipairs(rewritten) do recs[#recs + 1] = r end
  recs[#recs + 1] = d
  Th.record(src, d1, env(), recs)
  d.applied = { a = d.a, d = d.d }
  return #rewritten
end
local function delete(r)
  local a, d = r.a, r.d
  if r.applied then a, d = r.applied.a, r.applied.d end
  local keep = keep_on(env(), function(x) return version_of(x, r) end)
  local _, rewritten = S.apply(src, i1, "d1", { { t0 = a, t1 = d } }, "remove", 1, ramp, "test delete", keep)
  Th.record(src, d1, env(), rewritten)
end
local function found(t0, t1, want)
  local r = Th.find(src, d1, env(), t0, t1)
  return r ~= nil and math.abs(r.a - want.a) < 1e-9 and math.abs(r.d - want.d) < 1e-9
    and math.abs(r.level_db - want.level_db) < 1e-9
end

-- baseline -20 dB (one point, as the lane's fader sets it)
reaper.Undo_BeginBlock()
local e0 = S.get_env(src, i1)
reaper.DeleteEnvelopePointRange(e0, -1, math.huge)
reaper.InsertEnvelopePoint(e0, 0, reaper.ScaleToEnvelopeMode(reaper.GetEnvelopeScalingMode(e0), 10 ^ (BASE_DB / 20)), 0, 0, false, true)
reaper.Envelope_SortPoints(e0)
reaper.Undo_EndBlock("Throw Editor: neighbours test: baseline", -1)

-- word 1 (T0..T0+0.6): throw A with a long natural tail; word 2 (T0+0.9..T0+1.3): throw B starting in A's tail
local A = { a = T0, b = T0 + 0.1, c = T0 + 0.6, d = T0 + 1.4, level_db = -6, in_shape = 1, out_shape = 0, pts = {},
  sel = { T0, T0 + 0.6 } }
local B = { a = T0 + 0.9, b = T0 + 1.0, c = T0 + 1.3, d = T0 + 1.7, level_db = -3, in_shape = 1, out_shape = 1, pts = {},
  sel = { T0 + 0.9, T0 + 1.3 } }
commit(A)
local nre = commit(B)
check(nre == 1, "B written in A's tail: A drawn again with it (" .. nre .. ")")
check(found(T0, T0 + 0.6, A), "A still found for its word, as it was left")
check(found(T0 + 0.9, T0 + 1.3, B), "B found for its word")
check(near_db(val(T0 - 0.5), BASE_DB) and near_db(val(B.d + 0.01), BASE_DB) and near_db(val(T0 + 60), BASE_DB),
  "baseline before A, after B and to the end of the song")
local lowest = math.huge
for t = A.a, B.d, 0.002 do lowest = math.min(lowest, db(val(t))) end
check(lowest > BASE_DB - 0.01, string.format("A + B: never below the baseline (lowest %.2f dB)", lowest))
check(near_db(val((A.b + A.c) / 2), -6) and near_db(val((B.b + B.c) / 2), -3), "holds: A -6 dB, B -3 dB")
check(#Th.list(src, d1, env(), T0 - 1, T0 + 3) == 2, "both can be clicked in the waveform")

-- re-edit A (as returning to it in the throw editor): lower level, earlier start
local A2 = Th.find(src, d1, env(), T0, T0 + 0.6)
A2.applied = { a = A2.a, d = A2.d }
A2.level_db, A2.a = -10, T0 - 0.1
commit(A2)
check(found(T0, T0 + 0.6, A2) and found(T0 + 0.9, T0 + 1.3, B), "A re-edited: both found (A as edited, B as it was)")
check(near_db(val((A2.b + A2.c) / 2), -10) and near_db(val((B.b + B.c) / 2), -3), "holds: A -10 dB, B -3 dB")
check(near_db(val(A2.a - 0.01), BASE_DB) and near_db(val(B.d + 0.01), BASE_DB), "baseline on both sides")

-- live preview of A (dragging its level): B stays whole while previewing; stopping puts the envelope back
local _, before = reaper.GetEnvelopeStateChunk(env(), "", false)
local P = Th.find(src, d1, env(), T0, T0 + 0.6)
P.applied = { a = P.a, d = P.d }
P.level_db = -14
Pv.update(src, i1, d1, P, ramp, "k1", 0, function(e) return keep_on(e, function(r) return version_of(r, P) end) end)
check(near_db(val((P.b + P.c) / 2), -14) and near_db(val((B.b + B.c) / 2), -3), "preview: A at -14 dB, B kept at -3 dB")
P.level_db = -16
Pv.update(src, i1, d1, P, ramp, "k2", 0, function() error("asked again") end)
check(near_db(val((P.b + P.c) / 2), -16) and near_db(val((B.b + B.c) / 2), -3), "preview again: B still kept")
Pv.stop()
local _, after = reaper.GetEnvelopeStateChunk(env(), "", false)
check(before == after, "preview stopped: envelope as it was")

-- delete B: A gets its whole tail back, the baseline follows it
local Bnow = Th.find(src, d1, env(), T0 + 0.9, T0 + 1.3)
delete(Bnow)
check(found(T0, T0 + 0.6, A2) and Th.find(src, d1, env(), T0 + 0.9, T0 + 1.3) == nil, "B deleted: A found, B gone")
check(near_db(val(A2.d + 0.01), BASE_DB) and near_db(val(B.d), BASE_DB) and near_db(val(T0 + 60), BASE_DB),
  "B deleted: baseline after A")
check(val(T0 + 1.0) > 10 ^ (BASE_DB / 20) * 1.01, "B deleted: A's tail is back where B was")

-- Undo the delete: B back, both found
reaper.Undo_DoUndo2(0)
check(found(T0, T0 + 0.6, A2) and found(T0 + 0.9, T0 + 1.3, B), "Undo: B back, both found")

-- a third throw inside A's hold (nested): A's level resumes after it, baseline intact
local C = { a = T0 + 0.25, b = T0 + 0.3, c = T0 + 0.4, d = T0 + 0.45, level_db = 0, in_shape = 1, out_shape = 1, pts = {},
  sel = { T0 + 0.25, T0 + 0.4 } }
commit(C)
check(near_db(val(T0 + 0.5), -10) and near_db(val(T0 + 0.35), 0), "C inside A's hold: C at 0 dB, A back to -10 dB after it")
check(found(T0, T0 + 0.6, A2) and found(T0 + 0.25, T0 + 0.4, C) and found(T0 + 0.9, T0 + 1.3, B), "A, B, C all found")
check(near_db(val(T0 + 60), BASE_DB), "baseline to the end of the song")

reaper.Undo_BeginBlock()
reaper.DeleteTrack(d1) reaper.DeleteTrack(src)
reaper.Undo_EndBlock("Throw Editor: neighbours test (temporary tracks removed)", -1)
reaper.UpdateArrange()
w("%s", fails == 0 and "ALL OK" or (fails .. " FAILED"))
w("done")
out:close()
