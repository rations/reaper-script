-- Throw Editor: REAPER's 7 item fade shapes, for throw fade-ins and tails.
--
-- Measured on REAPER 7.61 (tests/measure_fades.lua, tests/measure_fade_actions.lua): a constant-level item was given
-- each shape via REAPER's own actions "Item: Set fade-in/out shape to type 1..7" (41514-41519, 41836 /
-- 41521-41526, 41837), which set (C_FADE*SHAPE, D_FADE*DIR):
--   type:      1      2      3       4       5       6      7
--   fade-in:  (0,0)  (1,0)  (2,+1)  (3,-1)  (4,+1)  (5,0)  (6,0)
--   fade-out: (0,0)  (1,0)  (2,-1)  (3,+1)  (4,-1)  (5,0)  (6,0)
-- and the item's audio was read back. Each measured gain curve equals the formula below to within 0.0001 at all
-- 101 measured points, and every fade-out is the mirror image of the same type's fade-in.
-- These are amplitude (gain) curves, as REAPER applies them to item audio. For throws they shape the envelope's
-- own value instead (see M.base), so the envelope lane shows the pictured curve.

local M = {}

-- Rising curve g(x), x = 0..1 across the fade-in, gain fraction 0..1. Fade-out of the same type = g(1 - x).
local G = {
  function(x) return x end,                          -- 1
  function(x) return 1 - (1 - x) ^ 2 end,            -- 2
  function(x) return x * x end,                      -- 3
  function(x) return 1 - (1 - x) ^ 4 end,            -- 4
  function(x) return x ^ 4 end,                      -- 5
  function(x) return x * x * (3 - 2 * x) end,        -- 6
  function(x)                                        -- 7
    if x < 0.5 then return 8 * x ^ 4 end
    return 1 - 8 * (1 - x) ^ 4
  end,
}

-- Shape 0 is Throw Editor's own "natural" tail (fade-out only): falls evenly in dB, -40 dB over 4 linear segments, then
-- closes. It is what the tail did before the REAPER shapes were added, and stays the default tail.
M.NATURAL = 0
M.TAIL_DB, M.TAIL_STEPS = 40, 4

M.IN_NAMES = {
  "Type 1: linear",
  "Type 2: rises quickly, eases into full",
  "Type 3: starts slowly, rises late",
  "Type 4: rises very quickly",
  "Type 5: starts very slowly, rises at the end",
  "Type 6: S-curve",
  "Type 7: steep S-curve",
}
M.OUT_NAMES = {
  [0] = "Natural: falls evenly in dB (Throw Editor)",
  "Type 1: linear",
  "Type 2: holds, then drops faster",
  "Type 3: drops fast, then eases out",
  "Type 4: holds long, drops steeply at the end",
  "Type 5: drops very fast, long quiet tail",
  "Type 6: S-curve",
  "Type 7: steep S-curve",
}

local function clamp01(x) return (x < 0 and 0) or (x > 1 and 1) or x end

-- Gain fraction (0..1) of a fade-in of `shape` (1..7) at x (0..1).
function M.fade_in(shape, x)
  local g = G[shape] or G[1]
  return g(clamp01(x))
end

-- The natural tail's gain fraction at x for drawing icons: linear (in gain) between its points.
local function natural(x)
  local s = clamp01(x) * M.TAIL_STEPS
  local k = math.floor(s)
  local function at(i) if i >= M.TAIL_STEPS then return 0 end return 10 ^ (-(M.TAIL_DB * i / M.TAIL_STEPS) / 20) end
  return at(k) + (at(k + 1) - at(k)) * (s - k)
end

-- Gain fraction (1..0) of a fade-out of `shape` (0 = natural, 1..7) at x (0..1).
function M.fade_out(shape, x)
  if shape == M.NATURAL then return natural(x) end
  local g = G[shape] or G[1]
  return g(1 - clamp01(x))
end

-- REAPER joins envelope points with straight lines in the envelope's own scale (send volume: fader scaling,
-- `mode` from GetEnvelopeScalingMode). Gain at fraction u between two points of gain g0, g1:
local function lerp_gain(mode, g0, g1, u)
  local r0, r1 = reaper.ScaleToEnvelopeMode(mode, g0), reaper.ScaleToEnvelopeMode(mode, g1)
  return reaper.ScaleFromEnvelopeMode(mode, r0 + (r1 - r0) * u)
end

-- Gain of the natural tail's point k (0..TAIL_STEPS) for a throw at `level` over a baseline `lo` (gain, default 0):
-- what is above the baseline falls evenly in dB (-TAIL_DB over the tail), then the tail ends on the baseline.
function M.natural_point(level, k, lo)
  lo = lo or 0
  if k >= M.TAIL_STEPS then return lo end
  return lo + (level - lo) * 10 ^ (-(M.TAIL_DB * k / M.TAIL_STEPS) / 20)
end

