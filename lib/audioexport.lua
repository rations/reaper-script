-- Throw Editor: export a take's audio to a 16 kHz mono 16-bit WAV (what whisper.cpp expects), in pure Lua.
-- Also measures a 10 ms RMS loudness curve in the same pass (used to refine word start/end times).
--
-- Verified: a take AudioAccessor works in ITEM time (start 0, end = item length), so
-- project time = item position + accessor time. Samples are pre-FX and interleaved.

local M = {}

M.RATE = 16000
M.FRAME = 0.010                     -- loudness frame length in seconds
local FRAME_SAMPLES = 160           -- 10 ms at 16 kHz
local BLOCK = 16000                 -- samples per GetAudioAccessorSamples call (1 s)

local function wav_header(data_bytes)
  return string.pack("<c4I4c4c4I4I2I2I4I4I2I2c4I4",
    "RIFF", 36 + data_bytes, "WAVE",
    "fmt ", 16, 1, 1, M.RATE, M.RATE * 2, 2, 16,
    "data", data_bytes)
end

--[[ Create an export job for one item's active take.
  Call job:step(max_seconds) repeatedly (e.g. once per defer cycle) until it returns true (finished).
  When finished: job.ok, job.err, job.rms_db (array of dB per 10 ms frame, item time), job.length. ]]
function M.new_job(item, wav_path)
  local take = reaper.GetActiveTake(item)
  if not take or reaper.TakeIsMIDI(take) then return nil, "no audio take" end
  local src = reaper.GetMediaItemTake_Source(take)
  local nch = reaper.GetMediaSourceNumChannels(src)
  if nch < 1 then nch = 1 end
  if nch > 2 then nch = 2 end -- mixdown of the first two channels is enough for speech detection
  local f, err = io.open(wav_path, "wb")
  if not f then return nil, err end
  f:write(wav_header(0)) -- placeholder, rewritten at the end
  local job = {
    item = item,
    take = take,
    acc = reaper.CreateTakeAudioAccessor(take),
    nch = nch,
    file = f,
    path = wav_path,
    pos = 0,                               -- next sample index (at 16 kHz, item time)
    length = reaper.GetMediaItemInfo_Value(item, "D_LENGTH"),
    data_bytes = 0,
    buf = reaper.new_array(BLOCK * nch),
    rms_db = {},
    frame_sum = 0, frame_n = 0,
  }
  job.total = math.floor(job.length * M.RATE + 0.5)

  function job:progress()
    if self.total <= 0 then return 1 end
    return math.min(1, self.pos / self.total)
  end

  function job:finish(ok, e)
    if self.acc then reaper.DestroyAudioAccessor(self.acc) self.acc = nil end
    if self.file then
      if ok then
        self.file:seek("set", 0)
        self.file:write(wav_header(self.data_bytes))
      end
      self.file:close()
      self.file = nil
    end
    self.ok, self.err, self.done = ok, e, true
    return true
  end

  -- Process up to max_seconds of audio. Returns true when finished.
  function job:step(max_seconds)
    if self.done then return true end
    local budget = math.max(1, math.floor((max_seconds or 10) * M.RATE / BLOCK))
    local nchan = self.nch
    local pack_fmt = {}
    for _ = 1, budget do
      local n = math.min(BLOCK, self.total - self.pos)
      if n <= 0 then return self:finish(true) end
      self.buf.clear()
      local r = reaper.GetAudioAccessorSamples(self.acc, M.RATE, nchan, self.pos / M.RATE, n, self.buf)
      if r < 0 then return self:finish(false, "GetAudioAccessorSamples failed") end
      local s = self.buf.table(1, n * nchan)
      local ints = {}
      local fsum, fn, rms = self.frame_sum, self.frame_n, self.rms_db
      for i = 1, n do
        local v
        if nchan == 2 then v = (s[2 * i - 1] + s[2 * i]) * 0.5 else v = s[i] end
        if v > 1 then v = 1 elseif v < -1 then v = -1 end
        ints[i] = math.floor(v * 32767 + 0.5)
        fsum = fsum + v * v
        fn = fn + 1
        if fn == FRAME_SAMPLES then
          local ms = fsum / fn
          rms[#rms + 1] = ms > 1e-12 and 10 * math.log(ms, 10) or -120
          fsum, fn = 0, 0
        end
      end
      self.frame_sum, self.frame_n = fsum, fn
      -- pack in chunks to stay well inside Lua's argument limits
      local CH = 2000
      for a = 1, n, CH do
        local b = math.min(n, a + CH - 1)
        local cnt = b - a + 1
        local fmt = pack_fmt[cnt]
        if not fmt then fmt = "<" .. string.rep("i2", cnt) pack_fmt[cnt] = fmt end
        self.file:write(string.pack(fmt, table.unpack(ints, a, b)))
      end
      self.data_bytes = self.data_bytes + n * 2
      self.pos = self.pos + n
    end
    if self.pos >= self.total then return self:finish(true) end
    return false
  end

  function job:cancel()
    if not self.done then self:finish(false, "cancelled") end
  end

  return job
end

return M
