# Project-onto-a-model fixtures

Inputs and edge cases for a cut on the line that follows a 3D model's surface (#170, engraving), written by
NativeCAM's tests for `ProjectOntoModelTests`. Run it with `NATIVECAM_UPDATE_GOLDENS=1` to write a missing one; existing
ones are never replaced. Each test asserts what NativeCAM does with its file:

- `dome.stl`: a domed plaque 100 mm by 75 mm, 4 mm thick at its edges, its top rising to a 12 mm crown,
  z = 4 + 8·(1 − u²)(1 − v²): slopes up to about 18° along it and 23° across it. It's a binary STL in mm, written for
  these tests from `domeSTL()`. The flat goldens, the format-39 project and the flat edge cases are cut on it, with
  its crown at the material top of a 6 × 5 × 0.75 in MDF blank.
- `runs-off-edge.nativecam`: a line drawn 30 mm past both ends of the dome. It's cut only where the bit is over the
  dome, with a warning, never deeper than its depth below the V-bit's drop onto the dome, and past the dome's ends
  nothing goes below the material top.
- `bottom-capped.nativecam`: the dome in 12.2 mm stock with a 6 mm cut depth, so the cut would reach past the bottom at
  the dome's edges. The cut stops at the material's bottom there, with a warning.
- `no-finish-before.nativecam`: the engraving ordered before the dome's rough and finish. The stock still over the
  model under the cut is a warning: up to so much uncut stock is still over the 3D model.
- `buried-past-stickout.nativecam`: the same, with the V-bit let out only 0.25 in. The stock over the model plus the
  depth is more than the bit reaches, so it's an error and `post` refuses the job.
- `missing-model.nativecam`: an engraving set to follow a model that isn't in the job. Refused with an error, and
  the toolpath's template line says the model is missing.
- `outside-profile-refused.nativecam`: an Outside profile set to follow the dome. Refused: only a cut On the line
  can follow a model.
- `follows-depth-and-surface-refused.nativecam`: a cut on the line set both to follow the dome's surface and to take
  its depth from the model's floor. Refused: choose one.
- `vcarve-not-yet.nativecam`: a V-carve set to follow the dome. Format 39 reads the field, but this version refuses
  it: V-carving onto a model comes in a later version.
- `indexed-refused.nativecam`: the engraved leg on a rotary job cut on faces. Refused, as flutes on a model are.
- `sheet-spoilboard-zero.nativecam`: the lettering on the dome (no 3D finish), with Z zeroed on the spoilboard. The
  setup sheet's Following a 3D model section says to zero Z on the spoilboard and that the material's thickness counts
  too, never the material top (#417).
- `sheet-wrapped.nativecam`: the engraved leg, wrapped. The sheet says the depth is measured towards the rotation axis
  and to zero Z on the axis, never straight down or on the material top (#417). It warns as the leg golden does, and
  that the axis's turn speed isn't set.

Saved project (in `../projects`): `project-onto-model-v39.nativecam`, the lettering engraved onto the dome, pinned
by its golden `decoded-project-onto-model-v39`.

Goldens (in `../golden`): `project-onto-model-engrave-dome-inch` (Mach4, the dome roughed, finished and engraved),
`project-onto-model-engrave-dome-grbl-mm`, `project-onto-model-engrave-dome-opensbp`,
`project-onto-model-engrave-wrapped-mm` (the flutes catalog's turned leg finished and a name engraved round it, Mach4
G93) and `project-onto-model-engrave-wrapped-linuxcnc`.
