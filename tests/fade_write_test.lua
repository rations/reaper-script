-- Check that shaped throws written by sends.write_pulse follow the fade formulas (fades.lua) once REAPER
-- interpolates the envelope, and that the envelope lane shows the shape pictures' curves (shapes in the lane's scale). Runs ONLY in a project whose file name contains "vocalfx test". Uses two temporary
-- tracks with a send between them (deleted afterwards, one undo step). Output: Data/ThrowEditor/fade_write_test.txt
local dir = debug.getinfo(1, "S").source:match("^@?(.*[/\\])tests[/\\]") or ""
package.path = dir .. "lib/?.lua;" .. package.path
local S, Fd = require("sends"), require("fades")
local out = io.open(reaper.GetResourcePath() .. "/Data/ThrowEditor/fade_write_test.txt", "w")
local function w(...) out:write(string.format(...), "\n") out:flush() end
local _, projfn = reaper.EnumProjects(-1)
if not projfn:find("vocalfx test", 1, true) then w("ABORT: not a test project: %s", projfn) out:close() return end

reaper.Undo_BeginBlock()
reaper.PreventUIRefresh(1)
local n = reaper.CountTracks(0)
reaper.InsertTrackAtIndex(n, false)
reaper.InsertTrackAtIndex(n + 1, false)
local src, dest = reaper.GetTrack(0, n), reaper.GetTrack(0, n + 1)
local idx = reaper.CreateTrackSend(src, dest)
local env = S.get_env(src, idx)
local mode = reaper.GetEnvelopeScalingMode(env)
local GAIN = 10 ^ (-3.4 / 20)
local START = reaper.GetProjectLength(0) + 60

-- pic (optional) = the shape picture's curve (0..1): the envelope's own value (as REAPER's lane draws it) must
-- follow it, as a fraction of the throw level's value; its worst error is reported as "lane".
local fails = 0
local function check(label, t_fade, len, f, pic)
  local worst_db, worst_amp, at, worst_lane = 0, 0, 0, 0
  local rtop = reaper.ScaleToEnvelopeMode(mode, GAIN)
  for k = 0, 1000 do
    local x = k / 1000
    local t = t_fade + len * x
    local _, raw = reaper.Envelope_Evaluate(env, t, 48000, 1)
    if pic then worst_lane = math.max(worst_lane, math.abs(raw / rtop - pic(x))) end
    local got = reaper.ScaleFromEnvelopeMode(mode, raw)
    local want = GAIN * f(x)
    local ea = math.abs(got - want) / GAIN
    if ea > worst_amp then worst_amp = ea end
    if want > GAIN * 0.01 then -- within 40 dB of the throw level
      local edb = math.abs(20 * math.log(math.max(got, 1e-9) / want, 10))
      if edb > worst_db then worst_db, at = edb, x end
    end
  end
  local bad = worst_db > 0.15 or (pic and worst_lane > 0.005)
  if bad then fails = fails + 1 end
  return string.format("%s %-16s max error %.3f dB (at x=%.3f), %.4f of level%s", bad and "FAIL" or "ok  ", label,
    worst_db, at, worst_amp, pic and string.format(", lane %.4f of the picture's height", worst_lane) or "")
end

local t = START
for _, lvl_db in ipairs({ -3.4, -20 }) do
  GAIN = 10 ^ (lvl_db / 20)
  for _, len in ipairs({ 0.03, 0.1, 1.0, 4.0 }) do
    w("level %.1f dB, fade length %.2f s", lvl_db, len)
    for shape = 1, 7 do
      local before = reaper.CountEnvelopePoints(env)
      S.write_pulse(env, t, t + len + 0.5, GAIN, 0.0005, len, len, shape, shape)
      local npts = reaper.CountEnvelopePoints(env) - before
      w("  in  %s", check("type " .. shape, t, len, Fd.base("in", shape, shape, GAIN, mode),
        function(x) return Fd.fade_in(shape, x) end))
      w("  out %s   [%d points for this throw]", check("type " .. shape, t + len + 0.5, len,
        Fd.base("out", shape, shape, GAIN, mode), function(x) return Fd.fade_out(shape, x) end), npts)
      t = t + 2 * len + 2
    end
  end
end
-- the natural tail: what the editor draws (natural_gain) vs what REAPER plays
GAIN = 10 ^ (-3.4 / 20)
S.write_pulse(env, t, t + 1, GAIN, 0.0005, 0, 1.0, 1, Fd.NATURAL)
w("natural tail out %s", check("natural", t + 1, 1.0, function(x) return Fd.natural_gain(GAIN, x, mode) / GAIN end))
-- user points: what REAPER plays vs what the throw editor draws (wave.draft_gain), across the whole throw
local Wv = require("wave")
for _, cfg in ipairs({ { 6, 6 }, { 1, Fd.NATURAL }, { 4, 3 } }) do
  t = t + 6
  local d = { a = t, b = t + 0.4, c = t + 1.4, d = t + 2.6, level_db = -3.4, in_shape = cfg[1], out_shape = cfg[2],
    mode = mode, pts = { { sec = "in", x = 0.3, r = 0.8 }, { sec = "in", x = 0.7, r = 0.5 },
      { sec = "hold", x = 0.5, r = 0.4 }, { sec = "out", x = 0.2, r = 1.2 }, { sec = "out", x = 0.6, r = 0.1 } } }
  S.write_pulse(env, d.a, d.c, 10 ^ (d.level_db / 20), 0.0005, d.b - d.a, d.d - d.c, d.in_shape, d.out_shape, d.pts)
  local worst_db, worst_amp, at = 0, 0, 0
  local lvl = 10 ^ (d.level_db / 20)
  for k = 0, 2600 do
    local tt = d.a + k / 1000
    local _, raw = reaper.Envelope_Evaluate(env, tt, 48000, 1)
    local got = reaper.ScaleFromEnvelopeMode(mode, raw)
    local want = Wv.draft_gain(d, tt)
    local ea = math.abs(got - want) / lvl
    if ea > worst_amp then worst_amp = ea end
    if want > lvl * 0.01 then
      local edb = math.abs(20 * math.log(math.max(got, 1e-9) / want, 10))
      if edb > worst_db then worst_db, at = edb, tt - d.a end
    end
  end
  if worst_db > 0.15 then fails = fails + 1 end
  w("%s points, shapes in=%d out=%d: max error %.3f dB (at %.3f s into the throw), %.4f of level", worst_db > 0.15 and "FAIL" or "ok  ", cfg[1], cfg[2],
    worst_db, at, worst_amp)
end
w("points written in total: %d", reaper.CountEnvelopePoints(env))

reaper.DeleteTrack(dest)
reaper.DeleteTrack(src)
reaper.PreventUIRefresh(-1)
reaper.Undo_EndBlock("Throw Editor: fade write test (temporary tracks, removed)", -1)
reaper.UpdateArrange()
w("%s", fails == 0 and "ALL OK" or (fails .. " FAILED"))
w("done")
out:close()
