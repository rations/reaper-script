-- Which (C_FADE*SHAPE, D_FADE*DIR) REAPER's own "fade shape" actions set, and the gain curve of each.
-- Runs ONLY in a project whose file name contains "vocalfx test". Uses a temporary track (removed afterwards) and
-- restores the item selection. Output: Data/ThrowEditor/fade_actions.txt
local res = reaper.GetResourcePath() .. "/Data/ThrowEditor/"
local out = io.open(res .. "fade_actions.txt", "w")
local function w(...) out:write(string.format(...), "\n") out:flush() end
local _, projfn = reaper.EnumProjects(-1)
if not projfn:find("vocalfx test", 1, true) then w("ABORT: not a test project: %s", projfn) out:close() return end

-- Main-section actions whose name mentions a fade shape.
local main = reaper.SectionFromUniqueID(0)
local acts = {}
local i = 0
while true do
  local cmd, name = reaper.kbd_enumerateActions(main, i)
  if not cmd or cmd == 0 then break end
  local l = name:lower()
  if l:find("fade") and (l:find("shape") or l:find("curve")) then acts[#acts + 1] = { cmd, name } w("action %d  %s", cmd, name) end
  i = i + 1
end
w("enumerated %d actions", i)

local SR, LEVEL, LEN = 48000, 16384, 3
local wav = res .. "work/fade_dc.wav"
local n = SR * LEN
local f = io.open(wav, "wb")
f:write("RIFF", string.pack("<I4", 36 + n * 2), "WAVE", "fmt ", string.pack("<I4I2I2I4I4I2I2", 16, 1, 1, SR, SR * 2, 2, 16),
  "data", string.pack("<I4", n * 2))
local block = string.rep(string.pack("<i2", LEVEL), 4800)
for _ = 1, n / 4800 do f:write(block) end
f:close()

-- remember the user's item selection
local saved = {}
for k = 0, reaper.CountSelectedMediaItems(0) - 1 do saved[#saved + 1] = reaper.GetSelectedMediaItem(0, k) end

reaper.Undo_BeginBlock()
reaper.PreventUIRefresh(1)
local ntr = reaper.CountTracks(0)
reaper.InsertTrackAtIndex(ntr, false)
local tr = reaper.GetTrack(0, ntr)
local START = reaper.GetProjectLength(0) + 60
local function new_item(pos)
  local it = reaper.AddMediaItemToTrack(tr)
  local tk = reaper.AddTakeToMediaItem(it)
  reaper.SetMediaItemTake_Source(tk, reaper.PCM_Source_CreateFromFile(wav))
  reaper.SetMediaItemInfo_Value(it, "D_POSITION", pos)
  reaper.SetMediaItemInfo_Value(it, "D_LENGTH", LEN)
  reaper.SetMediaItemInfo_Value(it, "D_FADEINLEN", 1)
  reaper.SetMediaItemInfo_Value(it, "D_FADEOUTLEN", 1)
  reaper.SetMediaItemInfo_Value(it, "D_FADEINLEN_AUTO", -1)
  reaper.SetMediaItemInfo_Value(it, "D_FADEOUTLEN_AUTO", -1)
  return it
end

-- 1) what each action sets
local probe = new_item(START)
local configs, seen = {}, {}
local function add_config(s, d)
  local key = string.format("%d/%.4f", s, d)
  if not seen[key] then seen[key] = true configs[#configs + 1] = { s, d } end
end
for _, a in ipairs(acts) do
  for _, k in ipairs({ "IN", "OUT" }) do
    reaper.SetMediaItemInfo_Value(probe, "C_FADE" .. k .. "SHAPE", 0)
    reaper.SetMediaItemInfo_Value(probe, "D_FADE" .. k .. "DIR", 0.123)
  end
  reaper.SelectAllMediaItems(0, false)
  reaper.SetMediaItemSelected(probe, true)
  reaper.Main_OnCommand(a[1], 0)
  local si, di = reaper.GetMediaItemInfo_Value(probe, "C_FADEINSHAPE"), reaper.GetMediaItemInfo_Value(probe, "D_FADEINDIR")
  local so, dout = reaper.GetMediaItemInfo_Value(probe, "C_FADEOUTSHAPE"), reaper.GetMediaItemInfo_Value(probe, "D_FADEOUTDIR")
  w("set %d -> in shape=%d dir=%.4f | out shape=%d dir=%.4f   (%s)", a[1], si, di, so, dout, a[2])
  if si ~= 0 or di ~= 0.123 then add_config(si, di) end
  if so ~= 0 or dout ~= 0.123 then add_config(so, dout) end
end
for _, s in ipairs({ 7, 8 }) do add_config(s, 0) end
for _, s in ipairs({ 2, 3, 4 }) do add_config(s, -1) add_config(s, 1) end

-- 2) measure each configuration
local items = {}
for k, c in ipairs(configs) do
  local it = new_item(START + 4 * k)
  for _, side in ipairs({ "IN", "OUT" }) do
    reaper.SetMediaItemInfo_Value(it, "C_FADE" .. side .. "SHAPE", c[1])
    reaper.SetMediaItemInfo_Value(it, "D_FADE" .. side .. "DIR", c[2])
  end
  items[k] = it
end
reaper.UpdateItemInProject(probe)
local acc = reaper.CreateTrackAudioAccessor(tr)
local buf = reaper.new_array(1)
local function read_at(t)
  buf.clear()
  reaper.GetAudioAccessorSamples(acc, SR, 1, t, 1, buf)
  return buf[1] / (LEVEL / 32768)
end
for k, c in ipairs(configs) do
  local p = START + 4 * k
  local fin, fout = {}, {}
  for j = 0, 100 do
    local x = math.min(math.max(j / 100, 1 / SR), 1 - 1 / SR)
    fin[#fin + 1] = string.format("%.5f", read_at(p + x))
    fout[#fout + 1] = string.format("%.5f", read_at(p + 2 + x))
  end
  w("shape=%d dir=%.4f (stored shape in=%d out=%d)", c[1], c[2], reaper.GetMediaItemInfo_Value(items[k], "C_FADEINSHAPE"),
    reaper.GetMediaItemInfo_Value(items[k], "C_FADEOUTSHAPE"))
  w("  in : %s", table.concat(fin, " "))
  w("  out: %s", table.concat(fout, " "))
end
reaper.DestroyAudioAccessor(acc)
reaper.DeleteTrack(tr)
reaper.SelectAllMediaItems(0, false)
for _, it in ipairs(saved) do reaper.SetMediaItemSelected(it, true) end
reaper.PreventUIRefresh(-1)
reaper.Undo_EndBlock("Throw Editor: measure fade-shape actions (temporary track, removed)", -1)
reaper.UpdateArrange()
os.remove(wav)
w("done")
out:close()
