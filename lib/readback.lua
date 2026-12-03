-- Throw Editor: read the throws from a send envelope's lane, as it is now. The lane is the only copy of a throw:
-- what the throw editor shows is read from here every time the lane changes (in REAPER or in Throw Editor).
--
-- Each bump in the lane (points rising from the level around it to a peak and falling back) becomes a draft
-- (a, b, c, d, level, shapes, user points) that writes the same curve again, so the throw editor shows it where it
-- is and it can be edited from there. Two throws that overlap meet at the lowest point between them.
--
-- A bump: from a peak, the points going out on each side while they fall (flat at the top is the hold), up to the
-- point where the envelope stops falling (flat: the baseline) or rises again (the next throw). Its points are
-- A (first), B..C (at the top: the hold) and D (last). The fade shapes are the ones closest to the points
-- (fades.lua); where the envelope still differs by more than TOL of the throw's height in the lane, user points are
-- added on the envelope's points (the worst first) until it fits. Between user points the curve runs straight in
-- the lane for Type 1 (fades.curve), as REAPER's own segments do, so points moved by hand are read back exactly.
-- Values are compared in the envelope's own scale (fader scaling for send volume: what the lane shows).

local Fd = require("fades")

local M = {}
local FLAT = 0.0005   -- points closer than this (fraction of the peak's lane height) count as level
local SIG = 0.02      -- a bump rises at least this much (fraction of its lane height) above both sides
local TOL = 0.01      -- the read-back curve stays within this (fraction of the throw's lane height) of the envelope
local MAX_NODES = 48  -- user points added per section at most

local cache = {} -- tostring(env) -> { sig =, list = bumps }

-- The envelope's points { {t=, r= (envelope value)} } and a signature that changes when they change.
local function read_points(env, mode)
  local P, s1, s2, s3 = {}, 0, 0, 0
  local n = reaper.CountEnvelopePoints(env)
  for k = 0, n - 1 do
    local _, t, v, shape, tension = reaper.GetEnvelopePoint(env, k)
    P[#P + 1] = { t = t, r = v }
    s1, s2, s3 = s1 + t * (k + 1), s2 + v * (k + 1), s3 + (shape + tension) * (k + 1)
  end
  return P, string.format("%d:%d:%.17g:%.17g:%.17g", mode, n, s1, s2, s3)
end

-- A string that changes whenever the lane's points change (cheap: reads the points, no fitting).
function M.signature(env)
  if not env then return "" end
  local _, sig = read_points(env, reaper.GetEnvelopeScalingMode(env))
  return sig
end

-- From the peak's point i, going dir (-1 / +1): the last point of the bump on that side.
local function walk(P, i, dir, top, flat)
  local at, k = i, i + dir
  while P[k] do
    local prev, r = P[at].r, P[k].r
    if r > prev + flat then break end                              -- rises again: the next throw
    if r >= prev - flat and prev < top - flat then break end       -- level below the top: the baseline
    at, k = k, k + dir
  end
  return at
end

-- The bumps in the envelope (time order): { a=, b=, c=, d= (times of A, B, C, D), peak= (time), iA, iB, iC, iD }.
-- Cached until the envelope's points change.
function M.bumps(env)
  if not env then return {} end
  local mode = reaper.GetEnvelopeScalingMode(env)
  local P, sig = read_points(env, mode)
  local key = tostring(env)
  local c = cache[key]
  if c and c.sig == sig then return c.list end
  for _, p in ipairs(P) do p.g = reaper.ScaleFromEnvelopeMode(mode, p.r) end
  local list, seen = {}, {}
  for i = 2, #P - 1 do
    local r = P[i].r
    local flat = FLAT * math.abs(r)
    if r > 0 and r >= P[i - 1].r - flat and r >= P[i + 1].r - flat
      and (r > P[i - 1].r + flat or r > P[i + 1].r + flat) then
      local iA, iD = walk(P, i, -1, r, flat), walk(P, i, 1, r, flat)
      local k = iA .. ":" .. iD
      if not seen[k] then
        seen[k] = true
        local top, ip = -math.huge, i
        for j = iA, iD do if P[j].r > top then top, ip = P[j].r, j end end
        if top - math.max(P[iA].r, P[iD].r) >= SIG * top then
          local tf = FLAT * top
          local iB, iC
          for j = iA, iD do
            if P[j].r >= top - tf then iB = iB or j iC = j end
          end
          if iB > iA and iC < iD then
            list[#list + 1] = { a = P[iA].t, b = P[iB].t, c = P[iC].t, d = P[iD].t, peak = P[ip].t,
              iA = iA, iB = iB, iC = iC, iD = iD, ip = ip, P = P, mode = mode }
          end
        end
      end
    end
  end
  table.sort(list, function(x, y) return x.a < y.a end)
  cache[key] = { sig = sig, list = list }
  return list
end

-- One section (sec = "in" / "hold" / "out") between points i0 and i1: the fade shape closest to the envelope and
-- the user points needed on top of it.
local function fit(env, bp, i0, i1, sec, level, lo)
  local P, mode = bp.P, bp.mode
  local ts, len = P[i0].t, P[i1].t - P[i0].t
  local function raw(g) return reaper.ScaleToEnvelopeMode(mode, g) end
  local samples = {} -- the points inside, and the middle of each segment (the envelope there)
  for k = i0, i1 - 1 do
    if k > i0 then samples[#samples + 1] = { x = (P[k].t - ts) / len, r = P[k].r, g = P[k].g, k = k } end
    local tm = (P[k].t + P[k + 1].t) / 2
    local _, v = reaper.Envelope_Evaluate(env, tm, 48000, 1)
    samples[#samples + 1] = { x = (tm - ts) / len, r = v }
  end
  local tol = TOL * raw(level)
  local function errs(f)
    local worst = -1
    for _, s in ipairs(samples) do
      s.e = math.abs(raw(level * f(s.x)) - s.r)
      if s.e > worst then worst = s.e end
    end
    return worst
  end
  local shapes = (sec == "in" and { 1, 2, 3, 4, 5, 6, 7 }) or (sec == "out" and { Fd.NATURAL, 1, 2, 3, 4, 5, 6, 7 })
    or { 1 }
  -- user points on the envelope's points (the worst first) until the curve fits
  local function with_points(b)
    local nodes, taken = {}, {}
    local e = errs(b)
    for _ = 1, MAX_NODES do
      if e <= tol then break end
      local pick
      for _, s in ipairs(samples) do
        if s.k and not taken[s.k] and (not pick or s.e > pick.e) then pick = s end
      end
      if not pick then break end
      taken[pick.k] = true
      nodes[#nodes + 1] = { sec = sec, x = pick.x, r = Fd.node_r(pick.g, level, mode, lo) }
      table.sort(nodes, function(p1, p2) return p1.x < p2.x end)
      e = errs(Fd.curve(b, nodes, level, mode, lo))
    end
    return nodes, e
  end
  local shape, base, best
  for _, sh in ipairs(shapes) do
    local b = Fd.base(sec, sh, sh, level, mode, lo)
    local e = errs(b)
    if not best or e < best - 1e-12 then shape, base, best = sh, b, e end
  end
  local nodes, e = with_points(base)
  if e > tol and shape ~= 1 then
    -- still off between the points: straight pieces (Type 1), as REAPER draws its segments
    local n1, e1 = with_points(Fd.base(sec, 1, 1, level, mode, lo))
    if e1 < e then shape, nodes = 1, n1 end
  end
  return shape, nodes
end

-- The draft that writes bump bp again: { a, b, c, d, level_db, in_shape, out_shape, pts, span = {A, D},
-- lo_in, lo_out (gain at A and D) }. ramp = the edge length Throw Editor writes for a fade of 0 (sends.edges): a
-- rise or fall that is just that edge (straight) is read as a fade of 0, as it was made. Computed once per bump.
function M.throw(env, bp, ramp)
  ramp = ramp or 0
  if bp.fit and bp.fit_ramp == ramp then return bp.fit end
  local P = bp.P
  local level = P[bp.ip].g
  if not level or level <= 0 then return nil end
  local in_shape, pin = fit(env, bp, bp.iA, bp.iB, "in", level, P[bp.iA].g)
  local out_shape, pout = fit(env, bp, bp.iC, bp.iD, "out", level, P[bp.iD].g)
  local pts = {}
  for _, q in ipairs(pin) do pts[#pts + 1] = q end
  if bp.iC > bp.iB then
    local _, ph = fit(env, bp, bp.iB, bp.iC, "hold", level, Fd.section_lo("hold", P[bp.iA].g, P[bp.iD].g))
    for _, q in ipairs(ph) do pts[#pts + 1] = q end
  end
  for _, q in ipairs(pout) do pts[#pts + 1] = q end
  local a, d = bp.a, bp.d
  local edge = function(len, shape, n) return ramp > 0 and n == 0 and shape == 1 and math.abs(len - ramp) < 1e-6 end
  if edge(bp.b - bp.a, in_shape, #pin) then a = bp.b end
  if edge(bp.d - bp.c, out_shape, #pout) then d = bp.c end
  bp.fit_ramp = ramp
  bp.fit = { a = a, b = bp.b, c = bp.c, d = d, level_db = 20 * math.log(level, 10), in_shape = in_shape,
    out_shape = out_shape, pts = pts, span = { bp.a, bp.d }, lo_in = P[bp.iA].g, lo_out = P[bp.iD].g }
  return bp.fit
end

return M
