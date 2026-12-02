-- VocalFX: remember every applied throw, so it can be loaded back into the throw editor and edited again.
--
-- Stored in the project (SetProjExtState), one JSON list per source track + return track (by GUID, so it survives
-- reordering tracks and sends): { {a=, b=, c=, d=, level_db=, in_shape=, out_shape=, pts={...}, fp={...}}, ... }
-- a..d / level / shapes / pts are the throw editor's draft (see wave.lua, fades.lua).
-- fp ("fingerprint") = the send envelope's values at FP_N times across the throw, read right after writing it.
-- A throw only counts as "still there" while the envelope gives the same values; anything else that changed it
-- (Undo, Remove, a newer overlapping throw, editing points in REAPER) makes it stale and it is dropped.

local json = require("json")

local M = {}
local EXT = "VocalFX"
local FP_N = 24

local function key(src, dest)
  return "throws:" .. reaper.GetTrackGUID(src) .. ":" .. reaper.GetTrackGUID(dest)
end

local function load(src, dest)
  local ok, s = reaper.GetProjExtState(0, EXT, key(src, dest))
  if ok == 0 or s == "" then return {} end
  local good, data = pcall(json.decode, s)
  if not good or type(data) ~= "table" then return {} end
  return data
end

local function save(src, dest, list)
  reaper.SetProjExtState(0, EXT, key(src, dest), #list > 0 and json.encode(list) or "")
  reaper.MarkProjectDirty(0)
end

local function fingerprint(env, a, d)
  local fp = {}
  for k = 0, FP_N - 1 do
    local _, v = reaper.Envelope_Evaluate(env, a + (d - a) * k / (FP_N - 1), 48000, 1)
    fp[#fp + 1] = v
  end
  return fp
end

local function still_there(env, rec)
  if not env or type(rec.fp) ~= "table" or #rec.fp ~= FP_N then return false end
  local now = fingerprint(env, rec.a, rec.d)
  for k = 1, FP_N do
    if math.abs(now[k] - rec.fp[k]) > 1e-6 * math.max(1, math.abs(rec.fp[k])) then return false end
  end
  return true
end

-- Copy of the throw fields only (no fingerprint), safe to edit.
local function copy(t)
  local pts = {}
  for _, q in ipairs(t.pts or {}) do pts[#pts + 1] = { sec = q.sec, x = q.x, r = q.r } end
  return { a = t.a, b = t.b, c = t.c, d = t.d, level_db = t.level_db, in_shape = t.in_shape, out_shape = t.out_shape,
    pts = pts }
end
M.copy = copy

-- After writing to (or removing from) a send envelope: drop throws that are no longer there, add the new ones
-- (`throws` = list of draft-like tables; may be empty).
function M.record(src, dest, env, throws)
  if not src or not dest then return end
  local keep = {}
  for _, rec in ipairs(load(src, dest)) do
    if still_there(env, rec) then keep[#keep + 1] = rec end
  end
  for _, t in ipairs(throws or {}) do
    local rec = copy(t)
    rec.fp = fingerprint(env, t.a, t.d)
    keep[#keep + 1] = rec
  end
  save(src, dest, keep)
end

-- The applied throw on this return whose open part (start A to end C, not the tail) overlaps t0..t1 the most and
-- is still there, as an editable copy, or nil. (A tail running over the next word does not claim that word.)
function M.find(src, dest, env, t0, t1)
  if not src or not dest or not env then return nil end
  local best, best_ov
  for _, rec in ipairs(load(src, dest)) do
    local ov = math.min(rec.c, t1) - math.max(rec.a, t0)
    if ov > 0 and (not best_ov or ov > best_ov) and still_there(env, rec) then best, best_ov = rec, ov end
  end
  return best and copy(best) or nil
end

return M
