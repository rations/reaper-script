-- Throw Editor: the window. Left: words of the source track, and the throw editor below them. Right: the throw's
-- settings and the track's FX returns.

local C = require("config")
local W = require("words")
local S = require("sends")
local T = require("transcribe")
local P = require("platform")
local Tm = require("timing")
local Wv = require("wave")
local Fd = require("fades")
local Th = require("throws")
local Pv = require("preview")
local Rb = require("readback")
local Dv = require("draftvals")

local M = {}

local ImGui
local ctx
local st = {
  src = nil,            -- source track
  src_guid = nil,
  follow = true,        -- follow REAPER's track selection
  words = {},
  meta = nil,
  sel = {},             -- selected word indices -> true
  anchor = nil,
  tsel = nil,           -- {a, b}: the time selection Throw Editor set itself (words, its ruler, a clicked throw)
  job = nil,
  msg = "",
  sends = {},
  wet = {},             -- dest track -> wet problems
  pulsed = {},          -- word index -> list of return labels with a throw during the word
  state_count = -1,
  last_refresh = 0,
  show_settings = false,
  edit = false,
  cfg = {},
  draft = nil,          -- throw being shaped in the waveform editor: {a, b, c, d, level_db}
  draft_sig = nil,      -- what the draft was made from (target + settings); a change resets it
  draft_tsig = nil,     -- the target part of draft_sig (a loaded throw is only reloaded when the target changes)
  panel_active = false, -- a "This throw" slider on the right is being dragged (heard live, written on release)
  view0 = 0, view1 = 1, -- waveform editor time range
  wave_send = nil,      -- send index the editor applies to
  solo = nil,           -- {src=, dest=, label=, saved=} while one return is soloed (other sends muted)
  src_solo = nil,       -- {tr=, was=} while "Solo source" has soloed the source track (was = its I_SOLO before)
}

local COL_PULSED = 0xFFB040FF
local COL_WARN = 0xFF6060FF
local COL_DIM = 0x909090FF

local function load_cfg()
  for k in pairs(C.defaults) do st.cfg[k] = C.get(k) end
end

local function fmt_time(t) return reaper.format_timestr_pos(t, "", 0) end

-- "Solo source": the source track soloed in place (I_SOLO 2: its sends are followed, so the throws on its
-- returns are heard with it). It moves with the source when another track becomes the source, and is taken
-- away again when the window closes. If the track is unsoloed in REAPER, it is simply forgotten.
local function src_solo_release()
  local o = st.src_solo
  st.src_solo = nil
  if o and reaper.ValidatePtr2(0, o.tr, "MediaTrack*") and reaper.GetMediaTrackInfo_Value(o.tr, "I_SOLO") ~= 0 then
    reaper.SetMediaTrackInfo_Value(o.tr, "I_SOLO", o.was)
    return true
  end
  return false
end
local function src_solo_set(tr)
  st.src_solo = { tr = tr, was = reaper.GetMediaTrackInfo_Value(tr, "I_SOLO") }
  reaper.SetMediaTrackInfo_Value(tr, "I_SOLO", 2)
end
local function src_solo_toggle()
  if not st.src then return end
  if reaper.GetMediaTrackInfo_Value(st.src, "I_SOLO") ~= 0 then
    if not (st.src_solo and st.src_solo.tr == st.src and src_solo_release()) then
      reaper.SetMediaTrackInfo_Value(st.src, "I_SOLO", 0) -- soloed in REAPER: unsolo it
    end
    st.src_solo = nil
  else
    src_solo_set(st.src)
  end
  reaper.UpdateArrange()
end

local function set_source(tr)
  if tr == st.src then return end
  if st.src_solo and src_solo_release() and tr then src_solo_set(tr) reaper.UpdateArrange() end
  st.src = tr
  st.src_guid = tr and reaper.GetTrackGUID(tr) or nil
  st.sel, st.anchor, st.pulsed = {}, nil, {}
  st.words, st.meta = {}, nil
  if tr then
    local w, meta = W.load(tr)
    st.words, st.meta = w or {}, meta
  end
  st.state_count = -1
end

-- Refresh sends, wet checks and pulse highlights when the project changes (incl. undo/redo).
local function refresh(force)
  if st.src and not reaper.ValidatePtr2(0, st.src, "MediaTrack*") then set_source(nil) end
  local sc = reaper.GetProjectStateChangeCount(0)
  local now = reaper.time_precise()
  if not force and sc == st.state_count and now - st.last_refresh < 2 then return end
  st.state_count, st.last_refresh = sc, now
  st.sends, st.wet, st.pulsed = {}, {}, {}
  if not st.src then return end
  st.sends = S.list(st.src)
  for _, s in ipairs(st.sends) do
    st.wet[s.dest] = S.wet_problems(s.dest)
    local env = S.peek_env(st.src, s.idx)
    if env then
      -- words under a throw (fade-in to the end of its tail) that is in the envelope now. Taken from the throw
      -- records, not from the level: with a baseline of effect under the whole track the send is never closed.
      local throws = Th.list(st.src, s.dest, env, -math.huge, math.huge, st.cfg.ramp_ms / 1000)
      for i, w in ipairs(st.words) do
        for _, r in ipairs(throws) do
          if r.span[1] <= w.t1 + 0.001 and r.span[2] >= w.t0 then
            st.pulsed[i] = st.pulsed[i] or {}
            table.insert(st.pulsed[i], s.label)
            break
          end
        end
      end
    end
  end
end

local function save_words()
  if st.src then W.save(st.src, st.words, st.meta) end
  st.state_count = -1
end

local function sel_count()
  local n = 0
  for _ in pairs(st.sel) do n = n + 1 end
  return n
end

local function sel_range()
  local a, b
  for i in pairs(st.sel) do
    local w = st.words[i]
    if w then
      if not a or w.t0 < a then a = w.t0 end
      if not b or w.t1 > b then b = w.t1 end
    end
  end
  return a, b
end

-- Set REAPER's time selection from Throw Editor (selected words, the throw editor's ruler, a clicked throw) and
-- remember it: only a time selection made here is a target (own_tsel).
local function set_tsel(a, b)
  reaper.GetSet_LoopTimeRange(true, false, a, b, false)
  st.tsel = { a, b }
end

-- REAPER's time selection if Throw Editor made it (still unchanged), else nil. One made in REAPER itself (e.g. over
-- the whole song, to ride the send's baseline) is not a target: the lyrics and the throw editor leave it alone.
local function own_tsel()
  local a, b = reaper.GetSet_LoopTimeRange(false, false, 0, 0, false)
  if b > a and st.tsel and math.abs(a - st.tsel[1]) < 1e-6 and math.abs(b - st.tsel[2]) < 1e-6 then return a, b end
  return nil
end

local function sync_time_selection()
  local a, b = sel_range()
  if a then
    set_tsel(a, b)
    reaper.SetEditCurPos(a, false, false)
  end
end

