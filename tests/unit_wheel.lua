-- Plain-Lua unit test (no REAPER): wheel.lua (the throw editor's mouse wheel follows REAPER's wheel shortcuts).
-- Run from the repo: lua tests/unit_wheel.lua   (Lua 5.3 or 5.4)
-- The shortcut texts are the ones REAPER 7.61 on macOS reported for actions 988 / 990 (read with
-- GetActionShortcutDesc on the user's Mac).
package.path = "lib/?.lua;" .. package.path
local descs = {
  [990] = { "Mousewheel", "Opt+HorizWheel" },
  [988] = { "Opt+Mousewheel", "Shift+Mousewheel", "HorizWheel", "Shift+HorizWheel" },
}
reaper = { -- just what wheel.map reads
  SectionFromUniqueID = function() return "main" end,
  CountActionShortcuts = function(_, cmd) return #(descs[cmd] or {}) end,
  GetActionShortcutDesc = function(_, cmd, i) return true, descs[cmd][i + 1] end,
}
local Wh = require("wheel")
local fails = 0
local function check(ok, what) if not ok then fails = fails + 1 end print((ok and "ok    " or "FAIL  ") .. what) end
local function near(a, b) return math.abs(a - b) < 1e-9 end
local ImGui = { Mod_Ctrl = 1, Mod_Shift = 2, Mod_Alt = 4, Mod_Super = 8 }

local m, a = Wh.parse("Opt+Shift+Mousewheel", true)
check(m == "alt+shift" and a == "v", "parse: Opt+Shift+Mousewheel")
m, a = Wh.parse("Cmd+Opt+Mousewheel", true)
check(m == "alt+primary" and a == "v", "parse: Cmd+Opt+Mousewheel (Cmd = primary)")
m, a = Wh.parse("Ctrl+HorizWheel", true)
check(m == "secondary" and a == "h", "parse: Ctrl on macOS is the Control key")
m = Wh.parse("Ctrl+Mousewheel", false)
check(m == "primary", "parse: Ctrl elsewhere is the primary modifier")
check(Wh.parse("Cmd+Z", true) == nil, "parse: a key shortcut is not a wheel")

local map = Wh.map(true)
check(map["|v"] == "zoom" and map["alt|h"] == "zoom", "map: Mousewheel and Opt+HorizWheel zoom")
check(map["alt|v"] == "scroll" and map["shift|v"] == "scroll" and map["|h"] == "scroll" and map["shift|h"] == "scroll",
  "map: Opt / Shift + Mousewheel, HorizWheel, Shift+HorizWheel scroll")
check(map["primary|v"] == nil, "map: Cmd+Mousewheel (vertical zoom of tracks) does nothing here")

-- plain wheel up one notch over the middle: zoom in around the mouse
local v0, v1 = Wh.view(ImGui, 0, 1, 0, 10, 12, 0.5, true)
check(v0 and near((v0 + v1) / 2, 11) and v1 - v0 < 2, string.format("wheel up zooms in around the mouse (%.3f..%.3f)", v0 or 0, v1 or 0))
v0, v1 = Wh.view(ImGui, 0, -1, 0, 10, 12, 0.25, true)
check(v0 and near(v0 + 0.25 * (v1 - v0), 10.5) and v1 - v0 > 2, "wheel down zooms out; the time under the mouse stays")
v0, v1 = Wh.view(ImGui, ImGui.Mod_Alt, 1, 0, 10, 12, 0.5, true)
check(v0 and near(v1 - v0, 2) and v0 < 10, "Opt+wheel up scrolls towards the start, same width")
v0, v1 = Wh.view(ImGui, 0, 0, -1, 10, 12, 0.5, true)
check(v0 and near(v1 - v0, 2) and v0 > 10, "trackpad sideways (horizontal wheel) scrolls")
check(Wh.view(ImGui, ImGui.Mod_Ctrl, 1, 0, 10, 12, 0.5, true) == nil, "Cmd+wheel: nothing")
v0 = Wh.view(ImGui, 0, 0, 5, 0.1, 2.1, 0.5, true)
check(v0 == 0, "never before 0")
v0, v1 = Wh.view(ImGui, 0, 50, 0, 10, 12, 0.5, true)
check(v1 - v0 >= 0.05 - 1e-12, "zoom in stops at 50 ms wide")

print(fails == 0 and "ALL OK" or (fails .. " FAILED"))
