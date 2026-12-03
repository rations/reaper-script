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

## How it works now (steps 1-3, done)

- **Reading:** `readback.lua` finds every bump in the lane (points rising from the level around them to a peak and
  falling back); two throws that overlap meet at the lowest point between them. Each bump becomes a draft with the
  closest fade shapes and user points where the lane differs, so writing it again leaves the lane as it is.
- **Words:** `throws.lua` links a bump to the words it was made for (and the note values), by where its open part
  lies. A bump drawn in REAPER is a throw too; a long one (hold over 4 s) is a ride of the baseline, not a throw.
- **Writing:** `sends.replace` takes out only the edited throw's own points and keeps the lane's level at its first
  and last point, so the baseline, a neighbour and anything drawn in REAPER outside it never change. Deleting a
  throw gives a neighbour back the tail it cut, or lets the next one start from the baseline.
- **Sync:** the window checks the lane's signature several times a second; when it changed (REAPER edit, Undo) the
  throw is read again and shown as the lane has it. The editor never writes unless something is changed in it.
- **Moved in REAPER:** dragging a throw's top or the baseline next to it moves only that segment's two points;
  a fade whose inner points still follow its shape is read as that shape between the new levels (no points), and
  Throw Editor's throws are then redrawn smooth (one undo step), once REAPER has made the undo point for the drag.
  Links keep the shapes a throw was made with, as a hint where several shapes fit.
- **User points** sit between the section's baseline and the throw level (lane scale), so changing the level keeps
  them in place and never pushes them below the baseline.
- No fingerprints, no stored shapes, no redrawing of other throws. Tests: `tests/lane_test.lua`.

Not yet: a throw lower than the baseline (a dip) is written but not read back as a throw (comes with pan, where
throws go both ways).

## Steps (each one tested in REAPER and committed on this branch)

1. ~~Throws from the lane only~~ (done): see above.
2. ~~Edits change only the edited throw~~ (done).
3. ~~Live sync~~ (done).
4. **Lane layer + pan lane:** `lane.lua` (volume / pan) under the reader and writer; pan envelope per send, pan scale and centre, bumps either side of the baseline, panel shows L/R.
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
