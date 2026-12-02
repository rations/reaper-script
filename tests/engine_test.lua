-- End-to-end engine test inside REAPER (no UI). Runs ONLY on a project whose file name contains "vocalfx test".
-- Track 25 must be the vocal; its first send must go to a test return. Results: Data/VocalFX/engine_test.txt
local dir = debug.getinfo(1, "S").source:match("^@?(.*[/\\])tests[/\\]") or ""
package.path = dir .. "lib/?.lua;" .. package.path
local T, W, S = require("transcribe"), require("words"), require("sends")
local out = io.open(reaper.GetResourcePath() .. "/Data/VocalFX/engine_test.txt", "w")
local function w(...) out:write(string.format(...), "\n") out:flush() end
local _, projfn = reaper.EnumProjects(-1)
if not projfn:find("vocalfx test", 1, true) then w("ABORT: not a test project: %s", projfn) out:close() return end
local src = reaper.GetTrack(0, 24)
w("source: %s", S.track_label(src))
local t_start = reaper.time_precise()
local job = T.start(src)
local function finish()
  w("job done ok=%s status=%s after %.1f s", tostring(job.ok), job.status, reaper.time_precise() - t_start)
  local words = W.load(src) or {}
  w("cached words: %d", #words)
  local picked = {}
  for i, x in ipairs(words) do
    if x.t1 > 119.5 and x.t0 < 125.5 then picked[i] = true w("  %3d %-12s %.3f-%.3f (whisper %.3f-%.3f)", i, x.text, x.t0, x.t1, x.r0, x.r1) end
  end
  local sends = S.list(src)
  w("sends: %d", #sends)
  for _, s in ipairs(sends) do
    w("  send %d -> %s fx=%s wet problems=%d", s.idx, s.label, table.concat(s.fx, ","), #S.wet_problems(s.dest))
  end
  if #sends > 0 then
    local spans = W.selected_spans(words, picked)
    for _, sp in ipairs(spans) do w("  span %.3f-%.3f (words %d-%d)", sp.t0, sp.t1, sp.first, sp.last) end
    S.apply(src, sends[1].idx, sends[1].label, spans, "remove", 1, 0.0005, "VocalFX test: clear")
    S.apply(src, sends[1].idx, sends[1].label, spans, "pulse", S.db_to_gain(-3.4), 0.0005, "VocalFX test: Whole")
    local env = S.peek_env(src, sends[1].idx)
    local _, chunk = reaper.GetEnvelopeStateChunk(env, "", false)
    w("chunk after Whole:\n%s", chunk)
    w("undo: %s", tostring(reaper.Undo_CanUndo2(0)))
  end
  out:close()
end
local function loop()
  job:tick()
  if job.done then finish() else reaper.defer(loop) end
end
loop()
