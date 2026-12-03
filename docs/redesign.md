# Redesign: the envelope lane is the master copy

Branch `redesign`. Throw Editor becomes a precise view of REAPER's own send envelope lanes, synced both ways,
built so that a send's **pan** can be shaped the same way as its **volume**.

## Why

Today Throw Editor keeps its own copy of every throw (handles, level, shapes, points) and only recognises a throw
while the lane still looks exactly as it was written (a "fingerprint"). Mixing also happens in REAPER's lane: the
baseline is ridden there, throw points are moved there. Every such edit made the two copies disagree, and the
editor lost the throw. Reading a changed throw back from the lane (on `master`) repairs that case; this branch
removes the second copy altogether.

## Principles

1. **One master copy: the lane.** What the editor shows is read from the envelope's points every time they change.
   What the editor changes is written straight into those points (one undo step per change). Nothing the editor
   shows can disagree with the lane.
2. **The editor only remembers what the lane cannot hold:** which words a throw was made for, and the note-value
   choices for its lengths. Shapes, levels, lengths, points and the baseline all come from the lane.
3. **Every edit made in REAPER is respected:** moved points, a moved baseline, points added or deleted, Undo/Redo
   in REAPER. The editor picks them up straight away and continues from there.
4. **Lanes, not "the volume":** the throw model, shapes, baseline handling, handles and preview work on a *lane*
   (a send envelope with its scale). Volume and pan are two kinds of lane.
5. **What works today keeps working:** the layout, lyrics, handles A/B/C/D, the 7 shapes + natural tail, user
   points, snap, note values, preview while dragging, Solo, Undo all, Cmd+Z.

## The parts

| Part | What it does |
|---|---|
| `lib/lane.lua` (new) | A send's lane: volume or pan. Finds/activates the envelope, its scale (fader scaling for volume, -1..+1 for pan), conversion to and from what is shown (dB / L-R %), its neutral level (volume: closed; pan: centre). |
| `lib/readback.lua` | Reads throws from a lane's points: bumps above the baseline (volume) or away from it on either side (pan), with the closest shapes and the user points needed. Becomes the only way a throw is known. |
| `lib/throws.lua` | Shrinks to the word association: throw ↔ words (and note values). Matched to the lane's bumps by position, no fingerprints. |
| `lib/sends.lua` | Writing a throw into a lane (unchanged maths, works on any lane). |
| `lib/ui.lua`, `lib/wave.lua` | The editor shows the selected lane; a Volume / Pan choice per return; the other lane drawn faintly behind. |

## Steps (each one tested in REAPER and committed on this branch)

1. **Lane layer:** `lane.lua` for volume (same behaviour as today), every envelope call goes through it.
2. **Throws from the lane only:** `throws.find` / `list` come from the lane's bumps; the records keep words and
   note values only. Tests: edits in REAPER (move points, baseline, add/delete points, Undo) always load.
3. **Live sync:** the editor re-reads the lane when its points change (cheap signature check), also while REAPER
   plays; preview and editing unchanged.
4. **Pan lane:** pan envelope per send, pan scale and centre, bumps either side of the baseline, panel shows L/R.
   The sign of REAPER's pan envelope values (which side is +1) is measured in REAPER first, not assumed.
5. **Both lanes in the editor:** Volume / Pan switch per return, the other one drawn faintly.
6. **Clean-up:** fingerprint code and its tests retired; docs and tests updated; then merged to `master` when the
   user has tried it.

## Questions for the user (asked when the step needs them)

- A bump drawn by hand in REAPER where no throw was ever made: should clicking it in the waveform make it an
  editable throw? (Recommended: yes when clicked in the waveform; a word never picks up a plain baseline ride by
  itself.)
- Pan throws: does the pan return to the baseline after the throw (like volume), or should a throw be able to
  leave the pan somewhere new?
