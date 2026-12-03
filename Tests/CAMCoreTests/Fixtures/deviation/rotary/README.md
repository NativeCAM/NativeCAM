# Rotary deviation map fixtures (#250)

Projects for `RotaryDeviationTests`: the deviation map on a rotary blank, compared radially round the axis and laid out as the unrolled sheet. `NATIVECAM_UPDATE_GOLDENS=1 scripts/test.sh --filter RotaryDeviationTests` rewrites them from the demos they're built from.

| Fixture | What it checks |
|---|---|
| `baluster.nativecam` | A Turned Profile compares clean against the drawn profile; a dent in the turned part is found at the right X and A |
| `table-leg.nativecam` | The square pommel and the stubs are gouges only: never read as left |
| `table-leg-2010.nativecam` | A measured blank (2.010 in) with spans drawn on its surface still compares clean (#331) |
| `pawn.nativecam` | The demo pawn: 3D rotary roughing and finishing against the model, plus Rounding |
| `pawn-along-y.nativecam` | The same pawn with the rotary axis along Y: the same result |
| `leg-flutes.nativecam` | A 3D rotary finish with wrapped flutes after it: the flutes' cells aren't compared (counted), never read as gouges |
| `pawn-rounding-only.nativecam` | Rounding alone compares against its diameter (`against: rounding`) |

The `.expect` sidecars list what the invariant sweep (#303) expects each to trip; they're the same rotary warnings as the demos they come from.
