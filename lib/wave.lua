-- Throw Editor: waveform editor. Shows the source track's audio around the target, word boundaries, the send
-- envelope that is already on the chosen return, and a draft throw with handles:
--
--   level  ────────●━━━━━━━━━━━━━━━━━━━●╲
--                 ╱ B (fully open)     C ╲  (fade-in and tail shapes: fades.lua)
--   base ────────● A (start)              ●D (end) ──── base
--
-- "base" is the send's level around the throw (d.lo_in before it, d.lo_out after it, set by the caller from the
-- envelope): 0 when the send is closed, or the bed of effect the user keeps under the whole track. The throw
-- starts from it and goes back to it; sends.write_pulse writes the same.
--
-- Drag A/B/C/D to shape the throw, drag the top line up/down for the level, or drag on an empty part of the
-- waveform to draw a new throw from where you press to where you release.
-- The ruler strip on top (and the white cursor line itself) moves REAPER's edit cursor; green = play position.
-- Verified: a TRACK audio accessor works in PROJECT time (start = first item position) and reads pre-FX audio.

local Fd = require("fades")
local Wh = require("wheel")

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
-- d.in_shape / d.out_shape as in fades.lua; d.mode = the send envelope's scaling mode, needed for the natural tail;
-- d.lo_in / d.lo_out = the baseline before / after the throw, gain, default 0).
function M.prepare(d)
  local g = 10 ^ (d.level_db / 20)
  local lo = { ["in"] = d.lo_in or 0, hold = Fd.section_lo("hold", d.lo_in, d.lo_out), out = d.lo_out or 0 }
  d.fn = {}
  for _, sec in ipairs({ "in", "hold", "out" }) do
    d.fn[sec] = Fd.curve(Fd.base(sec, d.in_shape or 1, d.out_shape or Fd.NATURAL, g, d.mode or 1, lo[sec]),
      Fd.nodes(d.pts, sec), g, d.mode or 1, lo[sec])
  end
end

-- The draft throw's gain at time t (the baseline before A and after D).
function M.draft_gain(d, t)
  local g = 10 ^ (d.level_db / 20)
  if t < d.a then return d.lo_in or 0 end
  if t > d.d then return d.lo_out or 0 end
  if not d.fn then M.prepare(d) end
  if t < d.b then return (d.b > d.a) and g * d.fn["in"]((t - d.a) / (d.b - d.a)) or g end
  if t <= d.c then return (d.c > d.b) and g * d.fn.hold((t - d.b) / (d.c - d.b)) or g end
  if d.d <= d.c then return d.lo_out or 0 end
  return g * d.fn.out((t - d.c) / (d.d - d.c))
end

-- Auto-scroll by pages: the view (v0..v1) moved so that t is in it, 5 % from its left edge, same width,
-- never before 0. Unchanged when t is already in the view.
-- Hand scroll: the view grabbed as v0..v1, moved by dx_frac of its width (mouse moved right = earlier times come
-- into view), same width, never before 0.
function M.pan(v0, v1, dx_frac)
  local wd = v1 - v0
  local a = math.max(0, v0 - dx_frac * wd)
  return a, a + wd
end

function M.follow(v0, v1, t)
  if t >= v0 and t <= v1 then return v0, v1 end
  local w = v1 - v0
  local a = math.max(0, t - 0.05 * w)
  return a, a + w
end

