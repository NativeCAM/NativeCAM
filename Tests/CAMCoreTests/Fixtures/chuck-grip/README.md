# Held in chuck (#284)

A rotary blank's length includes the part held in the chuck's jaws (`RotaryStock.chuckGrip`). X zero at the chuck end is the jaw face, nothing is cut inside the jaws, and the collision checks put the chuck there. A rotary job won't post until it's entered. `ChuckGripTests` loads these.

| File | What it covers |
|---|---|
| `grip-unset.nativecam` | A rounding with Held in chuck not entered: refused once, with what to do, toolpaths still made |
| `rounding-grip.nativecam` | A 2" square bar, 12" long with 1" in the chuck: the rounding's default start is a cutter radius past the jaw face (golden `rounding-grip-mach4.tap`) |
| `rounding-into-jaws.nativecam` | The same rounding started where it used to start, a radius from the blank's end: refused, "Cuts inside the chuck" |
| `rotary-finish-into-jaws.nativecam` | The #169 spool with its 3D finish started inside the jaws: refused |
| `holder-chuck-grip.nativecam` | A measured chuck with 30 mm of the blank held: the collet nut is caught at the real jaw face, which a chuck at the blank's end missed |

Also: `projects/chuck-grip-v34.nativecam` with `golden/decoded-chuck-grip-v34.tap` (format 34), and `golden/rotary-square-grip-inch.tap` (the indexed golden job posted from the jaw face).
