-- A throw changed in REAPER's envelope lane after it was written (its points moved, or the baseline moved under it)
-- is still found for its word: it is read back from the envelope (readback.lua) with the shape the envelope has
-- now, writing it again unchanged keeps the envelope as it is, it can be edited from there, and afterwards it is a
-- recorded throw again. A bump the user drew where no throw was written is not a throw, and a throw next to a
-- changed one is not taken for it. Runs ONLY in a project whose file name contains "vocalfx test"; temporary tracks,
-- deleted afterwards. Output: Data/ThrowEditor/readback_test.txt
local dir = debug.getinfo(1, "S").source:match("^@?(.*[/\\])tests[/\\]") or ""
package.path = dir .. "lib/?.lua;" .. package.path
local S, Th, Rb = require("sends"), require("throws"), require("readback")
local out = io.open(reaper.GetResourcePath() .. "/Data/ThrowEditor/readback_test.txt", "w")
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
reaper.Undo_EndBlock("Throw Editor: readback test setup (temporary tracks)", -1)
local T0 = reaper.GetProjectLength(0) + 60
local ramp = 0.0039
local BASE_DB = -20

local function env() return S.peek_env(src, i1) end
local function mode() return reaper.GetEnvelopeScalingMode(env()) end
local function raw_at(t) local _, v = reaper.Envelope_Evaluate(env(), t, 48000, 1) return v end
local function val(t) return reaper.ScaleFromEnvelopeMode(mode(), raw_at(t)) end
local function db(g) return g > 0 and 20 * math.log(g, 10) or -999 end
local function near_db(g, want, tol) return math.abs(db(g) - want) < (tol or 0.01) end

-- as ui.lua: version_of, keep_on, commit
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
local function load(t0, t1) -- as ui.reset_draft
  local r = Th.find(src, d1, env(), t0, t1)
  if r then r.applied = { a = r.a, d = r.d } r.sel = { t0, t1 } end
  return r
