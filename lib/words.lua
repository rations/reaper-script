-- Throw Editor: the word list of a track (text + project-time start/end), its cache in the project,
-- loudness-based refinement of word boundaries, and MIDI note/lyric segments.

local json = require("json")

local M = {}
local EXT = "VocalFX" -- storage name in projects (kept from the script's first name, so saved data loads)
local MIN_LEN = 0.030 -- seconds; no word is shorter than this

-- Word: { text=string, t0=number, t1=number, r0=number, r1=number }  (r0/r1 = raw whisper times, for "reset")

function M.track_guid(track)
  return reaper.GetTrackGUID(track)
end

-- Cache: one JSON blob per source track in the project file (SetProjExtState), so a project transcribed on one
-- machine shows its lyrics on every machine without re-running whisper.
function M.load(track)
  local ok, s = reaper.GetProjExtState(0, EXT, "words:" .. M.track_guid(track))
  if ok == 0 or s == "" then return nil end
  local good, data = pcall(json.decode, s)
  if not good or type(data) ~= "table" or type(data.words) ~= "table" then return nil end
  return data.words, data
end

function M.save(track, words, meta)
  local data = { v = 1, words = words, source = meta and meta.source or nil, model = meta and meta.model or nil }
  reaper.SetProjExtState(0, EXT, "words:" .. M.track_guid(track), json.encode(data))
  reaper.MarkProjectDirty(0)
end

function M.clear(track)
  reaper.SetProjExtState(0, EXT, "words:" .. M.track_guid(track), "")
  reaper.MarkProjectDirty(0)
end

function M.sort(words)
  table.sort(words, function(a, b) return a.t0 < b.t0 end)
end

-- Parse whisper.cpp -ojf JSON (with -ml 1 -sow: one word per segment) into words, in project time.
-- item_pos: project position of the item; item_len: its length (words beyond it are dropped).
function M.from_whisper_json(text, item_pos, item_len)
  local ok, data = pcall(json.decode, text)
  if not ok or type(data) ~= "table" or type(data.transcription) ~= "table" then
    return nil, "could not read whisper output"
  end
  local out = {}
  for _, seg in ipairs(data.transcription) do
    local w = (seg.text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    -- skip empty segments and whisper's non-speech markers like [BLANK_AUDIO] or (music)
    if w ~= "" and not w:match("^%[.*%]$") and not w:match("^%(.*%)$") and seg.offsets then
      local a, b = seg.offsets.from / 1000, seg.offsets.to / 1000
      if a < item_len then
        b = math.min(b, item_len)
        local wd = { text = w, t0 = item_pos + a, t1 = item_pos + b, r0 = item_pos + a, r1 = item_pos + b }
        -- DTW time of the word's first real token (centiseconds; -1 when DTW was not computed).
        -- whisper.h: "roughly corresponds to the moment in audio in which the token was output".
        for _, tok in ipairs(seg.tokens or {}) do
          if tok.t_dtw and tok.t_dtw >= 0 and not tostring(tok.text):match("^%[_") then
            wd.anchor = item_pos + tok.t_dtw / 100
            break
          end
        end
        out[#out + 1] = wd
      end
    end
  end
  return out
end

-- Make word times valid: sorted, non-overlapping, at least MIN_LEN long (whisper can give zero-length words).
function M.sanitize(words)
  M.sort(words)
  -- One forward pass: each word is made valid against the (already valid) word before it.
  for i, w in ipairs(words) do
    if w.t1 - w.t0 < MIN_LEN then w.t1 = w.t0 + MIN_LEN end
    local prev = words[i - 1]
    if prev and w.t0 < prev.t1 then
      -- overlapping: meet in the middle, but never leave the previous word shorter than MIN_LEN
      local b = math.max((w.t0 + prev.t1) / 2, prev.t0 + MIN_LEN)
      prev.t1, w.t0 = b, b
      if w.t1 - w.t0 < MIN_LEN then w.t1 = w.t0 + MIN_LEN end
    end
  end
end

--[[ Refine word boundaries with the item's loudness curve.
  rms_db[k] = level of the 10 ms frame starting at item time (k-1)*0.01.
  For each word: threshold = (loudest frame inside the word) - drop_db (never below -60 dB).
  - end:   if the audio is still loud at whisper's end, extend while it stays loud (up to the next word's start);
           if it is already quiet, pull the end back to the last loud frame.
  - start: if it is quiet at whisper's start, move the start forward to the first loud frame;
           if loud, move it back while still loud (down to the previous word's end).
  Only words that start inside [item_pos, item_pos + item_len] are touched. ]]
function M.refine(words, rms_db, item_pos, item_len, drop_db, frame)
  frame = frame or 0.010
  drop_db = drop_db or 24
  local nf = #rms_db
  if nf == 0 then return end
  local function idx(t) -- project time -> frame index (1-based, clamped)
    local k = math.floor((t - item_pos) / frame) + 1
    if k < 1 then k = 1 elseif k > nf then k = nf end
    return k
  end
  local function tstart(k) return item_pos + (k - 1) * frame end
  local QUIET_FRAMES = 5 -- 50 ms of quiet ends a word when extending
  for i, w in ipairs(words) do
    if w.t0 >= item_pos and w.t0 < item_pos + item_len then
      local prev_end = (words[i - 1] and words[i - 1].t1) or item_pos
      local next_start = (words[i + 1] and words[i + 1].t0) or math.min(item_pos + item_len, w.t1 + 2.0)
      local k0, k1 = idx(w.t0), idx(w.t1 - 1e-6)
      local peak = -120
      for k = k0, k1 do if rms_db[k] > peak then peak = rms_db[k] end end
      if peak > -60 then
        local thr = math.max(peak - drop_db, -60)
        -- end
        local kend
        if rms_db[k1] >= thr then
          local kmax, quiet = idx(next_start - 1e-6), 0
          kend = k1
          for k = k1 + 1, kmax do
            if rms_db[k] >= thr then kend, quiet = k, 0 else quiet = quiet + 1 if quiet >= QUIET_FRAMES then break end end
          end
        else
          kend = k1
          while kend > k0 and rms_db[kend] < thr do kend = kend - 1 end
        end
        local new_t1 = tstart(kend) + frame
        -- start
        local kst
        if rms_db[k0] < thr then
          kst = k0
          while kst < kend and rms_db[kst] < thr do kst = kst + 1 end
        else
          local kmin = idx(prev_end)
          kst = k0
          while kst > kmin and rms_db[kst - 1] >= thr do kst = kst - 1 end
        end
        local new_t0 = tstart(kst)
        if new_t0 < prev_end then new_t0 = prev_end end
        if new_t1 > next_start then new_t1 = next_start end
        if new_t1 - new_t0 >= MIN_LEN then w.t0, w.t1 = new_t0, new_t1 end
      end
    end
  end
  M.sanitize(words)
end

--[[ Place words using their DTW anchors and the loudness curve.
  whisper's DTW time ("anchor") is much closer to the singing than its segment times (which were ~0.3 s late on
  the test vocal), but it is not the word start: measured on the test vocal, the anchor of "us" (57.547) is at its
  very end, the anchor of "dry" (57.967) is in the middle of its vowel (the "d" closure is at 57.54-57.56).
  So word starts are chosen together:
  - start of word i: a 10 ms frame between (anchor of word i-1) - 150 ms and anchor of word i;
  - all starts are picked at once (dynamic programming) to be as quiet as possible in total (the gaps and consonant
    closures between sung words), in order, with every word at least MIN_WORD long. This stops two neighbouring
    words from claiming the same gap.
  - end of word i: the last frame at most `drop_db` below the word's peak before the next word's start
    (sung notes can dip inside a word, so a short dip does not end it).
  Without loudness data the starts are the anchors and each word ends where the next starts. ]]
local MIN_WORD = 0.060
function M.place_by_anchors(words, rms_db, item_pos, item_len, drop_db, frame)
  frame = frame or 0.010
  drop_db = drop_db or 24
  M.sort(words)
  local n = #words
  if n == 0 then return end
  local nf = rms_db and #rms_db or 0
  local function idx(t)
    local k = math.floor((t - item_pos) / frame) + 1
    if k < 1 then k = 1 elseif nf > 0 and k > nf then k = nf end
    return k
  end
  local function tstart(k) return item_pos + (k - 1) * frame end
  local anchor = {}
  for i, w in ipairs(words) do anchor[i] = w.anchor or w.r0 or w.t0 end

  if nf == 0 then
    for i, w in ipairs(words) do
      w.t0 = anchor[i]
      w.t1 = words[i + 1] and anchor[i + 1] or (anchor[i] + (w.r1 - w.r0))
    end
    M.sanitize(words)
    return
  end

  -- candidate frame ranges for each start
  local gap = math.max(1, math.floor(MIN_WORD / frame + 0.5))
  local lo, hi = {}, {}
  for i = 1, n do
    local a = (i > 1) and (anchor[i - 1] - 0.150) or (anchor[i] - 0.5)
    lo[i] = idx(math.max(a, item_pos))
    -- keep a valid placement possible: each range starts >= MIN_WORD after the previous range's start
    if i > 1 and lo[i] < lo[i - 1] + gap then lo[i] = lo[i - 1] + gap end
    hi[i] = math.max(lo[i], idx(anchor[i]))
  end
  -- DP: best[i][k] = quietness of start k for word i + best compatible choice for words 1..i-1
  local best, from = {}, {}
  for i = 1, n do
    best[i], from[i] = {}, {}
    -- prefix maximum over the previous word's candidates
    local pk, pmax, pbest = (i > 1) and lo[i - 1] or nil, -math.huge, nil
    for k = lo[i], hi[i] do
      local score = -(rms_db[k] or -120)
      if i == 1 then
        best[i][k] = score
      else
        while pk and pk <= hi[i - 1] and pk <= k - gap do
          local b = best[i - 1][pk]
          if b and b > pmax then pmax, pbest = b, pk end
          pk = pk + 1
        end
        if pbest then best[i][k], from[i][k] = score + pmax, pbest end
      end
    end
  end
  -- pick the best last start, walk back
  local bk, bv = nil, -math.huge
  for k, v in pairs(best[n]) do if v > bv then bk, bv = k, v end end
  local starts = {}
  if bk then
    local k = bk
    for i = n, 1, -1 do
      starts[i] = k
      k = from[i][k]
      if not k and i > 1 then starts = nil break end
    end
  end
  if not starts then -- no consistent placement (very dense words): fall back to anchors
    starts = {}
    for i = 1, n do starts[i] = idx(anchor[i]) end
  end
  for i, w in ipairs(words) do w.t0 = tstart(starts[i]) end

  -- ends
  for i, w in ipairs(words) do
    local nxt = words[i + 1]
    local limit = nxt and nxt.t0 or math.min(item_pos + item_len, anchor[i] + (w.r1 - w.r0) + 0.5)
    local k0, kl = idx(w.t0), idx(limit - 1e-6)
    local peak = -120
    for k = k0, kl do if rms_db[k] > peak then peak = rms_db[k] end end
    local thr = math.max(peak - drop_db, -60)
    local kend = k0
    for k = kl, k0, -1 do
      if rms_db[k] >= thr then kend = k break end
    end
    w.t1 = math.max(math.min(limit, tstart(kend) + frame), w.t0 + MIN_LEN)
  end
  M.sanitize(words)
end

-- MIDI: one segment per note (chord notes starting together are merged). If the take has lyric events
-- (MIDI text type 5) at a note's start, the lyric becomes the segment's text, otherwise the note name.
local NOTE = { "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B" }
function M.from_midi_track(track)
  local out = {}
  for ii = 0, reaper.CountTrackMediaItems(track) - 1 do
    local item = reaper.GetTrackMediaItem(track, ii)
    local take = reaper.GetActiveTake(item)
    if take and reaper.TakeIsMIDI(take) then
      local ipos = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
      local iend = ipos + reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
      local _, notecnt, _, textcnt = reaper.MIDI_CountEvts(take)
      local lyrics = {}
      for k = 0, textcnt - 1 do
        local ok, _, _, ppq, typ, msg = reaper.MIDI_GetTextSysexEvt(take, k, false, false, 0, 0, "")
        if ok and typ == 5 and msg ~= "" then lyrics[#lyrics + 1] = { t = reaper.MIDI_GetProjTimeFromPPQPos(take, ppq), text = msg } end
      end
      local segs = {}
      for k = 0, notecnt - 1 do
        local ok, _, muted, sppq, eppq, _, pitch = reaper.MIDI_GetNote(take, k)
        if ok and not muted then
          local a = reaper.MIDI_GetProjTimeFromPPQPos(take, sppq)
          local b = reaper.MIDI_GetProjTimeFromPPQPos(take, eppq)
          if b > ipos and a < iend then
            a, b = math.max(a, ipos), math.min(b, iend)
            local last = segs[#segs]
            if last and math.abs(last.t0 - a) < 0.010 then
              if b > last.t1 then last.t1 = b end
              last.text = last.text .. "+" .. NOTE[pitch % 12 + 1]
            else
              segs[#segs + 1] = { text = NOTE[pitch % 12 + 1] .. (pitch // 12 - 1), t0 = a, t1 = b }
            end
          end
        end
      end
      for _, s in ipairs(segs) do
        for _, l in ipairs(lyrics) do
          if math.abs(l.t - s.t0) < 0.010 then s.text = l.text break end
        end
        s.r0, s.r1 = s.t0, s.t1
        out[#out + 1] = s
      end
    end
  end
  M.sanitize(out)
  return out
end

-- Contiguous groups of selected word indices -> spans {t0, t1, first, last}.
-- Words are "contiguous" when they are neighbours in the list (gaps between neighbours are bridged).
function M.selected_spans(words, selected)
  local idxs = {}
  for i in pairs(selected) do if words[i] then idxs[#idxs + 1] = i end end
  table.sort(idxs)
  local spans = {}
  for _, i in ipairs(idxs) do
    local last = spans[#spans]
    if last and i == last.last + 1 then
      last.last, last.t1 = i, words[i].t1
    else
      spans[#spans + 1] = { first = i, last = i, t0 = words[i].t0, t1 = words[i].t1 }
    end
  end
  return spans
end

return M
