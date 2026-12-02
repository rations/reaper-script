-- Re-editing applied throws (throws.lua + sends.apply clear) and solo of one return (sends.solo_send / unsolo).
-- Runs ONLY in a project whose file name contains "vocalfx test". Temporary tracks, deleted afterwards (one undo
-- step). Output: Data/VocalFX/rethrow_solo_test.txt
local dir = debug.getinfo(1, "S").source:match("^@?(.*[/\\])tests[/\\]") or ""
package.path = dir .. "lib/?.lua;" .. package.path
local S, Th = require("sends"), require("throws")
local out = io.open(reaper.GetResourcePath() .. "/Data/VocalFX/rethrow_solo_test.txt", "w")
local fails = 0
local function w(...) out:write(string.format(...), "\n") out:flush() end
local function check(ok, what) if not ok then fails = fails + 1 end w("%s  %s", ok and "ok  " or "FAIL", what) end
local _, projfn = reaper.EnumProjects(-1)
if not projfn:find("vocalfx test", 1, true) then w("ABORT: not a test project: %s", projfn) out:close() return end

reaper.Undo_BeginBlock()
reaper.PreventUIRefresh(1)
local n = reaper.CountTracks(0)
for k = 0, 3 do reaper.InsertTrackAtIndex(n + k, false) end
local src, d1, d2, d3 = reaper.GetTrack(0, n), reaper.GetTrack(0, n + 1), reaper.GetTrack(0, n + 2), reaper.GetTrack(0, n + 3)
local i1, i2, i3 = reaper.CreateTrackSend(src, d1), reaper.CreateTrackSend(src, d2), reaper.CreateTrackSend(src, d3)
local T0 = reaper.GetProjectLength(0) + 60
local ramp = 0.0005

local function val(env, t)
  local _, v = reaper.Envelope_Evaluate(env, t, 48000, 1)
  return reaper.ScaleFromEnvelopeMode(reaper.GetEnvelopeScalingMode(env), v)
end
local function apply(d, clear)
  return S.apply(src, i1, "d1", { { t0 = d.a, t1 = d.c, fade_in = d.b - d.a, fade_out = d.d - d.c, in_shape = d.in_shape,
    out_shape = d.out_shape, pts = d.pts, clear = clear } }, "pulse", 10 ^ (d.level_db / 20), ramp, "test")
end

-- 1) apply + record + find
local d = { a = T0, b = T0 + 0.1, c = T0 + 0.6, d = T0 + 2.0, level_db = -3.4, in_shape = 6, out_shape = 5,
  pts = { { sec = "out", x = 0.3, r = 0.7 } } }
check(apply(d), "throw applied")
local env = S.peek_env(src, i1)
Th.record(src, d1, env, { d })
local f = Th.find(src, d1, env, T0 + 0.2, T0 + 0.4)
check(f ~= nil and math.abs(f.d - d.d) < 1e-9 and f.out_shape == 5 and #f.pts == 1 and math.abs(f.pts[1].r - 0.7) < 1e-9,
  "applied throw found again with its tail, shape and point")
check(Th.find(src, d1, env, T0 + 1.0, T0 + 1.5) == nil, "a word under the tail only does not load the throw")
check(Th.find(src, d2, S.peek_env(src, i2), T0, T0 + 1) == nil, "other return: nothing stored")

-- 2) re-edit: shorter tail; the old tail must be gone
local e = Th.copy(f)
e.d = T0 + 1.0
check(apply(e, { f.a, f.d }), "edited throw applied (old version cleared first)")
check(val(env, T0 + 1.5) < 1e-6 and val(env, T0 + 1.9) < 1e-6, "old tail (1.0-2.0 s) is closed after the edit")
check(val(env, T0 + 0.3) > 0.6, "throw still open in its middle")
Th.record(src, d1, env, { e })
local f2 = Th.find(src, d1, env, T0 + 0.2, T0 + 0.4)
check(f2 ~= nil and math.abs(f2.d - (T0 + 1.0)) < 1e-9, "edited version is the one found now")

-- 3) removed in REAPER -> stale -> dropped
S.apply(src, i1, "d1", { { t0 = T0, t1 = T0 + 1.0 } }, "remove", 1, ramp, "test remove")
check(Th.find(src, d1, env, T0 + 0.2, T0 + 0.4) == nil, "after Remove the stored throw is no longer offered")
Th.record(src, d1, env, {}) -- drops it from the project too
local _, left = reaper.GetProjExtState(0, "VocalFX", "throws:" .. reaper.GetTrackGUID(src) .. ":" .. reaper.GetTrackGUID(d1))
check(left == "", "stale throw removed from the project data")

-- 4) solo / unsolo (send 3 was muted by the user before)
reaper.SetTrackSendInfo_Value(src, 0, i3, "B_MUTE", 1)
local saved = S.solo_send(src, d2)
local m = function(i) return reaper.GetTrackSendInfo_Value(src, 0, i, "B_MUTE") end
check(m(i1) == 1 and m(i2) == 0 and m(i3) == 1, "solo d2: send 1 muted, send 2 open, send 3 stays muted")
S.unsolo(src, saved)
check(m(i1) == 0 and m(i2) == 0 and m(i3) == 1, "unsolo: back to exactly how it was (send 3 still muted by the user)")
reaper.SetTrackSendInfo_Value(src, 0, i2, "B_MUTE", 1) -- the soloed return itself muted before
saved = S.solo_send(src, d2)
check(m(i1) == 1 and m(i2) == 0, "solo unmutes the chosen return's send")
S.unsolo(src, saved)
check(m(i1) == 0 and m(i2) == 1 and m(i3) == 1, "unsolo restores that mute too")

for _, tr in ipairs({ d3, d2, d1, src }) do reaper.DeleteTrack(tr) end
reaper.PreventUIRefresh(-1)
reaper.Undo_EndBlock("VocalFX: re-edit/solo test (temporary tracks, removed)", -1)
reaper.UpdateArrange()
w("%s", fails == 0 and "ALL OK" or (fails .. " FAILED"))
w("done")
out:close()
