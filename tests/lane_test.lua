-- The lane is the only copy of a throw: throws are read from the send envelope's points (readback.lua, throws.lua),
-- an edit changes only that throw's own points (sends.replace), and edits made in REAPER (points moved, the
-- baseline moved) are what the throw editor loads next. Covers: a throw written and read back as made (also fades
-- of 0), words and note values kept by the link, points moved in REAPER, editing from there, neighbours (a throw in
-- another's tail) never changed by editing the other, delete giving a cut tail back, Undo, the baseline moved under
-- throws, a long ride is not a throw but a short bump drawn in REAPER is, and Undo all clears only Throw Editor's
-- throws. Runs ONLY in a project whose file name contains "vocalfx test"; temporary tracks, deleted afterwards.
-- Output: Data/ThrowEditor/lane_test.txt
local dir = debug.getinfo(1, "S").source:match("^@?(.*[/\\])tests[/\\]") or ""
package.path = dir .. "lib/?.lua;" .. package.path
local S, Th, Pv = require("sends"), require("throws"), require("preview")
local out = io.open(reaper.GetResourcePath() .. "/Data/ThrowEditor/lane_test.txt", "w")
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
reaper.Undo_EndBlock("Throw Editor: lane test setup (temporary tracks)", -1)
local T0 = reaper.GetProjectLength(0) + 60
local ramp = 0.0039
local BASE_DB = -20

local function env() return S.peek_env(src, i1) end
local function mode() return reaper.GetEnvelopeScalingMode(env()) end
local function val(t)
  local _, v = reaper.Envelope_Evaluate(env(), t, 48000, 1)
  return reaper.ScaleFromEnvelopeMode(mode(), v)
end
local function db(g) return g > 0 and 20 * math.log(g, 10) or -999 end
local function near_db(g, want, tol) return math.abs(db(g) - want) < (tol or 0.01) end

-- as ui.lua: reset_draft (load), commit, delete_throw, undo_all
local function load(t0, t1)
  local r = Th.find(src, d1, env(), t0, t1, ramp)
  if r then
    r.loaded = true
    r.applied = { a = r.span[1], d = r.span[2], lo_in = r.lo_in, lo_out = r.lo_out }
    r.sel = { t0, t1 }
  end
  return r
end
local function commit(d)
  local ok = S.edit(src, i1, d.applied and { d.applied.a, d.applied.d } or nil, S.from_draft(d), ramp, "test write")
  Th.link(src, d1, d)
  local ea, eb = S.edges(d.a, d.c, ramp, d.b - d.a, d.d - d.c)
  d.applied = { a = ea, d = eb }
  return ok
end
local function delete(r)
  local old = r.applied and { r.applied.a, r.applied.d } or { r.span[1], r.span[2] }
  local left, right
  for _, t in ipairs(Th.list(src, d1, env(), old[1] - 1e-6, old[2] + 1e-6, ramp)) do
    if math.abs(t.span[2] - old[1]) < 1e-6 and t.span[1] < old[1] then left = t end
    if math.abs(t.span[1] - old[2]) < 1e-6 and t.span[2] > old[2] then right = t end
  end
  S.delete(src, i1, old, left, right, ramp, "test delete")
end
-- the lane's points outside x0..x1 (exact), to show nothing there changed
local function points_outside(x0, x1)
  local o = {}
  local e = env()
  for k = 0, reaper.CountEnvelopePoints(e) - 1 do
    local _, t, v, sh, ten = reaper.GetEnvelopePoint(e, k)
    if t < x0 or t > x1 then o[#o + 1] = string.format("%.9f %.12g %d %.4f", t, v, sh, ten) end
  end
  return table.concat(o, "\n")
end
local function move_points(t0, t1, ddb) -- as dragging points in REAPER's lane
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
local function draw(pts_db) -- points drawn by hand in REAPER
  local e = env()
  for _, p in ipairs(pts_db) do
    reaper.InsertEnvelopePoint(e, p[1], reaper.ScaleToEnvelopeMode(mode(), 10 ^ (p[2] / 20)), 0, 0, false, true)
  end
  reaper.Envelope_SortPoints(e)
end

-- baseline -20 dB
reaper.Undo_BeginBlock()
local e0 = S.get_env(src, i1)
reaper.DeleteEnvelopePointRange(e0, -1, math.huge)
reaper.InsertEnvelopePoint(e0, 0, reaper.ScaleToEnvelopeMode(reaper.GetEnvelopeScalingMode(e0), 10 ^ (BASE_DB / 20)), 0, 0, false, true)
reaper.Envelope_SortPoints(e0)
reaper.Undo_EndBlock("Throw Editor: lane test: baseline", -1)

-- 1. a throw written, read back from the lane as it was made
local W1 = { T0, T0 + 0.6 }
local A = { a = T0, b = T0 + 0.1, c = T0 + 0.6, d = T0 + 1.4, level_db = -6, in_shape = 1, out_shape = 0, pts = {},
  sel = W1, notes = { tail_ms = "1/8" } }
commit(A)
local r = Th.find(src, d1, env(), W1[1], W1[2], ramp)
check(r and Th.same(r, A) and r.linked, "A written: read from the lane as made (handles, level, shapes)")
check(r and r.sel and r.sel[1] == W1[1] and r.notes and r.notes.tail_ms == "1/8", "A: its words and note values kept")
check(near_db(val(T0 - 0.5), BASE_DB) and near_db(val(A.d + 0.01), BASE_DB) and near_db(val(T0 + 100), BASE_DB),
  "baseline before and after A, to the end of the song")
local W4 = { T0 + 30, T0 + 30.4 }
local F = { a = T0 + 30, b = T0 + 30, c = T0 + 30.4, d = T0 + 30.4, level_db = -3, in_shape = 1, out_shape = 1, pts = {}, sel = W4 }
commit(F)
r = Th.find(src, d1, env(), W4[1], W4[2], ramp)
check(r and Th.same(r, F), string.format("fades of 0 read back as 0 (a=b: %s, c=d: %s)",
  tostring(r and math.abs(r.a - r.b) < 1e-9), tostring(r and math.abs(r.c - r.d) < 1e-9)))

-- 2. A's hold raised 3 dB in REAPER: loaded as it is now, edited from there; nothing outside A changes
move_points(A.b, A.c, 3)
local R = load(W1[1], W1[2])
check(R and near_db(10 ^ (R.level_db / 20), -3) and math.abs(R.span[1] - A.a) < 1e-9 and math.abs(R.span[2] - A.d) < 1e-9
  and R.notes and R.notes.tail_ms == "1/8", "moved in REAPER: loaded at -3 dB, same span, note values kept")
local outside = points_outside(R.span[1] - 1e-6, R.span[2] + 1e-6)
R.level_db = -8
commit(R)
check(points_outside(R.applied.a - 1e-6, R.applied.d + 1e-6) == outside, "edited: every point outside A exactly as it was")
check(near_db(val((R.b + R.c) / 2), -8), "edited: hold -8 dB")
do -- the read-back throw's user points keep their place between the baseline and the level: nothing below it
  local lowest = math.huge
  for t = R.applied.a, R.applied.d, 0.001 do lowest = math.min(lowest, db(val(t))) end
  check(lowest > BASE_DB - 0.01, string.format("edited at a lower level: never below the baseline (lowest %.2f dB)", lowest))
end
A = Th.find(src, d1, env(), W1[1], W1[2], ramp)
check(A and math.abs(A.level_db + 8) < 0.01, "A found as edited")

-- 3. B written into A's tail: A's points before B untouched; editing either leaves the other exactly as it is
local W2 = { T0 + 0.9, T0 + 1.2 }
local B = { a = T0 + 0.9, b = T0 + 0.95, c = T0 + 1.2, d = T0 + 1.8, level_db = -2, in_shape = 1, out_shape = 0, pts = {}, sel = W2 }
local before_B = points_outside(B.a - 1e-6, math.huge)
commit(B)
check(points_outside(B.a - 1e-6, math.huge) == before_B, "B in A's tail: A's points before B exactly as they were")
local a1, b1 = Th.find(src, d1, env(), W1[1], W1[2], ramp), Th.find(src, d1, env(), W2[1], W2[2], ramp)
check(a1 and b1 and math.abs(a1.level_db + 8) < 0.01 and math.abs(b1.level_db + 2) < 0.01
  and math.abs(a1.span[2] - b1.span[1]) < 1e-9, "both found; A ends where B starts")
check(#Th.list(src, d1, env(), T0 - 1, T0 + 3, ramp) == 2, "both can be clicked")
local LB = load(W2[1], W2[2])
local not_B = points_outside(LB.span[1] - 1e-6, LB.span[2] + 1e-6)
LB.level_db = 0
commit(LB)
check(points_outside(LB.applied.a - 1e-6, LB.applied.d + 1e-6) == not_B, "B edited: A (and all else) exactly as it was")
local LA = load(W1[1], W1[2])
local not_A = points_outside(LA.span[1] - 1e-6, LA.span[2] + 1e-6)
LA.level_db = -10
commit(LA)
check(points_outside(LA.applied.a - 1e-6, LA.applied.d + 1e-6) == not_A, "A edited: B (and all else) exactly as it was")
b1 = Th.find(src, d1, env(), W2[1], W2[2], ramp)
check(b1 and math.abs(b1.level_db) < 0.01, "B still found as it was")

-- 4. delete B: A's tail runs on where B was; Undo brings B back
delete(Th.find(src, d1, env(), W2[1], W2[2], ramp))
local a2 = Th.find(src, d1, env(), W1[1], W1[2], ramp)
check(Th.find(src, d1, env(), W2[1], W2[2], ramp) == nil, "B deleted: no throw for its words")
check(a2 and math.abs(a2.span[2] - (B.d + ramp * 0)) < 0.01 and near_db(val(B.d + 0.05), BASE_DB),
  string.format("A's tail given back, to where B ended (A now ends %.3f s after B's start)", a2 and a2.span[2] - B.a or -1))
reaper.Undo_DoUndo2(0)
a2, b1 = Th.find(src, d1, env(), W1[1], W1[2], ramp), Th.find(src, d1, env(), W2[1], W2[2], ramp)
check(a2 and b1 and math.abs(b1.level_db) < 0.01 and math.abs(a2.level_db + 10) < 0.01, "Undo: B back, both found")

-- 4b. delete A instead: B (which starts in A's tail) now starts from the baseline, its shape kept; Undo
local bA = Th.find(src, d1, env(), W2[1], W2[2], ramp)
delete(Th.find(src, d1, env(), W1[1], W1[2], ramp))
local bB = Th.find(src, d1, env(), W2[1], W2[2], ramp)
check(Th.find(src, d1, env(), W1[1], W1[2], ramp) == nil and near_db(val(T0 + 0.5), BASE_DB)
  and bB and near_db(bB.lo_in, BASE_DB) and math.abs(bB.level_db - bA.level_db) < 0.01
  and math.abs(bB.c - bA.c) < 1e-6 and math.abs(bB.d - bA.d) < 1e-6,
  "A deleted: no throw before B, B starts from the baseline and keeps its level and tail")
if bB then w("     B after: lo_in %.2f dB level %.2f (was %.2f) c %.4f/%.4f d %.4f/%.4f; at T0+0.5 %.2f dB", db(bB.lo_in),
  bB.level_db, bA.level_db, bB.c, bA.c, bB.d, bA.d, db(val(T0 + 0.5))) end
reaper.Undo_DoUndo2(0)
check(Th.find(src, d1, env(), W1[1], W1[2], ramp) ~= nil and Th.find(src, d1, env(), W2[1], W2[2], ramp) ~= nil, "Undo: A back")

-- 5. the baseline moved under the throws (everything dragged up 4 dB in REAPER), then B edited
move_points(-1, math.huge, 4)
b1 = load(W2[1], W2[2])
check(b1 and math.abs(b1.level_db - 4) < 0.01, "baseline moved: B read at +4 dB")
b1.level_db = 2
commit(b1)
check(near_db(val(T0 - 0.5), BASE_DB + 4) and near_db(val(T0 + 100), BASE_DB + 4), "the moved baseline kept around them")

-- 6. drawn in REAPER: a long ride is not a throw, a short bump is (editable), with no words
draw({ { T0 + 10, BASE_DB + 4 }, { T0 + 10.5, -8 }, { T0 + 17, -8 }, { T0 + 17.5, BASE_DB + 4 } })
check(Th.find(src, d1, env(), T0 + 12, T0 + 12.5, ramp) == nil and #Th.list(src, d1, env(), T0 + 9, T0 + 18, ramp) == 0,
  "a 6.5 s ride drawn in REAPER: not a throw")
draw({ { T0 + 20, BASE_DB + 4 }, { T0 + 20.1, -4 }, { T0 + 20.5, -4 }, { T0 + 21, BASE_DB + 4 } })
local u = Th.find(src, d1, env(), T0 + 20.1, T0 + 20.4, ramp)
check(u and not u.linked and math.abs(u.level_db + 4) < 0.01 and math.abs(u.span[1] - (T0 + 20)) < 1e-9,
  "a short bump drawn in REAPER: a throw that can be edited")

-- 6b. a live preview (restores the lane from its chunk, which rounds values): every throw still found as it was
local before_pv = #Th.made(src, d1, env(), ramp)
local P = load(W1[1], W1[2])
local p_level = P.level_db
P.level_db = P.level_db - 6
Pv.update(src, i1, d1, P, ramp, "k1", 0)
check(near_db(val((P.b + P.c) / 2), p_level - 6), "preview: A heard 6 dB lower")
Pv.stop()
local P2 = Th.find(src, d1, env(), W1[1], W1[2], ramp)
check(#Th.made(src, d1, env(), ramp) == before_pv and P2 and math.abs(P2.level_db - p_level) < 0.01,
  "preview stopped: A as it was, every throw still found")

-- 6c. a throw's top, then the baseline after it, dragged in REAPER's lane (REAPER moves the segment's two points by
-- the same amount in the lane): read with its shapes between the new levels and no points, marked `moved`; drawn
-- again (as ui.follow_lane_edits does) it is smooth, and nothing outside it changes
local W5 = { T0 + 40, T0 + 40.3 }
local G = { a = T0 + 40, b = T0 + 40.05, c = T0 + 40.3, d = T0 + 40.8, level_db = -12, in_shape = 4, out_shape = 3, pts = {}, sel = W5 }
commit(G)
local function move_raw(t0, t1, dr) -- in the lane's own units, as REAPER drags a segment
  local e = env()
  for k = 0, reaper.CountEnvelopePoints(e) - 1 do
    local _, t, v = reaper.GetEnvelopePoint(e, k)
    if t >= t0 - 1e-9 and t <= t1 + 1e-9 then reaper.SetEnvelopePoint(e, k, t, v + dr, nil, nil, nil, true) end
  end
  reaper.Envelope_SortPoints(e)
end
local function follow(t) -- as ui.follow_lane_edits
  S.redraw_many(src, { { idx = i1, throws = { t } } }, ramp, "test follow")
end
local function lowest_between(t0, t1)
  local lo = math.huge
  for t = t0, t1, 0.001 do lo = math.min(lo, db(val(t))) end
  return lo
end
local top_r = reaper.ScaleToEnvelopeMode(mode(), 10 ^ (-12 / 20))
move_raw(G.b, G.c, 0.08 * top_r) -- the top dragged up
local g1 = Th.find(src, d1, env(), W5[1], W5[2], ramp)
check(g1 and g1.moved and #g1.pts == 0 and g1.in_shape == 4 and g1.out_shape == 3 and g1.level_db > -12,
  string.format("top dragged up: read smooth with its shapes (%s/%s), %d points, moved=%s, level %.2f dB",
    tostring(g1 and g1.in_shape), tostring(g1 and g1.out_shape), g1 and #g1.pts or -1, tostring(g1 and g1.moved), g1 and g1.level_db or 0))
local outside_g = points_outside(g1.span[1] - 1e-6, g1.span[2] + 1e-6)
follow(g1)
local g2 = Th.find(src, d1, env(), W5[1], W5[2], ramp)
check(g2 and not g2.moved and #g2.pts == 0 and Th.same(g2, g1), "followed: the lane has the smooth throw (read back the same, nothing moved)")
check(points_outside(g2.span[1] - 1e-6, g2.span[2] + 1e-6) == outside_g, "followed: nothing outside the throw changed")
move_raw(g2.d, math.huge, -0.05 * top_r) -- the baseline after it dragged down (its last point with it)
local g3 = Th.find(src, d1, env(), W5[1], W5[2], ramp)
check(g3 and g3.moved and #g3.pts == 0 and g3.out_shape == 3, string.format("baseline after it dragged down: read smooth, moved=%s, %d points",
  tostring(g3 and g3.moved), g3 and #g3.pts or -1))
follow(g3)
local g4 = Th.find(src, d1, env(), W5[1], W5[2], ramp)
check(g4 and not g4.moved and #g4.pts == 0 and lowest_between(g4.c, g4.d) >= db(g4.lo_out) - 0.01,
  "followed: the tail runs smoothly down to the new baseline")

-- 7. Undo all: Throw Editor's throws (A, B, F) cleared, what was drawn in REAPER stays
local spans = {}
for _, t in ipairs(Th.made(src, d1, env(), ramp)) do spans[#spans + 1] = t.span end
check(#spans == 4, string.format("Undo all finds Throw Editor's throws (%d)", #spans))
S.clear_many(src, { { idx = i1, spans = spans } }, ramp, "test Undo all")
check(#Th.made(src, d1, env(), ramp) == 0 and near_db(val(T0 + 0.3), BASE_DB + 4) and near_db(val(T0 + 30.2), BASE_DB + 4),
  "Undo all: the throws gone, baseline there")
w("     after Undo all: made %d, at T0+0.3 %.2f dB, at T0+30.2 %.2f dB", #Th.made(src, d1, env(), ramp), db(val(T0 + 0.3)), db(val(T0 + 30.2)))
for _, t in ipairs(Th.list(src, d1, env(), -math.huge, math.huge, ramp)) do
  w("     left: %.3f..%.3f level %.2f linked %s", t.span[1] - T0, t.span[2] - T0, t.level_db, tostring(t.linked))
end
check(near_db(val(T0 + 12), -8) and near_db(val(T0 + 20.3), -4), "Undo all: the ride and the drawn bump untouched")
reaper.Undo_DoUndo2(0)
check(#Th.made(src, d1, env(), ramp) == 4, "Cmd+Z: they are back")

reaper.Undo_BeginBlock()
reaper.DeleteTrack(d1) reaper.DeleteTrack(src)
reaper.Undo_EndBlock("Throw Editor: lane test (temporary tracks removed)", -1)
reaper.UpdateArrange()
w("%s", fails == 0 and "ALL OK" or (fails .. " FAILED"))
w("done")
out:close()
