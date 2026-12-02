-- Several throws per return stay findable (also after a live preview restores the envelope from its chunk, which
-- rounds values), and after Undo the earlier version is found again. Runs ONLY in a project whose file name
-- contains "vocalfx test"; temporary tracks, deleted afterwards. Output: Data/ThrowEditor/throws_history_test.txt
local dir = debug.getinfo(1, "S").source:match("^@?(.*[/\\])tests[/\\]") or ""
package.path = dir .. "lib/?.lua;" .. package.path
local S, Th, Pv = require("sends"), require("throws"), require("preview")
local out = io.open(reaper.GetResourcePath() .. "/Data/ThrowEditor/throws_history_test.txt", "w")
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
reaper.Undo_EndBlock("Throw Editor: history test setup (temporary tracks)", -1)
local T0 = reaper.GetProjectLength(0) + 60
local ramp = 0.0005

local function throw(t, level, pts)
  return { a = t, b = t + 0.05, c = t + 0.6, d = t + 1.6, level_db = level, in_shape = 6, out_shape = 3, pts = pts or {},
    sel = { t, t + 0.6 } }
end
local function write(d, clear, desc)
  S.apply(src, i1, "d1", { { t0 = d.a, t1 = d.c, fade_in = d.b - d.a, fade_out = d.d - d.c, in_shape = d.in_shape,
    out_shape = d.out_shape, pts = d.pts, clear = clear } }, "pulse", 10 ^ (d.level_db / 20), ramp, desc or "test")
  Th.record(src, d1, S.peek_env(src, i1), { d })
end
local function env() return S.peek_env(src, i1) end

local A, B = throw(T0, -6, { { sec = "out", x = 0.4, r = 0.3 } }), throw(T0 + 5, -9)
write(A) write(B)
-- live preview elsewhere, then restored from the chunk (rounds values)
local P = throw(T0 + 10, -3)
Pv.update(src, i1, d1, P, ramp, Pv.key(P, ramp, i1), 0)
Pv.stop()
local C = throw(T0 + 15, -12)
write(C)
check(Th.find(src, d1, env(), T0, T0 + 0.6) ~= nil, "throw A still found after a preview and a newer throw")
check(Th.find(src, d1, env(), T0 + 5, T0 + 5.6) ~= nil, "throw B still found")
check(Th.find(src, d1, env(), T0 + 15, T0 + 15.6) ~= nil, "throw C found")

-- edit A (as the throw editor does: clear the old version, write the new one), then Undo
local A2 = Th.copy(A)
A2.level_db, A2.d = -3, T0 + 1.0
write(A2, { A.a, A.d }, "test edit A")
local f2 = Th.find(src, d1, env(), T0, T0 + 0.6)
check(f2 ~= nil and math.abs(f2.level_db + 3) < 1e-9, "after the edit, the edited version is found")
reaper.Undo_DoUndo2(0)
local f1 = Th.find(src, d1, env(), T0, T0 + 0.6)
check(f1 ~= nil and math.abs(f1.level_db + 6) < 1e-9 and #f1.pts == 1, "after Undo, the earlier version (with its point) is found")
reaper.Undo_DoRedo2(0)
local f3 = Th.find(src, d1, env(), T0, T0 + 0.6)
check(f3 ~= nil and math.abs(f3.level_db + 3) < 1e-9, "after Redo, the edited version is found again")

-- the throws that can be clicked in the waveform: one per word, only the version in the envelope
local all = Th.list(src, d1, env(), T0 - 1, T0 + 20)
local n_a, n_b, n_c, a_level = 0, 0, 0
for _, r in ipairs(all) do
  if math.abs(r.a - T0) < 1e-9 then n_a, a_level = n_a + 1, r.level_db end
  if math.abs(r.a - T0 - 5) < 1e-9 then n_b = n_b + 1 end
  if math.abs(r.a - T0 - 15) < 1e-9 then n_c = n_c + 1 end
end
check(#all == 3 and n_a == 1 and n_b == 1 and n_c == 1, "list: A, B and C once each (" .. #all .. " listed)")
check(a_level and math.abs(a_level + 3) < 1e-9, "list: A is the edited version (the one in the envelope)")
local some = Th.list(src, d1, env(), T0 + 4, T0 + 7)
check(#some == 1 and math.abs(some[1].a - T0 - 5) < 1e-9, "list: only the throws overlapping the view (B)")

reaper.Undo_BeginBlock()
reaper.DeleteTrack(d1) reaper.DeleteTrack(src)
reaper.Undo_EndBlock("Throw Editor: history test (temporary tracks removed)", -1)
reaper.UpdateArrange()
w("%s", fails == 0 and "ALL OK" or (fails .. " FAILED"))
w("done")
out:close()
