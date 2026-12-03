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
  local LO = { ["in"] = lo_in, out = lo_out, hold = Fd.section_lo("hold", lo_in, lo_out) }
  -- Points between the ends of a section (start time ts, length len): the user's points, plus inner points so
  -- each piece between them follows its curve within 0.1 dB.
  local function section(sec, ts, len)
    local nodes = Fd.nodes(pts, sec)
    if sec == "hold" and #nodes == 0 then return end
    local f = Fd.curve(Fd.base(sec, in_shape, out_shape, gain, mode, LO[sec]), nodes, gain, mode, LO[sec])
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

-- Existing envelope for highlighting only (never activates anything).
function M.peek_env(src, send_idx)
  local env = reaper.GetTrackSendInfo_Value(src, 0, send_idx, "P_ENV:<VOLENV")
  if not env or not reaper.ValidatePtr2(0, env, "TrackEnvelope*") then return nil end
  if not env_is_active(env) then return nil end
  return env
end

-- The write-style throw for a throw editor draft (a, b, c, d, level_db, in_shape, out_shape, pts).
function M.from_draft(d)
  return { t0 = d.a, t1 = d.c, gain = 10 ^ (d.level_db / 20), fade_in = d.b - d.a, fade_out = d.d - d.c,
    in_shape = d.in_shape, out_shape = d.out_shape, pts = d.pts }
end

--[[ The one way Throw Editor changes a lane (no undo point; edit / delete / clear_many and the live preview wrap it).
  old = {A, D}: the first and last point of a throw in the lane now (or nil). Its points are taken out and the lane's
  level at A and at D is kept there (a point each), so nothing outside A..D changes: the baseline, a neighbour whose
  tail it starts in, the next throw. Between them the lane runs straight until the new throw is written.
  w (or nil) = the new throw (write_pulse arguments); it starts from / returns to the lane's level where its first
  and last point land. ]]
function M.replace(env, old, w, ramp)
  if old then
    local va, vd = value_at(env, old[1]), value_at(env, old[2])
    reaper.DeleteEnvelopePointRange(env, old[1] - EPS, old[2] + EPS)
    reaper.InsertEnvelopePoint(env, old[1], va, 0, 0, false, true)
    if old[2] > old[1] + EPS then reaper.InsertEnvelopePoint(env, old[2], vd, 0, 0, false, true) end
    reaper.Envelope_SortPoints(env)
  end
  if w then M.write_pulse(env, w.t0, w.t1, w.gain, ramp, w.fade_in, w.fade_out, w.in_shape, w.out_shape, w.pts) end
end