-- What the buttons act on: selected words (one span per run of neighbouring words), else a time selection made in
-- Throw Editor (Shift+drag in the throw editor's ruler). REAPER's own time selections are not used.
local function target_spans()
  if sel_count() > 0 then return W.selected_spans(st.words, st.sel), "words" end
  local a, b = own_tsel()
  if a then return { { t0 = a, t1 = b } }, "time selection" end
  return {}, nil
end

-- Play from a little before t so the new throw can be heard (playback continues until the user stops it).
local function audition(t)
  local start = math.max(0, t - st.cfg.preroll_ms / 1000)
  if (reaper.GetPlayState() & 1) == 1 then
    reaper.SetEditCurPos(start, false, true) -- already playing: jump there
  else
    reaper.SetEditCurPos(start, false, false)
    reaper.OnPlayButton()
  end
  st.last_cursor = reaper.GetCursorPosition() -- our own move: the throw editor's view stays on the throw
  st.audition_cur = st.last_cursor           -- and stays there on stop too (see Auto-scroll)
end

-- A setting's length in seconds at time t: ms, or a note value following the tempo map.
local function L(key, t, backward)
  return Tm.length(st.cfg[key .. "_note"], st.cfg[key .. "_ms"], t, backward)
end

-- A new throw for one target span, from the defaults: it covers the whole word (or time selection), then holds
-- and fades out after it. It is shaped in the throw editor.
local function throw_for(sp)
  local a, c = sp.t0, sp.t1 + L("hold", sp.t1)
  return { t0 = a, t1 = c, fade_in = math.min(L("fade_in", a), c - a), fade_out = L("fade_out", c),
    in_shape = st.cfg.fade_in_shape, out_shape = st.cfg.fade_out_shape }
end

-- Remove: the throw on each target (the selected words, or Throw Editor's time selection) is taken out of the lane;
-- the send goes back to its level around it. Nothing else in the lane changes; where there is no throw, nothing is
-- written.
local function do_remove(s)
  Pv.stop() -- a live preview is taken away before writing for real
  local spans, kind = target_spans()
  if #spans == 0 then st.msg = "Select words, or Shift+drag a time selection in the throw editor's ruler." return end
  local ramp = st.cfg.ramp_ms / 1000
  local env = S.peek_env(st.src, s.idx)
  local found, seen = {}, {}
  for _, sp in ipairs(spans) do
    local t = env and Th.find(st.src, s.dest, env, sp.t0, sp.t1, ramp)
    if t and not seen[t.span[1]] then seen[t.span[1]] = true found[#found + 1] = t end
  end
  if #found == 0 then st.msg = string.format("No throw on %s to remove.", s.label) return end
  local desc = string.format("Throw Editor: Remove → %s (%d %s)", s.label, #found, #found == 1 and "throw" or "throws")
  local olds = {}
  for _, t in ipairs(found) do olds[#olds + 1] = t.span end
  S.clear_many(st.src, { { idx = s.idx, spans = olds } }, ramp, desc)
  st.msg = desc:gsub("^Throw Editor: ", "") .. " — on " .. kind
  st.draft_sig, st.draft_tsig = nil, nil -- the throw editor reloads: no throw there now
  st.keep_view = true
  refresh(true)
end

-- "Undo all": back to a clean slate on this source track. Every throw Throw Editor wrote on its returns is cleared
-- (the sends go back to their level around the throws, as before the first throw), as one undo step, after a
-- confirmation.
-- The word list and other tracks are not touched; the throw records stay, so Cmd+Z brings the throws back into
-- the throw editor too.
local function undo_all()
  if not st.src then return end
  Pv.stop()
  local jobs, total = {}, 0
  for _, s in ipairs(st.sends) do
    local env = S.peek_env(st.src, s.idx)
    local spans = {}
    for _, t in ipairs(env and Th.made(st.src, s.dest, env, st.cfg.ramp_ms / 1000) or {}) do spans[#spans + 1] = t.span end
    if #spans > 0 then
      jobs[#jobs + 1] = { idx = s.idx, spans = spans }
      total = total + #spans
    end
  end
  if total == 0 then st.msg = "Undo all: no throws on this track's returns." return end
  local name = S.track_label(st.src)
  if reaper.ShowMessageBox(string.format("Remove every throw on %s's returns (%d %s)?\n\n" ..
      "Your lyric edits stay. Cmd+Z (Edit > Undo) brings the throws back.", name, #jobs,
      #jobs == 1 and "return" or "returns"), "Throw Editor: Undo all", 4) ~= 6 then return end
  S.clear_many(st.src, jobs, st.cfg.ramp_ms / 1000, "Throw Editor: Undo all (" .. name .. ")")
  st.msg = string.format("Undo all: every throw on %s's returns removed (Cmd+Z brings them back)", name)
  st.draft_sig, st.draft_tsig = nil, nil -- the throw editor reloads (no throws now)
  st.keep_view = true
  refresh(true)
end

---------------------------------------------------------------- top bar
local function draw_top()
  ImGui.AlignTextToFramePadding(ctx)
  ImGui.Text(ctx, "Source:")
  ImGui.SameLine(ctx)
  ImGui.SetNextItemWidth(ctx, 260)
  if ImGui.BeginCombo(ctx, "##src", st.src and S.track_label(st.src) or "(select a track)") then
    for i = 0, reaper.CountTracks(0) - 1 do
      local tr = reaper.GetTrack(0, i)
      if ImGui.Selectable(ctx, S.track_label(tr) .. "##t" .. i, tr == st.src) then
        st.follow = false
        set_source(tr)
      end
    end
    ImGui.EndCombo(ctx)
  end
  ImGui.SameLine(ctx)
  ImGui.BeginDisabled(ctx, st.src == nil)
  local soloed = st.src ~= nil and reaper.GetMediaTrackInfo_Value(st.src, "I_SOLO") ~= 0
  if st.src_solo and st.src_solo.tr == st.src and not soloed then st.src_solo = nil end -- unsoloed in REAPER
  if soloed then ImGui.PushStyleColor(ctx, ImGui.Col_Button, 0xC8A020FF) end
  if ImGui.Button(ctx, "Solo source") then src_solo_toggle() end
  if soloed then ImGui.PopStyleColor(ctx) end
  if ImGui.IsItemHovered(ctx, ImGui.HoveredFlags_AllowWhenDisabled) then
    ImGui.SetTooltip(ctx, soloed and "This source track is soloed (in place: its returns are heard with it).\n" ..
      "It moves to the new source when you switch tracks. Click to unsolo." or
      "Solo this source track (in place: its returns and throws are heard with it).\n" ..
      "The solo moves with the source when you switch tracks.")
  end
  ImGui.EndDisabled(ctx)
  ImGui.SameLine(ctx)
  local rv
  rv, st.follow = ImGui.Checkbox(ctx, "Follow selected track", st.follow)
  ImGui.SameLine(ctx)
  ImGui.BeginDisabled(ctx, st.src == nil or (st.job ~= nil and not st.job.done))
  if ImGui.Button(ctx, (#st.words > 0) and "Re-transcribe" or "Transcribe") then
    if #st.words == 0 or reaper.ShowMessageBox("Replace the current word list (including your edits)?", "Throw Editor", 4) == 6 then
      st.job = T.start(st.src)
      st.msg = st.job.status
    end
  end
  ImGui.SameLine(ctx)
  if ImGui.Button(ctx, "Undo all") then undo_all() end
  if ImGui.IsItemHovered(ctx, ImGui.HoveredFlags_AllowWhenDisabled) then
    ImGui.SetTooltip(ctx, "Remove every throw on this track's returns: back to a clean slate.\n" ..
      "Asks first; lyric edits and other tracks stay. Cmd+Z brings them back.")
  end
  ImGui.EndDisabled(ctx)
  if st.job and not st.job.done then
    ImGui.SameLine(ctx)
    if ImGui.SmallButton(ctx, "Cancel") then st.job:cancel() end
  end
  ImGui.SameLine(ctx)
  rv, st.edit = ImGui.Checkbox(ctx, "Edit words", st.edit)
  ImGui.SameLine(ctx)
  rv, st.show_settings = ImGui.Checkbox(ctx, "Settings", st.show_settings)
  if st.msg ~= "" then ImGui.TextColored(ctx, COL_DIM, st.msg) else ImGui.TextDisabled(ctx, " ") end
end

---------------------------------------------------------------- settings
local function path_row(label, key, title, ext)
  ImGui.Text(ctx, label)
  ImGui.SameLine(ctx, 110)
  local ok = P.file_exists(st.cfg[key])
  ImGui.TextColored(ctx, ok and COL_DIM or COL_WARN, st.cfg[key] .. (ok and "" or "  (not found)"))
  ImGui.SameLine(ctx)
  if ImGui.SmallButton(ctx, "Locate…##" .. key) then
    local rv, fn = reaper.GetUserFileNameForRead(st.cfg[key], title, ext)
    if rv then st.cfg[key] = fn C.set(key, fn) end
  end
  ImGui.SameLine(ctx)
  if ImGui.SmallButton(ctx, "Default##" .. key) then C.reset(key) st.cfg[key] = C.get(key) end
end

local function draw_settings()
  if not st.show_settings then return end
  if ImGui.BeginChild(ctx, "settings", 0, 0, ImGui.ChildFlags_Borders | ImGui.ChildFlags_AutoResizeY) then
    path_row("whisper-cli", "whisper_path", "Locate whisper-cli", "")
    path_row("Model", "model_path", "Locate whisper model (ggml-*.bin)", "bin")
    ImGui.SetNextItemWidth(ctx, 80)
    local rv, v = ImGui.InputText(ctx, "Language (en, de, … or auto)", st.cfg.language)
    if rv then st.cfg.language = v C.set("language", v) end
    ImGui.SetNextItemWidth(ctx, 120)
    rv, v = ImGui.SliderDouble(ctx, "Threads", st.cfg.threads, 1, 16, "%.0f")
    if rv then st.cfg.threads = math.floor(v + 0.5) C.set("threads", st.cfg.threads) end
    rv, v = ImGui.Checkbox(ctx, "Refine word timing from the audio after transcribing", st.cfg.refine)
    if rv then st.cfg.refine = v C.set("refine", v) end
    ImGui.TextDisabled(ctx, string.format("REAPER %s · %s · ReaImGui %s", reaper.GetAppVersion(), P.os_name, select(3, ImGui.GetVersion())))
    ImGui.EndChild(ctx)
  end
end

---------------------------------------------------------------- words (left)
-- A click on word i (in the lyrics, or on its name in the throw editor): select it; Shift = the run from the last
-- clicked word, Cmd/Ctrl = add / take away. A plain click on the only selected word deselects it, except with
-- `keep` (the throw editor: a double-click there must not end up deselecting).
local function click_word(i, keep)
  local mods = ImGui.GetKeyMods(ctx)
  if (mods & ImGui.Mod_Shift) ~= 0 and st.anchor then
    st.sel = {}
    local a, b = math.min(st.anchor, i), math.max(st.anchor, i)
    for k = a, b do st.sel[k] = true end
  elseif (mods & ImGui.Mod_Ctrl) ~= 0 then
    st.sel[i] = (not st.sel[i]) or nil
    st.anchor = i
  else
    if st.sel[i] and sel_count() == 1 and not keep then st.sel = {} else st.sel = { [i] = true } end
    st.anchor = i
  end
  sync_time_selection()
end

-- Right-click menu on a word: Remove for each return (acts on all selected words, like the buttons).
local function draw_word_menu()
  if not ImGui.BeginPopup(ctx, "wordmenu") then return end
  local idxs = {}
  for i in pairs(st.sel) do idxs[#idxs + 1] = i end
  table.sort(idxs)
  if #idxs == 1 then
    ImGui.TextDisabled(ctx, string.format("“%s”", st.words[idxs[1]] and st.words[idxs[1]].text or "?"))
  elseif #idxs > 1 then
    ImGui.TextDisabled(ctx, string.format("%d words: “%s” … “%s”", #idxs, st.words[idxs[1]].text, st.words[idxs[#idxs]].text))
  end
  if #st.sends == 0 then
    ImGui.TextDisabled(ctx, "No returns yet: add a send on the right.")
  end
  for _, s in ipairs(st.sends) do
    ImGui.PushID(ctx, "wm" .. s.idx)
    ImGui.SeparatorText(ctx, s.label)
    if ImGui.MenuItem(ctx, "Remove throw") then do_remove(s) end
    ImGui.PopID(ctx)
  end
  ImGui.EndPopup(ctx)
end

local function draw_words()
  if not st.src then ImGui.TextWrapped(ctx, "Select a track in REAPER (or choose one above).") return end
  if #st.words == 0 then
    st.rdrag = nil
    ImGui.TextWrapped(ctx, "No words yet for this track. Click “Transcribe” (audio) or it will list MIDI notes for MIDI tracks.")
    ImGui.Spacing(ctx)
    ImGui.TextWrapped(ctx, "You can also Shift+drag a time selection in the throw editor's ruler and use the buttons on the right.")
    return
  end
  local avail_w = ImGui.GetContentRegionAvail(ctx)
  local sp_x = ImGui.GetStyleVar(ctx, ImGui.StyleVar_ItemSpacing)
  local x = 0
  for i, w in ipairs(st.words) do
    local tw = ImGui.CalcTextSize(ctx, w.text)
    local width = tw + 6
    local prev = st.words[i - 1]
    local newline = prev and (w.t0 - prev.t1 > 1.0) -- a pause of more than 1 s starts a new line
    if i > 1 and not newline and x + sp_x + width <= avail_w then
      ImGui.SameLine(ctx)
      x = x + sp_x + width
    else
      if newline then ImGui.Dummy(ctx, 1, 2) end
      x = width
    end
    local pulsed = st.pulsed[i]
    if pulsed then ImGui.PushStyleColor(ctx, ImGui.Col_Text, COL_PULSED) end
    if ImGui.Selectable(ctx, w.text .. "##w" .. i, st.sel[i] == true, ImGui.SelectableFlags_None, width, 0) then
      click_word(i)
    end
    if st.scroll_to_word == i then -- selected in the throw editor: bring it into view here too (if it is not)
      if not ImGui.IsItemVisible(ctx) then ImGui.SetScrollHereY(ctx, 0.5) end
      st.scroll_to_word = nil
    end
    if pulsed then ImGui.PopStyleColor(ctx) end
    -- right button: press on a word, hold and sweep over its neighbours to select them as one run;
    -- releasing opens the Remove menu (see after the loop)
    if ImGui.IsItemHovered(ctx, ImGui.HoveredFlags_AllowWhenBlockedByPopup) then
      if ImGui.IsMouseClicked(ctx, ImGui.MouseButton_Right) then
        st.rdrag = { anchor = i, cur = i, moved = false, keep = st.sel[i] == true }
      elseif st.rdrag and st.rdrag.cur ~= i and ImGui.IsMouseDown(ctx, ImGui.MouseButton_Right) then
        st.rdrag.cur, st.rdrag.moved = i, true
        st.sel = {}
        for k = math.min(st.rdrag.anchor, i), math.max(st.rdrag.anchor, i) do st.sel[k] = true end
        st.anchor = st.rdrag.anchor
      end
    end
    if ImGui.IsItemHovered(ctx) and not st.rdrag and not ImGui.IsPopupOpen(ctx, "wordmenu") then
      local tip = string.format("%s – %s", fmt_time(w.t0), fmt_time(w.t1))
      if pulsed then tip = tip .. "\nThrow on: " .. table.concat(pulsed, ", ") end
      ImGui.SetTooltip(ctx, tip .. "\nRight-click: Remove\n(hold the right button and sweep to take neighbouring words)")
    end
  end
  if st.rdrag then
    if ImGui.IsMouseDown(ctx, ImGui.MouseButton_Right) then
      -- sweeping past the top or bottom edge scrolls the word list
      local _, wy = ImGui.GetWindowPos(ctx)
      local _, wh = ImGui.GetWindowSize(ctx)
      local _, my = ImGui.GetMousePos(ctx)
      local step = 0
      if my < wy + 12 then step = -math.min(20, (wy + 12 - my) * 0.5)
      elseif my > wy + wh - 12 then step = math.min(20, (my - (wy + wh - 12)) * 0.5) end
      if step ~= 0 then
        ImGui.SetScrollY(ctx, math.max(0, math.min(ImGui.GetScrollMaxY(ctx), ImGui.GetScrollY(ctx) + step)))
      end
    else
      -- released: a plain right-click on a word outside the selection selects just that word
      if not st.rdrag.moved and not st.rdrag.keep then
        st.sel = { [st.rdrag.anchor] = true }
        st.anchor = st.rdrag.anchor
      end
      st.rdrag = nil
      sync_time_selection()
      ImGui.OpenPopup(ctx, "wordmenu")
    end
  end
  draw_word_menu()
end

---------------------------------------------------------------- word editor
local function draw_editor()
  if not st.edit or #st.words == 0 then return end
  ImGui.Separator(ctx)
  local idxs = {}
  for i in pairs(st.sel) do idxs[#idxs + 1] = i end
  table.sort(idxs)
  if #idxs ~= 1 then
    ImGui.TextDisabled(ctx, "Edit: select one word to change its text or timing.")
  else
    local i = idxs[1]
    local w = st.words[i]
    ImGui.SetNextItemWidth(ctx, 200)
    local rv, v = ImGui.InputText(ctx, "Text##edit", w.text)
    if rv and v ~= "" then w.text = v save_words() end
    local function nudge(label, field, delta)
      ImGui.SameLine(ctx)
      if ImGui.SmallButton(ctx, label .. "##" .. field) then
        w[field] = w[field] + delta
        W.sanitize(st.words)
        save_words()
        sync_time_selection()
      end
    end
    ImGui.AlignTextToFramePadding(ctx)
    ImGui.Text(ctx, "Start " .. fmt_time(w.t0))
    nudge("-10ms", "t0", -0.010) nudge("+10ms", "t0", 0.010)
    ImGui.SameLine(ctx, 0, 20)
    ImGui.Text(ctx, "End " .. fmt_time(w.t1))
    nudge("-10ms", "t1", -0.010) nudge("+10ms", "t1", 0.010)
    if ImGui.SmallButton(ctx, "Set from time selection") then
      local a, b = reaper.GetSet_LoopTimeRange(false, false, 0, 0, false)
      if b > a then w.t0, w.t1 = a, b W.sanitize(st.words) save_words() sync_time_selection() end
    end
    ImGui.SameLine(ctx)
    if ImGui.SmallButton(ctx, "Reset to whisper timing") and w.r0 then
      w.t0, w.t1 = w.r0, w.r1
      W.sanitize(st.words) save_words() sync_time_selection()
    end
    ImGui.SameLine(ctx)
    if ImGui.SmallButton(ctx, "Split") then
      local mid = (w.t0 + w.t1) / 2
      local a, b = w.text:match("^(%S+)%s+(.+)$")
      local nw = { text = b or (w.text .. "²"), t0 = mid, t1 = w.t1, r0 = mid, r1 = w.r1 }
      w.text, w.t1 = a or w.text, mid
      table.insert(st.words, i + 1, nw)
      save_words()
      sync_time_selection()
    end
    ImGui.SameLine(ctx)
    if i < #st.words and ImGui.SmallButton(ctx, "Merge with next") then
      local n = st.words[i + 1]
      w.text, w.t1, w.r1 = w.text .. " " .. n.text, n.t1, n.r1
      table.remove(st.words, i + 1)
      save_words()
      sync_time_selection()
    end
    ImGui.SameLine(ctx)
    if ImGui.SmallButton(ctx, "Delete") then
      table.remove(st.words, i)
      st.sel, st.anchor = {}, nil
      save_words()
    end
  end
  if ImGui.SmallButton(ctx, "Add word at time selection") then
    local a, b = reaper.GetSet_LoopTimeRange(false, false, 0, 0, false)
    if b > a then
      table.insert(st.words, { text = "new", t0 = a, t1 = b, r0 = a, r1 = b })
      W.sanitize(st.words)
      st.sel = {}
      save_words()
    else
      st.msg = "Make a time selection in REAPER first."
    end
  end
end

---------------------------------------------------------------- fade shape picker
-- A small picture of the chosen fade shape; clicking it opens the list of shapes (like REAPER's fade menu).
-- key = "fade_in_shape" or "fade_out_shape".
-- With `d` (the throw editor's draft) the picker changes that throw's own shape (an edit: it is written);
-- without it (right panel) it changes the setting used for new throws.
local function shape_picker(key, rising, d)
  local field = rising and "in_shape" or "out_shape"
  local own = d ~= nil
  local shape = own and d[field] or st.cfg[key]
  local names = rising and Fd.IN_NAMES or Fd.OUT_NAMES
  ImGui.PushID(ctx, key)
  local h = ImGui.GetFrameHeight(ctx)
  if ImGui.InvisibleButton(ctx, "##pick", 46, h) then ImGui.OpenPopup(ctx, "shapes") end
  local hovered = ImGui.IsItemHovered(ctx)
  local x0, y0 = ImGui.GetItemRectMin(ctx)
  local x1, y1 = ImGui.GetItemRectMax(ctx)
  local dl = ImGui.GetWindowDrawList(ctx)
  Fd.draw_icon(ImGui, dl, x0, y0, x1, y1, shape, rising, 0x303030FF, 0x5A4A30FF, 0xFFB040FF)
  ImGui.DrawList_AddRect(dl, x0, y0, x1, y1, hovered and 0xFFFFFFC0 or 0x808080A0)
  if hovered then
    ImGui.SetTooltip(ctx, (rising and "Fade-in shape: " or "Tail shape: ") .. (names[shape] or "?") .. "\nClick to change")
  end
  if ImGui.BeginPopup(ctx, "shapes") then
    for s = rising and 1 or 0, 7 do
      if ImGui.Selectable(ctx, "##s" .. s, s == shape, ImGui.SelectableFlags_None, 330, 28) then
        if own then d[field] = s else st.cfg[key] = s C.set(key, s) end
      end
      local a0, b0 = ImGui.GetItemRectMin(ctx)
      local _, b1 = ImGui.GetItemRectMax(ctx)
      local pdl = ImGui.GetWindowDrawList(ctx)
      Fd.draw_icon(ImGui, pdl, a0 + 2, b0 + 2, a0 + 72, b1 - 2, s, rising, 0xE0E0E0FF, 0xA8A8A8FF, 0x202020FF)
      ImGui.DrawList_AddText(pdl, a0 + 82, b0 + (b1 - b0) / 2 - 7, 0xFFFFFFFF, names[s])
    end
    ImGui.EndPopup(ctx)
  end
  ImGui.PopID(ctx)
end

---------------------------------------------------------------- returns (right)
-- One length setting: a note-value combo ("ms" = free) and, in ms mode, a slider.
local function len_row(label, key, max_ms, tip)
  local note = st.cfg[key .. "_note"]
  ImGui.PushID(ctx, key)
  ImGui.SetNextItemWidth(ctx, 62)
  if ImGui.BeginCombo(ctx, "##note", note) then
    for _, n in ipairs(Tm.NOTES) do
      if ImGui.Selectable(ctx, n[1], n[1] == note) then
        st.cfg[key .. "_note"] = n[1] C.set(key .. "_note", n[1])
      end
    end
    ImGui.EndCombo(ctx)
  end
  if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, "ms, or a note value that follows the project tempo") end
  ImGui.SameLine(ctx)
  if note == "ms" then
    ImGui.SetNextItemWidth(ctx, 140)
    local rv, v = ImGui.SliderDouble(ctx, label .. " (ms)", st.cfg[key .. "_ms"], 0, max_ms, "%.0f")
    if rv then st.cfg[key .. "_ms"] = v C.set(key .. "_ms", v) end
  else
    local spans = target_spans()
    local at = spans[1] and spans[1].t1 or reaper.GetCursorPosition()
    ImGui.AlignTextToFramePadding(ctx)
    ImGui.Text(ctx, string.format("%s = %.0f ms here", label, L(key, at) * 1000))
  end
  if tip and ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, tip) end
  ImGui.PopID(ctx)
end

-- Solo one return (mutes the source's other sends); again = undo. Only one solo at a time.
local function unsolo()
  if st.solo then S.unsolo(st.solo.src, st.solo.saved) st.solo = nil end
end
-- When the script ends: take away a live preview, undo a return Solo and the source Solo.
function M.shutdown()
  Pv.stop()
  unsolo()
  if src_solo_release() then reaper.UpdateArrange() end
end

local function toggle_solo(s)
  local again = st.solo and st.solo.src == st.src and st.solo.dest == s.dest
  unsolo()
  if not again then st.solo = { src = st.src, dest = s.dest, label = s.label, saved = S.solo_send(st.src, s.dest) } end
end

local function find_send(idx)
  for _, s in ipairs(st.sends) do if s.idx == idx then return s end end
  return st.sends[1]
end

-- "This throw": the throw in the throw editor, as values. Changing one changes that throw (heard while dragging,
-- written on release, one undo step each), exactly like dragging its handle in the editor.
-- A note value as a length (ms) of this throw, at the tempo where that length is: the start counts back from the
-- end of the word, hold forward from it, fade in from A, tail from C (as throw_for() does for new throws).
local function note_ms(d, key, note)
  local se = (d.sel and d.sel[2]) or d.c
  if key == "end_ms" then return Tm.length(note, 0, se, true) * 1000 end
  if key == "hold_ms" then return Tm.length(note, 0, se) * 1000 end
  if key == "fade_in_ms" then return Tm.length(note, 0, d.a) * 1000 end
  return Tm.length(note, 0, d.c) * 1000 -- tail_ms
end

-- The note value chosen for one of the throw's lengths, while the length still equals it; else "ms".
local function throw_note(d, key, cur)
  local n = d.notes and d.notes[key]
  if n and n ~= "ms" and math.abs(note_ms(d, key, n) - cur) < 0.5 then return n end
  return "ms"
end

local function draw_this_throw()
  local d = st.draft
  if not d then
    ImGui.TextWrapped(ctx, "No throw in the throw editor. Select a word, a run of words or a time selection.")
    return false
  end
  local s = find_send(st.wave_send)
  if not d.loaded then
    ImGui.TextWrapped(ctx, string.format("No throw here on %s.", s and s.label or "?"))
    ImGui.BeginDisabled(ctx, s == nil)
    if ImGui.Button(ctx, "Add throw##t") then st.add_throw = true end
    ImGui.EndDisabled(ctx)
    ImGui.SameLine(ctx)
    ImGui.TextDisabled(ctx, "(from the defaults), or drag across the waveform")
    return false
  end
  ImGui.TextColored(ctx, COL_PULSED, string.format("Throw on %s", s and s.label or "?"))
  local vals = Dv.values(d)
  local act = false
  local function done_item(tip)
    act = act or ImGui.IsItemActive(ctx)
    if tip and ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, tip) end
  end
  -- level: the slider's bottom (-60) is -inf, as in the editor; a lower level set in the editor is shown as it is
  local LV = -60
  local lv = vals.level_db
  ImGui.SetNextItemWidth(ctx, 140)
  local rv, v = ImGui.SliderDouble(ctx, "Send level (dB)##t", math.max(lv, LV), LV, 6,
    lv > LV and "%.1f" or Wv.fmt_db(lv), ImGui.SliderFlags_AlwaysClamp)
  if rv then Dv.set(d, "level_db", v <= LV + 1e-6 and Dv.DB_MIN or v) end
  done_item("Level of this throw (bottom = -inf). Same as dragging the orange level line.")
  -- each length: a note value that follows the project tempo where the throw is (or "ms"), and a slider.
  -- The note shown is the one chosen for this throw while its length still equals it (a drag makes it "ms").
  local function ms(label, key, lo, hi, tip)
    local cur = vals[key]
    local note = throw_note(d, key, cur)
    ImGui.PushID(ctx, key)
    ImGui.SetNextItemWidth(ctx, 62)
    if ImGui.BeginCombo(ctx, "##note", note) then
      for _, n in ipairs(Tm.NOTES) do
        if ImGui.Selectable(ctx, n[1], n[1] == note) then
          d.notes = d.notes or {}
          d.notes[key] = n[1]
          if n[1] ~= "ms" then Dv.set(d, key, note_ms(d, key, n[1])) end
        end
      end
      ImGui.EndCombo(ctx)
    end
    if ImGui.IsItemHovered(ctx) then
      ImGui.SetTooltip(ctx, "ms, or a note value that follows the project tempo here")
    end
    ImGui.SameLine(ctx)
    ImGui.SetNextItemWidth(ctx, 140)
    local r, nv = ImGui.SliderDouble(ctx, label .. "##t", cur, math.min(lo, cur), math.max(hi, cur),
      note ~= "ms" and ("%.0f ms = " .. note) or "%.0f")
    if r then Dv.set(d, key, nv) end
    done_item(tip)
    ImGui.PopID(ctx)
  end
  ms("Start (ms before word end)", "end_ms", 0, 1000,
    "Where the throw starts, counted back from the end of the word (or time selection). Same as handle A.")
  ms("Hold after word (ms)", "hold_ms", math.min(0, Dv.hold_min_ms(d)), 2000,
    "How long the throw stays open after the word ends (negative = closes before). Same as handle C.")
  ms("Fade in (ms)", "fade_in_ms", 0, 1000, "The throw rises over this time. Same as handle B.")
  ImGui.SameLine(ctx)
  shape_picker("fade_in_shape", true, d)
  ms("Tail / fade out (ms)", "tail_ms", 0, 4000, "The throw falls to silence over this time. Same as handle D.")
  ImGui.SameLine(ctx)
  shape_picker("fade_out_shape", false, d)
  if ImGui.Button(ctx, "Use as defaults") then
    st.cfg.level_db = math.max(-60, d.level_db)
    st.cfg.hold_ms = math.max(0, vals.hold_ms)
    st.cfg.fade_in_ms, st.cfg.fade_out_ms = vals.fade_in_ms, vals.tail_ms
    st.cfg.hold_note = throw_note(d, "hold_ms", vals.hold_ms)
    st.cfg.fade_in_note = throw_note(d, "fade_in_ms", vals.fade_in_ms)
    st.cfg.fade_out_note = throw_note(d, "tail_ms", vals.tail_ms)
    st.cfg.fade_in_shape, st.cfg.fade_out_shape = d.in_shape, d.out_shape
    for _, k in ipairs({ "level_db", "hold_ms", "fade_in_ms", "fade_out_ms", "hold_note", "fade_in_note", "fade_out_note", "fade_in_shape", "fade_out_shape" }) do C.set(k, st.cfg[k]) end
    st.msg = "Defaults for new throws set from this throw"
  end
  if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, "New throws will start like this one.") end
  return act
end

local function draw_defaults()
  local rv, v
  ImGui.TextDisabled(ctx, "New throws start from these (over the whole word or time selection).")
  ImGui.SetNextItemWidth(ctx, 140)
  rv, v = ImGui.SliderDouble(ctx, "Send level (dB)", st.cfg.level_db, -60, 6, "%.1f")
  if rv then st.cfg.level_db = v C.set("level_db", v) end
  len_row("Hold after word", "hold", 2000, "Keep the send open this long after the word ends.")
  len_row("Fade in", "fade_in", 1000, "The throw rises over this time (0 = hard edge).")
  ImGui.SameLine(ctx)
  shape_picker("fade_in_shape", true)
  len_row("Tail / fade out", "fade_out", 4000,
    "After the word (and Hold), the send fades down to silence over this time\ninstead of switching off.")
  ImGui.SameLine(ctx)
  shape_picker("fade_out_shape", false)
end

local function draw_returns()
  local spans, kind = target_spans()
  if kind == "words" then
    local a, b = sel_range()
    ImGui.Text(ctx, string.format("Target: %d word(s), %s – %s", sel_count(), fmt_time(a), fmt_time(b)))
  elseif kind then
    ImGui.Text(ctx, string.format("Target: time selection %s – %s", fmt_time(spans[1].t0), fmt_time(spans[1].t1)))
  else
    ImGui.TextDisabled(ctx, "Target: nothing selected")
  end
  local at = spans[1] and spans[1].t0 or reaper.GetCursorPosition()
  local bpm, num, den = Tm.tempo_at(at)
  ImGui.TextDisabled(ctx, string.format("Tempo here: %.1f BPM, %d/%d", bpm, num, den))
  ImGui.Separator(ctx)

  -- the throw in the editor, or the defaults for new ones (the editor's throw is shown whenever it changes)
  local act = false
  if ImGui.BeginTabBar(ctx, "settings_tabs") then
    local jump = st.draft ~= nil and st.tab_for ~= st.draft_tsig -- a new word / time selection: show its throw
    st.tab_for = st.draft_tsig
    if ImGui.BeginTabItem(ctx, "This throw", nil, jump and ImGui.TabItemFlags_SetSelected or ImGui.TabItemFlags_None) then
      act = draw_this_throw()
      ImGui.EndTabItem(ctx)
    end
    if ImGui.BeginTabItem(ctx, "Defaults for new throws") then
      draw_defaults()
      ImGui.EndTabItem(ctx)
    end
    ImGui.EndTabBar(ctx)
  end
  st.panel_active = act
  ImGui.Separator(ctx)
  local rv, v
  ImGui.SetNextItemWidth(ctx, 140)
  rv, v = ImGui.SliderDouble(ctx, "Edge ramp (ms)", st.cfg.ramp_ms, 0, 20, "%.1f")
  if rv then st.cfg.ramp_ms = v C.set("ramp_ms", v) end
  ImGui.SameLine(ctx)
  ImGui.SetNextItemWidth(ctx, 90)
  rv, v = ImGui.SliderDouble(ctx, "Play throw pre-roll (ms)", st.cfg.preroll_ms, 0, 4000, "%.0f")
  if rv then st.cfg.preroll_ms = v C.set("preroll_ms", v) end
  if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, "\"Play throw\" starts this long before the throw.") end
  ImGui.Separator(ctx)

  if st.solo and not reaper.ValidatePtr2(0, st.solo.src, "MediaTrack*") then st.solo = nil end
  if st.solo and st.solo.src ~= st.src then
    ImGui.TextColored(ctx, COL_PULSED, string.format("Solo on: %s → %s", S.track_label(st.solo.src), st.solo.label))
    ImGui.SameLine(ctx)
    if ImGui.SmallButton(ctx, "Unsolo") then unsolo() end
  end
  if not st.src then return end
  if #st.sends == 0 then
    ImGui.TextWrapped(ctx, "This track has no sends yet. Add one to an FX-return track below.")
  end
  local flags = ImGui.TableFlags_RowBg | ImGui.TableFlags_BordersInnerH
  if #st.sends > 0 and ImGui.BeginTable(ctx, "returns", 2, flags) then
    ImGui.TableSetupColumn(ctx, "Return", ImGui.TableColumnFlags_WidthStretch)
    ImGui.TableSetupColumn(ctx, "Apply", ImGui.TableColumnFlags_WidthFixed)
    for _, s in ipairs(st.sends) do
      ImGui.TableNextRow(ctx)
      ImGui.TableNextColumn(ctx)
      ImGui.PushID(ctx, tostring(s.idx))
      ImGui.AlignTextToFramePadding(ctx)
      ImGui.Text(ctx, s.label)
      if ImGui.IsItemHovered(ctx) then
        ImGui.SetTooltip(ctx, #s.fx > 0 and ("FX: " .. table.concat(s.fx, ", ")) or "No FX on this track")
      end
      local probs = st.wet[s.dest] or {}
      if #probs > 0 then
        ImGui.SameLine(ctx)
        ImGui.TextColored(ctx, COL_WARN, "not 100% wet")
        if ImGui.IsItemHovered(ctx) then
          local t = {}
          for _, pr in ipairs(probs) do t[#t + 1] = pr.text end
          ImGui.SetTooltip(ctx, "Dry signal passes through this return:\n" .. table.concat(t, "\n"))
        end
        local fixable = false
        for _, pr in ipairs(probs) do if pr.fixable then fixable = true end end
        if fixable then
          ImGui.SameLine(ctx)
          if ImGui.SmallButton(ctx, "Make 100% wet") then S.make_wet(s.dest) refresh(true) end
        end
      end
      ImGui.TableNextColumn(ctx)
      local soloed = st.solo and st.solo.src == st.src and st.solo.dest == s.dest
      if soloed then ImGui.PushStyleColor(ctx, ImGui.Col_Button, 0xC8A020FF) end
      if ImGui.Button(ctx, "Solo") then toggle_solo(s) end
      if soloed then ImGui.PopStyleColor(ctx) end
      if ImGui.IsItemHovered(ctx) then
        ImGui.SetTooltip(ctx, soloed and "Soloed: only this return is heard (with the dry track). Click to undo." or
          "Hear only this return (with the dry track): mutes this track's other sends\n" ..
          "until you click again or close the Throw Editor.")
      end
      ImGui.SameLine(ctx)
      ImGui.BeginDisabled(ctx, #spans == 0)
      if ImGui.Button(ctx, "Remove") then do_remove(s) end
      if ImGui.IsItemHovered(ctx) then
        ImGui.SetTooltip(ctx, "Remove the throws on this return from the selected words (or time selection)")
      end
      ImGui.EndDisabled(ctx)
      ImGui.PopID(ctx)
    end
    ImGui.EndTable(ctx)
  end
  ImGui.Spacing(ctx)
  ImGui.SetNextItemWidth(ctx, -1)
  if ImGui.BeginCombo(ctx, "##add", "Add send to a return track…") then
    for _, tr in ipairs(S.candidates(st.src)) do
      if ImGui.Selectable(ctx, S.track_label(tr) .. "##add" .. tostring(tr)) then
        S.add_send(st.src, tr)
        refresh(true)
      end
    end
    ImGui.EndCombo(ctx)
  end
end

---------------------------------------------------------------- throw editor (waveform, bottom left)

-- Build the draft throw from the target + settings (called when either changes, or on "Reset").
-- If the target has a throw in the editor's return lane, it is loaded as the lane has it now (handles, level,
-- shapes, points: read from the lane, so changes made in REAPER are there) to be edited from there; `new` = ignore it.
-- d.applied = {a, d, lo_in, lo_out}: where that throw's points are in the lane and the lane's level at its ends.
local function reset_draft(new)
  Pv.stop() -- a drag preview goes: the lane is read as it really is
  local keep_view = st.keep_view
  st.keep_view = nil
  st.base_key = nil  -- the next frame takes the new draft as "what is in the envelope" (nothing is written)
  local spans = target_spans()
  if #spans ~= 1 then st.draft = nil return end
  local s = find_send(st.wave_send)
  local env = s and S.peek_env(st.src, s.idx)
  st.lane_sig = Rb.signature(env)
  local rec = (not new and env) and Th.find(st.src, s.dest, env, spans[1].t0, spans[1].t1, st.cfg.ramp_ms / 1000) or nil
  if rec then
    rec.loaded = true
    rec.applied = { a = rec.span[1], d = rec.span[2], lo_in = rec.lo_in, lo_out = rec.lo_out }
    st.draft = rec
  else
    local th = throw_for(spans[1])
    st.draft = { a = th.t0, b = th.t0 + th.fade_in, c = th.t1, d = th.t1 + th.fade_out, level_db = st.cfg.level_db,
      in_shape = st.cfg.fade_in_shape, out_shape = st.cfg.fade_out_shape, pts = {},
      notes = { hold_ms = st.cfg.hold_note, fade_in_ms = st.cfg.fade_in_note, tail_ms = st.cfg.fade_out_note } }
  end
  st.draft.sel = { spans[1].t0, spans[1].t1 }
  st.view_set = true
  -- picked in the waveform (or a time selection made there): the view stays if the throw fits in it
  if keep_view and math.min(spans[1].t0, st.draft.a) >= st.view0 and st.draft.d <= st.view1 then return end
  local v0, v1 = math.min(spans[1].t0, st.draft.a) - 0.4, st.draft.d + 0.6
  if v1 - v0 < 1.5 then local m = (v0 + v1) / 2 v0, v1 = m - 0.75, m + 0.75 end
  st.view0, st.view1 = math.max(0, v0), v1
end

local function draft_signature()
  local idxs = {}
  for i in pairs(st.sel) do idxs[#idxs + 1] = i end
  table.sort(idxs)
  local a, b = own_tsel()
  if not a then a, b = 0, 0 end
  local target = table.concat({ table.concat(idxs, ","), #idxs == 0 and string.format("%.4f-%.4f", a, b) or "",
    tostring(st.src), tostring(st.wave_send) }, "|")
  local parts = { target }
  for _, k in ipairs({ "level_db", "hold_ms", "fade_in_ms", "fade_out_ms", "hold_note", "fade_in_note", "fade_out_note", "fade_in_shape", "fade_out_shape" }) do parts[#parts + 1] = tostring(st.cfg[k]) end
  return table.concat(parts, "|"), target
end

-- Top of REAPER's volume envelope lanes: Preferences > Editing Behavior > Envelope Display > "Volume envelope range"
-- (choices -inf..+0dB / +6dB / +12dB / +24dB), stored in the ini setting "volenvrange" (not documented).
-- Only confirmed values are mapped: on macOS (REAPER 7.61), volenvrange = 2 while the preference shows -inf..+6dB
-- Any other value draws up to +6 dB and is reported (second return value) instead of guessed.
local RANGE_TOP = { [2] = 6 }
local function env_top_db()
  if not reaper.get_config_var_string then return 6, nil end
  local ok, v = reaper.get_config_var_string("volenvrange")
  local top = ok and RANGE_TOP[tonumber(v) or -1]
  if top then return top, nil end
  return 6, ok and v or "?"
end

-- Write the draft into the send's lane (one undo step), in place of the throw it was loaded from: only that throw's
-- points change (sends.replace), so nothing made in REAPER outside it is touched. The draft is linked to its words.
local function commit(d, s)
  Pv.stop()
  local desc = string.format("Throw Editor: throw → %s", s.label)
  local ramp = st.cfg.ramp_ms / 1000
  local old = d.applied and { d.applied.a, d.applied.d } or nil
  if S.edit(st.src, s.idx, old, S.from_draft(d), ramp, desc) then
    Th.link(st.src, s.dest, d)
    local ea, eb = S.edges(d.a, d.c, ramp, d.b - d.a, d.d - d.c)
    local env = S.peek_env(st.src, s.idx)
    local _, lo_in = reaper.Envelope_Evaluate(env, ea, 48000, 1)
    local _, lo_out = reaper.Envelope_Evaluate(env, eb, 48000, 1)
    local mode = reaper.GetEnvelopeScalingMode(env)
    d.loaded = true
    d.applied = { a = ea, d = eb, lo_in = reaper.ScaleFromEnvelopeMode(mode, lo_in),
      lo_out = reaper.ScaleFromEnvelopeMode(mode, lo_out) }
    st.lane_sig = Rb.signature(env)
    st.msg = desc:gsub("^Throw Editor: ", "") .. " (written)"
  else
    st.msg = "Could not get the send's volume envelope."
  end
  refresh(true)
end

-- Delete one throw (right-click > Delete throw in the throw editor): its points are taken out of the lane, which
-- runs straight from its level at the throw's first point to its level at the last (a throw whose tail it started
-- in gets that tail back), one undo step. r = the draft being edited or another throw on the return.
local function delete_throw(r, s)
  Pv.stop()
  local ramp = st.cfg.ramp_ms / 1000
  local old = r.applied and { r.applied.a, r.applied.d } or (r.span and { r.span[1], r.span[2] })
  if not old then return end
  local env = S.peek_env(st.src, s.idx)
  local left, right -- a throw whose tail it starts in, a throw starting in its tail
  for _, t in ipairs(env and Th.list(st.src, s.dest, env, old[1] - 1e-6, old[2] + 1e-6, ramp) or {}) do
    if math.abs(t.span[2] - old[1]) < 1e-6 and t.span[1] < old[1] then left = t end
    if math.abs(t.span[1] - old[2]) < 1e-6 and t.span[2] > old[2] then right = t end
  end
  local desc = string.format("Throw Editor: delete throw → %s", s.label)
  if S.delete(st.src, s.idx, old, left, right, ramp, desc) then
    st.msg = desc:gsub("^Throw Editor: ", "")
  else
    st.msg = "Could not get the send's volume envelope."
  end
  if r == st.draft then -- the throw editor reloads (no throw there now); another throw just goes from the waveform
    st.draft_sig, st.draft_tsig = nil, nil
    st.keep_view = true
  end
  refresh(true)
end

local function draw_wave_panel()
  if not st.src then Pv.stop() return end
  -- A new target reloads the editor. Changed defaults (right panel, "Defaults for new throws") only remake a
  -- New throw: a throw already in the envelope keeps its own values.
  local editing = Wv.dragging or Wv.rdrag or st.panel_active
  local sig, tsig = draft_signature()
  if sig ~= st.draft_sig and not editing then
    local keep = tsig == st.draft_tsig and st.draft and st.draft.loaded
    st.draft_sig, st.draft_tsig = sig, tsig
    if not keep then reset_draft() end
  end

  ImGui.AlignTextToFramePadding(ctx)
  ImGui.Text(ctx, "Throw editor")
  ImGui.SameLine(ctx)
  local s = find_send(st.wave_send)
  ImGui.SetNextItemWidth(ctx, 170)
  if ImGui.BeginCombo(ctx, "##wsend", s and s.label or "(no sends)") then
    for _, x in ipairs(st.sends) do
      if ImGui.Selectable(ctx, x.label .. "##ws" .. x.idx, s == x) then st.wave_send = x.idx end
    end
    ImGui.EndCombo(ctx)
  end
  ImGui.SameLine(ctx)
  ImGui.BeginDisabled(ctx, st.draft == nil or s == nil)
  if ImGui.Button(ctx, "Play throw") then audition(st.draft.a) end
  if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, "Play from the pre-roll before the throw") end
  ImGui.SameLine(ctx)
  if ImGui.Button(ctx, "Reset") then
    local old = st.draft and st.draft.loaded and st.draft.applied
    reset_draft(true)
    if old and st.draft then -- replace the written throw with one from the settings right away
      st.draft.applied = old
      commit(st.draft, s)
      st.base_key = nil
    end
  end
  if ImGui.IsItemHovered(ctx) then
    ImGui.SetTooltip(ctx, "Replace this throw with one made from the settings on the right\n(removes your points; Cmd+Z undoes)")
  end
  ImGui.EndDisabled(ctx)
  ImGui.SameLine(ctx)
  local playing = (reaper.GetPlayState() & 1) == 1
  if playing then
    if ImGui.Button(ctx, "Stop") then reaper.OnStopButton() end
  else
    if ImGui.Button(ctx, "Play") then reaper.OnPlayButton() end
    if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, "Play from the edit cursor (white line)") end
  end
  ImGui.SameLine(ctx)
  -- REAPER's Repeat (transport loop button): read every frame, so both always show the same
  local looping = reaper.GetSetRepeat(-1) == 1
  if looping then ImGui.PushStyleColor(ctx, ImGui.Col_Button, 0x3C6496FF) end
  if ImGui.Button(ctx, "Loop") then reaper.GetSetRepeat(2) end -- (> 1 = toggle)
  if looping then ImGui.PopStyleColor(ctx) end
  if ImGui.IsItemHovered(ctx) then
    -- 40621 = Options: Toggle loop points linked to time selection (found with kbd_getTextFromCmd, REAPER 7.61)
    local linked = reaper.GetToggleCommandState(40621) ~= 0
    local where = linked and "between the time-selection tabs" or "between REAPER's loop points (not linked to the time selection)"
    ImGui.SetTooltip(ctx, (looping and "Loop is on: playback repeats " .. where .. ".\nClick to switch it off."
      or "Loop playback " .. where .. ".") .. "\nSame as the Repeat button in REAPER's transport.")
  end
  ImGui.SameLine(ctx)
  local rv, v = ImGui.Checkbox(ctx, "Snap to grid", st.cfg.snap)
  if rv then st.cfg.snap = v C.set("snap", v) end
  if ImGui.IsItemHovered(ctx) then ImGui.SetTooltip(ctx, "Handles snap to REAPER's grid (follows the project tempo).") end
  ImGui.SameLine(ctx)
  rv, v = ImGui.Checkbox(ctx, "Auto-scroll", st.cfg.autoscroll)
  if rv then st.cfg.autoscroll = v C.set("autoscroll", v) end
  if ImGui.IsItemHovered(ctx) then
    ImGui.SetTooltip(ctx, "The waveform follows playback (a page at a time) and jumps to the edit cursor\n" ..
      "when it is moved elsewhere (e.g. by clicking REAPER's timeline).\nUntick to keep the waveform where it is.")
  end

  local d = st.draft
  if not d or not s then Pv.stop() end
  if st.add_throw then -- "Add throw" (here or in "This throw" on the right): the new throw as it is, one undo step
    st.add_throw = nil
    if d and not d.loaded and s then
      commit(d, s)
      st.base_key = nil
    end
  end
  if not d then
    ImGui.TextDisabled(ctx, "Select one word, a run of neighbouring words, or Shift+drag a time selection in the ruler " ..
      "above the waveform to shape a throw here. (Time selections made in REAPER are left alone.)")
    if not st.view_set then -- nothing shown yet: start around the edit cursor
      local cur = reaper.GetCursorPosition()
      st.view0 = math.max(0, cur - 0.5)
      st.view1, st.view_set = st.view0 + 3, true
    end
  elseif not d.loaded then
    -- no throw on this word / time selection: nothing is drawn until one is added
    ImGui.AlignTextToFramePadding(ctx)
    ImGui.TextDisabled(ctx, string.format("No throw here on %s.", s and s.label or "?"))
    ImGui.SameLine(ctx)
    ImGui.BeginDisabled(ctx, s == nil)
    if ImGui.Button(ctx, "Add throw") then st.add_throw = true end
    ImGui.EndDisabled(ctx)
    if ImGui.IsItemHovered(ctx) then
      ImGui.SetTooltip(ctx, "Write a throw over the whole word (or time selection), made from\n" ..
        "\"Defaults for new throws\" on the right. Cmd+Z undoes.")
    end
    ImGui.SameLine(ctx)
    ImGui.TextDisabled(ctx, "or drag across the waveform to draw one")
  else
    ImGui.AlignTextToFramePadding(ctx)
    ImGui.Text(ctx, "Fade-in shape")
    ImGui.SameLine(ctx)
    shape_picker("fade_in_shape", true, d)
    ImGui.SameLine(ctx, 0, 18)
    ImGui.Text(ctx, "Tail shape")
    ImGui.SameLine(ctx)
    shape_picker("fade_out_shape", false, d)
    local npts = #(d.pts or {})
    ImGui.SameLine(ctx, 0, 18)
    if npts > 0 then
      if ImGui.SmallButton(ctx, string.format("Clear points (%d)", npts)) then d.pts = {} end
    else
      ImGui.TextDisabled(ctx, "Double-click the orange line to add a point")
    end
    ImGui.TextColored(ctx, COL_PULSED, string.format("Throw on %s", s and s.label or "?"))
    if ImGui.IsItemHovered(ctx) then
      ImGui.SetTooltip(ctx, "This is the throw in the envelope, as you last left it.\n" ..
        "Every change here is written straight away (one undo step each; Cmd+Z undoes).\n" ..
        "Right-click it in the waveform to delete it.")
    end
    ImGui.SameLine(ctx)
    ImGui.TextDisabled(ctx, string.format("start %s · open %.0f ms · until %s · tail %.0f ms (%.2f beats) · level %s dB",
      fmt_time(d.a), (d.c - d.a) * 1000, fmt_time(d.c), (d.d - d.c) * 1000, Tm.qn_between(d.c, d.d), Wv.fmt_db(d.level_db)))
  end
  local env = s and S.peek_env(st.src, s.idx) or nil
  local top_db, unknown_range = env_top_db()
  if unknown_range then
    ImGui.TextDisabled(ctx, string.format("(REAPER's Volume envelope range setting %s is not known to Throw Editor yet: " ..
      "drawing up to +6 dB)", unknown_range))
  end
  -- the send envelope's scaling (read only; the envelope is not activated here)
  local senv = s and reaper.GetTrackSendInfo_Value(st.src, 0, s.idx, "P_ENV:<VOLENV")
  if d then d.mode = (senv and reaper.ValidatePtr2(0, senv, "TrackEnvelope*")) and reaper.GetEnvelopeScalingMode(senv) or 1 end
  -- the send's level around the draft (its baseline), as writing it will find it (sends.levels_for): inside the
  -- throw it was loaded from, the lane's level at that throw's ends; a live preview is skipped over
  if d then
    local ramp = st.cfg.ramp_ms / 1000
    local ea, eb = S.edges(d.a, d.c, ramp, d.b - d.a, d.d - d.c)
    d.lo_in, d.lo_out = S.levels_for(env, ea, eb, d.applied, Pv.span() and { Pv.span() } or nil)
  end
  -- Auto-scroll (page jumps), not while something is being dragged:
  --  * playback: when the play line leaves the page it was on (runs off the right edge, loops or jumps back), or
  --    playback starts outside the view. A word clicked elsewhere during playback stays in view until then.
  --    Less than a page before the view (e.g. the pre-roll of "Play throw") it is left to run into the view.
  --  * the edit cursor was moved outside the view (e.g. a click in REAPER's timeline).
  --  * playback stopped (not paused): back to the edit cursor, as REAPER's arrange view does. Not after "Play
  --    throw" (its pre-roll start is the edit cursor; the view stays on the throw being edited).
  local cur = reaper.GetCursorPosition()
  local running = (reaper.GetPlayState() & 3) ~= 0 -- playing or paused
  local stopped = st.was_running and not running
  st.was_running = running
  local after_audition = stopped and st.audition_cur and math.abs(cur - st.audition_cur) < 1e-9
  if stopped then st.audition_cur = nil end -- the next playback from here is the user's own
  if st.cfg.autoscroll and not (Wv.dragging or Wv.rdrag or st.panel_active) then
    if stopped and not after_audition then
      st.view0, st.view1 = Wv.follow(st.view0, st.view1, cur)
    end
    if playing then
      local pp = reaper.GetPlayPosition()
      local inside = pp >= st.view0 and pp <= st.view1
      local coming = pp < st.view0 and st.view0 - pp <= st.view1 - st.view0
      if not inside and not coming and (st.pp_was_in or not st.was_playing) then
        st.view0, st.view1 = Wv.follow(st.view0, st.view1, pp)
      end
    end
    if st.last_cursor and math.abs(cur - st.last_cursor) > 1e-9 then
      st.view0, st.view1 = Wv.follow(st.view0, st.view1, cur)
    end
  end
  st.last_cursor, st.was_playing = cur, playing
  if playing then
    local pp = reaper.GetPlayPosition()
    st.pp_was_in = pp >= st.view0 and pp <= st.view1
  end
  local ta, tb = reaper.GetSet_LoopTimeRange(false, false, 0, 0, false)
  -- throws on this return that can be clicked in the waveform (not the one being edited); looked up again when the
  -- view, the return or the project changes, and at least every 0.5 s
  local others = {}
  if s and env then
    local key = table.concat({ tostring(st.src), s.idx, string.format("%.3f %.3f", st.view0, st.view1),
      reaper.GetProjectStateChangeCount(0) }, "|")
    local now = reaper.time_precise()
    if key ~= st.vt_key or now - (st.vt_t or 0) > 0.5 then
      st.vt_key, st.vt_t = key, now
      st.vt_list = Th.list(st.src, s.dest, env, st.view0, st.view1, st.cfg.ramp_ms / 1000)
    end
    for _, r in ipairs(st.vt_list or {}) do
      local mine = d and ((r.sel and d.sel and math.abs(r.sel[1] - d.sel[1]) < 1e-6 and math.abs(r.sel[2] - d.sel[2]) < 1e-6)
        or (d.applied and math.abs(r.span[1] - d.applied.a) < 1e-6 and math.abs(r.span[2] - d.applied.d) < 1e-6))
      if not mine then others[#others + 1] = r end
    end
  end
  Wv.draw({ ImGui = ImGui, ctx = ctx, track = st.src, words = st.words, view0 = st.view0, view1 = st.view1,
    draft = d, draft_hidden = d ~= nil and not d.loaded, env = env, throws = others, sel = tb > ta and { ta, tb } or nil, snap = st.cfg.snap, top_db = top_db,
    is_mac = P.is_mac, height = math.max(80, select(2, ImGui.GetContentRegionAvail(ctx)) - 4) })
  -- the ruler's tabs set REAPER's time selection, live while dragging (the loop points follow it when REAPER's
  -- "loop points linked to time selection" is on, as by default). The selected words are let go, so the time
  -- selection becomes what the editor and the buttons act on.
  if Wv.sel_drag then
    set_tsel(Wv.sel_drag[1], Wv.sel_drag[2])
    if next(st.sel) then st.sel, st.anchor = {}, nil end
  end
  -- hand scroll in the ruler: the waveform moves with the mouse
  if Wv.pan_view then st.view0, st.view1 = Wv.pan_view[1], Wv.pan_view[2] Wv.pan_view = nil end
  -- mouse wheel over the throw editor: zoom / scroll as REAPER's arrange view does
  if Wv.wheel_view then st.view0, st.view1 = Wv.wheel_view[1], Wv.wheel_view[2] Wv.wheel_view = nil end
  -- a word's name clicked in the waveform: select it, as a click in the lyrics does; the view stays
  if Wv.word_click then
    local i = Wv.word_click
    Wv.word_click = nil
    if st.words[i] then
      click_word(i, true)
      st.scroll_to_word = i
      st.keep_view = true
      st.draft_sig, st.draft_tsig = draft_signature()
      reset_draft()
      return
    end
  end
  -- right-click > Delete throw in the waveform
  if Wv.delete then
    local r = Wv.delete
    Wv.delete = nil
    if s then delete_throw(r, s) end
    return
  end
  -- a throw clicked in the waveform: its words (or its time selection) become the target, so it is loaded here
  if Wv.pick then
    local r = Wv.pick
    Wv.pick = nil
    local sa, sb = (r.sel and r.sel[1]) or r.a, (r.sel and r.sel[2]) or r.c
    st.sel, st.anchor = {}, nil
    for i, w in ipairs(st.words) do -- the run of words the throw was made for, if it was made for words
      if math.abs(w.t0 - sa) < 1e-6 then
        for j = i, #st.words do
          if math.abs(st.words[j].t1 - sb) < 1e-6 then
            for k = i, j do st.sel[k] = true end
            st.anchor = i
            break
          end
          if st.words[j].t1 > sb then break end
        end
        break
      end
    end
    set_tsel(sa, sb)
    st.keep_view = true
    st.draft_sig, st.draft_tsig = draft_signature()
    reset_draft()
    return -- the loaded throw is taken as it is next frame (nothing is written)
  end
  if Wv.sel_done then
    local r = Wv.sel_done
    Wv.sel_done = nil
    set_tsel(r[1], r[2])
    if next(st.sel) then st.sel, st.anchor = {}, nil end
    st.keep_view = true
    st.draft_sig, st.draft_tsig = draft_signature()
    reset_draft()
    return -- the new draft is taken as it is next frame (nothing is written)
  end
  -- Changes are written as they are made: while dragging, a live preview (heard straight away, no undo point);
  -- on release (or any other change: shape, deleted point...) the throw is written for real as one undo step.
  if s and d then
    local ramp = st.cfg.ramp_ms / 1000
    local key = Pv.key(d, ramp, s.idx)
    if not st.base_key then st.base_key = key end
    if Wv.dragging or st.panel_active then -- (re-read: a drag may have started in Wv.draw this frame)
      if key ~= st.base_key or Pv.active() then
        Pv.update(st.src, s.idx, s.dest, d, ramp, key, 0.04)
      end
    elseif Wv.rdrag then -- the time selection is being moved: the editor follows when it is let go
    elseif key ~= st.base_key then
      commit(d, s)
      st.base_key = Pv.key(d, ramp, s.idx)
    else
      if Pv.active() then Pv.stop() end -- a drag that ended where it started
      -- The lane changed in REAPER (points moved, the baseline ridden, Undo/Redo...): show what it has now. Checked
      -- often and cheaply (the lane's signature); the throw is read again only when the lane really changed, and
      -- the draft is replaced only if the throw there is not what the editor shows (so a throw just written here
      -- stays as it was drawn). Nothing is written.
      local now = reaper.time_precise()
      if now - (st.sync_check or 0) > 0.15 then
        st.sync_check = now
        local env = S.peek_env(st.src, s.idx)
        local sig = Rb.signature(env)
        if sig ~= st.lane_sig then
          st.lane_sig = sig
          local sp = target_spans()[1]
          local rec = sp and env and Th.find(st.src, s.dest, env, sp.t0, sp.t1, ramp)
          if (d.loaded and (not rec or not Th.same(rec, d))) or (not d.loaded and rec) then
            local v0, v1 = st.view0, st.view1
            reset_draft()
            st.view0, st.view1 = v0, v1
          elseif rec and d.loaded then
            d.applied = { a = rec.span[1], d = rec.span[2], lo_in = rec.lo_in, lo_out = rec.lo_out }
          end
          refresh(true)
        end
      end
    end
  end
end

-- A throw's top (hold) or the baseline next to it dragged in REAPER's lane: REAPER moves just the two points of that
-- segment, so the throw's fades keep their old points and get a kink. Throw Editor's throws whose fades are like
-- that (readback `moved`) are drawn again with their shapes between the new levels, as one undo step ("throws
-- follow"), so the lane stays smooth. Only once REAPER has finished the edit: an edit in REAPER ends with an undo
-- point, which changes the project's state count (measured: envelope changes without an undo point, as during a
-- drag, do not), so nothing is written while the mouse is still down. Not again for a lane state already followed
-- once (Cmd+Z of the follow brings that state back and it stays).
local function follow_lane_edits()
  if not st.src or Wv.dragging or Wv.rdrag or st.panel_active or Pv.active() then return end
  local now = reaper.time_precise()
  if now - (st.lane_follow_t or 0) < 0.15 then return end
  st.lane_follow_t = now
  st.lane_follow = st.lane_follow or {}
  st.lane_followed = st.lane_followed or {}
  local count = reaper.GetProjectStateChangeCount(0)
  local ramp = st.cfg.ramp_ms / 1000
  for _, s in ipairs(st.sends or {}) do
    local env = S.peek_env(st.src, s.idx)
    if env then
      local k = tostring(env)
      local sig = Rb.signature(env)
      local f = st.lane_follow[k]
      if not f then
        st.lane_follow[k] = { sig = sig, count = count }
      elseif sig == f.sig then
        f.count = count
      elseif count ~= f.count then -- the lane changed and REAPER has made an undo point since: the edit is done
        if not st.lane_followed[sig] then
          local moved = {}
          for _, t in ipairs(Th.list(st.src, s.dest, env, -math.huge, math.huge, ramp)) do
            if t.moved and t.linked then moved[#moved + 1] = t end
          end
          if #moved > 0 then
            st.lane_followed[sig] = true
            S.redraw_many(st.src, { { idx = s.idx, throws = moved } }, ramp,
              string.format("Throw Editor: %d %s follow the new level → %s", #moved, #moved == 1 and "throw" or "throws", s.label))
            sig, count = Rb.signature(env), reaper.GetProjectStateChangeCount(0)
            st.lane_followed[sig] = true
          end
        end
        f.sig, f.count = sig, count
      end
    end
  end
end

-- Cmd+Z / Cmd+Shift+Z (Ctrl+Z / Ctrl+Shift+Z or Ctrl+Y on Windows and Linux) while this window has the keyboard:
-- REAPER does not get keys typed into a ReaImGui window, so its Undo / Redo is called from here. Shortcut() only
-- fires when this window is focused and no text field is being typed in (a text field keeps its own undo). Not in
-- the middle of a drag: the change being dragged is written (one undo step) when it is let go.
local function undo_keys()
  if Wv.dragging or Wv.rdrag or st.panel_active then return end
  local undo = ImGui.Shortcut(ctx, ImGui.Mod_Ctrl | ImGui.Key_Z)
  local redo = ImGui.Shortcut(ctx, ImGui.Mod_Ctrl | ImGui.Mod_Shift | ImGui.Key_Z)
    or ImGui.Shortcut(ctx, ImGui.Mod_Ctrl | ImGui.Key_Y)
  if not (undo or redo) then return end
  if Pv.active() then Pv.stop() end
  if undo then reaper.Undo_DoUndo2(0) else reaper.Undo_DoRedo2(0) end
  reaper.UpdateArrange()
  st.undo_check = nil -- the throw editor shows the version in the envelope now, on the next frame
end

---------------------------------------------------------------- main
function M.init(imgui)
  ImGui = imgui
  ctx = ImGui.CreateContext("Throw Editor")
  load_cfg()
  if reaper.CountSelectedTracks(0) > 0 then set_source(reaper.GetSelectedTrack(0, 0)) end
end

-- One frame. Returns false when the window was closed.
function M.frame()
  -- follow REAPER's track selection
  if st.follow and reaper.CountSelectedTracks(0) > 0 then
    local tr = reaper.GetSelectedTrack(0, 0)
    if tr ~= st.src then set_source(tr) end
  end
  -- background transcription
  if st.job and not st.job.done then
    st.job:tick()
    st.msg = st.job.status
    if st.job.done and st.job.ok and st.job.track == st.src then
      st.words, st.meta = W.load(st.src)
      st.words = st.words or {}
      st.sel, st.anchor = {}, nil
      st.state_count = -1
    end
  end
  refresh(false)
  follow_lane_edits()
  -- Selected words stay selected when the time selection is changed in REAPER (e.g. over the whole song, to ride
  -- the send's baseline): only choices made in Throw Editor (the lyrics, the throw editor) change the target.

  ImGui.SetNextWindowSize(ctx, 1000, 680, ImGui.Cond_FirstUseEver)
  local visible, open = ImGui.Begin(ctx, "Throw Editor", true)
  if visible then
    undo_keys()
    draw_top()
    draw_settings()
    local avail_w = ImGui.GetContentRegionAvail(ctx)
    local right_w = math.max(330, avail_w * 0.42)
    local left_w = avail_w - right_w - 8
    local _, avail_h = ImGui.GetContentRegionAvail(ctx)
    local wave_h = math.max(170, avail_h * 0.42)
    ImGui.BeginGroup(ctx)
    if ImGui.BeginChild(ctx, "words", left_w, avail_h - wave_h - 4, ImGui.ChildFlags_Borders) then
      draw_words()
      draw_editor()
      ImGui.EndChild(ctx)
    end
    -- the wheel over the throw editor zooms / scrolls its timeline, not this panel or the window
    if ImGui.BeginChild(ctx, "wave", left_w, 0, ImGui.ChildFlags_Borders,
        ImGui.WindowFlags_NoScrollWithMouse | ImGui.WindowFlags_NoScrollbar) then
      draw_wave_panel()
      ImGui.EndChild(ctx)
    end
    ImGui.EndGroup(ctx)
    ImGui.SameLine(ctx)
    if ImGui.BeginChild(ctx, "returns", 0, 0, ImGui.ChildFlags_Borders) then
      draw_returns()
      ImGui.EndChild(ctx)
    end
    ImGui.End(ctx)
  end
  return open
end

return M
