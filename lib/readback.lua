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

-- Least squares for y = a*u + b*v over rows { {u, v, y}, ... }: a, b (nil if the rows do not tell them apart).
local function solve2(rows)
  local suu, suv, svv, suy, svy = 0, 0, 0, 0, 0
  for _, q in ipairs(rows) do
    suu, suv, svv = suu + q[1] * q[1], suv + q[1] * q[2], svv + q[2] * q[2]
    suy, svy = suy + q[1] * q[3], svy + q[2] * q[3]
  end
  local det = suu * svv - suv * suv
  if det <= 1e-9 * suu * svv or det <= 0 then return nil end
  return (suy * svv - svy * suv) / det, (svy * suu - suy * suv) / det
end

-- One section (sec = "in" / "hold" / "out") between points i0 and i1: the fade shape closest to the envelope and
-- the user points needed on top of it, and `moved` (see free_fit).
local function fit(env, bp, i0, i1, sec, level, lo, hint)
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
  -- The section's ends may have been moved in REAPER while its own points were not: dragging the throw's top (hold)
  -- or the baseline next to it moves just the two points of that segment, so the fade's points still follow one
  -- shape, but between end levels that are no longer there. free_err(sh) = how far the fade's inner points (at
  -- least 3) are from shape sh with both end levels left free (nil if it cannot tell); then that shape is the
  -- section's shape between the levels its ends have now, with no user points, and `moved` = the lane is to be
  -- redrawn so (ui.lua does it).
  local inner, n_pts = {}, 0
  if i1 - i0 >= 2 then
    local x_first, x_last = (P[i0 + 1].t - ts) / len, (P[i1 - 1].t - ts) / len
    for _, sm in ipairs(samples) do
      if sm.k then inner[#inner + 1] = sm n_pts = n_pts + 1
      elseif sm.x > x_first and sm.x < x_last then inner[#inner + 1] = sm end
    end
  end
  local function free_err(sh)
    if sec == "hold" or n_pts < 3 then return nil end
    local predict -- x -> envelope value, with the end levels fitted to the inner points
    if sh == Fd.NATURAL then
      -- the natural tail's points sit at k / TAIL_STEPS: gain = lo + (top - lo) * q_k
      local rows = {}
      for _, sm in ipairs(inner) do
        if sm.k then
          local kf = sm.x * Fd.TAIL_STEPS
          local k = math.floor(kf + 0.5)
          if math.abs(kf - k) > 0.02 or k < 1 or k >= Fd.TAIL_STEPS then return nil end
          local q = Fd.natural_point(1, k, 0)
          rows[#rows + 1] = { 1 - q, q, sm.g }
        end
      end
      local glo, gtop = solve2(rows)
      if not (glo and gtop and gtop > 0 and glo >= 0) then return nil end
      predict = function(x) return raw(Fd.natural_gain(gtop, x, mode, glo)) end
    else
      local function g(x) if sec == "in" then return Fd.fade_in(sh, x) end return Fd.fade_out(sh, x) end
      local rows = {}
      for _, sm in ipairs(inner) do
        if sm.k then local gx = g(sm.x) rows[#rows + 1] = { 1 - gx, gx, sm.r } end
      end
      local rlo, rtop = solve2(rows)
      if not (rlo and rtop) then return nil end
      predict = function(x) local gx = g(x) return rlo * (1 - gx) + rtop * gx end
    end
    local fe = 0
    for _, sm in ipairs(inner) do fe = math.max(fe, math.abs(predict(sm.x) - sm.r)) end
    return fe
  end
  local function valid(sh) for _, x in ipairs(shapes) do if x == sh then return true end end return false end
  -- the shape the throw was made with (hint, from its link) first: several shapes can fit a few points equally well
  if hint and valid(hint) then
    if errs(Fd.base(sec, hint, hint, level, mode, lo)) <= tol then return hint, {}, false end
    local fe = free_err(hint)
    if fe and fe <= tol then return hint, {}, true end
  end
  local shape, base, best
  for _, sh in ipairs(shapes) do
    local b = Fd.base(sec, sh, sh, level, mode, lo)
    local e = errs(b)
    if not best or e < best - 1e-12 then shape, base, best = sh, b, e end
  end
  if best <= tol then return shape, {}, false end
  local free_shape, free_e
  for _, sh in ipairs(shapes) do
    local fe = free_err(sh)
    if fe and fe <= tol and (not free_e or fe < free_e) then free_shape, free_e = sh, fe end
  end
  if free_shape then return free_shape, {}, true end
  local nodes, e = with_points(base)
  if e > tol and shape ~= 1 then
    -- still off between the points: straight pieces (Type 1), as REAPER draws its segments
    local n1, e1 = with_points(Fd.base(sec, 1, 1, level, mode, lo))
    if e1 < e then shape, nodes = 1, n1 end
  end
  return shape, nodes, false
end

-- The draft that writes bump bp again: { a, b, c, d, level_db, in_shape, out_shape, pts, span = {A, D},
-- lo_in, lo_out (gain at A and D), moved (true: a fade's ends were moved in REAPER, see fit; the draft has the
-- fade's shape between its new levels, which the lane does not have yet) }. ramp = the edge length Throw Editor writes for a fade of 0 (sends.edges): a
-- rise or fall that is just that edge (straight) is read as a fade of 0, as it was made. hint (optional) =
-- {in_shape, out_shape} the throw was made with: preferred wherever they fit the lane. Computed once per bump.
function M.throw(env, bp, ramp, hint)
  ramp = ramp or 0
  local fk = tostring(ramp) .. "|" .. tostring(hint and hint.in_shape) .. "|" .. tostring(hint and hint.out_shape)
  if bp.fit and bp.fit_key == fk then return bp.fit end
  local P = bp.P
  local level = P[bp.ip].g
  if not level or level <= 0 then return nil end
  local in_shape, pin, moved_in = fit(env, bp, bp.iA, bp.iB, "in", level, P[bp.iA].g, hint and hint.in_shape)
  local out_shape, pout, moved_out = fit(env, bp, bp.iC, bp.iD, "out", level, P[bp.iD].g, hint and hint.out_shape)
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
  bp.fit_key = fk
  bp.fit = { a = a, b = bp.b, c = bp.c, d = d, level_db = 20 * math.log(level, 10), in_shape = in_shape,
    out_shape = out_shape, pts = pts, span = { bp.a, bp.d }, lo_in = P[bp.iA].g, lo_out = P[bp.iD].g,
    moved = moved_in or moved_out or nil }
  return bp.fit
end

return M
