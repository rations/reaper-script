-- Throw Editor: transcribe a track's audio items with whisper.cpp, in the background.
-- Per item: export 16 kHz WAV (a few seconds of audio per defer cycle) -> run whisper-cli in the background ->
-- poll for its ".done" file -> parse the JSON -> words in project time -> optional loudness refinement.

local P = require("platform")
local C = require("config")
local A = require("audioexport")
local W = require("words")

local M = {}

local function safe_name(s) return (s:gsub("[^%w]", "")) end

-- Returns a job object; call job:tick() every defer cycle until job.done. job.status is a short text for the UI.
function M.start(track)
  local job = { track = track, done = false, status = "", words = {}, items = {}, index = 0, phase = "next" }

  local whisper, model = C.get("whisper_path"), C.get("model_path")
  local items = {}
  local has_midi = false
  for i = 0, reaper.CountTrackMediaItems(track) - 1 do
    local it = reaper.GetTrackMediaItem(track, i)
    local tk = reaper.GetActiveTake(it)
    if tk then
      if reaper.TakeIsMIDI(tk) then has_midi = true else items[#items + 1] = it end
    end
  end

  function job:fail(msg)
    self.done, self.ok, self.status = true, false, msg
  end

  if #items == 0 then
    if has_midi then
      local words = W.from_midi_track(track)
      W.save(track, words, { source = "midi" })
      job.words, job.done, job.ok = words, true, true
      job.status = string.format("%d MIDI notes", #words)
    else
      job:fail("No audio or MIDI items on this track.")
    end
    return job
  end
  if not P.file_exists(whisper) then job:fail("whisper-cli not found: " .. whisper .. "  (Settings → Locate)") return job end
  if not P.file_exists(model) then job:fail("Model not found: " .. model .. "  (Settings → Locate)") return job end

  job.items = items
  local work = P.work_dir()
  local base_name = safe_name(reaper.GetTrackGUID(track))

  function job:cancel()
    if self.export then self.export:cancel() end
    self:fail("Cancelled.")
  end

  function job:tick()
    if self.done then return end
    if self.phase == "next" then
      self.index = self.index + 1
      if self.index > #self.items then
        W.sanitize(self.words)
        W.save(self.track, self.words, { source = "whisper", model = P.basename(model) })
        self.done, self.ok = true, true
        self.status = string.format("%d words", #self.words)
        return
      end
      local it = self.items[self.index]
      self.item_pos = reaper.GetMediaItemInfo_Value(it, "D_POSITION")
      self.item_len = reaper.GetMediaItemInfo_Value(it, "D_LENGTH")
      self.base = P.join(work, base_name .. "_" .. self.index)
      for _, ext in ipairs({ ".wav", ".json", ".log", ".done" }) do os.remove(self.base .. ext) end
      local exp, err = A.new_job(it, self.base .. ".wav")
      if not exp then self:fail("Export failed: " .. tostring(err)) return end
      self.export = exp
      self.phase = "export"
    end
    if self.phase == "export" then
      self.export:step(20) -- up to 20 s of audio per cycle
      self.status = string.format("Item %d/%d: reading audio %d%%", self.index, #self.items, math.floor(self.export:progress() * 100))
      if not self.export.done then return end
      if not self.export.ok then self:fail("Export failed: " .. tostring(self.export.err)) return end
      self.rms = self.export.rms_db
      self.export = nil
      local argv = { whisper, "-m", model, "-f", self.base .. ".wav", "-t", tostring(C.get("threads")),
        "-l", C.get("language"), "-ml", "1", "-sow", "-ojf", "-np", "-of", self.base }
      local dtw = C.dtw_preset(model)
      if dtw then
        -- DTW word timing needs flash attention off: whisper.cpp v1.9.6 src/whisper.cpp:3823 silently disables
        -- dtw_token_timestamps when flash_attn is on (and flash_attn is on by default in whisper-cli).
        argv[#argv + 1] = "-dtw" argv[#argv + 1] = dtw argv[#argv + 1] = "-nfa"
      end
      local ok, err = P.run_background({ argv }, self.base .. "_job", self.base .. ".log", self.base .. ".done")
      if not ok then self:fail("Could not start whisper: " .. tostring(err)) return end
      self.t_start = reaper.time_precise()
      self.phase = "whisper"
    end
    if self.phase == "whisper" then
      local secs = reaper.time_precise() - self.t_start
      self.status = string.format("Item %d/%d: transcribing… %ds", self.index, #self.items, math.floor(secs))
      if not P.file_exists(self.base .. ".done") then return end
      local rc = tonumber((P.read_file(self.base .. ".done") or ""):match("%-?%d+")) or -1
      local text = P.read_file(self.base .. ".json")
      if rc ~= 0 or not text then
        local log = P.read_file(self.base .. ".log") or ""
        self:fail(string.format("whisper failed (exit %d): %s", rc, log:sub(-300)))
        return
      end
      local words, err = W.from_whisper_json(text, self.item_pos, self.item_len)
      if not words then self:fail(err) return end
      local has_anchor = false
      for _, x in ipairs(words) do if x.anchor then has_anchor = true break end end
      local rms = C.get("refine") and self.rms or nil
      if has_anchor then
        W.place_by_anchors(words, rms, self.item_pos, self.item_len, C.get("refine_db"), A.FRAME)
      elseif rms then
        W.refine(words, rms, self.item_pos, self.item_len, C.get("refine_db"), A.FRAME)
      end
      for _, w in ipairs(words) do self.words[#self.words + 1] = w end
      for _, ext in ipairs({ ".wav", ".done", "_job.sh", "_job.cmd" }) do os.remove(self.base .. ext) end
      self.phase = "next"
    end
  end

  return job
end

return M
