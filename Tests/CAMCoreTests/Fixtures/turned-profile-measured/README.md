# Turned Profile on a measured blank (#331)

The table leg from `turned-profile/table-leg-square-pommel.nativecam` (a pommel drawn on a 2.000 in square bar's faces, then a collar, a bead and a taper), with the blank entered at another size. `TurnedProfileMeasuredBlankTests` loads these.

| File | What it covers |
|---|---|
| `table-leg-blank-2010.nativecam` | The blank entered at its measured 2.010 in square. The pommel, drawn 0.010 in under the entered faces, is read as drawn on the surface and stays square, with a warning that the drawing and the blank differ |
| `table-leg-blank-1990.nativecam` | The blank entered at 1.990 in square. The pommel, drawn 0.010 in over the entered faces, stays square (not refused as bigger than the blank), with the same warning |
| `table-leg-pommel-under-faces.nativecam` | The control: blank at 2.000 in, pommel drawn 0.050 in under the faces. Past the 0.8 mm slack it's turned round as drawn, with a warning that the corners go |

The nominal case, blank and drawing both 2.000 in, is `turned-profile/table-leg-square-pommel.nativecam`.
