-- A throw found for its words only (throws.lua) and solo of one return (sends.solo_send / unsolo).
-- Runs ONLY in a project whose file name contains "vocalfx test". Temporary tracks, deleted afterwards (one undo
-- step). Output: Data/ThrowEditor/rethrow_solo_test.txt
local dir = debug.getinfo(1, "S").source:match("^@?(.*[/\\])tests[/\\]") or ""
package.path = dir .. "lib/?.lua;" .. package.path
local S, Th = require("sends"), require("throws")
local out = io.open(reaper.GetResourcePath() .. "/Data/ThrowEditor/rethrow_solo_test.txt", "w")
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
-- a throw read from the lane: found for its words, not for a word under its tail only, not on another return
local d = { a = T0, b = T0 + 0.1, c = T0 + 0.6, d = T0 + 2.0, level_db = -3.4, in_shape = 6, out_shape = 5, pts = {},
  sel = { T0 + 0.2, T0 + 0.4 } }
check(S.edit(src, i1, nil, S.from_draft(d), ramp, "test"), "throw written")
Th.link(src, d1, d)
local env = S.peek_env(src, i1)
local f = Th.find(src, d1, env, T0 + 0.2, T0 + 0.4, ramp)
check(f ~= nil and math.abs(f.d - d.d) < 1e-9 and f.out_shape == 5 and f.in_shape == 6,
  "found again with its tail and shapes")
check(Th.find(src, d1, env, T0 + 1.0, T0 + 1.5, ramp) == nil, "a word under the tail only does not load the throw")
check(Th.find(src, d2, S.peek_env(src, i2), T0, T0 + 1, ramp) == nil, "other return: nothing there")
check(val(env, T0 + 0.3) > 0.6, "throw open in its middle")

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
reaper.Undo_EndBlock("Throw Editor: re-edit/solo test (temporary tracks, removed)", -1)
reaper.UpdateArrange()
w("%s", fails == 0 and "ALL OK" or (fails .. " FAILED"))
w("done")
out:close()
