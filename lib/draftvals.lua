-- Throw Editor: the throw editor's draft as the values shown on the right ("This throw"), and back.
-- Pure Lua (no REAPER / ImGui calls), so it can be tested on its own (tests/unit_draftvals_follow.lua).
--
-- Draft d = { a, b, c, d (seconds), level_db, in_shape, out_shape, sel = {t0, t1} (the words / time selection the
-- throw was made for) }. A = throw starts, B = fully open, C = starts to fall, D = closed (see wave.lua).
-- The rules for changing a value are the same as dragging the matching handle in the throw editor (wave.lua).

local M = {}

M.DB_MIN = -150 -- = -inf (wave.lua DB_MIN)
M.DB_MAX = 6

local function sel_end(d) return (d.sel and d.sel[2]) or d.c end

-- Panel values (ms, dB) of a draft.
function M.values(d)
  return {
    level_db = d.level_db,
    fade_in_ms = (d.b - d.a) * 1000,
    tail_ms = (d.d - d.c) * 1000,
    hold_ms = (d.c - sel_end(d)) * 1000, -- negative when C was dragged before the end of the word
    end_ms = (sel_end(d) - d.a) * 1000,
    in_shape = d.in_shape,
    out_shape = d.out_shape,
  }
end

-- Lowest hold (ms): C may not go before B (as when dragging C).
function M.hold_min_ms(d) return (d.b - sel_end(d)) * 1000 end

-- Change one panel value in the draft.
function M.set(d, key, v)
  if key == "level_db" then
    d.level_db = math.max(M.DB_MIN, math.min(M.DB_MAX, v))
  elseif key == "fade_in_ms" then
    d.b = d.a + math.max(0, math.min(v / 1000, d.c - d.a))
  elseif key == "tail_ms" then
    d.d = d.c + math.max(0, v / 1000)
  elseif key == "hold_ms" then -- moves C and D together (the tail keeps its length)
    local tail = d.d - d.c
    d.c = math.max(d.b, sel_end(d) + v / 1000)
    d.d = d.c + tail
  elseif key == "end_ms" then -- moves A; the fade-in keeps its length where it fits
    local fin = d.b - d.a
    d.a = math.max(0, math.min(sel_end(d) - v / 1000, d.c - 0.01))
    d.b = math.min(d.a + fin, d.c)
  elseif key == "in_shape" or key == "out_shape" then
    d[key] = v
  end
end

return M
