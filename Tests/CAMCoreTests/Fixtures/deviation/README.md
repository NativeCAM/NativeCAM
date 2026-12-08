# Deviation map fixtures

Fixtures for the deviation map (#172), the simulated stock compared with the 3D model and the 2.5D design cell by
cell, used by `DeviationTests`, `DeviationDesignTests` and `DeviationSlopeTests`. Each test simulates a job, builds the target on the simulation's own cells (`DeviationTarget`) and
checks the map, its clusters and the toolpath and move named for a gouge.

- `relief.nativecam`: the demo relief (`nativecam-cli demo3d`), saved so the model stays put when the demo changes.
  Finished, it has no gouge, and the material left is at the relief's steep foot, where the 1/4" ball can't reach. The
  cut-out's kerf round the medallion is cut by design and isn't compared. Roughing alone leaves the allowance.
  Compared with `golden/relief-inch.tap` (the same job as posted) through `--project`, it's clean, and with a 0.02" plunge
  written into the finishing moves, `--fail-on-gouge` exits 1 and names the plunge's line. The summary and JSON report
  are the goldens `deviation-relief-cli.txt` and `deviation-relief.json`.
- `steep-boss.stl`: a square boss 20 mm across its top, 10 mm high, with 85° sides, on a 50 mm base 1 mm thick (written
  by `DeviationTests.bossSTL` in update mode, never replaced). Finished with a ball, the walls are compared across their
  slope and flagged as steep, with no false gouge.
- `v-groove.stl`: a 60 × 40 mm plate 6 mm thick with a V-groove 3 mm deep and 2 mm wide along its middle (written by
  `DeviationTests.grooveSTL`). A tapered ball with a 1.5 mm tip can't reach the groove's floor: material left there,
  and no gouge.

The Model outline case reuses the sunk cross of `../material-corners`: finished, the panel round it is untouched, and a
0.5 mm plunge into a convex corner of the panel shows as a gouge in the material round the model.

The 2.5D design (`DeviationDesignTests`):

- `sign-2d.nativecam`: the demo sign (`nativecam-cli demo`): V-carved title, pocketed plaque, drilled holes and an
  outside profile with tabs. As designed it has no gouge, and only its design is compared (it has no model). Posted
  and compared through `--project`, it's clean; with a plunge 0.02" below the plaque's floor written into the file,
  `--fail-on-gouge` exits 1 and names the plunge's line. The tests also cut the plaque 0.5 mm past its wall (a negative
  allowance) and plant a plunge 0.5 mm below its floor.
- `overcut-2d.nativecam`: the same sign cut out with a −0.5 mm allowance, 0.5 mm inside its drawn outline: a gouge
  through the material along the wall, split at the tabs, named for "Cut out sign".

