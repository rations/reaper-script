-- Throw Editor: sends from a source track to FX-return tracks, and pulses on each send's volume envelope.
--
-- Verified on REAPER 7.61 (Mac):
-- * GetTrackSendInfo_Value(src, 0, i, "P_ENV:<VOLENV") returns the envelope (userdata) even for a new send;
--   it starts inactive with no points.
-- * Activating it adds a point at t=0 with gain 1 (0 dB). A freshly activated envelope therefore gets a
--   0 baseline instead (like a hand-drawn reference pulse), so the send stays closed outside pulses.
-- * Send volume envelopes use fader scaling: API point values are raw fader units (0 dB = 716.2178),
--   the .rpp file stores linear gain. Always convert with ScaleToEnvelopeMode(mode, gain).
-- * The pulse written below produces exactly a hand-drawn reference chunk
--   (PT t0-ramp 0 / PT t0 g / PT t1 g / PT t1+ramp 0).

local Fd = require("fades")

local M = {}

local HAS_ENV_STRING = reaper.APIExists("GetSetEnvelopeInfo_String") -- ACTIVE/VISIBLE attributes need v7.19+
local EPS = 1e-7

function M.db_to_gain(db) return 10 ^ (db / 20) end

function M.track_label(tr)
  if not tr or not reaper.ValidatePtr2(0, tr, "MediaTrack*") then return "?" end
  local num = math.floor(reaper.GetMediaTrackInfo_Value(tr, "IP_TRACKNUMBER"))
  local _, name = reaper.GetTrackName(tr)
  return string.format("%d: %s", num, name)
end

