-- Throw Editor: the throws on a send, read from its envelope lane, and which words each one was made for.
--
-- The lane is the only copy of a throw (readback.lua reads it every time the lane changes): its points can be moved
-- in REAPER or in the throw editor, and the editor always shows what the lane has now. What the lane cannot hold is
-- kept here, as "links" in the project (SetProjExtState), one JSON list per source track + return track (by GUID):
--   { {a=, c=, d=, sel={t0, t1}, notes={...}, in_shape=, out_shape=}, ... }   oldest first
-- a..c = the throw's open part (fade-in + hold) when Throw Editor last wrote it, sel = the words / time selection it
-- was made for, notes = the note value chosen per length (see ui.lua), in_shape / out_shape = the fade shapes it
-- was made with (only a hint for reading the lane: several shapes can fit a few points; the lane decides). A bump in the lane takes the link whose open
-- part overlaps its own the most (newest first), so a throw moved or reshaped in REAPER keeps its words.
-- Links saved by earlier versions (records with more fields) are read the same way.
--
-- A bump with no link is a throw too (one drawn in REAPER can be edited here), except a long one (hold longer than
-- RIDE seconds): that is a ride of the send's baseline, not a throw on a word.

local json = require("json")
local Rb = require("readback")

local M = {}
local EXT = "VocalFX" -- storage name in projects (kept from the script's first name, so saved data loads)
local MAX = 200       -- links kept per source + return
local RIDE = 4        -- seconds

local function key(src, dest)
  return "throws:" .. reaper.GetTrackGUID(src) .. ":" .. reaper.GetTrackGUID(dest)
end

local function load_raw(src, dest)
  local ok, s = reaper.GetProjExtState(0, EXT, key(src, dest))
  if ok == 0 then return "" end
  return s
end

local function decode(s)
  if s == "" then return {} end
  local good, data = pcall(json.decode, s)
  if not good or type(data) ~= "table" then return {} end
  local out = {}
  for _, l in ipairs(data) do
    if type(l) == "table" and type(l.a) == "number" and type(l.c) == "number" then out[#out + 1] = l end
  end
  return out
end

local function save(src, dest, list)
  reaper.SetProjExtState(0, EXT, key(src, dest), #list > 0 and json.encode(list) or "")
  reaper.MarkProjectDirty(0)
end

local function sel_key(sel) return string.format("%.6f-%.6f", sel[1], sel[2]) end

-- Copy of a throw's fields, safe to edit.
local function copy(t)
  local pts = {}
  for _, q in ipairs(t.pts or {}) do pts[#pts + 1] = { sec = q.sec, x = q.x, r = q.r } end
  local notes
  if type(t.notes) == "table" then
    notes = {}
    for k, v in pairs(t.notes) do notes[k] = v end
  end
  return { a = t.a, b = t.b, c = t.c, d = t.d, level_db = t.level_db, in_shape = t.in_shape, out_shape = t.out_shape,
    pts = pts, sel = t.sel and { t.sel[1], t.sel[2] } or nil, notes = notes,
    span = t.span and { t.span[1], t.span[2] } or nil, lo_in = t.lo_in, lo_out = t.lo_out, linked = t.linked,
    moved = t.moved }
end
M.copy = copy

-- Same throw shape (handles, level, shapes, user points), with a tolerance small enough to be invisible: a throw
-- read back from the lane after Throw Editor wrote it counts as the same.
function M.same(r, t)
  if not r or not t then return false end
  local function near(x, y, tol) return math.abs((x or 0) - (y or 0)) <= tol end
  if not (near(r.a, t.a, 1e-5) and near(r.b, t.b, 1e-5) and near(r.c, t.c, 1e-5) and near(r.d, t.d, 1e-5)
    and near(r.level_db, t.level_db, 0.01)) or r.in_shape ~= t.in_shape or r.out_shape ~= t.out_shape
    or #(r.pts or {}) ~= #(t.pts or {}) then return false end
  for i, q in ipairs(r.pts or {}) do
    local p = t.pts[i]
    if q.sec ~= p.sec or not near(q.x, p.x, 1e-3) or not near(q.r, p.r, 1e-3) then return false end
  end
  return true
end

local function same_sel(x, y)
  return x and y and math.abs(x[1] - y[1]) < 1e-6 and math.abs(x[2] - y[2]) < 1e-6
end

local cache = {} -- key(src, dest) -> { k =, list = }

-- Every throw in the lane now, in time order, with its words (sel) and note values when it has a link.
-- ramp = Throw Editor's edge length (a fade of 0), see readback.throw.
local function all(src, dest, env, ramp)
  if not src or not dest or not env then return {} end
  local raw = load_raw(src, dest)
  local ck = key(src, dest)
  local k = Rb.signature(env) .. "|" .. tostring(ramp) .. "|" .. raw
  local c = cache[ck]
  if c and c.k == k then return c.list end
  local links = decode(raw)
  local used, sels = {}, {}
  local out = {}
  for _, b in ipairs(Rb.bumps(env)) do
    local best, best_ov
    for i = #links, 1, -1 do
      local l = links[i]
      if not used[i] and not (type(l.sel) == "table" and sels[sel_key(l.sel)]) then
        local ov = math.min(l.c, b.c) - math.max(l.a, b.a)
        if ov > 0 and (not best_ov or ov > best_ov) then best, best_ov = i, ov end
      end
    end
    local hint = best and { in_shape = tonumber(links[best].in_shape), out_shape = tonumber(links[best].out_shape) } or nil
    local t = Rb.throw(env, b, ramp, hint)
    if t then
      t = copy(t)
      if best then
        local l = links[best]
        used[best] = true
        t.linked = true
        if type(l.sel) == "table" then
          t.sel = { l.sel[1], l.sel[2] }
          sels[sel_key(l.sel)] = true
        end
        if type(l.notes) == "table" then
          t.notes = {}
          for nk, v in pairs(l.notes) do t.notes[nk] = v end
        end
        out[#out + 1] = t
      elseif b.c - b.b <= RIDE then
        out[#out + 1] = t
      end
    end
  end
  cache[ck] = { k = k, list = out }
  return out
end

-- The throw for target t0..t1, as an editable copy, or nil: the one made for exactly this target first, else the
-- one whose open part (A to C, not the tail) overlaps it most. (A tail running over the next word does not claim
-- that word.) t.span = {first, last point} of the throw in the lane now; t.lo_in / t.lo_out = the lane's level
-- there (gain).
function M.find(src, dest, env, t0, t1, ramp)
  local best, best_score
  for _, t in ipairs(all(src, dest, env, ramp)) do
    local score
    if same_sel(t.sel, { t0, t1 }) then score = math.huge
    else
      local ov = math.min(t.c, t1) - math.max(t.a, t0)
      if ov > 0 then score = ov end
    end
    if score and (not best_score or score > best_score) then best, best_score = t, score end
  end
  return best and copy(best) or nil
end

-- The throws whose span overlaps v0..v1, as editable copies, in time order.
function M.list(src, dest, env, v0, v1, ramp)
  local out = {}
  for _, t in ipairs(all(src, dest, env, ramp)) do
    if t.span[2] >= v0 and t.span[1] <= v1 then out[#out + 1] = copy(t) end
  end
  return out
end

-- After Throw Editor wrote throw t (a draft: a, c, d, sel, notes): t is linked to its words. Links of the same
-- words, or whose open part overlaps t's, are replaced. A deleted throw keeps its link (a link with no bump in the
-- lane does nothing), so Cmd+Z brings it back with its words. remove = true: only take those links away.
function M.link(src, dest, t, remove)
  if not src or not dest or not t then return end
  local out = {}
  for _, l in ipairs(decode(load_raw(src, dest))) do
    local overlaps = math.min(l.c, t.c) - math.max(l.a, t.a) > 0
    if not (same_sel(l.sel, t.sel) or overlaps) then out[#out + 1] = l end
  end
  if not remove then
    local notes
    if type(t.notes) == "table" then
      notes = {}
      for k, v in pairs(t.notes) do notes[k] = v end
    end
    out[#out + 1] = { a = t.a, c = t.c, d = t.d, sel = t.sel and { t.sel[1], t.sel[2] } or nil, notes = notes,
      in_shape = t.in_shape, out_shape = t.out_shape }
  end
  while #out > MAX do table.remove(out, 1) end
  save(src, dest, out)
end

-- The throws Throw Editor made on this source + return that are in the lane now (linked ones), as editable copies:
-- what "Undo all" clears.
function M.made(src, dest, env, ramp)
  local out = {}
  for _, t in ipairs(all(src, dest, env, ramp)) do
    if t.linked then out[#out + 1] = copy(t) end
  end
  return out
end

return M
