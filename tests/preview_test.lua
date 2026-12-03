-- Live preview (preview.lua): audible draft, exact restore, no undo points, steps aside after outside changes.
-- Runs ONLY in a project whose file name contains "vocalfx test". Temporary tracks, deleted afterwards.
-- Output: Data/ThrowEditor/preview_test.txt
local dir = debug.getinfo(1, "S").source:match("^@?(.*[/\\])tests[/\\]") or ""
package.path = dir .. "lib/?.lua;" .. package.path
local S, Pv = require("sends"), require("preview")
local out = io.open(reaper.GetResourcePath() .. "/Data/ThrowEditor/preview_test.txt", "w")
local fails = 0
local function w(...) out:write(string.format(...), "\n") out:flush() end
local function check(ok, what) if not ok then fails = fails + 1 end w("%s  %s", ok and "ok  " or "FAIL", what) end
local _, projfn = reaper.EnumProjects(-1)
if not projfn:find("vocalfx test", 1, true) then w("ABORT: not a test project: %s", projfn) out:close() return end

local function chunk(env) local _, c = reaper.GetEnvelopeStateChunk(env, "", false) return c end
local function val(env, t)
  local _, v = reaper.Envelope_Evaluate(env, t, 48000, 1)
  return reaper.ScaleFromEnvelopeMode(reaper.GetEnvelopeScalingMode(env), v)
end

reaper.Undo_BeginBlock()
local n = reaper.CountTracks(0)
for k = 0, 2 do reaper.InsertTrackAtIndex(n + k, false) end
local src, d1, d2 = reaper.GetTrack(0, n), reaper.GetTrack(0, n + 1), reaper.GetTrack(0, n + 2)
local i1, i2 = reaper.CreateTrackSend(src, d1), reaper.CreateTrackSend(src, d2)
reaper.Undo_EndBlock("Throw Editor: preview test setup (temporary tracks)", -1)
local T0 = reaper.GetProjectLength(0) + 60
local ramp = 0.0005

-- an existing throw on send 1 (a real apply, one undo step)
S.edit(src, i1, nil, { t0 = T0, t1 = T0 + 0.5, gain = 0.5, fade_in = 0, fade_out = 0 }, ramp, "test throw")
local env1 = S.peek_env(src, i1)
local before = chunk(env1)
local undo_before = reaper.Undo_CanUndo2(0)

-- 1) preview a draft elsewhere: audible, changes follow, restore is exact, no undo points
local d = { a = T0 + 2, b = T0 + 2.1, c = T0 + 2.5, d = T0 + 3.0, level_db = -6, in_shape = 1, out_shape = 6, pts = {} }
Pv.update(src, i1, d1, d, ramp, Pv.key(d, ramp, i1), 0)
check(math.abs(val(env1, T0 + 2.3) - 10 ^ (-6 / 20)) < 1e-3, "preview is in the envelope (level -6 dB)")
d.level_db = -12
Pv.update(src, i1, d1, d, ramp, Pv.key(d, ramp, i1), 0)
check(math.abs(val(env1, T0 + 2.3) - 10 ^ (-12 / 20)) < 1e-3, "a change to the draft is heard (now -12 dB)")
check(math.abs(val(env1, T0 + 0.25) - 0.5) < 1e-3, "the existing throw is untouched meanwhile")
check(reaper.Undo_CanUndo2(0) == undo_before, "preview made no undo point")
Pv.stop()
check(chunk(env1) == before, "stop: envelope exactly as before the preview")

-- 2) re-editing preview (d.applied): the old version is hidden while previewing, back after stop
local e = { a = T0, b = T0, c = T0 + 0.3, d = T0 + 0.3, level_db = -20, in_shape = 1, out_shape = 0, pts = {},
  applied = { a = T0 - ramp, d = T0 + 0.5 + ramp } } -- its first / last point
Pv.update(src, i1, d1, e, ramp, Pv.key(e, ramp, i1), 0)
check(val(env1, T0 + 0.4) < 1e-6 and math.abs(val(env1, T0 + 0.1) - 0.1) < 1e-3, "edited preview replaces the old version")
Pv.stop()
check(chunk(env1) == before, "stop: old version back")

-- 3) send with no envelope yet: back to inactive after stop
local raw2 = reaper.GetTrackSendInfo_Value(src, 0, i2, "P_ENV:<VOLENV")
local before2 = chunk(raw2)
Pv.update(src, i2, d2, d, ramp, Pv.key(d, ramp, i2), 0)
check(S.peek_env(src, i2) ~= nil, "preview activates a fresh send envelope")
Pv.stop()
check(chunk(raw2) == before2 and S.peek_env(src, i2) == nil, "stop: fresh envelope inactive again, as before")

-- 4) changed elsewhere during the preview (e.g. a point drawn by hand): kept, not overwritten
Pv.update(src, i1, d1, d, ramp, Pv.key(d, ramp, i1), 0)
reaper.InsertEnvelopePoint(env1, T0 + 5, reaper.ScaleToEnvelopeMode(reaper.GetEnvelopeScalingMode(env1), 0.25), 0, 0, false, false)
Pv.stop()
check(math.abs(val(env1, T0 + 5) - 0.25) < 1e-3, "hand edit during the preview is kept (no restore over it)")
check(not Pv.active(), "preview stepped aside")

reaper.Undo_BeginBlock()
for _, tr in ipairs({ d2, d1, src }) do reaper.DeleteTrack(tr) end
reaper.Undo_EndBlock("Throw Editor: preview test (temporary tracks removed)", -1)
reaper.UpdateArrange()
w("%s", fails == 0 and "ALL OK" or (fails .. " FAILED"))
w("done")
out:close()