--[[ The levels (gain) a throw whose points run from a to b starts from and returns to, as replace will find them:
  inside `base` = {a=A, d=D, lo_in=, lo_out=} (the throw being edited, as it was read from the lane: its span and the
  lane's level at its ends) the straight line between those levels; elsewhere the lane. `own` = spans { {s, e} } of
  the lane that a live preview has changed: skipped over (outside them the lane is as it was). ]]
function M.levels_for(env, a, b, base, own)
  if not env then return 0, 0 end
  local mode = reaper.GetEnvelopeScalingMode(env)
  local function inside(t, s0, s1) return t >= s0 - EPS and t <= s1 + EPS end
  local function at(t, dir)
    for _ = 1, 8 do
      local moved = false
      for _, sp in ipairs(own or {}) do
        if inside(t, sp[1], sp[2]) and not (base and inside(t, base.a, base.d)) then
          t = (dir < 0) and (sp[1] - 2 * EPS) or (sp[2] + 2 * EPS)
          moved = true
        end
      end
      if not moved then break end
    end
    if base and inside(t, base.a, base.d) then
      local ra = reaper.ScaleToEnvelopeMode(mode, base.lo_in or 0)
      local rd = reaper.ScaleToEnvelopeMode(mode, base.lo_out or 0)
      local u = (base.d > base.a) and math.min(1, math.max(0, (t - base.a) / (base.d - base.a))) or 0
      return reaper.ScaleFromEnvelopeMode(mode, ra + (rd - ra) * u)
    end
    return reaper.ScaleFromEnvelopeMode(mode, value_at(env, t))
  end
  return at(a - EPS, -1), at(b + EPS, 1)
end

local function undo_block(desc, fn)
  reaper.Undo_BeginBlock()
  reaper.PreventUIRefresh(1)
  local ok = fn()
  reaper.PreventUIRefresh(-1)
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateArrange()
  reaper.Undo_EndBlock(desc, -1)
  return ok
end

-- Write throw w (from_draft) on send send_idx of src, in place of the throw whose points run old = {A, D} (or nil:
-- a new throw), as ONE undo step. Returns false if the send has no volume envelope.
function M.edit(src, send_idx, old, w, ramp, desc)
  return undo_block(desc, function()
    local env = M.get_env(src, send_idx)
    if not env then return false end
    M.replace(env, old, w, ramp)
    return true
  end)
end

-- Delete the throw whose points run old = {A, D}, as ONE undo step: the lane runs straight from its level at A to
-- its level at D. left (optional) = the throw (draft read from the lane, with span) whose tail it started in: that
-- tail is given back, running on to D with its own shape. right (optional) = the throw that started in its tail
-- (at D): that one now starts from the level before the deleted throw, with its own shape.
function M.delete(src, send_idx, old, left, right, ramp, desc)
  return undo_block(desc, function()
    local env = M.peek_env(src, send_idx)
    if not env then return false end
    if right and right.span and math.abs(right.span[1] - old[2]) < 1e-6 then
      local va = value_at(env, old[1])
      reaper.DeleteEnvelopePointRange(env, old[1] - EPS, old[2] + EPS)
      reaper.InsertEnvelopePoint(env, old[1], va, 0, 0, false, true)
      reaper.InsertEnvelopePoint(env, old[2], va, 0, 0, false, true)
      reaper.Envelope_SortPoints(env)
      M.replace(env, { right.span[1], right.span[2] }, M.from_draft(right), ramp)
    else
      M.replace(env, old, nil, ramp)
    end
    if left and left.span and math.abs(left.span[2] - old[1]) < 1e-6 then
      local w = M.from_draft(left)
      w.fade_out = old[2] - left.c
      M.replace(env, { left.span[1], old[2] }, w, ramp)
    end
    return true
  end)
end

-- Write throws again as they are read from the lane (drafts with span), as ONE undo step: used when the ends of a
-- throw's fades were moved in REAPER (readback `moved`), so the fades take their shape between the new levels.
-- jobs = { {idx = send index, throws = { t, ... }}, ... }. Returns the number of throws written.
function M.redraw_many(src, jobs, ramp, desc)
  local n = 0
  undo_block(desc, function()
    for _, j in ipairs(jobs) do
      local env = M.peek_env(src, j.idx)
      if env then
        for _, t in ipairs(j.throws) do
          M.replace(env, { t.span[1], t.span[2] }, M.from_draft(t), ramp)
          n = n + 1
        end
      end
    end
    return true
  end)
  return n
end

-- Delete several throws on several sends of src, as ONE undo step (used by "Undo all" and Remove).
-- jobs = { {idx = send index, spans = { {A, D}, ... }}, ... }. Throws that touch (one starting in another's tail)
-- are taken out together: the lane runs from the level before the first to the level after the last.
-- Returns the number of throws deleted.
function M.clear_many(src, jobs, ramp, desc)
  local n = 0
  undo_block(desc, function()
    for _, j in ipairs(jobs) do
      local env = M.peek_env(src, j.idx)
      if env then
        local spans = {}
        for _, sp in ipairs(j.spans) do spans[#spans + 1] = { sp[1], sp[2] } end
        table.sort(spans, function(x, y) return x[1] < y[1] end)
        local merged = {}
        for _, sp in ipairs(spans) do
          local last = merged[#merged]
          if last and sp[1] <= last[2] + 1e-6 then last[2] = math.max(last[2], sp[2]) else merged[#merged + 1] = sp end
        end
        for _, sp in ipairs(merged) do M.replace(env, sp, nil, ramp) end
        n = n + #spans
      end
    end
    return true
  end)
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