-- What the natural tail actually plays (its 4 straight segments in the envelope's scale), level = throw gain,
-- lo = the level it falls back to (the envelope's level after the throw; default 0 = closed).
function M.natural_gain(level, x, mode, lo)
  local s = clamp01(x) * M.TAIL_STEPS
  local k = math.floor(s)
  if k >= M.TAIL_STEPS then return lo or 0 end
  return lerp_gain(mode or 0, M.natural_point(level, k, lo), M.natural_point(level, k + 1, lo), s - k)
end

-- Points to write for a shaped fade so that REAPER's straight lines stay within TOL_DB of the curve.
-- f(x) = gain fraction at x (0..1), level = throw gain, len = fade length in seconds (limits the smallest step).
-- Returns the inner points { {x, gain}, ... } in order (the caller writes the x = 0 and x = 1 points).
-- lo = the baseline the section starts from / returns to (gain, optional; see M.base).
-- Below -60 dB under the throw level (QUIET) the check is on level instead of dB.
-- The lane (the envelope's own value, as REAPER draws it) also stays within TOL_LANE of the throw level's height,
-- so the envelope lane shows the shape picture's curve.
M.TOL_DB, M.QUIET, M.MIN_STEP, M.TOL_LANE = 0.1, 0.001, 0.0002, 0.004
function M.inner_points(f, level, mode, len, lo)
  local pts = {}
  local function db(g) return 20 * math.log(math.max(g, 1e-12), 10) end
  -- height the lane tolerance is measured against: the throw level, or the baseline `lo` if that is higher
  local rtop = math.max(reaper.ScaleToEnvelopeMode(mode, level), reaper.ScaleToEnvelopeMode(mode, lo or 0))
  local function ok(x0, x1)
    local g0, g1 = level * f(x0), level * f(x1)
    local r0, r1 = reaper.ScaleToEnvelopeMode(mode, g0), reaper.ScaleToEnvelopeMode(mode, g1)
    for j = 1, 3 do
      local x = x0 + (x1 - x0) * j / 4
      local want = level * f(x)
      if rtop > 0 and math.abs(r0 + (r1 - r0) * j / 4 - reaper.ScaleToEnvelopeMode(mode, want)) > M.TOL_LANE * rtop then
        return false
      end
      local got = lerp_gain(mode, g0, g1, j / 4)
      if want < level * M.QUIET then
        if math.abs(got - want) > level * M.QUIET then return false end
      elseif math.abs(db(got) - db(want)) > M.TOL_DB then
        return false
      end
    end
    return true
  end
  local function seg(x0, x1, depth)
    if depth >= 14 or (x1 - x0) * len < M.MIN_STEP or ok(x0, x1) then return end
    local xm = (x0 + x1) / 2
    seg(x0, xm, depth + 1)
    pts[#pts + 1] = { xm, level * f(xm) }
    seg(xm, x1, depth + 1)
  end
  -- start from a few even pieces so no bend in the curve is skipped
  local N = 4
  for i = 0, N - 1 do
    seg(i / N, (i + 1) / N, 0)
    if i < N - 1 then pts[#pts + 1] = { (i + 1) / N, level * f((i + 1) / N) } end
  end
  return pts
end

-- A throw has three sections: "in" (fade-in, A->B), "hold" (B->C, flat at the level) and "out" (tail, C->D).
-- Base curve of a section, as a gain fraction of the throw level at x (0..1 across the section).
-- level/mode are needed for the natural tail, whose real curve depends on the envelope's scaling.
-- lo = the envelope's level (gain) the section starts from ("in") or returns to ("out"): the send's baseline
-- around the throw. Default 0 (closed); with 0 every curve is exactly what it was before baselines.
-- The 7 shapes are applied to the envelope's own value (its scale, as REAPER's envelope lane and the throw editor
-- draw it: fader scaling for send volume), not to gain: the envelope then has the shape shown in the shape
-- pictures (Type 1 is a straight line in the lane), stretched from the baseline to the throw level. The natural
-- tail is defined in dB (natural_point) and stays as it is.
local function in_env_scale(g, level, mode, lo)
  local rtop = reaper.ScaleToEnvelopeMode(mode or 1, level or 1)
  if not level or level <= 0 or rtop <= 0 then return g end
  local rlo = (lo and lo > 0) and reaper.ScaleToEnvelopeMode(mode or 1, lo) or 0
  if rlo == 0 then return function(x) return reaper.ScaleFromEnvelopeMode(mode or 1, g(x) * rtop) / level end end
  return function(x) return reaper.ScaleFromEnvelopeMode(mode or 1, rlo + g(x) * (rtop - rlo)) / level end
end

function M.base(sec, in_shape, out_shape, level, mode, lo)
  if sec == "in" then return in_env_scale(function(x) return M.fade_in(in_shape, x) end, level, mode, lo) end
  if sec == "out" then
    if out_shape == M.NATURAL then return function(x) return M.natural_gain(level, x, mode, lo) / level end end
    return in_env_scale(function(x) return M.fade_out(out_shape, x) end, level, mode, lo)
  end
  return function() return 1 end
end

-- A user point's height r: where it sits between the section's baseline (lo, gain) and the throw level, in the
-- lane's own scale (0 = on the baseline, 1 = at the level), as the shapes are stretched (in_env_scale). So a point
-- keeps its place between the baseline and the top when the level changes, and never ends up below the baseline.
local function node_span(level, mode, lo)
  local rtop = reaper.ScaleToEnvelopeMode(mode, level)
  local rlo = reaper.ScaleToEnvelopeMode(mode, lo or 0)
  if math.abs(rtop - rlo) < 1e-9 then rlo = 0 end
  return rlo, rtop
end
-- gain of a point of height r
function M.node_gain(r, level, mode, lo)
  local rlo, rtop = node_span(level, mode, lo)
  return reaper.ScaleFromEnvelopeMode(mode, rlo + r * (rtop - rlo))
end
-- height r of a point at gain g
function M.node_r(g, level, mode, lo)
  local rlo, rtop = node_span(level, mode, lo)
  if math.abs(rtop - rlo) < 1e-12 then return 0 end
  return (reaper.ScaleToEnvelopeMode(mode, g) - rlo) / (rtop - rlo)
end
-- the baseline a section's points are measured from: "in" starts from lo_in, "out" returns to lo_out, the hold sits
-- above the lower of the two
function M.section_lo(sec, lo_in, lo_out)
  if sec == "in" then return lo_in or 0 elseif sec == "out" then return lo_out or 0 end
  return math.min(lo_in or 0, lo_out or 0)
end

-- The user's points in one section, sorted by x. pts = { {sec=, x=0..1, r=height (see node_gain)}, ... }
function M.nodes(pts, sec)
  local out = {}
  for _, q in ipairs(pts or {}) do if q.sec == sec then out[#out + 1] = q end end
  table.sort(out, function(p1, p2) return p1.x < p2.x end)
  return out
end

-- Curve of a section through the user's points. Between two neighbouring points the base curve's own piece is
-- stretched to meet them, so a point added on the line changes nothing, and moving it bends the curve around it
-- while keeping the chosen shape (all base curves are monotonic; a flat piece falls back to a straight line).
-- The stretch is done in the envelope's own scale, as the shapes are (see base): a piece of a straight shape
-- (Type 1, the hold) between two points is a straight line in REAPER's envelope lane, like a segment between two
-- points there. level = throw gain, mode = envelope scaling, lo = the section's baseline (section_lo).
function M.curve(base, nodes, level, mode, lo)
  if not nodes or #nodes == 0 then return base end
  local xs, rs = { 0 }, { base(0) }
  for _, q in ipairs(nodes) do xs[#xs + 1] = q.x rs[#rs + 1] = M.node_gain(q.r, level, mode, lo) / level end
  xs[#xs + 1] = 1 rs[#rs + 1] = base(1)
  local lane = level and level > 0 and mode
  local function to(r) if lane then return reaper.ScaleToEnvelopeMode(mode, r * level) end return r end
  local function from(v) if lane then return reaper.ScaleFromEnvelopeMode(mode, v) / level end return v end
  return function(x)
    local i = 1
    while i < #xs - 1 and x > xs[i + 1] do i = i + 1 end
    local x0, x1, r0, r1 = xs[i], xs[i + 1], to(rs[i]), to(rs[i + 1])
    if x1 <= x0 then return from(r1) end
    local b0, b1 = to(base(x0)), to(base(x1))
    local u
    if math.abs(b1 - b0) > 1e-4 * math.max(math.abs(b0), math.abs(b1), 1e-9) then u = (to(base(x)) - b0) / (b1 - b0)
    else u = (x - x0) / (x1 - x0) end
    return from(r0 + (r1 - r0) * u)
  end
end

-- Draw a small picture of a shape (like REAPER's fade menu) into rect x0,y0 - x1,y1. rising = fade-in.
function M.draw_icon(ImGui, dl, x0, y0, x1, y1, shape, rising, col_bg, col_fill, col_line)
  ImGui.DrawList_AddRectFilled(dl, x0, y0, x1, y1, col_bg)
  local w, h = x1 - x0, y1 - y0
  local px, py
  for i = 0, math.floor(w) do
    local x = i / math.floor(w)
    local g = rising and M.fade_in(shape, x) or M.fade_out(shape, x)
    local yy = y1 - g * (h - 2) - 1
    ImGui.DrawList_AddLine(dl, x0 + i, yy, x0 + i, y1, col_fill, 1)
    if px then ImGui.DrawList_AddLine(dl, px, py, x0 + i, yy, col_line, 1.5) end
    px, py = x0 + i, yy
  end
end

return M
