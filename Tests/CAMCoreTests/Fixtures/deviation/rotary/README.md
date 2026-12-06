# Rotary deviation map fixtures (#250)

Projects for `RotaryDeviationTests`: the deviation map on a rotary blank, compared radially round the axis and laid out as the unrolled sheet. `NATIVECAM_UPDATE_GOLDENS=1 scripts/test.sh --filter RotaryDeviationTests` rewrites them from the demos they're built from.

| Fixture | What it checks |
|---|---|
| `baluster.nativecam` | A Turned Profile compares clean against the drawn profile; a dent in the turned part is found at the right X and A |
| `table-leg.nativecam` | The square pommel and the stubs are gouges only: never read as left |
| `table-leg-2010.nativecam` | A measured blank (2.010 in) with spans drawn on its surface still compares clean (#331) |
| `pawn.nativecam` | The demo pawn: 3D rotary roughing and finishing against the model, plus Rounding |
| `pawn-along-y.nativecam` | The same pawn with the rotary axis along Y: the same result |
| `baluster-pin-holes.nativecam` | The baluster plus indexed pin holes at 0°, 90°, 180° and 270°: the report says the indexed toolpaths' cuts weren't compared |
| `pawn-round-30.nativecam` | The pawn rounded to 30 mm, inside its Ø38 mm model: the Rounding's cut is a gouge, named (#348 tryout) |
| `baluster-round-40.nativecam` | The baluster rounded to 40 mm before turning, inside its drawn beads: a gouge, named |
| `baluster-notched-last.nativecam` | A second Turned Profile with the cove 1 mm lower, run last: the outer drawing is the target, so the notch is a gouge |
| `leg-flutes.nativecam` | `flute-reach/leg-flutes-after-finish` (a 3D rotary finish with wrapped flutes after it), its flutes' ball let out 1.5" so the collet nut clears the blank past the leg's foot and the job posts (#390). The flutes are judged against their own ball's envelope; a dent between two flutes, or just beside a flute's groove, is found |
| `pawn-rounding-only.nativecam` | Rounding alone compares against its diameter (`against: rounding`) |

The `.expect` sidecars list what the invariant sweep (#303) expects each to trip; they're the same rotary warnings as the demos they come from.
