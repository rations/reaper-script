-- Print placed words (project time) in a range. Usage: lua tests/print_words.lua <json> <wav> <item_pos> <from> <to>
local dir = arg[0]:match("^(.*)/tests/") or "."
package.path = dir .. "/lib/?.lua;" .. package.path
reaper = setmetatable({}, { __index = function() return function() end end })
local W = require("words")
local function read(p) local f = assert(io.open(p, "rb")) local s = f:read("a") f:close() return s end
local wav = read(arg[2])
local da = wav:find("data", 37, true)
local n = string.unpack("<I4", wav, da + 4) // 2
local rms, sum, cnt = {}, 0, 0
for i = 1, n do
  local v = string.unpack("<i2", wav, da + 8 + (i - 1) * 2) / 32768
  sum, cnt = sum + v * v, cnt + 1
  if cnt == 160 then rms[#rms + 1] = sum / cnt > 1e-12 and 10 * math.log(sum / cnt, 10) or -120 sum, cnt = 0, 0 end
end
local pos = tonumber(arg[3])
local words = W.from_whisper_json(read(arg[1]), pos, n / 16000)
W.place_by_anchors(words, rms, pos, n / 16000, 24, 0.010)
for _, w in ipairs(words) do
  if w.t1 > tonumber(arg[4]) and w.t0 < tonumber(arg[5]) then
    print(string.format("%-10s %.3f - %.3f   (anchor %.3f, whisper %.3f-%.3f)", w.text, w.t0, w.t1, w.anchor or -1, w.r0, w.r1))
  end
end
