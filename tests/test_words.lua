-- Offline test (plain Lua 5.3/5.4, no REAPER): parse whisper JSON, refine with loudness, print an ASCII view.
-- Usage: lua tests/test_words.lua <whisper.json> <16k mono wav> [from_s to_s ...]
local dir = arg[0]:match("^(.*)/tests/") or "."
package.path = dir .. "/lib/?.lua;" .. package.path
reaper = setmetatable({}, { __index = function() return function() end end }) -- not used by tested functions
local W = require("words")

local function read(p) local f = assert(io.open(p, "rb")) local s = f:read("a") f:close() return s end
local wav = read(arg[2])
local data_at = wav:find("data", 37, true)
local n = string.unpack("<I4", wav, data_at + 4) // 2
local pos = data_at + 8
local rms, sum, cnt = {}, 0, 0
for i = 1, n do
  local v = string.unpack("<i2", wav, pos + (i - 1) * 2) / 32768
  sum, cnt = sum + v * v, cnt + 1
  if cnt == 160 then rms[#rms + 1] = sum / cnt > 1e-12 and 10 * math.log(sum / cnt, 10) or -120 sum, cnt = 0, 0 end
end
local item_pos, item_len = 0, n / 16000
local raw = assert(W.from_whisper_json(read(arg[1]), item_pos, item_len))
local ref = assert(W.from_whisper_json(read(arg[1]), item_pos, item_len))
W.sanitize(raw)
local anchors = 0
for _, x in ipairs(ref) do if x.anchor then anchors = anchors + 1 end end
print("words with DTW anchor: " .. anchors)
if anchors > 0 then W.place_by_anchors(ref, rms, item_pos, item_len, 24, 0.010)
else W.refine(ref, rms, item_pos, item_len, 24, 0.010) end
print(string.format("%d words; %d frames", #raw, #rms))
local zero = 0
for _, w in ipairs(raw) do if w.r1 - w.r0 < 0.001 then zero = zero + 1 end end
print("zero-length words in whisper output: " .. zero)
local bad = 0
for i = 1, #ref - 1 do if not (ref[i].t1 <= ref[i + 1].t0 + 1e-9 and ref[i].t1 - ref[i].t0 >= 0.03 - 1e-9) then print("BAD", i, ref[i].text, ref[i].t0, ref[i].t1, ref[i+1].text, ref[i+1].t0, ref[i+1].t1) bad = bad + 1 end end
if bad > 0 then os.exit(1) end
print("refined: sorted, no overlaps, all >= 30 ms")

local function lane(ws, a, b)
  local line = {}
  for k = 1, math.floor((b - a) * 20) do line[k] = " " end
  for _, w in ipairs(ws) do
    if w.t1 > a and w.t0 < b then
      local s = math.max(1, math.floor((w.t0 - a) * 20) + 1)
      local e = math.min(#line, math.floor((w.t1 - a) * 20))
      for k = s, e do line[k] = "-" end
      line[s] = "|"
      for j = 1, #w.text do if s + j <= e then line[s + j] = w.text:sub(j, j) end end
    end
  end
  return table.concat(line)
end
local function loud(a, b)
  local t = {}
  for k = 1, math.floor((b - a) * 20) do
    local f = math.floor((a + (k - 1) * 0.05) / 0.01) + 1
    local m = -120
    for j = f, f + 4 do if rms[j] and rms[j] > m then m = rms[j] end end
    t[k] = m > -30 and "#" or (m > -40 and "+" or (m > -50 and "." or " "))
  end
  return table.concat(t)
end
for k = 3, #arg, 2 do
  local a, b = tonumber(arg[k]), tonumber(arg[k + 1])
  print(string.format("--- %.1f-%.1f s (one char = 50 ms)", a, b))
  print("loud    |" .. loud(a, b) .. "|")
  print("whisper |" .. lane(raw, a, b) .. "|")
  print("refined |" .. lane(ref, a, b) .. "|")
end
