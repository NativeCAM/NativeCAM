# Development

[← Back to the README](../README.md)

AI agents working in this repository start at [AGENTS.md](../AGENTS.md), which links the [agent docs](agents/).

- [Project layout](#project-layout)
- [Tests](#tests)
- [Golden G-code](#golden-g-code)
- [The invariant sweep](#the-invariant-sweep)
- [Developer aids](#developer-aids)
- [Measuring toolpath changes](#measuring-toolpath-changes)
- [Test data from other projects](#test-data-from-other-projects)

## Project layout

```text
Sources/
  CAMCore/        The engine, pure Swift with no UI: geometry, model, importers, toolpaths, simulation, posts
  CClipper2/      Vendored Clipper2 2.0.1 (polygon offsetting) behind a small C bridge
  NativeCAM/      The SwiftUI app; Viewport/ is the Metal renderer (shaders compiled at runtime)
  nativecam-cli/  Command-line front end
Tests/CAMCoreTests/  Swift Testing suite and fixtures
examples/         Demo projects and the G-code they produce
docs/             These pages and the README images
Resources/        The app's Info.plist (bundle keys and the .nativecam document type), icon and credits, copied in by build-app.sh
scripts/          build-app.sh, test.sh, test-times.sh, capture-window.sh, snapshot-check.sh, make-icon.swift, measure/ (toolpath timing and part comparison)
```

Conventions inside `CAMCore`: all lengths are millimetres, design XY is relative to the material's lower-left corner, and Z = 0 is the material top. Posts convert to the chosen work origin and units. Each controller is described by a `Dialect` (what it accepts and how it reads files); `PostProcessors.post(for:)` picks the post for a project's machine, and `GCodeCheck` reads exported files back against the dialect.

## Tests

Run the test suite (Swift Testing):

```bash
scripts/test.sh
```

The script adds the compiler and linker flags Swift Testing needs when only the Command Line Tools are installed, and builds the tests optimized in their own folder (`.build/tests`), because the geometry and simulation run about 100× slower unoptimized. Extra arguments pass through to `swift test`, for example `scripts/test.sh --filter PostTests`. For a debuggable, unoptimized run, use `NATIVECAM_TEST_DEBUG=1 scripts/test.sh`.

The tests run in parallel, and the time printed for each one (`passed after … seconds`) runs from its `started` line to when its end is recorded. That includes the wait for a free thread before and after the test runs. While the long 3D and rotary tests hold every thread, that wait is most of the run, so nearly every test shows about the whole run's time. On GitHub's runners the log can also sit for minutes after a quick test's `started` line. To time one test, run it on its own by suite and name: `scripts/test.sh --filter NestingEngineTests/aPartFitsOnlyWhenItMayTurn`. The filter matches the suite's type name, not the file's, so `NestingTests/…` matches nothing. To find the slow ones, `scripts/test-times.sh` runs the suite one test at a time, so each time is the test's own, and lists the 20 slowest. It takes a count and `swift test` arguments, for example `scripts/test-times.sh 40 --filter Nesting`, and writes the whole log to `.build/test-times.log`.

GitHub Actions runs the same script, then `swift build` for the app and the command-line tool, on every push to `main`, that is after each merge ([`.github/workflows/tests.yml`](../.github/workflows/tests.yml)). It uses GitHub's Apple-silicon macOS 26 image with Xcode 26. When a golden file differs, the run keeps the new output as a `golden-actual` download on the run's page.

Pull requests get only a quick check ([`.github/workflows/pr-build.yml`](../.github/workflows/pr-build.yml)): it builds the app and the command-line tool, without the tests, since the whole suite takes about half an hour on GitHub's runners. Instead, before a pull request merges, its author merges the latest `main` into it (no rebase), runs the whole `scripts/test.sh` locally, and reports the `main` commit it tested. It merges only if `main` hasn't moved since; otherwise the author merges `main` again and re-runs the tests. If a run on `main` fails, nothing else merges until it's green again: the last-merged pull request's author fixes it forward, or that merge is reverted.

## Golden G-code

The golden-file tests (`GoldenPostTests` for the Avid Mach4 post, and one suite per other controller) compare posted files byte for byte, line endings included, with files in [`Tests/CAMCoreTests/Fixtures/golden/`](../Tests/CAMCoreTests/Fixtures/golden/):

- a hand-written job that reaches every branch of a post, under each machine setting
- the demo jobs end to end
- each controller's acceptance program
- project files saved by an earlier build ([`Fixtures/projects/`](../Tests/CAMCoreTests/Fixtures/projects/)), which must keep loading and posting the same bytes

Every golden file also has to pass the export checks. When a test fails, the new output is saved to `.build/golden-actual/`. If the change is intended, accept it with `NATIVECAM_UPDATE_GOLDENS=1 scripts/test.sh --filter GoldenPostTests` (or the relevant suite) and review `git diff Tests/CAMCoreTests/Fixtures` before committing. Saved project files are never regenerated: add a new one when the format changes.

## The invariant sweep

Goldens prove a file hasn't changed, not that it's right. The invariant sweep (`InvariantSweepTests`, [#303](https://github.com/NativeCAM/NativeCAM/issues/303)) checks rules that hold for any job. It runs on every `Tests/CAMCoreTests/Fixtures/**/*.nativecam` file and every demo (`demo`, `demo3d`, `demonest`, `demosheets` and the app's pawn and table leg). A new fixture joins the sweep just by existing. Each case generates the job, posts it and checks:

- **No unlisted warnings or errors.** Every warning and error from the job's checks, and from `GCodeCheck` on each exported file, has to be listed in the fixture's sidecar (below).
- **The invariants, through every post.** Each file is posted for Avid's Mach4 profile and for every other controller NativeCAM writes (Grbl, grblHAL, FluidNC, Carbide Motion, LinuxCNC, Masso, Centroid, Buildbotics, ShopBot and RichAuto). Each must keep these rules:
  - `rapid-below-stock`: no `G00` moves sideways below the stock top. None goes down below it either, unless something earlier in the job (in this file or an earlier one on the same tile, sheet and side) has cut there that deep, or the bit is clear of the stock's edge.
  - `stop-spindle-on`: no `M00` or `M01` (ShopBot: a bare `PAUSE`) with the spindle running.
  - `feed`: no `F` (ShopBot: no `MS` or `JS` speed) of zero or less.
  - `g93-feed`: every `G93` move's `F` is at most `RotaryWrap.maxInverseTime`. It doesn't turn the axis faster than its turn speed, or move the tip faster than the machine's maximum feed.
  - `line-length`: no line is longer than the controller reads.
  - `header-extents`: the Mach4 header's `Program extents` agree with the feed moves in the file.
- **No gouge in the posted file.** Each file is read back after arc fitting and rounding, and every feed move is sampled every 0.05 mm. For each toolpath that follows a model (3D roughing and finishing, mouldings, flutes on a model, and a profile round a model's outline), no sample may go more than 0.025 mm into the model's surface. The surface is the exact drop-cutter surface of the model's triangles for the toolpath's own bit and allowance, no higher than the material top. Depth is measured square to the surface: straight down overstates it on a slope, and at a wall a hair's touch would read as the wall's whole height. Where a toolpath is bounded by selected vectors, or an outside profile cuts the part out, only the model inside counts, and only where the whole bit is inside it. Rotary jobs aren't checked yet.
  - Why 0.025 mm, a quarter of the deviation map's 0.1 mm: the finish may leave each straight move up to 0.01 mm below the surface (`refineDrops`), then drop points within another 0.01 mm (`simplify3D`). Arc fitting may dip 0.0005 mm (`ArcFitter.surfaceEpsilon`), and rounding to the file's last decimal adds up to 0.00127 mm. That sums to 0.0218 mm. Measured, every fixture's finish stays within 0.015 mm, and posting adds less than 0.001 mm.
  - V-carves aren't held to it. Their generator's own error at the default spacing is up to 0.025 mm by design, and `VCarveSurfaceCheck` already checks every V-carve's moves against its walls.
- **The setup sheet's X along a rotary blank** (`sheet-x`, the [#296](https://github.com/NativeCAM/NativeCAM/issues/296) class). On a rotary job:
  - the sheet's "Cutting extents X … along the blank" must match the file's feed moves;
  - each turned part's "from X a to b" must match its toolpath's moves, to within a bit's diameter;
  - each part's stubs must add up to the blank's length, and the part must start where the stub showing out of the jaws ends;
  - each 3D rotary model's X range must lie within the cut.

  The tolerance is half the sheet's last digit, plus the file's last decimal, plus 0.05 mm for arcs. A sheet whose wording the check can't read fails, so the check can't go quiet.
- **Every order dependency on the setup sheet** (`sheet-depends`, the [#374](https://github.com/NativeCAM/NativeCAM/issues/374) class). Each note that says one toolpath relies on another, whatever its severity, must be in the sheet's **Depends on other toolpaths** section, with the toolpath it depends on. That holds for every layout: one side, both sides and nested sheets.
- **Messages in the project's units.** The job is generated twice: as saved, and again with the display units flipped. A message with a length in the other system fails (`units`). Names the project gives (tools, toolpaths, layers, the material) and quoted text are skipped, and so is a length given in both systems, such as `1.2000 in (30.480 mm)`. The other posts' `GCodeCheck` results aren't held to the sidecar: a rotary job on a Grbl post is meant to fail them.

**Sidecars.** A fixture that is meant to trip warnings or errors, or that a known bug breaks, lists them in a `<fixture>.expect` file next to it. A demo's sidecar is `Fixtures/invariant-sweep/demos/<demo>.expect`. Lines starting with `#` are comments:

```text
error: <text>                  an error whose "<toolpath>: <message>" (or "G-code: <message>") contains <text>
warning: <text>                the same, for a warning
broken: <invariant>[@<post>] #<issue> [note]
                               an invariant a known bug breaks; @<post> (a Dialect id such as grbl) limits it to one post
```

An `error:` or `warning:` line may end in `[#<issue>]` to name the bug behind it. A `broken:` line must name one. Anything the case trips that no line matches fails. So does a line that matches nothing: once a bug is fixed, the sweep says its line is stale, and the fix's PR deletes it. Keep `error:` and `warning:` text to the stable start of the message (`Rough medallion: Chip load`), not its numbers.

When the sweep finds a new failure, decide which kind it is:

- **A real bug:** file an issue, labelled `bug` (and `safety` if it could crash, gouge or post wrong G-code). Then list it in the sidecar with the issue number. Fix it in its own PR.
- **A wrong check:** fix the check. Never loosen one to make a fixture pass.

**Every catalogue machine.** `everyCatalogueMachine` runs a sample of cases on each machine in the built-in catalogue (its default controller, keeping the case's rotary axis), posted with that machine's own post. The sample is the demo sign, the relief, both nesting demos, the pawn, a two-sided job and a stepped chamfer. What a case trips there beyond its sidecar is that machine's fallout: a small machine's travel errors, feeds over its maximum, a controller NativeCAM can't write. It's pinned in `Fixtures/invariant-sweep/machines/<machine id>.golden`. Accept an intended change with `NATIVECAM_UPDATE_GOLDENS=1 scripts/test.sh --filter InvariantSweepTests`. The golden's `#` lines are kept, and every `broken:` line in it needs one naming its issue. The gouge check is left out here: it depends on the machine only through the file's units, decimals and arc fitting, and the main sweep runs it on every case.

`NATIVECAM_SWEEP_FULL=1` runs every case on every machine instead (about 37 times the main sweep's cost, so not in CI). It writes each machine's fallout to `.build/invariant-sweep-machines/<machine id>.txt`, and fails only on a `broken:` line.

The sweep runs one case per fixture, side by side. On a 10-core Mac it takes about 490 CPU-seconds and 100 seconds alone, and the machine sample another 240 CPU-seconds and 50 seconds. To run it alone, use `scripts/test.sh --filter InvariantSweepTests`.

## Developer aids

For checking UI changes without clicking through the app:

- **Offscreen snapshots.** `build/NativeCAM.app/Contents/MacOS/NativeCAM -NativeCAMSnapshotProject <project.nativecam> -NativeCAMSnapshotOut <dir>` renders the main window (`window.png`, as the window server composites it, so the Metal viewport and the sidebar's and inspector's materials are drawn: the window goes on screen for a moment, all but one column of points past the screen's right edge, and is captured again until the frame passes a check that its sidebar and inspector have drawn and the 3D view has finished a frame showing the job's toolpaths and model preview, not the empty stock box a heavy job shows while it's generated (#394), logged as `check PASS: window.png is a real frame of the job`, after `window 3D view drew N of N toolpaths, model drawn` and the check's own test, `check PASS: window.png waits for the job to be drawn`; after a minute without such a frame it logs `check FAIL` with what was missing), the finished simulation and the toolpaths to PNGs (and, for a rotary job, the blank half way through its first turn; for each toolpath with corner reliefs, the top view with it selected, so its corner marks show, `corners-op-*.png`; for each profile with tabs or chosen starts, the same with its tab and start marks, `tabs-op-*.png`; for each rest toolpath, the same with its rest areas shaded, `rest-op-*.png`; on a flat job **Compare** can judge (a 3D model, or a 2.5D toolpath it can judge), the finished stock with **Compare** on, `sim-deviation.png` and `sim-deviation-iso.png`, with its legend, summary and probe, `deviation-legend.png`, `deviation-summary.png` and `deviation-probe.png`, the summary logged as `snapshot: deviation: …`, and checks that the probe reads the worst place's value and that a pick from the top view lands on it), then quits. It also draws Job Setup, each toolpath's inspector and the machine setup assistant's setup step at full height (`inspector-*.png`), the Tool Library's editor for each bit the toolpaths use (`tool-T*.png`), the sidebar with each toolpath's checks open as they open by themselves (`sidebar.png`) and all closed (`sidebar-checks-closed.png`), Export's review sheet when the job has warnings or errors (`export-checks.png`) and with an error added, blocked (`export-checks-blocked.png`), and logs the job's checks, where each went in the sidebar and whether it opens, what Export's review decides, why each corner and tab drawn in orange is flagged, and the export checks as **Export** would show them. On the demo sign it also runs a canvas interaction self-check (select, drag, marquee, nudge, copy/paste, delete). With `-NativeCAMSnapshotNest YES` it first nests every part as **Toolpaths ▸ Nest Parts…** does (a fixed 300 layouts, or `-NativeCAMSnapshotNestLayouts n`; up to the sheets last set, or `-NativeCAMSnapshotNestSheets n`), checks the layout with the parts' exact outlines and runs the sheet's live search, draws the sheet (`nest-sheet.png`) and the toolpaths from above before and after (`nest-before.png`, `nest-after.png`, and `nest-after-sheet-2.png` and so on for each further sheet, checking each sheet's file stays in the machine's travel), then snapshots the nested project. With `-NativeCAMSnapshotInlay YES` it first makes an inlay pair from every closed vector as **Add Toolpath ▸ Inlay…** does (`-NativeCAMSnapshotInlayBoundary margin|vector|board` picks the plug's boundary, `-NativeCAMSnapshotInlayRaster YES` has the V-bit clear the flats in raster lines), draws the dialog for each boundary (`inlay-sheet-*.png`) and the plug's inspector offering to update its pocket (`inspector-inlay-mismatch.png`), and logs each flat end mill's time on each side, the pair and its checks. With `-NativeCAMSnapshotFromModel YES` it opens **Toolpaths ▸ 2.5D from 3D Model…** on the first flat 3D model and draws the dialog (`from-model-sheet.png`), makes what it makes as **Create** does, logs each shape, toolpath, warning and note and the job's checks, checks that no toolpath cuts into the model, and draws a derived shape's and the model's inspector (`inspector-derived.png`, `inspector-model.png`). It also checks the follow-ups (#364): Place at True Size staged and not applied until Create (`from-model-sheet-true-size.png`, when the model isn't at its true size), Cancel applying nothing (`from-model-sheet-cancel.png`), Create, a re-run and moving the model each being one undo step on a document that refreshes in the same write, a derived shape held still by a drag, and a copy of one being plain vectors. With `-NativeCAMSnapshotCalibration YES` it saves the calibration programs for the project's machine as **File ▸ Calibration Programs…** does (to `calibration/` in the output folder), logs their checks, draws the sheet's Programs tab (`calibration-programs.png`), then fits times made up from slower settings and draws the Enter Times tab with the result (`calibration-fit.png`). With `-NativeCAMSnapshotSurfacing YES` it builds **File ▸ Surface Spoilboard…**'s programs for the project's machine (the whole bed, then a 24 × 36 in board along Y, one way), saves them with their air cuts to `surfacing/` in the output folder, logs each plan and its checks, and draws the sheet (`surfacing-sheet.png`, `surfacing-sheet-custom.png`) and a refusal (`surfacing-sheet-refused.png`). With `-NativeCAMSnapshotRestart YES` it draws **File ▸ Export Restart…**'s sheet at pass 2 of the second toolpath (`restart-sheet.png`), exactly at line 200 (`restart-sheet-line.png`) and refused past the end (`restart-sheet-refused.png`), and logs each restart's header and checks. For tutorial screenshots it can put the window in a state, each drawn to a PNG of its own once the window has drawn the job (#363, #370, #384): `-NativeCAMSnapshotSelect <n|name>` selects a toolpath, named as `post --toolpaths` names one (`window-selected.png`); `-NativeCAMSnapshotSimProgress <0.4|40%|move:N>` pauses the simulation at that fraction of the run time or just after that move (`window-sim.png`, `sim-progress-iso.png`, `sim-progress-top.png`); `-NativeCAMSnapshotCanvasNotice YES` shows the note a refused drag of the first derived shape gives (`window-canvas-notice.png`); and `-NativeCAMSnapshotFromModelMenu YES` draws **2.5D from 3D Model…** greyed out with its help for each reason it's off (`from-model-menu-no-model.png`, `-rotary.png`, `-several.png`; a drawing, not the system menu). With `-NativeCAMSnapshotLaunch YES` it draws the launch window shown when the app opens with no project, with the snapshot project as its one recent project (`launch-window.png`) and with none (`launch-window-empty.png`). Pass the paths as `-Key value` pairs; plain file arguments would be opened as documents.
- **Snapshot check.** `scripts/snapshot-check.sh` (`--build` builds the app first) runs snapshot mode on each project in `scripts/snapshot-projects.txt` (the demos, the JOY inlay fixture, the format-18 edge-profile project, the format-19 chamfer project and the grid-tiled project with registration holes, with the flags each line gives) and fails when a run's `window.png` isn't a real frame or any check it logs fails. The PNGs and logs go to `.build/snapshot-check/`. Run it before relying on snapshot screenshots in a PR or tutorial; it isn't part of CI, which has no screen to draw on.
- **Window captures.** With the app running, `scripts/capture-window.sh` saves PNGs of its windows exactly as composited on screen to `~/Library/Caches/NativeCAM/Captures/`. Arguments put the front window in a state first, for example `scripts/capture-window.sh tag=sim simulate=0.5`, `select=op:0`, `tools=1`, `machinesetup=avid-pro6060:controller` or `vectricpp=/path/post.pp`; the script lists them all.
- **Icon and logo.** `scripts/make-icon.swift` draws the app icon, the README logo and the GitHub social preview from one piece of artwork: `swift scripts/make-icon.swift <iconset-dir> docs/images`, then `iconutil -c icns <iconset-dir> -o Resources/AppIcon.icns`.

## Measuring toolpath changes

- **Timing.** `scripts/measure/analyze.py job.tap` breaks a posted job down per toolpath (cutting and rapid length, retracts, plunges, segment sizes) and times it at constant velocity and with an acceleration model (15 in/s² by default; pass `--accel 50` to match NativeCAM's own estimate).
- **Drop-cutter speed.** `NATIVECAM_BENCH=1 scripts/test.sh --filter DropCutterBenchmark` times the demo relief's 3D finish (with its ball nose and with V-bits and a bull nose), the demo pawn's 3D rotary finish and both whole jobs, and writes the figures to `.build/dropcutter-bench.txt`. It's off in normal runs.
- **Nesting speed.** `NATIVECAM_BENCH=1 scripts/test.sh --filter NestingBenchmark` nests 52 parts (four sets of the shelf demo's, lettering, a star and an ellipse) on a 96" × 48" sheet and times the first layout and 2 s and 5 s searches, writing the figures to `.build/nesting-bench.txt`. It's off in normal runs.
- **Part comparison.** Simulate the before and after G-code with the same grid, `nativecam-cli sim job.tap --cell 0.25 --heights out.bin`, then `scripts/measure/compare_parts.py before.bin after.bin --ellipse cx cy rx ry` (or `--rect x0 y0 x1 y1`, in mm) reports how much of the finished part changed.

## Test data from other projects

Copy fixtures only from permissively licensed projects (MIT, BSD, Apache, Boost) and record the source in a `SOURCE.md` beside them. Tests for behaviour found in GPL or LGPL projects should be re-derived, not copied. Never commit vendor tool libraries or Vectric posts: they aren't licensed for redistribution, so tests use fixtures written for them.
