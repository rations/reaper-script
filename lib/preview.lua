-- Throw Editor: live preview. The throw editor's draft is written into the send envelope while it is being shaped, so
-- every change can be heard straight away (during playback or with "Play throw") before Apply.
--
-- The envelope's state chunk is saved when a preview starts and put back when it stops, so nothing stays behind
-- unless Apply writes it for real (Apply stops the preview first and then writes one normal undo step).
-- Previews make no undo points. If the envelope is changed by anything else meanwhile (Undo, editing points in
-- REAPER), the envelope no longer matches what the preview wrote: the preview then steps aside without restoring,
-- so the other change is kept.

local S = require("sends")

local M = {}
local cur = nil -- { src, idx, dest, env, orig, wrote, key, t, checked, span, keep }
local CHECK_EVERY = 0.5

local function chunk(env)
  local ok, c = reaper.GetEnvelopeStateChunk(env, "", false)
  return ok and c or nil
end

local function untouched()
  return cur and reaper.ValidatePtr2(0, cur.env, "TrackEnvelope*") and chunk(cur.env) == cur.wrote
end

function M.active() return cur ~= nil end

-- The part of the envelope the preview wrote now ({first point, last point} in project time), or nil.
function M.span() return cur and cur.span or nil end

-- Take the preview away: the envelope goes back to how it was before the preview started.
function M.stop()
  if not cur then return end
  if untouched() then
    reaper.PreventUIRefresh(1)
    reaper.SetEnvelopeStateChunk(cur.env, cur.orig, false)
    reaper.PreventUIRefresh(-1)
    reaper.TrackList_AdjustWindows(false)
    reaper.UpdateArrange()
  end
  cur = nil
end

--[[ Preview draft d (wave.lua draft: a, b, c, d, level_db, in_shape, out_shape, pts, applied) on send `idx` of
  src (return track `dest`). `key` identifies the draft's current state; the envelope is rewritten only when it
  changes, and at most every `min_interval` seconds (while dragging).
  get_keep(env) (optional) = the other throws on this return in the envelope (as for sends.apply's keep): asked
  once when a preview starts, while the envelope is still untouched, and kept whole while previewing. ]]
function M.update(src, idx, dest, d, ramp, key, min_interval, get_keep)
  local now = reaper.time_precise()
  if cur and (cur.src ~= src or cur.dest ~= dest) then M.stop() end
  if cur and now - cur.checked > CHECK_EVERY then
    if not untouched() then cur = nil else cur.checked = now end -- changed elsewhere: keep that, start over
  end
  if cur and cur.key == key then return end
  if cur and now - cur.t < (min_interval or 0) then return end
  local raw = reaper.GetTrackSendInfo_Value(src, 0, idx, "P_ENV:<VOLENV")
  if not raw or not reaper.ValidatePtr2(0, raw, "TrackEnvelope*") then return end
  reaper.PreventUIRefresh(1)
  if cur then
    if untouched() then reaper.SetEnvelopeStateChunk(cur.env, cur.orig, false) else cur = nil end
  end
  if not cur then
    cur = { src = src, idx = idx, dest = dest, orig = chunk(raw) }
    cur.keep = get_keep and get_keep(raw) or {}
  end
  local env = S.get_env(src, idx) -- activates the envelope if needed (undone by stop, which restores the chunk)
  cur.env = env
  S.render(env, d.applied and { { d.applied.a - ramp, d.applied.d + ramp } } or {},
    { { t0 = d.a, t1 = d.c, gain = 10 ^ (d.level_db / 20), fade_in = d.b - d.a, fade_out = d.d - d.c,
      in_shape = d.in_shape, out_shape = d.out_shape, pts = d.pts } }, cur.keep, ramp)
  cur.span = { S.edges(d.a, d.c, ramp, d.b - d.a, d.d - d.c) }
  reaper.PreventUIRefresh(-1)
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateArrange()
  cur.wrote, cur.key, cur.t, cur.checked = chunk(env), key, now, now
end

-- A string that changes whenever anything that shapes the draft changes.
function M.key(d, ramp, idx)
  local parts = { string.format("%.6f|%.6f|%.6f|%.6f|%.4f|%s|%s|%.6f|%s", d.a, d.b, d.c, d.d, d.level_db,
    tostring(d.in_shape), tostring(d.out_shape), ramp, tostring(idx)) }
  if d.applied then parts[#parts + 1] = string.format("%.6f-%.6f", d.applied.a, d.applied.d) end
  for _, q in ipairs(d.pts or {}) do parts[#parts + 1] = string.format("%s:%.5f:%.5f", q.sec, q.x, q.r) end
  return table.concat(parts, "|")
end

return M
