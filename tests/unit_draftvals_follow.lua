-- Plain-Lua unit test (no REAPER): draftvals (right panel <-> throw editor draft) and wave.follow (auto-scroll).
-- Run from the repo: lua tests/unit_draftvals_follow.lua   (Lua 5.3 or 5.4)
package.path = "lib/?.lua;" .. package.path
reaper = reaper or {} -- wave.lua only calls REAPER inside its drawing functions
local Dv = require("draftvals")
local fails = 0
local function check(ok, what) if not ok then fails = fails + 1 end print((ok and "ok    " or "FAIL  ") .. what) end
local function near(a, b) return math.abs(a - b) < 1e-9 end
local function draft()
  return { a = 10, b = 10.1, c = 11, d = 12, level_db = -6, in_shape = 1, out_shape = 0, sel = { 10, 10.8 } }
end

-- values
local d = draft()
local v = Dv.values(d)
check(near(v.fade_in_ms, 100) and near(v.tail_ms, 1000) and near(v.hold_ms, 200) and near(v.end_ms, 800)
  and v.level_db == -6, "values: fade in 100, tail 1000, hold 200, start 800 ms before word end")

-- round trips
for _, k in ipairs({ "fade_in_ms", "tail_ms", "hold_ms", "end_ms", "level_db" }) do
  local e = draft()
  local want = ({ fade_in_ms = 50, tail_ms = 2500, hold_ms = 400, end_ms = 300, level_db = -20 })[k]
  Dv.set(e, k, want)
  check(near(Dv.values(e)[k], want), "set/values round trip: " .. k)
end

-- rules (as the handle drags in wave.lua)
d = draft() Dv.set(d, "hold_ms", 500)
check(near(d.c, 11.3) and near(d.d - d.c, 1), "hold moves C and D together (tail keeps 1 s)")
d = draft() Dv.set(d, "hold_ms", -5000)
check(near(d.c, d.b), "hold cannot move C before B")
d = draft() Dv.set(d, "fade_in_ms", 99999)
check(near(d.b, d.c), "fade in is clamped to C")
d = draft() Dv.set(d, "fade_in_ms", -5)
check(near(d.b, d.a), "fade in is not negative")
d = draft() Dv.set(d, "tail_ms", -1)
check(near(d.d, d.c), "tail is not negative")
d = draft() Dv.set(d, "end_ms", 300)
check(near(d.a, 10.5) and near(d.b - d.a, 0.1), "start moves A, fade in keeps its length")
d = draft() Dv.set(d, "end_ms", -5000)
check(near(d.a, d.c - 0.01) and near(d.b, d.c), "start cannot pass C")
d = draft() Dv.set(d, "end_ms", 99999)
check(d.a == 0, "start is not before 0")
d = draft() Dv.set(d, "level_db", -999)
check(d.level_db == Dv.DB_MIN, "level bottom is -inf (DB_MIN)")
d = draft() Dv.set(d, "level_db", 99)
check(d.level_db == Dv.DB_MAX, "level top is +6 dB")
d = draft() d.sel = nil
check(near(Dv.values(d).hold_ms, 0), "no sel: hold counted from C")

-- wave.follow (page jumps), when present
local okw, Wv = pcall(require, "wave")
if okw and Wv.follow then
  local a, b = Wv.follow(10, 14, 12)
  check(a == 10 and b == 14, "follow: inside the view -> unchanged")
  a, b = Wv.follow(10, 14, 14.01)
  check(near(b - a, 4) and near(a, 14.01 - 0.2), "follow: past the right edge -> next page, same width")
  a, b = Wv.follow(10, 14, 3)
  check(near(a, 3 - 0.2) and near(b - a, 4), "follow: before the view (loop back) -> jumps back")
  a, b = Wv.follow(10, 14, 0.1)
  check(a == 0 and near(b, 4), "follow: never before 0")
  -- hand scroll in the ruler
  a, b = Wv.pan(10, 14, 0.25)
  check(near(a, 9) and near(b, 13), "pan: mouse a quarter width right -> 1 s earlier, same width")
  a, b = Wv.pan(10, 14, -0.5)
  check(near(a, 12) and near(b, 16), "pan: mouse half width left -> 2 s later")
  a, b = Wv.pan(1, 5, 1)
  check(a == 0 and near(b, 4), "pan: never before 0, width kept")
elseif okw then
  print("(wave.follow not there yet)")
else
  check(false, "wave.lua loads: " .. tostring(Wv))
end

print(fails == 0 and "ALL OK" or (fails .. " FAILED"))
os.exit(fails == 0 and 0 or 1)