function M.fx_names(tr)
  local names = {}
  for fx = 0, reaper.TrackFX_GetCount(tr) - 1 do
    local _, n = reaper.TrackFX_GetFXName(tr, fx)
    n = n:gsub("^%u+%d?i?:%s*", ""):gsub("%s*%(.-%)$", "") -- "VST: ReaDelay (Cockos)" -> "ReaDelay"
    names[#names + 1] = n
  end
  return names
end

-- Check that every FX on a return track is 100% wet. Returns a list of problems (empty = OK).
-- Rules: a parameter named "Dry" must be at -inf (ReaDelay, ReaVerb, ...); a parameter named "Wet", "Mix" or
-- "Dry/Wet" whose value is shown as a plain percentage must be 100. dB-valued "Wet" params are ignored.
function M.wet_problems(tr)
  local probs = {}
  for fx = 0, reaper.TrackFX_GetCount(tr) - 1 do
    if reaper.TrackFX_GetEnabled(tr, fx) then
      local _, fxname = reaper.TrackFX_GetFXName(tr, fx)
      for p = 0, reaper.TrackFX_GetNumParams(tr, fx) - 1 do
        local _, pn = reaper.TrackFX_GetParamName(tr, fx, p)
        local lp = pn:lower()
        if lp == "dry" or lp == "wet" or lp == "mix" or lp == "dry/wet" or lp == "wet/dry" then
          local _, f = reaper.TrackFX_GetFormattedParamValue(tr, fx, p)
          if lp == "dry" then
            if not f:lower():find("inf") and reaper.TrackFX_GetParamNormalized(tr, fx, p) > 0 then
              probs[#probs + 1] = { fx = fx, param = p, text = string.format("%s: Dry = %s", fxname, f), fixable = true }
            end
          else
            local n = tonumber(f:match("^%s*(%d+%.?%d*)%s*%%?%s*$") or "")
            if n and n < 99.5 then
              probs[#probs + 1] = { fx = fx, param = p, text = string.format("%s: %s = %s", fxname, pn, f), fixable = false }
            end
          end
        end
      end
    end
  end
  return probs
end

-- Set every fixable "Dry" parameter to -inf (normalized 0). One undo step.
function M.make_wet(tr)
  local probs = M.wet_problems(tr)
  reaper.Undo_BeginBlock()
  for _, pr in ipairs(probs) do
    if pr.fixable then reaper.TrackFX_SetParamNormalized(tr, pr.fx, pr.param, 0) end
  end
  reaper.Undo_EndBlock("Throw Editor: make return 100% wet", -1)
end

-- All sends of src to other tracks: { {idx=, dest=, label=, fx=} }
function M.list(src)
  local out = {}
  for i = 0, reaper.GetTrackNumSends(src, 0) - 1 do
    local dest = reaper.GetTrackSendInfo_Value(src, 0, i, "P_DESTTRACK")
    if dest and reaper.ValidatePtr2(0, dest, "MediaTrack*") then
      out[#out + 1] = { idx = i, dest = dest, label = M.track_label(dest), fx = M.fx_names(dest) }
    end
  end
  return out
end

-- Tracks that could become a new return for src (every other track that src doesn't already send to).
function M.candidates(src)
  local have = {}
  for _, s in ipairs(M.list(src)) do have[s.dest] = true end
  local out = {}
  for i = 0, reaper.CountTracks(0) - 1 do
    local tr = reaper.GetTrack(0, i)
    if tr ~= src and not have[tr] then out[#out + 1] = tr end
  end
  return out
end

function M.add_send(src, dest)
  reaper.Undo_BeginBlock()
  local idx = reaper.CreateTrackSend(src, dest)
  reaper.Undo_EndBlock("Throw Editor: add send to " .. M.track_label(dest), -1)
  return idx
end

local function env_is_active(env)
  if HAS_ENV_STRING then
    local _, v = reaper.GetSetEnvelopeInfo_String(env, "ACTIVE", "", false)
    return v == "1"
  end
  local _, chunk = reaper.GetEnvelopeStateChunk(env, "", false)
  return chunk:match("\nACT 1") ~= nil
end

-- Return the send's volume envelope, active and visible. A newly activated envelope gets a 0 baseline.
function M.get_env(src, send_idx)
  local env = reaper.GetTrackSendInfo_Value(src, 0, send_idx, "P_ENV:<VOLENV")
  if not env or not reaper.ValidatePtr2(0, env, "TrackEnvelope*") then return nil end
  if not env_is_active(env) then
    if HAS_ENV_STRING then
      reaper.GetSetEnvelopeInfo_String(env, "ACTIVE", "1", true)
      reaper.GetSetEnvelopeInfo_String(env, "VISIBLE", "1", true)
      reaper.GetSetEnvelopeInfo_String(env, "ARM", "1", true)
      local mode = reaper.GetEnvelopeScalingMode(env)
      reaper.DeleteEnvelopePointRange(env, -1, math.huge)
      reaper.InsertEnvelopePoint(env, 0, reaper.ScaleToEnvelopeMode(mode, 0), 0, 0, false, true)
      reaper.Envelope_SortPoints(env)
    else
      -- REAPER < 7.19: edit the envelope's state chunk (points in the chunk are linear gain).
      local _, chunk = reaper.GetEnvelopeStateChunk(env, "", false)
      chunk = chunk:gsub("\nACT [^\n]*", "\nACT 1 -1"):gsub("\nVIS [^\n]*", "\nVIS 1 1 1"):gsub("\nARM [^\n]*", "\nARM 1")
      chunk = chunk:gsub("\nPT [^\n]*", "")
      chunk = chunk:gsub("\n>%s*$", "\nPT 0 0 0\n>\n")
      reaper.SetEnvelopeStateChunk(env, chunk, false)
    end
  end
  return env
end

local function value_at(env, t)
  local _, v = reaper.Envelope_Evaluate(env, t, 48000, 1)
  return v
end

-- First and last point time of a throw written by write_pulse (t0..t1 open, fade lengths in seconds).
function M.edges(t0, t1, ramp, fade_in, fade_out)
  local a = (fade_in and fade_in > 0) and t0 or (t0 - ramp)
  local b = (fade_out and fade_out > 0) and (t1 + fade_out) or (t1 + ramp)
  return a, b
end

--[[ The send's baseline around a throw whose points run from a to b: the envelope's level (gain) just before a and
  just after b, which is what write_pulse starts from and returns to. `own` = spans { {s, e}, ... } of the envelope
  that belong to the throw being edited (the version already written, a live preview): a time inside one of them
  is moved out past its edge first, so the throw's own points are not read as the baseline. ]]
function M.levels_around(env, a, b, own)
  if not env then return 0, 0 end
  local mode = reaper.GetEnvelopeScalingMode(env)
  local function outside(t, dir)
    for _ = 1, 8 do
      local moved = false
      for _, sp in ipairs(own or {}) do
        if t >= sp[1] - EPS and t <= sp[2] + EPS then
          t = (dir < 0) and (sp[1] - 2 * EPS) or (sp[2] + 2 * EPS)
          moved = true
        end
      end
      if not moved then break end
    end
    return t
  end
  return reaper.ScaleFromEnvelopeMode(mode, value_at(env, outside(a - EPS, -1))),
    reaper.ScaleFromEnvelopeMode(mode, value_at(env, outside(b + EPS, 1)))
end

--[[ Write one throw: send level `gain` from t0 to t1. Before and after it the envelope keeps the level it had there
  (the send's baseline: a bed of effect under the whole track, or closed = 0): the throw rises from the level just
  before its first point and falls back to the level just after its last point, and nothing outside is changed.
  fade_in:  seconds to rise from the baseline to `gain`, starting at t0 (0 = a `ramp`-long edge just before t0).
  fade_out: seconds to fall from `gain` to the baseline, starting at t1 (0 = a `ramp`-long edge just after t1).
  in_shape:  REAPER fade type 1..7 for the rise (default 1, linear); see fades.lua.
  out_shape: REAPER fade type 1..7 for the tail, or 0 (default) = natural tail: what is above the baseline falls
             evenly in dB, -40 dB over 4 linear points, then the baseline.
  The shapes apply to the envelope's own value (fades.base), so REAPER's envelope lane shows the shape pictures'
  curves (from the baseline to the throw level). Shaped fades are written as short linear segments (point shape 0,
  as in a hand-drawn reference pulse), each point at gain * curve(x). REAPER interpolates straight lines in fader
  units, so fades.inner_points places points where needed to stay within 0.1 dB of the curve (checked by
  tests/fade_write_test.lua).
  pts: optional user points { {sec="in"|"hold"|"out", x=0..1 across that section, r=gain fraction}, ... };
       the curve passes through them (fades.curve). Without points in a section it is written as before.
  A throw written over (part of) another one starts from / returns to that throw's level where they meet.
  With a baseline of 0 (send closed) the points are exactly those written before baselines were kept.
  Returns the baseline gains before and after (lo_in, lo_out). ]]
function M.write_pulse(env, t0, t1, gain, ramp, fade_in, fade_out, in_shape, out_shape, pts)
  fade_in, fade_out = fade_in or 0, fade_out or 0
  in_shape, out_shape = in_shape or 1, out_shape or Fd.NATURAL
  local mode = reaper.GetEnvelopeScalingMode(env)
  local function raw(g) return reaper.ScaleToEnvelopeMode(mode, g) end
  local function pt(t, g) reaper.InsertEnvelopePoint(env, t, raw(g), 0, 0, false, true) end
  local a, b = M.edges(t0, t1, ramp, fade_in, fade_out)      -- first and last point (on the baseline)
  local top0 = (fade_in > 0) and (t0 + fade_in) or t0       -- fully open from here
  if top0 > t1 then top0 = t1 end
  -- the baseline on each side, read before anything is deleted
  local lo_in, lo_out = M.levels_around(env, a, b)
  local LO = { ["in"] = lo_in, out = lo_out, hold = 0 }
  -- Points between the ends of a section (start time ts, length len): the user's points, plus inner points so
  -- each piece between them follows its curve within 0.1 dB.
  local function section(sec, ts, len)
    local nodes = Fd.nodes(pts, sec)
    if sec == "hold" and #nodes == 0 then return end
    local f = Fd.curve(Fd.base(sec, in_shape, out_shape, gain, mode, LO[sec]), nodes)
    local xs = { 0 }
    for _, q in ipairs(nodes) do xs[#xs + 1] = q.x end
    xs[#xs + 1] = 1
    for i = 1, #xs - 1 do
      local x0, x1 = xs[i], xs[i + 1]
      if x1 > x0 then
        local piece = function(u) return f(x0 + (x1 - x0) * u) end
        for _, q in ipairs(Fd.inner_points(piece, gain, mode, len * (x1 - x0), LO[sec])) do
          pt(ts + len * (x0 + (x1 - x0) * q[1]), q[2])
        end
      end
      if i < #xs - 1 then pt(ts + len * x1, gain * f(x1)) end
    end
  end
  reaper.DeleteEnvelopePointRange(env, a - EPS, b + EPS)
  if reaper.CountEnvelopePoints(env) == 0 then reaper.InsertEnvelopePoint(env, 0, raw(lo_in), 0, 0, false, true) end
  pt(a, lo_in)
  if top0 > a and fade_in > 0 then section("in", a, top0 - a) end
  pt(top0, gain)
  if t1 > top0 then section("hold", top0, t1 - top0) end
  pt(t1, gain)
  if fade_out > 0 then
    if out_shape == Fd.NATURAL and #Fd.nodes(pts, "out") == 0 then
      -- 4 straight segments
      for k = 1, Fd.TAIL_STEPS - 1 do
        pt(t1 + fade_out * k / Fd.TAIL_STEPS, Fd.natural_point(gain, k, lo_out))
      end
    else
      section("out", t1, fade_out)
    end
  end
  pt(b, lo_out)
  reaper.Envelope_SortPoints(env)
  return lo_in, lo_out
end

--[[ Take the throws out between t0 and t1 (and `ramp` around them): the send goes back to the level around them.
  The points there are deleted and the envelope's level just outside is kept on both sides. If the two sides differ
  (the span cuts through a throw, or the baseline changes under it), it drops straight to the lower one at t0 / t1:
  a throw crossing the edge is cut cleanly. With the send closed around the throws (baseline 0) this is exactly
  what it was before baselines were kept. ]]
function M.remove_range(env, t0, t1, ramp)
  local mode = reaper.GetEnvelopeScalingMode(env)
  local z = reaper.ScaleToEnvelopeMode(mode, 0)
  local before = value_at(env, t0 - ramp - EPS)
  local after = value_at(env, t1 + ramp + EPS)
  local lo = math.min(before, after)
  reaper.DeleteEnvelopePointRange(env, t0 - ramp - EPS, t1 + ramp + EPS)
  if before > z + 1e-9 then
    reaper.InsertEnvelopePoint(env, t0 - ramp, before, 0, 0, false, true)
    if before > lo + 1e-9 then reaper.InsertEnvelopePoint(env, t0, lo, 0, 0, false, true) end
  end
  if after > z + 1e-9 then
    if after > lo + 1e-9 then reaper.InsertEnvelopePoint(env, t1, lo, 0, 0, false, true) end
    reaper.InsertEnvelopePoint(env, t1 + ramp, after, 0, 0, false, true)
  end
  reaper.Envelope_SortPoints(env)
end

-- Existing envelope for highlighting only (never activates anything).
function M.peek_env(src, send_idx)
  local env = reaper.GetTrackSendInfo_Value(src, 0, send_idx, "P_ENV:<VOLENV")
  if not env or not reaper.ValidatePtr2(0, env, "TrackEnvelope*") then return nil end
  if not env_is_active(env) then return nil end
  return env
end

--[[ Apply an operation to one send for a list of spans, as ONE undo step.
  op = "pulse" (spans get throws) or "remove". spans: { {t0=, t1=, fade_in=, fade_out=, in_shape=, out_shape=, pts=, clear=} }
  in project time (fade_in/fade_out in seconds, shapes as in write_pulse; all optional). ]]
function M.apply(src, send_idx, dest_label, spans, op, gain, ramp, desc)
  reaper.Undo_BeginBlock()
  reaper.PreventUIRefresh(1)
  local env = M.get_env(src, send_idx)
  if env then
    for _, s in ipairs(spans) do
      -- s.clear = {t0, t1}: the previous version of a throw being re-edited; it is removed first (same undo step)
      if s.clear then M.remove_range(env, s.clear[1], s.clear[2], ramp) end
      if op == "remove" then M.remove_range(env, s.t0, s.t1, ramp)
      else M.write_pulse(env, s.t0, s.t1, gain, ramp, s.fade_in, s.fade_out, s.in_shape, s.out_shape, s.pts) end
    end
  end
  reaper.PreventUIRefresh(-1)
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateArrange()
  reaper.Undo_EndBlock(desc or ("Throw Editor: " .. op .. " on " .. dest_label), -1)
  return env ~= nil
end

-- Close several sends of src over several spans, as ONE undo step (used by "Undo all").
-- jobs = { {idx = send index, spans = { {t0, t1}, ... }}, ... }. Envelopes that are not active are left alone.
-- Returns the number of spans cleared.
function M.remove_many(src, jobs, ramp, desc)
  reaper.Undo_BeginBlock()
  reaper.PreventUIRefresh(1)
  local n = 0
  for _, j in ipairs(jobs) do
    local env = M.peek_env(src, j.idx)
    if env then
      for _, sp in ipairs(j.spans) do
        M.remove_range(env, sp[1], sp[2], ramp)
        n = n + 1
      end
    end
  end
  reaper.PreventUIRefresh(-1)
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateArrange()
  reaper.Undo_EndBlock(desc, -1)
  return n
end

-- Solo one return: mute every other send of src so only `dest` is heard (with the dry track); `dest`'s own send is
-- unmuted if it was muted. Returns what was changed, for unsolo. Send mutes only, no track solo.
function M.solo_send(src, dest)
  local saved = {}
  for i = 0, reaper.GetTrackNumSends(src, 0) - 1 do
    local d = reaper.GetTrackSendInfo_Value(src, 0, i, "P_DESTTRACK")
    local was = reaper.GetTrackSendInfo_Value(src, 0, i, "B_MUTE")
    local want = (d == dest) and 0 or 1
    if was ~= want then
      saved[#saved + 1] = { dest = d, mute = was }
      reaper.SetTrackSendInfo_Value(src, 0, i, "B_MUTE", want)
    end
  end
  reaper.TrackList_AdjustWindows(false)
  return saved
end

-- Undo solo_send: put back the mute state of each send it changed (found again by return track).
function M.unsolo(src, saved)
  if not src or not reaper.ValidatePtr2(0, src, "MediaTrack*") then return end
  for _, sv in ipairs(saved or {}) do
    for i = 0, reaper.GetTrackNumSends(src, 0) - 1 do
      if reaper.GetTrackSendInfo_Value(src, 0, i, "P_DESTTRACK") == sv.dest then
        reaper.SetTrackSendInfo_Value(src, 0, i, "B_MUTE", sv.mute)
      end
    end
  end
  reaper.TrackList_AdjustWindows(false)
end

return M
