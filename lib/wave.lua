-- VocalFX: waveform editor. Shows the source track's audio around the target, word boundaries, the send
-- envelope that is already on the chosen return, and a draft throw with handles:
--
--   level  ────────●━━━━━━━━━━━━━━━━━━━●╲
--                 ╱ B (fully open)     C ╲  (fade-in and tail shapes: fades.lua)
--   0  ──────────● A (start)              ●D (end)
--
-- Drag A/B/C/D to shape the throw, drag the top line up/down for the level, or drag on an empty part of the
-- waveform to draw a new throw from where you press to where you release.
-- The ruler strip on top (and the white cursor line itself) moves REAPER's edit cursor; green = play position.
-- Verified: a TRACK audio accessor works in PROJECT time (start = first item position) and reads pre-FX audio.

local Fd = require("fades")

local M = {}

-- Vertical scale for the envelope: the same as REAPER's envelope lane. Height is REAPER's own envelope value
-- (ScaleToEnvelopeMode with the send envelope's scaling mode: fader scaling for send volume), from -inf at the
-- bottom to the volume envelope range's top (p.top_db) at the top. Measured on REAPER 7.61 (fader scaling):
-- -inf = 0, -60 dB = 79.5, -24 dB = 313.3, -6 dB = 592.8, 0 dB = 716.2, +6 dB = 852.3, +12 dB = 1000.
-- Level handle range: down to the bottom of the lane. The bottom is kept at -150 dB (shown as -inf) rather than
-- true silence, so the user's points (stored relative to the level) keep their shape when it is raised again.
local DB_MIN, DB_MAX = -150, 6
M.DB_MIN = DB_MIN
function M.fmt_db(db) return db <= DB_MIN + 0.01 and "-inf" or string.format("%.1f", db) end
local GRID_DB = { 12, 6, 0, -6, -12, -18, -24, -36, -48, -60, -90 }

local peaks = { key = nil, mins = {}, maxs = {} }

-- min/max per pixel column of the track's audio between t0 and t1 (mono mix, 8 kHz is plenty for drawing)
local function compute_peaks(track, t0, t1, cols)
  local key = tostring(track) .. ":" .. t0 .. ":" .. t1 .. ":" .. cols
  if peaks.key == key then return peaks end
  local rate = 8000
  local total = math.max(1, math.floor((t1 - t0) * rate))
  local mins, maxs = {}, {}
  for c = 1, cols do mins[c], maxs[c] = 0, 0 end
  local acc = reaper.CreateTrackAudioAccessor(track)
  local block = 4096
  local buf = reaper.new_array(block * 2)
  local pos = 0
  while pos < total do
    local n = math.min(block, total - pos)
    buf.clear()
    local r = reaper.GetAudioAccessorSamples(acc, rate, 2, t0 + pos / rate, n, buf)
    if r > 0 then
      local s = buf.table(1, n * 2)
      for i = 1, n do
        local v = (s[2 * i - 1] + s[2 * i]) * 0.5
        local c = math.floor((pos + i - 1) / total * cols) + 1
        if v < mins[c] then mins[c] = v end
        if v > maxs[c] then maxs[c] = v end
      end
    end
    pos = pos + n
  end
  reaper.DestroyAudioAccessor(acc)
  peaks = { key = key, mins = mins, maxs = maxs }
  return peaks
end

local function db_of(g) return g > 1e-6 and 20 * math.log(g, 10) or -200 end

-- Start and end time of a section of the draft ("in" = A->B, "hold" = B->C, "out" = C->D).
local function bounds(d, sec)
  if sec == "in" then return d.a, d.b elseif sec == "hold" then return d.b, d.c end
  return d.c, d.d
end
M.bounds = bounds

-- Build the draft's section curves (shapes and user points d.pts, as sends.write_pulse writes them;
-- d.in_shape / d.out_shape as in fades.lua; d.mode = the send envelope's scaling mode, needed for the natural tail).
function M.prepare(d)
  local g = 10 ^ (d.level_db / 20)
  d.fn = {}
  for _, sec in ipairs({ "in", "hold", "out" }) do
    d.fn[sec] = Fd.curve(Fd.base(sec, d.in_shape or 1, d.out_shape or Fd.NATURAL, g, d.mode or 1), Fd.nodes(d.pts, sec))
  end
end

-- The draft throw's gain at time t.
function M.draft_gain(d, t)
  local g = 10 ^ (d.level_db / 20)
  if t < d.a or t > d.d then return 0 end
  if not d.fn then M.prepare(d) end
  if t < d.b then return (d.b > d.a) and g * d.fn["in"]((t - d.a) / (d.b - d.a)) or g end
  if t <= d.c then return (d.c > d.b) and g * d.fn.hold((t - d.b) / (d.c - d.b)) or g end
  if d.d <= d.c then return 0 end
  return g * d.fn.out((t - d.c) / (d.d - d.c))
end

--[[ Draw the editor and handle dragging.
  p = { ImGui=, ctx=, track=, words=, view0=, view1=, draft={a,b,c,d,level_db}|nil, env=existing envelope|nil,
        sel={t0, t1}|nil (REAPER's time selection, drawn as a band), snap=bool, height=number }
  Dragging across empty waveform selects a region: M.region = {t0, t1} while dragging, M.region_done on release.
  A right-click on empty waveform sets M.menu_t (the time clicked). The caller reads and clears these.
  Returns true if the draft changed. ]]
function M.draw(p)
  local ImGui, ctx = p.ImGui, p.ctx
  local w = math.max(100, ImGui.GetContentRegionAvail(ctx))
  local RULER = 16
  local h = (p.height or 150) - RULER
  local v0, v1 = p.view0, p.view1
  local playing = (reaper.GetPlayState() & 1) == 1

  -- ruler: click or drag to move REAPER's edit cursor (while playing, playback jumps there on release)
  local rx, ry = ImGui.GetCursorScreenPos(ctx)
  ImGui.InvisibleButton(ctx, "##ruler", w, RULER)
  local r_active = ImGui.IsItemActive(ctx)
  local r_released = ImGui.IsItemDeactivated(ctx)
  if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, "Click or drag to move the edit cursor") end
  local function rt(x) return v0 + (math.max(rx, math.min(rx + w, x)) - rx) / w * (v1 - v0) end
  if r_active or r_released then
    local mx = ImGui.GetMousePos(ctx)
    local t = rt(mx)
    if p.snap then t = reaper.SnapToGrid(0, t) end
    if playing then
      M.cursor_preview = t
      if r_released then reaper.SetEditCurPos(t, false, true) M.cursor_preview = nil end
    else
      reaper.SetEditCurPos(t, false, false)
    end
  end
  local rdl = ImGui.GetWindowDrawList(ctx)
  ImGui.DrawList_AddRectFilled(rdl, rx, ry, rx + w, ry + RULER, 0x2A2A2AFF)
  local qa = math.ceil(reaper.TimeMap2_timeToQN(0, v0))
  for q = qa, math.floor(reaper.TimeMap2_timeToQN(0, v1)) do
    local xq = rx + (reaper.TimeMap2_QNToTime(0, q) - v0) / (v1 - v0) * w
    ImGui.DrawList_AddLine(rdl, xq, ry + RULER - 5, xq, ry + RULER, 0xFFFFFF80, 1)
  end

  local x0, y0 = ImGui.GetCursorScreenPos(ctx)
  ImGui.InvisibleButton(ctx, "##wave", w, h)
  local hovered, active = ImGui.IsItemHovered(ctx), ImGui.IsItemActive(ctx)
  local activated = ImGui.IsItemActivated(ctx)
  local dl = ImGui.GetWindowDrawList(ctx)
  local function tx(t) return x0 + (t - v0) / (v1 - v0) * w end
  local function xt(x) return v0 + (x - x0) / w * (v1 - v0) end
  local mode = (p.draft and p.draft.mode) or (p.env and reaper.GetEnvelopeScalingMode(p.env)) or 1
  local top_gain = 10 ^ ((p.top_db or 6) / 20)
  local rmax = reaper.ScaleToEnvelopeMode(mode, top_gain)
  local function gy(g) -- gain -> y, as REAPER's envelope lane draws it
    local r = reaper.ScaleToEnvelopeMode(mode, math.max(0, math.min(g, top_gain)))
    return y0 + h - r / rmax * h
  end
  local function gain_at_y(y) -- y -> gain
    return reaper.ScaleFromEnvelopeMode(mode, math.max(0, math.min(1, (y0 + h - y) / h)) * rmax)
  end
  local function yg(y) return db_of(gain_at_y(y)) end -- y -> dB

  ImGui.DrawList_PushClipRect(dl, x0, y0, x0 + w, y0 + h, true)
  ImGui.DrawList_AddRectFilled(dl, x0, y0, x0 + w, y0 + h, 0x1C1C1CFF)
  -- the region being dragged out, else REAPER's time selection
  local ra, rb
  if M.dragging == "region" and M.region then ra, rb = M.region[1], M.region[2]
  elseif p.sel then ra, rb = p.sel[1], p.sel[2] end
  if ra and rb > ra and rb > v0 and ra < v1 then
    local xa, xb = math.max(x0, tx(ra)), math.min(x0 + w, tx(rb))
    ImGui.DrawList_AddRectFilled(dl, xa, y0, xb, y0 + h, 0xFFFFFF1A)
    ImGui.DrawList_AddLine(dl, xa, y0, xa, y0 + h, 0xFFFFFF50, 1)
    ImGui.DrawList_AddLine(dl, xb, y0, xb, y0 + h, 0xFFFFFF50, 1)
  end
  -- waveform
  local cols = math.floor(w)
  local pk = compute_peaks(p.track, v0, v1, cols)
  local mid = y0 + h / 2
  for c = 1, cols do
    local a, b = pk.mins[c], pk.maxs[c]
    if b - a > 0.0005 then
      ImGui.DrawList_AddLine(dl, x0 + c - 1, mid - b * h * 0.48, x0 + c - 1, mid - a * h * 0.48, 0x5A7A9AFF, 1)
    end
  end
  -- dB grid like REAPER's envelope lane (labels only where there is room), -inf at the bottom
  local last_y = y0 - 100
  for _, gdb in ipairs(GRID_DB) do
    if gdb <= (p.top_db or 6) then
      local yy = gy(10 ^ (gdb / 20))
      if yy - last_y >= 13 and y0 + h - yy >= 13 then
        ImGui.DrawList_AddLine(dl, x0, yy, x0 + w, yy, gdb == 0 and 0xFFFFFF30 or 0xFFFFFF14, 1)
        ImGui.DrawList_AddText(dl, x0 + w - 30, (yy - y0 < 13) and (yy + 1) or (yy - 13), 0xFFFFFF60,
          (gdb > 0 and "+" or "") .. gdb)
        last_y = yy
      end
    end
  end
  ImGui.DrawList_AddText(dl, x0 + w - 30, y0 + h - 14, 0xFFFFFF60, "-inf")
  -- word boundaries and labels
  for _, wd in ipairs(p.words or {}) do
    if wd.t1 > v0 and wd.t0 < v1 then
      local xa = tx(wd.t0)
      ImGui.DrawList_AddLine(dl, xa, y0, xa, y0 + h, 0xFFFFFF30, 1)
      ImGui.DrawList_AddText(dl, xa + 3, y0 + 2, 0xD0D0D0FF, wd.text)
    end
  end
  -- grid lines (quarter notes) for orientation
  local q0 = math.ceil(reaper.TimeMap2_timeToQN(0, v0))
  local q1 = reaper.TimeMap2_timeToQN(0, v1)
  for q = q0, math.floor(q1) do
    local xq = tx(reaper.TimeMap2_QNToTime(0, q))
    ImGui.DrawList_AddLine(dl, xq, y0 + h - 6, xq, y0 + h, 0xFFFFFF60, 1)
  end
  -- existing envelope on the chosen return (dim)
  if p.env then
    local mode = reaper.GetEnvelopeScalingMode(p.env)
    local px, py
    for c = 0, cols, 2 do
      local _, raw = reaper.Envelope_Evaluate(p.env, xt(x0 + c), 48000, 1)
      local yy = gy(reaper.ScaleFromEnvelopeMode(mode, raw))
      if px then ImGui.DrawList_AddLine(dl, px, py, x0 + c, yy, 0xC08030A0, 1.5) end
      px, py = x0 + c, yy
    end
  end
  -- draft throw (bright) with handles
  local changed = false
  local d = p.draft
  local gtop, hs, point_at
  if d then
    d.pts = d.pts or {}
    M.prepare(d)
    local px, py
    for c = 0, cols do
      local yy = gy(M.draft_gain(d, xt(x0 + c)))
      if px then ImGui.DrawList_AddLine(dl, px, py, x0 + c, yy, 0xFFB040FF, 2) end
      px, py = x0 + c, yy
    end
    gtop = 10 ^ (d.level_db / 20)
    hs = { a = { d.a, 0 }, b = { d.b, gtop }, c = { d.c, gtop }, d = { d.d, 0 } }
    for name, hv in pairs(hs) do
      local col = (M.dragging == name) and 0xFFFFFFFF or 0xFFB040FF
      ImGui.DrawList_AddCircleFilled(dl, tx(hv[1]), gy(hv[2]) + ((hv[2] == 0) and -4 or 0), 5, col)
    end
    -- user points (double-click the line to add; drag; double-click or right-click to delete)
    local function pt_screen(q)
      local s0, s1 = bounds(d, q.sec)
      return tx(s0 + q.x * (s1 - s0)), gy(q.r * gtop)
    end
    point_at = function(mx, my)
      local best_i, best_d = nil, 8
      for i, q in ipairs(d.pts) do
        local s0, s1 = bounds(d, q.sec)
        if s1 > s0 then
          local qx, qy = pt_screen(q)
          local dd = math.max(math.abs(mx - qx), math.abs(my - qy))
          if dd < best_d then best_i, best_d = i, dd end
        end
      end
      return best_i
    end
    for _, q in ipairs(d.pts) do
      local s0, s1 = bounds(d, q.sec)
      if s1 > s0 then
        local qx, qy = pt_screen(q)
        ImGui.DrawList_AddCircleFilled(dl, qx, qy, 4.5, (M.drag_pt == q and M.dragging == "pt") and 0xFFFFFFFF or 0xFFE0B0FF)
        ImGui.DrawList_AddCircle(dl, qx, qy, 4.5, 0x000000FF, 0, 1)
      end
    end
  end
  local skip = false
  if hovered then
    local mx, my = ImGui.GetMousePos(ctx)
    local i = d and point_at(mx, my)
    if d and ImGui.IsMouseDoubleClicked(ctx, 0) then
      skip = true
      if i then
        table.remove(d.pts, i)
        M.dragging = "none"
        changed = true
      else
        local t = xt(mx)
        if t > d.a and t < d.d then
          local sec = (t < d.b and "in") or (t <= d.c and "hold") or "out"
          local s0, s1 = bounds(d, sec)
          if s1 > s0 then
            local x = (t - s0) / (s1 - s0)
            local q = { sec = sec, x = x, r = d.fn[sec](x) }
            d.pts[#d.pts + 1] = q
            M.dragging, M.drag_pt = "pt", q
            M.grab = { mx = mx, my = my, x = q.x, r = q.r }
            changed = true
          end
        end
      end
    elseif i and ImGui.IsMouseClicked(ctx, 1) then
      table.remove(d.pts, i)
      changed = true
    elseif ImGui.IsMouseClicked(ctx, 1) then
      M.menu_t = xt(mx)
    elseif i and not active then
      ImGui.SetTooltip(ctx, "Drag to move this point.\nDouble-click or right-click to delete it.")
    end
  end
  -- start dragging: a point, a handle, the level line, the edit cursor, else select a region
  if activated and not skip then
    local mx, my = ImGui.GetMousePos(ctx)
    local best, bestd = nil, 9
    if d then
      local pi = point_at(mx, my)
      if pi then
        best, bestd, M.drag_pt = "pt", 0, d.pts[pi]
        M.grab = { mx = mx, my = my, x = d.pts[pi].x, r = d.pts[pi].r }
      end
      for name, hv in pairs(hs) do
        local dx = math.abs(mx - tx(hv[1]))
        local dy = math.abs(my - gy(hv[2]))
        if dx < bestd and dy < 20 then best, bestd = name, dx end
      end
      if not best and mx > tx(d.b) and mx < tx(d.c) and math.abs(my - gy(gtop)) < 8 then best = "level" end
      M.orig = { a = d.a, b = d.b, c = d.c, d = d.d, level_db = d.level_db }
    end
    if not best and math.abs(mx - tx(reaper.GetCursorPosition())) < 5 then best = "cursor" end
    M.dragging = best or "region"
    M.press_t, M.press_x, M.region = xt(mx), mx, nil
  end
  if active and M.dragging then
    local mx, my = ImGui.GetMousePos(ctx)
    local t = xt(math.max(x0, math.min(x0 + w, mx)))
    if p.snap then t = reaper.SnapToGrid(0, t) end
    if M.dragging == "region" then
      local s = p.snap and reaper.SnapToGrid(0, M.press_t) or M.press_t
      local a, b = math.min(s, t), math.max(s, t)
      -- a plain click (moved less than 3 pixels) selects nothing
      M.region = (math.abs(mx - M.press_x) >= 3 and b > a) and { a, b } or nil
      ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_ResizeEW)
    elseif M.dragging == "cursor" then
      if playing then M.cursor_preview = t else reaper.SetEditCurPos(t, false, false) end
      ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_ResizeEW)
    elseif d and M.orig then
      local o = M.orig
      local fin, tail = o.b - o.a, o.d - o.c
      if M.dragging == "a" then
        d.a = math.min(t, o.c - 0.01) d.b = math.min(d.a + fin, o.c)
      elseif M.dragging == "b" then
        d.b = math.max(o.a, math.min(t, o.c))
      elseif M.dragging == "c" then
        d.c = math.max(t, o.b) d.d = d.c + tail
      elseif M.dragging == "d" then
        d.d = math.max(t, o.c)
      elseif M.dragging == "level" then
        d.level_db = math.max(DB_MIN, math.min(DB_MAX, yg(my)))
      elseif M.dragging == "pt" then
        -- move a user point within its section, between its neighbours
        local q = M.drag_pt
        local s0, s1 = bounds(d, q.sec)
        if s1 > s0 then
          local lo, hi = 0.002, 0.998
          for _, o in ipairs(d.pts) do
            if o ~= q and o.sec == q.sec then
              if o.x < q.x then lo = math.max(lo, o.x + 0.002) else hi = math.min(hi, o.x - 0.002) end
            end
          end
          -- relative to where the point was grabbed, so it does not jump on the first click
          local tg = s0 + M.grab.x * (s1 - s0) + (mx - M.grab.mx) / w * (v1 - v0)
          if p.snap then tg = reaper.SnapToGrid(0, tg) end
          if lo <= hi then q.x = math.max(lo, math.min(hi, (tg - s0) / (s1 - s0))) end
          -- vertical movement in REAPER's envelope scale, like dragging a point in its envelope lane
          local r0 = reaper.ScaleToEnvelopeMode(mode, M.grab.r * gtop)
          local gain = reaper.ScaleFromEnvelopeMode(mode, math.max(0, math.min(rmax, r0 + (M.grab.my - my) / h * rmax)))
          q.r = gain / gtop
        end
      end
      changed = true
      if M.dragging == "pt" then ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_ResizeAll)
      elseif M.dragging == "level" then ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_ResizeNS)
      else ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_ResizeEW) end
    end
  end
  if ImGui.IsItemDeactivated(ctx) and M.dragging == "region" then
    M.region_done, M.region = M.region, nil
  end
  if ImGui.IsItemDeactivated(ctx) and M.dragging == "cursor" and M.cursor_preview then
    reaper.SetEditCurPos(M.cursor_preview, false, true)
    M.cursor_preview = nil
  end
  if not active then M.dragging = nil end
  -- edit cursor (white, with a marker in the ruler) and play position (green)
  local cur = M.cursor_preview or reaper.GetCursorPosition()
  if cur >= v0 and cur <= v1 then
    local xc = tx(cur)
    ImGui.DrawList_AddLine(dl, xc, y0, xc, y0 + h, 0xFFFFFFD0, 1.5)
    ImGui.DrawList_AddRectFilled(rdl, xc - 4, ry, xc + 4, ry + RULER, 0xFFFFFFD0)
  end
  if playing then
    local pp = reaper.GetPlayPosition()
    if pp >= v0 and pp <= v1 then ImGui.DrawList_AddLine(dl, tx(pp), y0, tx(pp), y0 + h, 0x40FF60FF, 1.5) end
  end
  ImGui.DrawList_PopClipRect(dl)
  ImGui.DrawList_AddRect(dl, x0, y0, x0 + w, y0 + h, 0x606060FF)
  if hovered and not active then
    local mx = ImGui.GetMousePos(ctx)
    ImGui.DrawList_AddLine(dl, mx, y0, mx, y0 + h, 0xFFFFFF40, 1)
  end
  return changed
end

return M