The sloped 2.5D surfaces (#256, `DeviationSlopeTests`):

- `sign-2d.nativecam` again: its V-carved title is compared down its walls (the distance in from the outline over
  tan(half angle)) and is clean, with no wall cell below half the tolerance. A plunge 0.5 mm below a wall is caught and
  named for "V-carve title"; posted, with a dip 0.02" below a wall written into the file, `--fail-on-gouge` exits 1 and
  names the dip's line.
- `inlay-2d.nativecam`: the catalog's `projects/inlay-v6.nativecam` with both sides turned on. Its pocket and its plug
  (carved round the mirrored design from the plug's start depth), each run on its own, are clean.
- `prism-2d.nativecam`: the catalog's `projects/shaped-v8.nativecam` with only its diamond prism on, and a five-pointed
  star added as a full prism. The star isn't a job to cut: at 0.8142" it's deeper than the 60° 1/2" V-bit reaches
  (0.4330") and goes into the spoilboard, so `post` warns three times. It's kept as the capped-slope case, the slopes
  stopping at a step where the bit runs out of V; `prism-cut-2d.nativecam` is the one to cut. Clean, the star's inside corners compared as valleys rising along their bisectors (measured
  as rounded corners instead, they'd read as gouges about 1.8 mm deep along each valley). A plunge 0.5 mm below the
  star's slope is caught and named for "Star".
- `prism-cut-2d.nativecam` (#266): the same with a smaller star (14 mm to its points, 5.5 mm to its inside corners), a
  full prism the bit reaches. `post` writes it with no warning, and it and its posted file compare clean.
- `chamfer-2d.nativecam`: the catalog's `projects/chamfer-v19.nativecam` (a hexagon bevelled on both sides with an
  overcut, from a 0.05" start depth, and a cove form bit's round-nose chamfer round the board) with four 20 mm squares
  bevelled 2 mm wide by a 90° V-bit: top edge outside with sharp corners and with rounded ones, bottom edge inside, and
  bottom edge on both sides. Clean, and past the sharp square's corner the target is the mitred hip, past the rounded
  one the cone round the corner. A plunge 0.5 mm below the sharp square's bevel is caught and named.
- `edge-profile-2d.nativecam`: the catalog's `projects/edge-profile-v18.nativecam` with the catalog's ogee bit (from
  `projects/bit-shapes-v15.nativecam`) round the outside in place of the roundover, on a ramp entry at the chip-load
  chart's feed, so `post` writes it with no warning. Clean, the waste beside the board and the opening's slug (crossed by
  the passes' leads and the cut-out's) not compared. A plunge 0.5 mm below the ogee, on the part, is caught and named.
  The tests also compare the catalog's roundover project and `../edge-profile/inside-corner-sharper.nativecam` clean.
- `flute-2d.nativecam`: the catalog's `projects/shaped-v8.nativecam` with only its ball-nose flutes on (a ramp at the
  start, from a 0.02" start depth), and three V-bit flutes 3 mm deep with smooth ramps 30 mm long at both ends. Clean,
  each V flute's middle at its full depth; a plunge 0.5 mm below one is caught and named.
- `flute-model-2d.nativecam`: `relief.nativecam` with a flute that follows the relief, 2 mm deep with ramps both ends,
  cut across it after the finish. Its groove replaces the model's target under it (#256): no gouge, the target along its
  middle well below the model's surface (as a flute measured from the material top, the same simulation gouges the
  model there). The material left is the relief's own, at its steep foot.
- `form-profile-2d.nativecam` (#269): three parts on a 200 × 100 mm board cut by Profile toolpaths with the catalog's
  form bits (from `projects/bit-shapes-v15.nativecam`, at the chip-load chart's feed, on a ramp entry): a 40 mm square
  with the roundover round its outside, a 40 mm square with the ogee round its outside, and a 30 mm hole rounded over
  from the inside. `post` warns that each form bit ramps into uncut material (it's a check fixture; to cut it, clear
  the waste first). Clean, with the rims compared down the bits' profiles; measured as vertical walls, as before #269,
  13% of it read as gouged, up to 7 mm deep. A plunge 0.5 mm below the roundover, on the part, is caught and named.
  The tests also compare the catalog's `projects/bit-shapes-v15.nativecam`, where #269 was found, clean.
- `form-profile-overcut-2d.nativecam` (#269): the same with the roundover on a −0.5 mm allowance, cutting into the
  part: a gouge round its rim, named for "Round over".

The tests also compare the catalog's flutes that follow a model no 3D toolpath cuts (`../flutes-on-model/runs-off-start`,
`runs-off-end` and `runs-off-edge`): their grooves are a 2.5D target of their own, and clean. The refused job is now the
catalog's shaped project with only its flutes on, cut with a flat end mill: a bit fluting isn't meant for, with no target.
- `drill-wider-2d.nativecam`: the sign with its four mounting holes drawn Ø3.2 mm and still drilled with its 1/4" end mill (#381). `post` warns that the bit is wider than the drawn holes, and the map reads the ring past each drawn hole as a gouge through the material, named for the drill; `--fail-on-gouge` exits 1. Used by `DrillWiderThanHoleTests`.

Design conflicts (#404, `DesignConflictTests`):

- `edge-roundover-then-profile-2d.nativecam`: an 80 × 50 mm panel 38 mm thick with a 1-1/2" roundover (the stepped form
  bit of `projects/edge-profile-v18`), then a correct 3 mm outside profile round it with a 1/4" end mill. The roundover
  cuts below the profile's part: a gouge, worded as a design conflict naming both, and `--fail-on-gouge` still exits 1.
  Its wrapped twin is `wrapped/edge-roundover-then-profile`.
