-- Throw Editor: remember every throw written to a send envelope, so it can be loaded back into the throw editor.
--
-- Stored in the project (SetProjExtState), one JSON list per source track + return track (by GUID, so it survives
-- reordering tracks and sends), oldest first:
--   { {a=, b=, c=, d=, level_db=, in_shape=, out_shape=, pts={...}, sel={t0, t1}, notes={...}, fp={...}}, ... }
-- a..d / level / shapes / pts are the throw editor's draft (see wave.lua, fades.lua); sel = the words / time
-- selection the throw was made for; notes = note value chosen per length ("1/8"..., see ui.lua). fp ("fingerprint") = the send envelope's values at FP_N times across the
-- throw, read right after writing it.
-- A throw counts as "in the envelope" while the envelope still gives those values. Older versions are kept (up to
-- MAX per return), so after Undo/Redo the version that is back in the envelope is found again.
-- Values are compared as gain with a tolerance: restoring an envelope from its state chunk (live preview) rounds
-- times and gains to 8 decimals (seen on REAPER 7.61), which must not count as a change.

local json = require("json")

local M = {}
local EXT = "VocalFX" -- storage name in projects (kept from the script's first name, so saved data loads)
local FP_N = 24
local MAX = 80          -- records kept per source + return
local TOL = 1e-4        -- gain tolerance: 1e-4 absolute (-80 dB) + 1e-4 relative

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

local function in_envelope(env, rec)
  if not env or type(rec.fp) ~= "table" or #rec.fp ~= FP_N then return false end
  local mode = reaper.GetEnvelopeScalingMode(env)
  local now = fingerprint(env, rec.a, rec.d)
  for k = 1, FP_N do
    local g0 = reaper.ScaleFromEnvelopeMode(mode, rec.fp[k])
    local g1 = reaper.ScaleFromEnvelopeMode(mode, now[k])
    if math.abs(g1 - g0) > TOL + TOL * math.abs(g0) then return false end
  end
  return true
end

-- Copy of the throw fields only (no fingerprint), safe to edit.
local function copy(t)
  local pts = {}
  for _, q in ipairs(t.pts or {}) do pts[#pts + 1] = { sec = q.sec, x = q.x, r = q.r } end
  local notes
  if type(t.notes) == "table" then
    notes = {}
    for k, v in pairs(t.notes) do notes[k] = v end
  end
  return { a = t.a, b = t.b, c = t.c, d = t.d, level_db = t.level_db, in_shape = t.in_shape, out_shape = t.out_shape,
    pts = pts, sel = t.sel and { t.sel[1], t.sel[2] } or nil, notes = notes }
end
M.copy = copy

local function same_throw(r, t)
  if math.abs(r.a - t.a) > 1e-9 or math.abs(r.b - t.b) > 1e-9 or math.abs(r.c - t.c) > 1e-9
    or math.abs(r.d - t.d) > 1e-9 or math.abs(r.level_db - t.level_db) > 1e-9
    or r.in_shape ~= t.in_shape or r.out_shape ~= t.out_shape or #(r.pts or {}) ~= #(t.pts or {}) then return false end
  for i, q in ipairs(r.pts or {}) do
    local p = t.pts[i]
    if q.sec ~= p.sec or math.abs(q.x - p.x) > 1e-9 or math.abs(q.r - p.r) > 1e-9 then return false end
  end
  return true
end

M.same = same_throw

-- After writing to a send envelope: add the new throws (`throws` = draft-like tables, each may carry sel).
-- An identical earlier record is replaced; beyond MAX, the oldest records no longer in the envelope go first.
function M.record(src, dest, env, throws)
  if not src or not dest or not env then return end
  local list = load(src, dest)
  for _, t in ipairs(throws or {}) do
    for i = #list, 1, -1 do if same_throw(list[i], t) then table.remove(list, i) end end
    local rec = copy(t)
    rec.fp = fingerprint(env, t.a, t.d)
    list[#list + 1] = rec
  end
  local i = 1
  while #list > MAX and i <= #list do
    if not in_envelope(env, list[i]) then table.remove(list, i) else i = i + 1 end
  end
  while #list > MAX do table.remove(list, 1) end
  save(src, dest, list)
end

-- The throw for target t0..t1 that is in the envelope now, as an editable copy, or nil:
-- one made for exactly this target first, else the one whose open part (A to C, not the tail) overlaps it most.
-- Newer records win ties. (A tail running over the next word does not claim that word.)
function M.find(src, dest, env, t0, t1)
  if not src or not dest or not env then return nil end
  local best, best_score
  for _, rec in ipairs(load(src, dest)) do
    local score
    if rec.sel and math.abs(rec.sel[1] - t0) < 1e-6 and math.abs(rec.sel[2] - t1) < 1e-6 then
      score = math.huge
    else
      local ov = math.min(rec.c, t1) - math.max(rec.a, t0)
      if ov > 0 then score = ov end
    end
    if score and (not best_score or score >= best_score) and in_envelope(env, rec) then best, best_score = rec, score end
  end
  return best and copy(best) or nil
end

-- The throws in the envelope now whose A..D overlaps v0..v1 (newest first, one per word / time selection), as
-- editable copies: the throws that can be clicked in the throw editor's waveform.
function M.list(src, dest, env, v0, v1)
  if not src or not dest or not env then return {} end
  local out, seen = {}, {}
  local list = load(src, dest)
  for i = #list, 1, -1 do
    local r = list[i]
    if r.d >= v0 and r.a <= v1 then
      local k = r.sel and string.format("%.6f-%.6f", r.sel[1], r.sel[2]) or ("#" .. i)
      if not seen[k] and in_envelope(env, r) then
        seen[k] = true
        out[#out + 1] = copy(r)
      end
    end
  end
  return out
end

-- Every span A..D that Throw Editor has written on this source + return (all recorded versions, merged where they touch
-- or overlap), in time order: what "Undo all" clears. Includes versions no longer in the envelope as they were
-- written (e.g. one whose tail a later throw wrote over), so nothing Throw Editor wrote is left behind.
function M.spans(src, dest)
  if not src or not dest then return {} end
  local all = {}
  for _, r in ipairs(load(src, dest)) do
    if type(r.a) == "number" and type(r.d) == "number" and r.d >= r.a then all[#all + 1] = { r.a, r.d } end
  end
  table.sort(all, function(x, y) return x[1] < y[1] end)
  local out = {}
  for _, sp in ipairs(all) do
    local last = out[#out]
    if last and sp[1] <= last[2] then last[2] = math.max(last[2], sp[2])
    else out[#out + 1] = { sp[1], sp[2] } end
  end
  return out
end

return M
