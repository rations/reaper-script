-- Measure REAPER's 7 item fade shapes (C_FADEINSHAPE / C_FADEOUTSHAPE 0..6) as gain curves.
-- Runs ONLY in a project whose file name contains "vocalfx test". It adds a temporary track at the end, far after
-- the song, with one 3 s constant-level item per shape (fade in 0-1 s, flat 1-2 s, fade out 2-3 s), reads the
-- track's audio back with a track AudioAccessor, then deletes the track.
-- Output: Data/ThrowEditor/fade_shapes.txt  (gain = sample / constant level, 101 points per fade, plus user-item info)
local res = reaper.GetResourcePath() .. "/Data/ThrowEditor/"
local out = io.open(res .. "fade_shapes.txt", "w")
local function w(...) out:write(string.format(...), "\n") out:flush() end
local _, projfn = reaper.EnumProjects(-1)
if not projfn:find("vocalfx test", 1, true) then w("ABORT: not a test project: %s", projfn) out:close() return end

-- How the user's own items are set (shape + curvature), to know which curvature the menu leaves.
local hist = {}
for t = 0, reaper.CountTracks(0) - 1 do
  local tr = reaper.GetTrack(0, t)
  for i = 0, reaper.CountTrackMediaItems(tr) - 1 do
    local it = reaper.GetTrackMediaItem(tr, i)
    for _, k in ipairs({ "IN", "OUT" }) do
      local len = reaper.GetMediaItemInfo_Value(it, "D_FADE" .. k .. "LEN")
      if len > 0 then
        local key = string.format("%s shape=%d dir=%.3f", k, reaper.GetMediaItemInfo_Value(it, "C_FADE" .. k .. "SHAPE"),
          reaper.GetMediaItemInfo_Value(it, "D_FADE" .. k .. "DIR"))
        hist[key] = (hist[key] or 0) + 1
      end
    end
  end
end
for k, n in pairs(hist) do w("user items: %s  x%d", k, n) end

-- Constant-level 48 kHz mono 16-bit WAV, 3 s.
local SR, LEVEL, LEN = 48000, 16384, 3
local wav = res .. "work/fade_dc.wav"
local n = SR * LEN
local f = io.open(wav, "wb")
f:write("RIFF", string.pack("<I4", 36 + n * 2), "WAVE", "fmt ", string.pack("<I4I2I2I4I4I2I2", 16, 1, 1, SR, SR * 2, 2, 16),
  "data", string.pack("<I4", n * 2))
local block = string.rep(string.pack("<i2", LEVEL), 4800)
for _ = 1, n / 4800 do f:write(block) end
f:close()

-- Each configuration: shape, fade-in curvature, fade-out curvature.
local configs = {}
for s = 0, 6 do configs[#configs + 1] = { s, 0, 0 } end
for _, d in ipairs({ -0.5, 0.5 }) do for _, s in ipairs({ 0, 1, 2 }) do configs[#configs + 1] = { s, d, d } end end

reaper.Undo_BeginBlock()
reaper.PreventUIRefresh(1)
local ntr = reaper.CountTracks(0)
reaper.InsertTrackAtIndex(ntr, false)
local tr = reaper.GetTrack(0, ntr)
local START = math.max(reaper.GetProjectLength(0), 0) + 60
for i, c in ipairs(configs) do
  local it = reaper.AddMediaItemToTrack(tr)
  local tk = reaper.AddTakeToMediaItem(it)
  local src = reaper.PCM_Source_CreateFromFile(wav)
  reaper.SetMediaItemTake_Source(tk, src)
  reaper.SetMediaItemInfo_Value(it, "D_POSITION", START + (i - 1) * 4)
  reaper.SetMediaItemInfo_Value(it, "D_LENGTH", LEN)
  reaper.SetMediaItemInfo_Value(it, "D_FADEINLEN", 1)
  reaper.SetMediaItemInfo_Value(it, "D_FADEOUTLEN", 1)
  reaper.SetMediaItemInfo_Value(it, "D_FADEINLEN_AUTO", -1)
  reaper.SetMediaItemInfo_Value(it, "D_FADEOUTLEN_AUTO", -1)
  reaper.SetMediaItemInfo_Value(it, "C_FADEINSHAPE", c[1])
  reaper.SetMediaItemInfo_Value(it, "C_FADEOUTSHAPE", c[1])
  reaper.SetMediaItemInfo_Value(it, "D_FADEINDIR", c[2])
  reaper.SetMediaItemInfo_Value(it, "D_FADEOUTDIR", c[3])
end
reaper.UpdateItemInProject(reaper.GetTrackMediaItem(tr, 0))

local acc = reaper.CreateTrackAudioAccessor(tr)
local buf = reaper.new_array(SR)
local function read_at(t) -- one sample at project time t (accessor = project time for track accessors)
  buf.clear()
  reaper.GetAudioAccessorSamples(acc, SR, 1, t, 1, buf)
  return buf[1] / (LEVEL / 32768)
end
for i, c in ipairs(configs) do
  local p = START + (i - 1) * 4
  local fin, fout = {}, {}
  for k = 0, 100 do
    -- sample k/100 of the way through each fade; first/last points nudged inside the fade by one sample
    local x = k / 100
    local tin = p + math.min(math.max(x, 1 / SR), 1 - 1 / SR)
    fin[#fin + 1] = string.format("%.5f", read_at(tin))
    fout[#fout + 1] = string.format("%.5f", read_at(p + 2 + math.min(math.max(x, 1 / SR), 1 - 1 / SR)))
  end
  w("shape=%d dirin=%.2f dirout=%.2f flat=%.5f", c[1], c[2], c[3], read_at(p + 1.5))
  w("  in : %s", table.concat(fin, " "))
  w("  out: %s", table.concat(fout, " "))
end
reaper.DestroyAudioAccessor(acc)
reaper.DeleteTrack(tr)
reaper.PreventUIRefresh(-1)
reaper.Undo_EndBlock("Throw Editor: measure fade shapes (temporary track, removed)", -1)
reaper.UpdateArrange()
os.remove(wav)
w("done")
out:close()