--[[ Draw the editor and handle dragging.
  p = { ImGui=, ctx=, track=, words=, view0=, view1=, draft={a,b,c,d,level_db}|nil, env=existing envelope|nil,
        sel={t0, t1}|nil (REAPER's time selection), snap=bool, height=number, is_mac=bool (wheel modifier names),
        draft_hidden=bool (the draft is not in the envelope: it is not drawn and has no handles; a drag across the
        waveform draws it, which writes it) }
  Outputs for the caller: M.rdrag (ruler being dragged), M.sel_drag / M.sel_done (time selection from the ruler),
  M.pan_view = {v0, v1} (hand scroll in the ruler; the caller takes it as its view and clears it),
  M.wheel_view = {v0, v1} (mouse wheel zoom / scroll, as in REAPER; taken the same way),
  M.delete = the draft or one of p.throws, chosen with right-click > Delete throw (the caller deletes it),
  M.word_click = index into p.words of a word whose name (top strip of the waveform) was clicked (the caller
  selects it, as a click in the lyrics does).
  Returns true if the draft changed. ]]
function M.draw(p)
  local ImGui, ctx = p.ImGui, p.ctx
  local w = math.max(100, ImGui.GetContentRegionAvail(ctx))
  local RULER = 20
  local h = (p.height or 150) - RULER
  local v0, v1 = p.view0, p.view1
  local playing = (reaper.GetPlayState() & 1) == 1

  -- Ruler, like REAPER's timeline above the tracks:
  --   click = move the edit cursor (while playing, playback jumps there)
  --   drag = hand scroll: the timeline moves with the mouse until it is let go (M.pan_view = the new view)
  --   drag one of the time selection's two tabs = move that edge; Shift+drag = make a new time selection
  --   (both snap with "Snap to grid").
  -- The time selection is REAPER's own: p.sel is read from REAPER each frame, and the caller writes M.sel_drag
  -- (while dragging) / M.sel_done (on release) back to it, so both windows always show the same selection.
  local rx, ry = ImGui.GetCursorScreenPos(ctx)
  ImGui.InvisibleButton(ctx, "##ruler", w, RULER)
  local r_hover, r_active = ImGui.IsItemHovered(ctx), ImGui.IsItemActive(ctx)
  local r_activated, r_released = ImGui.IsItemActivated(ctx), ImGui.IsItemDeactivated(ctx)
  local function rt(x) return v0 + (math.max(rx, math.min(rx + w, x)) - rx) / w * (v1 - v0) end
  local function rxt(t) return rx + (t - v0) / (v1 - v0) * w end
  local function snapt(t) return p.snap and reaper.SnapToGrid(0, t) or t end
  local sel = p.sel
  local function tab_at(x) -- 1 = start tab, 2 = end tab, nil = none
    if not sel then return nil end
    local da, db = math.abs(x - rxt(sel[1])), math.abs(x - rxt(sel[2]))
    if da <= 6 and da <= db then return 1 elseif db <= 6 then return 2 end
    return nil
  end
  local rmx = ImGui.GetMousePos(ctx)
  if r_activated then
    local tab = tab_at(rmx)
    local shift = (ImGui.GetKeyMods(ctx) & ImGui.Mod_Shift) ~= 0
    M.rdrag = { tab = tab, x = rmx, t = rt(rmx), other = tab and sel[3 - tab], moved = false,
      make_sel = not tab and shift, pan = not tab and not shift, v0 = v0, v1 = v1 }
  end
  if r_active and M.rdrag then
    local g, t = M.rdrag, snapt(rt(rmx))
    if math.abs(rmx - g.x) >= 3 then g.moved = true end
    if g.tab then
      M.sel_drag = { math.min(t, g.other), math.max(t, g.other) }
    elseif g.make_sel and g.moved then
      local s0 = snapt(g.t)
      M.sel_drag = { math.min(s0, t), math.max(s0, t) }
    elseif g.pan and g.moved then -- the time grabbed stays under the mouse (the raw mouse x, not clamped)
      M.pan_view = { M.pan(g.v0, g.v1, (rmx - g.x) / w) }
    end
    if g.pan then
      if g.moved then ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_Hand) end
    elseif g.tab or g.moved then ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_ResizeEW) end
  end
  if r_released and M.rdrag then
    if M.rdrag.tab or (M.rdrag.make_sel and M.rdrag.moved) then
      M.sel_done = M.sel_drag
    elseif M.rdrag.moved then -- end of a hand scroll: the view stays where it was let go
    else
      reaper.SetEditCurPos(snapt(rt(rmx)), false, playing) -- a click: edit cursor (playback jumps there)
    end
    M.rdrag, M.sel_drag = nil, nil
  end
  if r_hover and not r_active then
    if tab_at(rmx) then
      ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_ResizeEW)
      ImGui.SetTooltip(ctx, "Drag to move this end of the time selection")
    else
      ImGui.SetTooltip(ctx, "Click: move the edit cursor\nDrag: scroll left / right\nShift+drag: make a time selection")
    end
  end
  local shown = M.sel_drag or sel -- the selection as it is now (while dragging, one frame ahead of REAPER)
  local rdl = ImGui.GetWindowDrawList(ctx)
  ImGui.DrawList_AddRectFilled(rdl, rx, ry, rx + w, ry + RULER, 0x2A2A2AFF)
  if shown and shown[2] > shown[1] and shown[2] > v0 and shown[1] < v1 then
    local xa, xb = rxt(shown[1]), rxt(shown[2])
    ImGui.DrawList_PushClipRect(rdl, rx, ry, rx + w, ry + RULER, true)
    ImGui.DrawList_AddRectFilled(rdl, xa, ry, xb, ry + RULER, 0x3C6496FF)
    ImGui.DrawList_AddTriangleFilled(rdl, xa, ry, xa + 9, ry, xa, ry + 10, 0xA8D0FFFF) -- start tab
    ImGui.DrawList_AddTriangleFilled(rdl, xb, ry, xb - 9, ry, xb, ry + 10, 0xA8D0FFFF) -- end tab
    ImGui.DrawList_AddLine(rdl, xa, ry, xa, ry + RULER, 0xA8D0FFFF, 1)
    ImGui.DrawList_AddLine(rdl, xb, ry, xb, ry + RULER, 0xA8D0FFFF, 1)
    ImGui.DrawList_PopClipRect(rdl)
  end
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
  -- the mouse wheel over the ruler or the waveform does what it does in REAPER's arrange view (wheel.lua: zoom
  -- around the mouse, or scroll), not in the middle of a drag
  if (hovered or r_hover) and not active and not r_active then
    local wv, wh = ImGui.GetMouseWheel(ctx)
    if wv ~= 0 or wh ~= 0 then
      local mx = ImGui.GetMousePos(ctx)
      local a, b = Wh.view(ImGui, ImGui.GetKeyMods(ctx), wv, wh, v0, v1, math.max(0, math.min(1, (mx - x0) / w)), p.is_mac)
      if a then M.wheel_view = { a, b } end
    end
  end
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
  if shown and shown[2] > shown[1] and shown[2] > v0 and shown[1] < v1 then -- time selection, as in REAPER
    local xa, xb = tx(shown[1]), tx(shown[2])
    ImGui.DrawList_AddRectFilled(dl, xa, y0, xb, y0 + h, 0xFFFFFF12)
    ImGui.DrawList_AddLine(dl, xa, y0, xa, y0 + h, 0xA8D0FF50, 1)
    ImGui.DrawList_AddLine(dl, xb, y0, xb, y0 + h, 0xA8D0FF50, 1)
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
  -- word boundaries and labels; a click on a word's name (the top strip) selects that word
  local WORD_STRIP = 16
  local function word_at(mx, my)
    if my < y0 or my > y0 + WORD_STRIP or mx < x0 or mx > x0 + w then return nil end
    local t = xt(mx)
    for i, wd in ipairs(p.words or {}) do -- the name itself (it can run past a short word's end)
      local xa = tx(wd.t0)
      if mx >= xa and mx <= xa + 6 + ImGui.CalcTextSize(ctx, wd.text) then return i end
    end
    for i, wd in ipairs(p.words or {}) do if t >= wd.t0 and t <= wd.t1 then return i end end
    return nil
  end
  local word_hover = (hovered and not active and not ImGui.IsPopupOpen(ctx, "throwmenu"))
    and word_at(ImGui.GetMousePos(ctx)) or nil
  for i, wd in ipairs(p.words or {}) do
    if wd.t1 > v0 and wd.t0 < v1 then
      local xa = tx(wd.t0)
      ImGui.DrawList_AddLine(dl, xa, y0, xa, y0 + h, 0xFFFFFF30, 1)
      if i == word_hover then
        local tw, th = ImGui.CalcTextSize(ctx, wd.text)
        ImGui.DrawList_AddRectFilled(dl, xa + 1, y0 + 1, xa + 5 + tw, y0 + 3 + th, 0x3C6496FF)
      end
      ImGui.DrawList_AddText(dl, xa + 3, y0 + 2, (i == word_hover) and 0xFFFFFFFF or 0xD0D0D0FF, wd.text)
    end
  end
  -- grid lines (quarter notes) for orientation
  local q0 = math.ceil(reaper.TimeMap2_timeToQN(0, v0))
  local q1 = reaper.TimeMap2_timeToQN(0, v1)
  for q = q0, math.floor(q1) do
    local xq = tx(reaper.TimeMap2_QNToTime(0, q))
    ImGui.DrawList_AddLine(dl, xq, y0 + h - 6, xq, y0 + h, 0xFFFFFF60, 1)
  end
  -- existing envelope on the chosen return (REAPER's envelope, thin magenta: not orange, which is the throw being edited)
  if p.env then
    local mode = reaper.GetEnvelopeScalingMode(p.env)
    local px, py
    for c = 0, cols, 2 do
      local _, raw = reaper.Envelope_Evaluate(p.env, xt(x0 + c), 48000, 1)
      local yy = gy(reaper.ScaleFromEnvelopeMode(mode, raw))
      if px then ImGui.DrawList_AddLine(dl, px, py, x0 + c, yy, 0xD860C8D0, 1.5) end
      px, py = x0 + c, yy
    end
  end
  -- other throws on this return (p.throws, not the one being edited): hover one on the envelope line to light it
  -- up, click it to edit it (M.pick, read by the caller)
  local menu_open = ImGui.IsPopupOpen(ctx, "throwmenu")
  local hot = (M.dragging == "pick") and M.pick_cand or nil
  if menu_open and M.menu_target and M.menu_target ~= p.draft then hot = M.menu_target end
  if not hot and not menu_open and hovered and (activated or not active) and p.throws and p.env then
    local mx, my = ImGui.GetMousePos(ctx)
    local t = xt(mx)
    local _, raw = reaper.Envelope_Evaluate(p.env, t, 48000, 1)
    if math.abs(my - gy(reaper.ScaleFromEnvelopeMode(reaper.GetEnvelopeScalingMode(p.env), raw))) < 10 then
      for _, r in ipairs(p.throws) do
        if t >= r.a and t <= r.d then hot = r break end
      end
    end
  end
  if hot and p.env then
    local emode = reaper.GetEnvelopeScalingMode(p.env)
    local ca, cb = math.max(0, math.floor(tx(hot.a) - x0)), math.min(cols, math.ceil(tx(hot.d) - x0))
    local px, py
    for c = ca, cb do
      local _, raw = reaper.Envelope_Evaluate(p.env, xt(x0 + c), 48000, 1)
      local yy = gy(reaper.ScaleFromEnvelopeMode(emode, raw))
      if px then ImGui.DrawList_AddLine(dl, px, py, x0 + c, yy, 0xFFA0F0FF, 2.5) end
      px, py = x0 + c, yy
    end
  end
  -- draft throw (bright) with handles
  local changed = false
  local rc_point = false -- this right-click deleted a point
  local d = p.draft
  if d then
    d.pts = d.pts or {}
    M.prepare(d)
    local hidden = p.draft_hidden and M.dragging ~= "new" -- not in the envelope (yet): nothing to show or grab
    local gtop = 10 ^ (d.level_db / 20)
    local hs = hidden and {} or { a = { d.a, d.lo_in or 0 }, b = { d.b, gtop }, c = { d.c, gtop }, d = { d.d, d.lo_out or 0 } }
    if not hidden then
      local px, py
      for c = 0, cols do
        local yy = gy(M.draft_gain(d, xt(x0 + c)))
        if px then ImGui.DrawList_AddLine(dl, px, py, x0 + c, yy, 0xFFB040FF, 2) end
        px, py = x0 + c, yy
      end
    end
    for name, hv in pairs(hs) do
      local col = (M.dragging == name) and 0xFFFFFFFF or 0xFFB040FF
      ImGui.DrawList_AddCircleFilled(dl, tx(hv[1]), gy(hv[2]) + ((hv[2] == 0) and -4 or 0), 5, col)
    end
    -- user points (double-click the line to add; drag; double-click or right-click to delete)
    local function pt_screen(q)
      local s0, s1 = bounds(d, q.sec)
      return tx(s0 + q.x * (s1 - s0)), gy(Fd.node_gain(q.r, gtop, mode, Fd.section_lo(q.sec, d.lo_in, d.lo_out)))
    end
    local function point_at(mx, my)
      if hidden then return nil end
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
    for _, q in ipairs(hidden and {} or d.pts) do
      local s0, s1 = bounds(d, q.sec)
      if s1 > s0 then
        local qx, qy = pt_screen(q)
        ImGui.DrawList_AddCircleFilled(dl, qx, qy, 4.5, (M.drag_pt == q and M.dragging == "pt") and 0xFFFFFFFF or 0xFFE0B0FF)
        ImGui.DrawList_AddCircle(dl, qx, qy, 4.5, 0x000000FF, 0, 1)
      end
    end
    local skip = false
    if hovered then
      local mx, my = ImGui.GetMousePos(ctx)
      local i = point_at(mx, my)
      if ImGui.IsMouseDoubleClicked(ctx, 0) and not hidden then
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
              local q = { sec = sec, x = x,
                r = Fd.node_r(gtop * d.fn[sec](x), gtop, mode, Fd.section_lo(sec, d.lo_in, d.lo_out)) }
              d.pts[#d.pts + 1] = q
              M.dragging, M.drag_pt = "pt", q
              M.grab = { mx = mx, my = my, x = q.x, r = q.r }
              changed = true
            end
          end
        end
      elseif i and ImGui.IsMouseClicked(ctx, 1) then
        table.remove(d.pts, i)
        changed, rc_point = true, true
      elseif i and not active then
        ImGui.SetTooltip(ctx, "Drag to move this point.\nDouble-click or right-click to delete it.")
      elseif word_hover and not active then
        ImGui.SetTooltip(ctx, "Click to select this word (as in the lyrics)")
      elseif hot and not active then
        ImGui.SetTooltip(ctx, "Click to edit this throw\nRight-click: delete it")
      elseif hidden and not active and not menu_open then
        ImGui.SetTooltip(ctx, "No throw here yet: drag across the waveform to draw one")
      end
    end
    -- start dragging
    if activated and not skip then
      local mx, my = ImGui.GetMousePos(ctx)
      local best, bestd = nil, 9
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
      if not best and not hidden and mx > tx(d.b) and mx < tx(d.c) and math.abs(my - gy(gtop)) < 8 then best = "level" end
      if not best and math.abs(mx - tx(reaper.GetCursorPosition())) < 5 then best = "cursor" end
      if not best and hot then best, M.pick_cand = "pick", hot end
      if not best then
        local wi = word_at(mx, my)
        if wi then best, M.word_cand = "word", wi end
      end
      M.dragging = best or "new"
      M.press_t, M.press_x = xt(mx), mx
      M.orig = { a = d.a, b = d.b, c = d.c, d = d.d, level_db = d.level_db }
    end
    if active and M.dragging then
      local mx, my = ImGui.GetMousePos(ctx)
      local t = xt(math.max(x0, math.min(x0 + w, mx)))
      if p.snap then t = reaper.SnapToGrid(0, t) end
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
          local qlo = Fd.section_lo(q.sec, d.lo_in, d.lo_out)
          local r0 = reaper.ScaleToEnvelopeMode(mode, Fd.node_gain(M.grab.r, gtop, mode, qlo))
          local gain = reaper.ScaleFromEnvelopeMode(mode, math.max(0, math.min(rmax, r0 + (M.grab.my - my) / h * rmax)))
          q.r = Fd.node_r(gain, gtop, mode, qlo)
        end
      elseif M.dragging == "cursor" then
        if playing then M.cursor_preview = t else reaper.SetEditCurPos(t, false, false) end
        changed = false
      elseif M.dragging == "pick" or M.dragging == "word" then -- a click picks the throw / selects the word;
        if math.abs(mx - M.press_x) >= 3 then M.dragging = "new" end         -- moving draws a throw instead
      end
      if M.dragging == "new" then
        local s = p.snap and reaper.SnapToGrid(0, M.press_t) or M.press_t
        local a, c = math.min(s, t), math.max(s, t)
        if c - a > 0.01 then d.a, d.b, d.c, d.d = a, math.min(a + fin, c), c, c + tail end
      end
      changed = true
      if M.dragging == "pt" then ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_ResizeAll)
      elseif M.dragging == "level" then ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_ResizeNS)
      else ImGui.SetMouseCursor(ctx, ImGui.MouseCursor_ResizeEW) end
    end
  end
  if not d and hovered and word_hover and not active then
    ImGui.SetTooltip(ctx, "Click to select this word (as in the lyrics)")
  elseif not d and hovered and hot and not active then
    ImGui.SetTooltip(ctx, "Click to edit this throw\nRight-click: delete it")
  end
  -- right-click on a throw (the one being edited, or another one on this return): a menu to delete it.
  -- A right-click on a point deletes the point instead (above).
  if hovered and not active and ImGui.IsMouseClicked(ctx, 1) then
    local t = xt(ImGui.GetMousePos(ctx))
    local target
    if d and not p.draft_hidden and t >= d.a and t <= d.d then target = d
    else target = hot end
    if not target and p.throws then
      for _, r in ipairs(p.throws) do if t >= r.a and t <= r.d then target = r break end end
    end
    if target and not rc_point then
      M.menu_target = target
      ImGui.OpenPopup(ctx, "throwmenu")
    end
  end
  if ImGui.BeginPopup(ctx, "throwmenu") then
    if ImGui.MenuItem(ctx, "Delete throw") then M.delete = M.menu_target end
    ImGui.EndPopup(ctx)
  end
  if not d and activated then
    local mx, my = ImGui.GetMousePos(ctx)
    local wi = word_at(mx, my)
    if wi then M.dragging, M.word_cand, M.press_x = "word", wi, mx
    elseif hot then M.dragging, M.pick_cand, M.press_x = "pick", hot, mx end
  end
  if not d and active and (M.dragging == "pick" or M.dragging == "word")
    and math.abs(ImGui.GetMousePos(ctx) - M.press_x) >= 3 then
    M.dragging = "none"
  end
  if ImGui.IsItemDeactivated(ctx) and M.dragging == "pick" then M.pick = M.pick_cand end
  if ImGui.IsItemDeactivated(ctx) and M.dragging == "word" then M.word_click = M.word_cand end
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
