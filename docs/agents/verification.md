# Verifying output

[← Back to AGENTS.md](../../AGENTS.md)

How an agent checks its output before handing it to a human. None of these checks replaces the human's own: the acceptance test, an air cut and watching the first real cut are theirs (see [AGENTS.md](../../AGENTS.md#hard-safety-rules)).

**Real-machine validation is the human's,** following the [Validation Handbook](https://github.com/NativeCAM/Validate/raw/main/docs/validation/NativeCAM-Validation-Handbook.pdf), which lives in [NativeCAM/Validate](https://github.com/NativeCAM/Validate). There, an agent may rebuild its kit and PDFs with `docs/validation/build-kit.sh` against a NativeCAM checkout (it writes files only, and refuses any kit project that fails `post`), add tests to `docs/validation/handbook/tests/`, and fit times the human measured, but never runs a test or fills in a result.

- [What "safety" means here](#what-safety-means-here)
- [Reading post's checks](#reading-posts-checks)
- [The simulator](#the-simulator)
- [Estimates](#estimates)
- [Goldens and scripts/test.sh](#goldens-and-scriptstestsh)
- [Snapshot mode for UI screenshots](#snapshot-mode-for-ui-screenshots)
- [A checklist before hand-over](#a-checklist-before-hand-over)

## What "safety" means here

In NativeCAM, safety means three things, in this order:

1. **No crash.** The machine must not hit anything: a clamp or fixture (keep-outs), the rotary's chuck or tailstock, the end of its travel. A rapid must never move sideways through material.
2. **No gouge.** The bit must not cut the finished part or go deeper than asked: an inside corner, a lead into a neighbouring part, a 3D finish below the model, a wrapped design mirrored round the blank.
3. **No wrong G-code.** The controller must read the file as meant: the right units, a tool change that really stops, a dwell in the unit the controller reads, arcs within its tolerance, `G93` feeds where needed, every move on the line the toolpath asked for.

A test or check that guards one of these is never loosened to make a job or a test pass. A change that would alter posted G-code is checked against the goldens (below). In the repository's issues, bugs of these kinds carry the `safety` label and are fixed first.

## Reading post's checks

`nativecam-cli post` runs two sets of checks and prints them as `[severity] …` lines:

| Lines | Come from | What they check |
|---|---|---|
| `[severity] <toolpath>: …` | The job's checks (`CAMEngine`) | Each toolpath against the material, the machine and the tools: depth into the spoilboard, depth against the bit's cutting length, toolpaths off the material, the work area, keep-outs, tool-number clashes, chip loads against the charts, rapids below the surface, V-carves below their walls, rotary-blank limits, inlay fit, empty toolpaths |
| `[severity] G-code: …` | The export checks (`GCodeCheck`), reading the posted file back | **Against the controller:** units before moving, line length, accepted codes, arcs, dwells, spindle on before cutting, a lift after each tool change, A moves, `G93` rules. **Against the toolpaths:** every cutting move, arc, feed, dwell, tool, spindle speed and rotary angle. **Against the machine:** the whole program's extent, park included, against the travel |

What each severity means, and what to do:

| Severity | `post` | What the agent does |
|---|---|---|
| `error` | Writes no G-code, exits 1 | Fix the project. If you can't, report it. **Never `--force`** |
| `warning` | Writes the file | Read it, fix it when the fix is clear (a feed the chip-load check suggests, a design too big for the board), and report any you leave |
| `info` | Writes the file | Pass on the ones that ask the human to do something (measure the rotary's centre height, the spindle's nut height at the top of Z, or the rotary's chuck, headstock and tailstock, jog the rotary to check its direction, change the bit between files) | `Cuts through the material (…)` is reported for a cut down to exactly the material's bottom too, not only past it. `Holds its floor at … deep, …` means a 3D toolpath was stopped above a cut-out's tabs: check the model is meant to be left uncut below that, for the cut-out to finish.

**Errors about the machine and the bit** ([#151](https://github.com/NativeCAM/NativeCAM/issues/151)). `post` refuses these and exits 1; in the app, Export lists them and won't write the file:

- `The program moves … in X, retracts and park included, … more than the machine's … of X travel.` (or Y). The program can't fit on the machine, wherever the work is zeroed. Make it smaller, nest or tile it, or check the machine's travel.
- `The program spans … in Z; with … of tool sticking out that's … more than the machine's … of Z travel.` The lowest move is out of reach of the highest with that bit. Check the Z travel, the park and safe heights, and the stickout.
- `Depth … is more than … sticks out of the collet (…), so the collet nut would hit the stock.` On a 2.5D toolpath. Cut shallower, or ask the human to let the bit out further and set its stickout.
- `The collet nut (ø…, <holder>) would hit the model … deep at X …, Y …, Z … (move n; m moves in all). Let the bit out to at least … and set its stickout …` (also `the spindle nose`, `the spindle body`, `material still standing here (not the model)`, `a clamp`, `the rotary's chuck`, and on a rotary job `X …, A …° …`). The holder collision checks ([#169](https://github.com/NativeCAM/NativeCAM/issues/169)): a part above the bit would go into something. Ask the human to let the bit out (and set its stickout), fit a slimmer nut, rough first, move the clamp, or keep the toolpath from the blank's end. Don't change the stickout in the project yourself unless the human says the bit really is out that far. `(…, default, not measured)` means the holder is NativeCAM's default: say so when you hand over.
- `The shank of '…' (ø…) above its flutes would rub the model …`. A shank wider than the cutter in a narrow, deep feature; a longer stickout doesn't help.
- `… is … above the spoilboard, but the gantry's underside is only …` / `At its highest (safe Z) the tip has to be … above the spoilboard, but …` / `At its lowest the tip has to be …`. The work under a measured gantry, and the Z travel with the nut's measured height at the top of Z.
- `The V-bit goes … below the carving's walls at X … Y …, so it would cut past the outline.` The V-carve surface check ([#177](https://github.com/NativeCAM/NativeCAM/issues/177)): a V-carve's bit, sampled along every cutting move, goes deeper than the walls it carves by more than the deviation map's gouge tolerance (0.1 mm, or 0.004 in). With `This is a NativeCAM bug` the generator is wrong: report it to the human with the project, and don't hand over the file. With `The plug is cut … deep, but the bit's V reaches only …` or `The flat bottom is … deep, but the bit's V reaches only …` the design is: the flat (a plug's start depth plus surface clearance, or a flat depth) is deeper than the V-bit's V, so clearing it the bit's side cuts the walls. Lower the pocket depth, surface clearance or flat depth, or ask the human for a V-bit with a taller V ([#321](https://github.com/NativeCAM/NativeCAM/issues/321)). With `The sample spacing (…) is coarse`, lower the V-carve's `sampleSpacing` (0.25 mm is the default). Below the gouge tolerance, past 0.03 mm, the same line ends `cutting a little past the outline.` and is a warning. It also checks a detail V-bit's pass (`‹name› – detail`) against the main bit's walls.
- `Refused: the cut round “…” comes within … of the part “…” cuts, …` / `Refused: the edge profile round “…” …` / `Refused: the chamfer round “…” …` ([#190](https://github.com/NativeCAM/NativeCAM/issues/190), [#399](https://github.com/NativeCAM/NativeCAM/issues/399), [#405](https://github.com/NativeCAM/NativeCAM/issues/405)). A profile's, edge profile's or chamfer's bit reaches a part another toolpath cuts. `the part “Part B” drawn round what “Recess” cuts` ([#403](https://github.com/NativeCAM/NativeCAM/issues/403)) is a drawn part: a closed shape no toolpath cuts, with a pocket or V-carve inside it. Move the parts apart or use a smaller bit; if the drawn shape isn't meant as a part, delete it or move it off the job. A shape drawn on the face of the part the refused edge profile, chamfer or outside profile shapes (a border inside a sign's edge) isn't named (#411): only what the pocket or V-carve inside it cuts is.
- A setting a toolpath can't cut ([#401](https://github.com/NativeCAM/NativeCAM/issues/401)): a bit its kind can't use (`Edge Profile can't use …`, `Chamfers need a V-bit, an engraving bit or a form bit …`, `Prism carving needs a V-bit …`), `A form bit can't rise on both sides of one vector …`, a chamfer width beyond the form bit's profile, a chamfer width or prism depth of 0, `… doesn't reach it at … deep: there's no profile to cut.` The toolpath would cut nothing, so `post` refuses rather than writing the job without it. Fix the setting, or turn the toolpath off if it isn't wanted.
- A V-carve's detail V-bit (`detailTool`): `… is blunter than the main bit`, `a detail bit must be a V-bit or engraving bit`, `An inlay can't have a detail bit` and `can't be used on rotary stock yet (#281)` are errors; fix the project. `The detail V-bit's pass comes before the main V-bit's` is a NativeCAM bug: report it. `… is within 5° of the main bit` and `… is entered as pointed, but a real V-bit's tip never is` are warnings to pass on: the human should use a sharper detail bit, or measure its tip. An info line saying the detail bit `has nothing to cut` means the main bit is entered as pointed (or no wider at the tip): no detail toolpath is written, so ask the human for the main bit's measured tip flat.
- `Cuts round the model to within a tab thickness of the material's bottom, … and its floor can't be held a tab thickness up` / `Cuts to … deep, below the floor held for the tabs of “…”`. A 3D roughing or finishing would cut the part free before its tabbed cut-out holds it ([#155](https://github.com/NativeCAM/NativeCAM/issues/155)). Make the tabs thinner, lift the model, or set the 3D toolpath's boundary to `model`. Never `--force` it.

**Warnings that should stop a hand-over until the human has seen them**, because the file is written anyway:

- `Toolpath extends beyond the material edges.` Often a part off the material: nest it, or move it.
- `Cuts … into the spoilboard (material is … thick).` A depth or thickness is wrong.
- `Cuts down to the material's bottom, and 3D toolpaths leave no tabs, …` A 3D toolpath frees whatever it cuts round while it's still cutting. Add a tabbed cut-out (which holds the 3D floor above its tabs), lift the model, or use the `model` boundary.
- `Depth … exceeds the cutting length of …, so the shank rubs below the flutes.` The bit can't cut that deep without its shank rubbing.
- `No vectors on layer …` / `No shapes selected.` A toolpath that cuts nothing.
- On a two-sided job, `meets through the board at …` (the two sides' cuts make a hole nobody drew; at a through-cut's tabs it's an error, as the part comes free), `comes within … of side A's …` (a hole if the board is thinner than its nominal thickness) and `nothing flat to sit on` / `bounded to the whole material` (side B would rock on the dowels).
- On a rotary job, the direction note (`jog the rotary axis positive…`). Wrapped work comes out mirrored if the direction is wrong.
- On an indexed rotary job, `Breaks … into "…" on the face at …` (two faces' cuts meet inside the blank, [#360](https://github.com/NativeCAM/NativeCAM/issues/360)) and `Leaves a wall less than … / about … thick between it and "…" on the face at …` (they come within 1 mm without meeting, [#361](https://github.com/NativeCAM/NativeCAM/issues/361)). Fine when designed, such as a mortise cut from both faces; otherwise ask the human which cut to make shallower or move. Don't change the depths yourself.
- On an indexed rotary job, `Cuts only air: the turning before it has already removed everything it would cut` or `Everything it cuts is removed by the turning after it` (also `the rounding`, `the 3D rotary toolpath`, `the passes round the blank`): a pass round the blank removes the face toolpath's whole cut, so the part won't have that feature ([#393](https://github.com/NativeCAM/NativeCAM/issues/393)). The project's drawing disagrees with itself: ask the human whether the feature should be deeper or elsewhere. `sim --deviation` lists the same toolpaths as design conflicts.

Grep for them: `post … | grep -E '^\[(error|warning)\]'`. An empty result, a 0 exit status and the expected toolpath count in the `Generated n toolpaths` line are the minimum before a hand-over.

For what each check covers, see [Export checks](../controllers.md#export-checks-air-cuts-and-setup-sheets). The checks run the same way in the app's **Checks** panel and on **Export**.

## The simulator

`nativecam-cli sim` carves a heightmap with each bit's true shape (see [Command line](cli.md#sim)):

- **Rapids through material.** `[error] n rapid move(s) cut through material` is a crash waiting to happen. `sim` still exits 0, so grep its stdout for `[error]`.
- **Holder collisions.** `[error] n holder collision check(s) failed …` counts the collision checks `post` lists in full (the nut, the spindle or the shank into something).
- **Removed volume.** `Removed 82.8 cm³ of material`. Compare it with what the design should remove (a pocket's area × depth, say). A figure near zero means the toolpaths cut nothing. On a rotary job, each face's removal is reported on its own.
- **Gouges and material left.** `sim --deviation --fail-on-gouge` compares the stock with the model, and with the profiles', pockets', holes', V-carves', prisms', chamfers', edge profiles' and flutes' design (gouges only): it exits 1 on a gouge beyond the tolerance and names the toolpath and move. Run it on every flat job with a 3D model or a 2.5D toolpath it can judge, and report the cell size it printed with the result: a gouge narrower than about two cells may not show. For a posted file, `sim file.tap --project job.nativecam --deviation` checks what the controller will run, a rotary file included: it's simulated round the blank (#342). See [Deviation map](cli.md#deviation-map).
- **Two-sided jobs.** `sim` simulates each side in its own frame, side B starting with side A's through-cuts empty, and reports each side and both together. `--side A|B|both` picks; with both, `--png` writes Both Sides (side A above, side B's cuts below, lined up with side A) and a PNG per side. Look at Both Sides for cuts that meet through the board. See [Two-sided jobs](cli.md#two-sided-jobs).
- **The picture.** `--png` writes the heightmap, shaded, and darker where deeper. Look at it: holes where holes should be, nothing cut where nothing should be, letters the right way round.
- **Before and after.** To measure how much a change alters the part, simulate both G-code files on the same grid and compare the heightmaps:

  ```bash
  nativecam-cli sim before.tap --cell 0.25 --heights before.bin
  nativecam-cli sim after.tap --cell 0.25 --heights after.bin
  scripts/measure/compare_parts.py before.bin after.bin --rect 0 0 300 200   # mm; or --ellipse cx cy rx ry
  ```

  `scripts/measure/analyze.py job.tap` breaks a posted file down per toolpath (cutting and rapid length, retracts, plunges) with its own timing.

`sim` on a **G-code file** uses the default 24 × 18 × 0.75 in block and the starter tools by number, so it's only a rough check for another program's file. `sim` on a **project** simulates what `post` would write, and is the one to trust.

The simulator sees each bit from below: it can't show an undercut (a dovetail's, or a back bore's), and a wrapped wall shows very slightly radial. See [Known limits](../known-limits.md).

## Estimates

`post` prints the run-time estimate; `sim` on a project ends at the same job time. It times the posted moves with the controller's look-ahead planner, the machine's accelerations and corner tolerance, tool changes (`toolChangeSeconds`; 60 s manual, 15 s ATC) and, on a rotary job, each turn of the blank. See [Run-time estimates](../machines.md#run-time-estimates).

Report it as an estimate. The accelerations are class defaults (50 in/s² X/Y on the Avid profile) until the human runs the timing suite and the fit is applied, and no estimate has yet been timed against a real machine. `distance/feed alone` is the naive figure, for comparison only.

## Goldens and scripts/test.sh

When a task changes engine or post code, the test suite is the check:

```bash
scripts/test.sh                                  # the whole suite, optimised, in .build/tests
scripts/test.sh --filter GoldenPostTests         # one suite; the filter matches the type name
NATIVECAM_TEST_DEBUG=1 scripts/test.sh            # unoptimised, for a debugger
```

Use `scripts/test.sh`, not plain `swift test`. It adds the flags Swift Testing needs with only the Command Line Tools, and builds optimised, since the geometry and simulation are far slower unoptimised. GitHub Actions runs the same script, plus `swift build` for the app and the CLI, on every push to `main`; a pull request gets only a build of the app and the CLI: run `scripts/test.sh` yourself, on your branch with the latest `main` merged in, before a pull request merges.

**Golden G-code.** `GoldenPostTests` and one suite per controller compare posted files **byte for byte**, line endings included, with [`Tests/CAMCoreTests/Fixtures/golden/`](../../Tests/CAMCoreTests/Fixtures/golden/): a job reaching every branch of a post, the demos, each controller's acceptance program, and the saved projects in [`Fixtures/projects/`](../../Tests/CAMCoreTests/Fixtures/projects/). Every golden must also pass the export checks.

- A mismatch writes the new output to `.build/golden-actual/` (and CI keeps it as a `golden-actual` download).
- Only when the change is **meant** to alter the G-code, accept it with `NATIVECAM_UPDATE_GOLDENS=1 scripts/test.sh --filter <Suite>`, then read `git diff Tests/CAMCoreTests/Fixtures` line by line and say in the PR what changed and why. Never update goldens to make an unexplained difference go away.
- Saved projects in `Fixtures/projects/` are **never regenerated**. When the format changes, add a new one named for its format (`feature-vNN.nativecam`).
- New features add their own fixtures as new files: goldens, a saved project and, where it applies, import fixtures. The `*CatalogTests` suites post each catalogued fixture and check it.

**The invariant sweep.** `InvariantSweepTests` ([#303](https://github.com/NativeCAM/NativeCAM/issues/303)) posts every fixture and demo through every controller's post. It checks rules rather than bytes: no rapid below the stock top into uncut material, no stop with the spindle running, no zero feed, `G93` feeds in bounds, lines within the controller's limit, header extents that match the moves, and every message in the project's units. It also reads each posted file back and checks every feed move against the model it follows: no more than 0.025 mm into it, after arc fitting and rounding. On a rotary job, the setup sheet's X along the blank must agree with the file's. A sample of cases also runs on every machine in the catalogue, with each machine's fallout pinned in a golden. Every warning and error the job and the export checks report must be listed in the fixture's `<fixture>.expect` sidecar. The format is in [Development](../development.md#the-invariant-sweep).

- **A new fixture must pass the sweep.** If it's meant to trip warnings or errors, list them in its sidecar, as a new file next to it. Read each one before listing it: a warning nobody meant is a finding.
- **When the sweep fails on main or on your change,** decide whether the engine or the check is wrong. A real bug gets its own issue (`bug`, plus `safety` for a crash, gouge or wrong G-code) and a `broken: <invariant> #<issue>` or `[#<issue>]` line in the sidecar. Never edit a check, or a sidecar, to hide a failure you haven't explained.
- **When you fix a bug a sidecar names,** the sweep reports the line as stale. Delete it in the same PR.

`CommandLineTests` covers the CLI. Don't add a test count to any doc.

## Snapshot mode for UI screenshots

The app has a snapshot mode that renders the main window and more to PNGs, logs its checks, then quits. It's for screenshots in PRs and tutorials, and for checking UI changes without clicking through the app. It needs a logged-in Mac session with a screen: the window goes on screen for a moment, all but one column of points past the right edge. It doesn't run in CI.

```bash
scripts/build-app.sh                                                        # builds build/NativeCAM.app
build/NativeCAM.app/Contents/MacOS/NativeCAM \
  -NativeCAMSnapshotProject "$PWD/examples/Demo Sign.nativecam" \
  -NativeCAMSnapshotOut "$PWD/.build/snap" 2> .build/snap.log
grep -E 'check (PASS|FAIL)' .build/snap.log
```

**Never pass a plain file path to the app.** `NativeCAM job.nativecam` opens the file as a document in a window that waits for a person. Every path goes in as a `-Key value` pair, which AppKit reads as user defaults, not documents. Use absolute paths.

| Flag | What it does |
|---|---|
| `-NativeCAMSnapshotProject <path>` | The project (required) |
| `-NativeCAMSnapshotOut <dir>` | Where the PNGs go (required; made if missing) |
| `-NativeCAMSnapshotImport <file.dxf\|.svg\|.pdf\|.stl\|…>` | Imports a file first, as **File ▸ Import** and `nativecam-cli import` do (the same code), and logs each shape's layer. The project file isn't changed: to keep the import, use `nativecam-cli import` |
| `-NativeCAMSnapshotTemplate <template>` | Applies a template first, and draws the Apply Template sheet |
| `-NativeCAMSnapshotTemplateSetup YES` | …with its job setup |
| `-NativeCAMSnapshotTemplateMissing create\|skip` | …and what to do about missing layers |
| `-NativeCAMTemplatesFolder <dir>` | Where the Apply Template menu looks |
| `-NativeCAMSnapshotNest YES` | Nests every part first (300 layouts), checks the layout, draws `nest-sheet.png`, `nest-before.png`, `nest-after.png` (and `nest-after-sheet-2.png`…) |
| `-NativeCAMSnapshotNestLayouts n`, `-NativeCAMSnapshotNestSheets n` | …with `n` layouts, on up to `n` sheets |
| `-NativeCAMSnapshotInlay YES` | Makes an inlay pair from every closed vector first, draws the dialog (`inlay-sheet-*.png`) and the plug's inspector (`inspector-inlay-mismatch.png`) |
| `-NativeCAMSnapshotInlayBoundary margin\|vector\|board`, `-NativeCAMSnapshotInlayRaster YES` | …with that plug boundary, and raster flat clearing |
| `-NativeCAMSnapshotCalibration YES` | Saves the calibration programs to `calibration/` in the output folder, through the same review as the sheet (nothing past an error; warnings acknowledged), logs the review, and draws the sheet's tabs (`calibration-programs.png`, `calibration-fit.png`) and, when there's something to review, the review (`calibration-checks.png`, and `calibration-checks-warnings.png` without the programs that couldn't be made) |
| `-NativeCAMSnapshotSurfacing YES` | Builds and saves File ▸ Surface Spoilboard…'s programs (the whole bed, a 24 × 36 in board along Y one way) to `surfacing/` in the output folder, logs their checks, and draws the sheet (`surfacing-sheet.png`, `surfacing-sheet-custom.png`) and a refusal (`surfacing-sheet-refused.png`) |
| `-NativeCAMSnapshotSelect <n\|name>` | Draws the window again with that toolpath selected: its row highlighted in the sidebar and its inspector open (`window-selected.png`, #384). The highlight is grey, as a window that isn't the key one draws it: making it key would bring the app in front of the person's work. Name it as `post --toolpaths` does: its number in the run order from 1, its id, or a name only one toolpath has. A toolpath it can't find is a `check FAIL` saying why |
| `-NativeCAMSnapshotSimProgress <0.4\|40%\|move:N>` | Draws the simulation paused part way (#363): at that fraction of the run time (the scrubber's scale), or just after the job's move `N` (its motions in run order from 1; the pauses between toolpaths and the blank's turns aren't moves). Writes the window there (`window-sim.png`, with the simulation bar) and the 3D view there (`sim-progress-iso.png`, `sim-progress-top.png`), and logs `snapshot: sim progress: <time> of <total>, move m of n, in <toolpath>`. A move the job hasn't got is a `check FAIL` |
| `-NativeCAMSnapshotCanvasNotice YES` | Draws the window again with the note a refused drag of the job's first shape derived from a 3D model shows over the canvas, the shape selected (`window-canvas-notice.png`, #370), and logs the note. The note stays up for the picture instead of fading after 4 s. On a job with no derived shape it's a `check FAIL`: add `-NativeCAMSnapshotFromModel YES` to make some first |
| `-NativeCAMSnapshotFromModelMenu YES` | Draws **Toolpaths ▸ 2.5D from 3D Model…** greyed out with its help under it, for each reason it's off (#370): no 3D model (`from-model-menu-no-model.png`), the model on the rotary blank (`from-model-menu-rotary.png`) and several flat models with none selected (`from-model-menu-several.png`), each made from the job, and logs each reason. It's a drawing of the item and its help, not a picture of the system menu, which would wait for a person to close it. A job with no model gets only the first |

**What it writes:** `window.png` (the whole window as the window server composites it, Metal viewport included; the hooks above add `window-selected.png`, `window-sim.png` and `window-canvas-notice.png`, each a window of its own, put in its state once it has drawn the job and taken once the 3D view has finished a frame after that, logged as `check PASS: window-….png is a real frame in its state`), `sim-iso.png`, `sim-top.png` and `sim-below.png` (the finished simulation; `sim-below.png` is the iso view from underneath, showing the bottom face and the through cuts), on a flat job **Compare** can judge (a 3D model, or a 2.5D toolpath it can judge) `sim-deviation.png` and `sim-deviation-iso.png` (the finished stock with Compare on, from above and in iso), `deviation-legend.png`, `deviation-summary.png` and `deviation-probe.png` (the legend, the summary popover, and the legend with the probe pinned at the worst place), with the summary and the probe logged as `snapshot: deviation: …` and `snapshot: deviation probe: …`, `toolpaths-iso.png`, `inspector-*.png` (Job Setup, each toolpath's inspector, the machine setup step), `tool-T*.png` (each bit's editor), `setup-sheet.html`, and, where they apply, `sim-turning.png`, `sim-tile-2.png`, `tiles-top.png`, `corners-op-*.png`, `rest-op-*.png`, and on a job of 2 or more parts `part-labels.png` (`part-labels-sheet-2.png`, …: the top view with View ▸ Show Part Labels on) `nest-report.html` and `part-labels.html`. The full list is in [Development](../development.md#developer-aids).

**What it logs** on stderr, each line starting `snapshot: `: the job's issues (`job info: …`, `job warning: …`), the export checks (`export check: 0 job errors, 0 G-code errors`), and self-checks as `check PASS: …` or `check FAIL: …`. **`check PASS: window.png is a real frame of the job`** means the capture isn't blank and was taken after the 3D view finished a frame showing all of the job's toolpaths and its model (#394); `window 3D view drew N of N toolpaths` before it says what was drawn. Without it, don't use the PNGs.

**`scripts/snapshot-check.sh`** runs snapshot mode on every project in [`scripts/snapshot-projects.txt`](../../scripts/snapshot-projects.txt), each line a project and its flags. It fails when a run's `window.png` isn't a real frame or any check fails. `--build` builds the app first. Output goes to `.build/snapshot-check/<project>/`. Run it before relying on snapshot screenshots in a PR or tutorial:

```text
$ scripts/snapshot-check.sh
PASS  examples/Demo Sign.nativecam
PASS  examples/Demo Pawn.nativecam
…
PASS  Tests/CAMCoreTests/Fixtures/projects/cut-direction-v27.nativecam
```

`scripts/capture-window.sh` is different: it captures the windows of an app that's already running, for a session a person is driving. Snapshot mode is the agent's way in.

## A checklist before hand-over

- [ ] `post` exited 0, without `--force`
- [ ] `Generated n toolpaths` is the count expected, and every toolpath has a time
- [ ] no `[error]` lines; every `[warning]` read, fixed or reported
- [ ] `sim` printed no `[error]`, and its removed volume is plausible
- [ ] the heightmap PNG (or snapshot) looks like the design
- [ ] on a flat job: `sim --deviation --fail-on-gouge` exited 0, and its cell size is reported
- [ ] units: `outputUnits` is what the human's controller runs in (the file's header says `G20` or `G21`)
- [ ] tools: every bit has its own number, and the setup sheet's load order matches what the human has
- [ ] for rotary jobs: the direction note and the centre-height note passed on
- [ ] for nested or multi-part jobs: `post --report` printed `Parts:` with the count expected, and every shape it lists as `not cut out`, `off the sheet` or `partly cut free` is explained to the human
- [ ] for any controller other than Avid Mach4: said that its output hasn't been run on a real machine
- [ ] if code changed: `scripts/test.sh` passes, and any golden diff is explained
