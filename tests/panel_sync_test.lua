-- "This throw" panel values change the loaded throw (draftvals.set), which is written like the throw editor's
-- commit(): the envelope has the new values, the edited throw is found again, Undo brings back the old one and the
-- defaults (ExtState) are untouched. Runs ONLY in a project whose file name contains "vocalfx test"; temporary
-- tracks, deleted afterwards. Output: Data/ThrowEditor/panel_sync_test.txt
local dir = debug.getinfo(1, "S").source:match("^@?(.*[/\\])tests[/\\]") or ""
package.path = dir .. "lib/?.lua;" .. package.path
local S, Th, Dv, C = require("sends"), require("throws"), require("draftvals"), require("config")
local out = io.open(reaper.GetResourcePath() .. "/Data/ThrowEditor/panel_sync_test.txt", "w")
local fails = 0
local function w(...) out:write(string.format(...), "\n") out:flush() end
local function check(ok, what) if not ok then fails = fails + 1 end w("%s  %s", ok and "ok  " or "FAIL", what) end
local _, projfn = reaper.EnumProjects(-1)
if not projfn:find("vocalfx test", 1, true) then w("ABORT: not a test project: %s", projfn) out:close() return end

local defaults_before = {}
for _, k in ipairs({ "level_db", "hold_ms", "fade_out_ms", "fade_out_shape" }) do defaults_before[k] = C.get(k) end

reaper.Undo_BeginBlock()
local n = reaper.CountTracks(0)
reaper.InsertTrackAtIndex(n, false) reaper.InsertTrackAtIndex(n + 1, false)
local src, d1 = reaper.GetTrack(0, n), reaper.GetTrack(0, n + 1)
local i1 = reaper.CreateTrackSend(src, d1)
reaper.Undo_EndBlock("Throw Editor: panel sync test setup (temporary tracks)", -1)
local T0 = reaper.GetProjectLength(0) + 60
local ramp = 0.0005
local function env() return S.peek_env(src, i1) end
local function val(t)
  local e = env()
  local _, v = reaper.Envelope_Evaluate(e, t, 48000, 1)
  return reaper.ScaleFromEnvelopeMode(reaper.GetEnvelopeScalingMode(e), v)
end
-- as ui.lua commit(): clear the version in the envelope, write the draft, remember it
local function commit(d)
  S.apply(src, i1, "d1", { { t0 = d.a, t1 = d.c, fade_in = d.b - d.a, fade_out = d.d - d.c, in_shape = d.in_shape,
    out_shape = d.out_shape, pts = d.pts, clear = d.applied and { d.applied.a, d.applied.d } or nil } }, "pulse",
    10 ^ (d.level_db / 20), ramp, "test commit")
  Th.record(src, d1, env(), { d })
  d.loaded, d.applied = true, { a = d.a, d = d.d }
end

local word = { T0, T0 + 0.6 }
local d0 = { a = T0, b = T0 + 0.05, c = T0 + 0.6, d = T0 + 1.6, level_db = -6, in_shape = 1, out_shape = 3, pts = {},
  sel = { word[1], word[2] } }
commit(d0)

-- note values: stored with the throw, and a 1/4 note is one beat at the tempo where it is (timing.lua)
local Tm = require("timing")
local fnd = Th.find(src, d1, env(), word[1], word[2])
check(fnd ~= nil and fnd.notes == nil, "a throw without note choices loads without them")
d0.notes = { tail_ms = "1/8", hold_ms = "ms" }
Th.record(src, d1, env(), { d0 })
fnd = Th.find(src, d1, env(), word[1], word[2])
check(fnd ~= nil and fnd.notes and fnd.notes.tail_ms == "1/8" and fnd.notes.hold_ms == "ms",
  "note choices are stored with the throw and loaded again")
local bpm = select(3, reaper.TimeMap_GetTimeSigAtTime(0, T0))
check(math.abs(Tm.length("1/4", 0, T0) - 60 / bpm) < 1e-6 and math.abs(Tm.length("1/8", 0, T0) - 30 / bpm) < 1e-6,
  string.format("1/4 = one beat, 1/8 = half a beat at the local tempo (%.2f BPM)", bpm))

-- load it as the throw editor does, then change it from the panel
local d = Th.find(src, d1, env(), word[1], word[2])
check(d ~= nil, "throw loaded for the word")
d.loaded, d.applied = true, { a = d.a, d = d.d }
Dv.set(d, "level_db", -12)
Dv.set(d, "hold_ms", 300)   -- C = word end + 0.3
Dv.set(d, "tail_ms", 500)   -- D = C + 0.5
Dv.set(d, "out_shape", 1)   -- linear tail
check(math.abs(Dv.values(d).hold_ms - 300) < 1e-6 and math.abs(Dv.values(d).tail_ms - 500) < 1e-6,
  "panel values read back from the draft")
commit(d)
check(math.abs(val(T0 + 0.75) - 10 ^ (-12 / 20)) < 1e-3, "envelope: new level -12 dB, open until word end + 300 ms")
do -- linear in the envelope lane (the shape picture): half way down = half the level's lane height
  local m = reaper.GetEnvelopeScalingMode(env())
  local half = reaper.ScaleFromEnvelopeMode(m, 0.5 * reaper.ScaleToEnvelopeMode(m, 10 ^ (-12 / 20)))
  check(math.abs(val(T0 + 0.9 + 0.25) - half) < 3e-3, "envelope: linear 500 ms tail (half way = half the lane height)")
end
check(val(T0 + 1.45) < 1e-6, "envelope: old tail (to word end + 1.0 s) is gone")
local f = Th.find(src, d1, env(), word[1], word[2])
check(f ~= nil and math.abs(f.level_db + 12) < 1e-9 and math.abs(f.d - (T0 + 1.4)) < 1e-9 and f.out_shape == 1,
  "the edited throw is the one found for the word")

reaper.Undo_DoUndo2(0)
f = Th.find(src, d1, env(), word[1], word[2])
check(f ~= nil and math.abs(f.level_db + 6) < 1e-9 and f.out_shape == 3, "after Undo the earlier throw is back")
check(math.abs(val(T0 + 0.3) - 10 ^ (-6 / 20)) < 1e-3, "envelope after Undo: -6 dB again")

local same = true
for k, v in pairs(defaults_before) do if C.get(k) ~= v then same = false end end
check(same, "defaults for new throws untouched")

reaper.Undo_BeginBlock()
reaper.DeleteTrack(d1) reaper.DeleteTrack(src)
reaper.Undo_EndBlock("Throw Editor: panel sync test (temporary tracks removed)", -1)
reaper.UpdateArrange()
w("%s", fails == 0 and "ALL OK" or (fails .. " FAILED"))
w("done")
out:close()
