# Deviation map fixtures

Fixtures for the deviation map (#172), the simulated stock compared with the 3D model cell by cell, used by
`DeviationTests`. Each test simulates a job, builds the target on the simulation's own cells (`DeviationTarget`) and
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