end
-- the envelope's values (lane scale) over t0..t1, to compare before / after
local function snapshot(t0, t1)
  local s = {}
  for k = 0, 400 do s[#s + 1] = raw_at(t0 + (t1 - t0) * k / 400) end
  return s
end
local function same_lane(s0, s1, top_db, what)
  local top = reaper.ScaleToEnvelopeMode(mode(), 10 ^ (top_db / 20))
  local worst = 0
  for k = 1, #s0 do worst = math.max(worst, math.abs(s1[k] - s0[k])) end
  check(worst <= 0.012 * top, string.format("%s (largest difference %.2f%% of the lane height)", what, 100 * worst / top))
end
-- move the points with time in t0..t1 by +ddb dB (as dragging them in REAPER's lane)
local function move_points(t0, t1, ddb)
  local e = env()
  for k = 0, reaper.CountEnvelopePoints(e) - 1 do
    local _, t, v = reaper.GetEnvelopePoint(e, k)
    if t >= t0 - 1e-9 and t <= t1 + 1e-9 then
      local g = reaper.ScaleFromEnvelopeMode(mode(), v) * 10 ^ (ddb / 20)
      reaper.SetEnvelopePoint(e, k, t, reaper.ScaleToEnvelopeMode(mode(), g), nil, nil, nil, true)
    end
  end
  reaper.Envelope_SortPoints(e)
end

-- baseline -20 dB
reaper.Undo_BeginBlock()
local e0 = S.get_env(src, i1)
reaper.DeleteEnvelopePointRange(e0, -1, math.huge)
reaper.InsertEnvelopePoint(e0, 0, reaper.ScaleToEnvelopeMode(reaper.GetEnvelopeScalingMode(e0), 10 ^ (BASE_DB / 20)), 0, 0, false, true)
reaper.Envelope_SortPoints(e0)
reaper.Undo_EndBlock("Throw Editor: readback test: baseline", -1)

-- 1. throw A on word 1, then its hold points raised 3 dB in REAPER's lane
local W1 = { T0, T0 + 0.6 }
local A = { a = T0, b = T0 + 0.1, c = T0 + 0.6, d = T0 + 1.4, level_db = -6, in_shape = 1, out_shape = 0, pts = {}, sel = W1 }
commit(A)
-- read straight from the envelope as written: the same throw, no user points
local function read_unchanged(t, what)
  local got
  for _, b in ipairs(Rb.bumps(env())) do if math.abs(b.a - t.a) < 1e-6 then got = Rb.throw(env(), b) end end
  check(got and math.abs(got.d - t.d) < 1e-6 and math.abs(got.b - t.b) < 1e-6 and math.abs(got.c - t.c) < 1e-6
    and math.abs(got.level_db - t.level_db) < 0.01 and got.in_shape == t.in_shape and got.out_shape == t.out_shape
    and #got.pts == 0, string.format("%s read from the envelope as written: shapes %s/%s, %d user points", what,
    got and got.in_shape, got and got.out_shape, got and #got.pts or -1))
end
read_unchanged(A, "A")
check(not Th.find(src, d1, env(), W1[1], W1[2]).read_back, "A written: found as recorded")
move_points(A.b, A.c, 3)
local snap = snapshot(T0 - 0.5, T0 + 2)
local R = load(W1[1], W1[2])
check(R ~= nil and R.read_back, "A's hold moved in REAPER: still found for its word (read back from the envelope)")
check(R and math.abs(R.level_db - (-3)) < 0.01 and math.abs(R.a - A.a) < 1e-6 and math.abs(R.b - A.b) < 1e-6
  and math.abs(R.c - A.c) < 1e-6 and math.abs(R.d - A.d) < 1e-6,
  string.format("read back as moved: level %.2f dB (want -3), A..D as written", R and R.level_db or 0))
check(#Th.list(src, d1, env(), -math.huge, math.huge) == 1, "listed (clickable, word lit) once")
-- writing it back unchanged leaves the envelope as it is; then it is a recorded throw again
commit(R)
same_lane(snap, snapshot(T0 - 0.5, T0 + 2), -3, "written back unchanged: envelope as it was")
local R2 = Th.find(src, d1, env(), W1[1], W1[2])
check(R2 and not R2.read_back and Th.same(R2, R), "then recorded again (found as written)")

-- 2. throw B on word 2; then the baseline and everything with it moved up 4 dB (all points dragged in REAPER)
local W2 = { T0 + 4, T0 + 4.5 }
local B = { a = T0 + 4, b = T0 + 4.05, c = T0 + 4.5, d = T0 + 5.5, level_db = 0, in_shape = 3, out_shape = 2, pts = {}, sel = W2 }
commit(B)
read_unchanged(B, "B")
move_points(-1, math.huge, 4)
snap = snapshot(T0 + 3.5, T0 + 6)
local RB = load(W2[1], W2[2])
check(RB ~= nil and RB.read_back and math.abs(RB.level_db - 4) < 0.01,
  string.format("baseline moved: B read back at %.2f dB (want 4)", RB and RB.level_db or 0))
local RA = load(W1[1], W1[2])
check(RA ~= nil and RA.read_back and math.abs(RA.level_db - 1) < 0.01, "A read back too (-3 + 4 dB)")
commit(RB)
same_lane(snap, snapshot(T0 + 3.5, T0 + 6), 4, "B written back unchanged: envelope as it was")
check(near_db(val(B.a - 0.2), BASE_DB + 4) and near_db(val(B.d + 0.2), BASE_DB + 4), "baseline (moved) kept around B")
-- 3. edit B from where it is: level -2 dB
RB = Th.find(src, d1, env(), W2[1], W2[2])
RB.applied = { a = RB.a, d = RB.d } RB.sel = W2
RB.level_db = -2
commit(RB)
check(near_db(val((RB.b + RB.c) / 2), -2) and near_db(val(B.a - 0.2), BASE_DB + 4) and near_db(val(B.d + 0.2), BASE_DB + 4),
  "B edited: hold -2 dB, moved baseline on both sides")
check(not Th.find(src, d1, env(), W2[1], W2[2]).read_back, "B edited: recorded")

-- 4. a neighbour C written into A's tail (A read back): A kept whole, both found
local W3 = { T0 + 0.9, T0 + 1.2 }
snap = snapshot(T0 - 0.5, T0 + 0.85)
local C = { a = T0 + 0.9, b = T0 + 0.95, c = T0 + 1.2, d = T0 + 1.6, level_db = 0, in_shape = 1, out_shape = 0, pts = {}, sel = W3 }
commit(C)
same_lane(snap, snapshot(T0 - 0.5, T0 + 0.85), 1, "C in A's tail: A unchanged up to C")
local fa, fc = Th.find(src, d1, env(), W1[1], W1[2]), Th.find(src, d1, env(), W3[1], W3[2])
check(fa and fc and not fa.read_back and not fc.read_back and math.abs(fa.level_db - 1) < 0.01 and math.abs(fc.level_db) < 0.01,
  "A and C both found as recorded")

-- 5. a bump drawn in REAPER where no throw was written is not a throw
local e = env()
local m = reaper.GetEnvelopeScalingMode(e)
for _, p in ipairs({ { T0 + 10, BASE_DB + 4 }, { T0 + 10.5, -8 }, { T0 + 12, -8 }, { T0 + 12.5, BASE_DB + 4 } }) do
  reaper.InsertEnvelopePoint(e, p[1], reaper.ScaleToEnvelopeMode(m, 10 ^ (p[2] / 20)), 0, 0, false, true)
end
reaper.Envelope_SortPoints(e)
check(Th.find(src, d1, env(), T0 + 11, T0 + 11.5) == nil, "a ride drawn in REAPER: no throw for its words")
check(#Th.list(src, d1, env(), T0 + 9, T0 + 13) == 0, "and nothing to click there")

reaper.Undo_BeginBlock()
reaper.DeleteTrack(d1) reaper.DeleteTrack(src)
reaper.Undo_EndBlock("Throw Editor: readback test (temporary tracks removed)", -1)
reaper.UpdateArrange()
w("%s", fails == 0 and "ALL OK" or (fails .. " FAILED"))
w("done")
out:close()
