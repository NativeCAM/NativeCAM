# Turned Profile (#176)

A half-profile drawn along a rotary blank, turned into a surface of revolution and cut with 3D rotary roughing and finishing. `TurnedProfileTests` loads these and checks every cutting point against the exact radius the drawn profile allows.

| File | What it covers |
|---|---|
| `baluster-round.nativecam` | 2" round poplar × 12", 1" in the chuck: collar, bead, cove, taper, bead. 1/4" end mill roughing, 1/4" ball spiral finish (goldens `turned-baluster-mach4.tap`, and `turned-baluster-grblhal-1.tap` and `-2.tap`, a file per tool) |
| `table-leg-square-pommel.nativecam` | 2" square bar × 10", 0.75" held: a pommel drawn on the faces stays square, then a collar, a bead and a taper (golden `turned-table-leg-mach4.tap`) |
| `candlestick-mm.nativecam` | 50 mm round × 200 mm, 25 mm held, finish only in rings, LinuxCNC in mm (golden `turned-candlestick-linuxcnc-mm.tap`) |
| `negative-allowance.nativecam` | The baluster with its finish allowance at −0.020" and its roughing allowance at −0.010" (#350): each is taken as 0 with a warning, and the moves are those of 0 |
| `no-tailstock.nativecam` | A knob held in the chuck alone: tailstock clearance 0, slenderness warned at 6:1 |
| `baluster-profile-in.dxf`, `baluster-profile-mm.dxf` | The baluster profile drawn on the side view, in inches and in mm (`$INSUNITS` set): both import in their unit and turn the same |
| `baluster-profile-mm-no-units.dxf` | The mm drawing with no unit: read as inches, refused as bigger than the blank, naming the unit |
| `crosses-axis`, `touches-axis`, `doubles-back`, `bigger-than-blank`, `corners-only-square-bar`, `longer-than-blank`, `inside-chuck-clearance`, `inside-tailstock-clearance`, `grip-unset`, `closed-profile`, `two-profiles`, `shorter-than-bit`, `grbl-no-g93` (`.nativecam`) | One refusal each: an error, nothing cut, `post` refuses |

Also `projects/turned-profile-v36.nativecam` with `golden/decoded-turned-profile-v36.tap` (format 36).
