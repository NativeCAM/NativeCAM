# Snapshot mode projects

Projects for the app's snapshot mode (`scripts/snapshot-check.sh` runs each one listed in
`scripts/snapshot-projects.txt`).

- `heavy-relief.nativecam`: `examples/Demo Relief.nativecam` with its 3D finish at a 1% stepover, so the job takes
  several seconds to generate and the window shows the empty stock box at first. `window.png` must wait for the 3D view
  to draw all three toolpaths and the model (#394): logged as `window 3D view drew 3 of 3 toolpaths, model drawn` and
  `check PASS: window.png is a real frame of the job`, after about 7 s on an M-series Mac (before #394 it passed at 2 s
  on the stock box). It's kept out of `Tests/CAMCoreTests/Fixtures/` on purpose: the invariant sweep runs every
  project there through every post and the gouge check, and this one is slow by design.
