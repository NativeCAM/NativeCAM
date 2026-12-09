# Command line for agents

[← Back to AGENTS.md](../../AGENTS.md)

`nativecam-cli` is the engine without the UI, in [`Sources/nativecam-cli/main.swift`](../../Sources/nativecam-cli/main.swift). This page lists every command with its arguments, defaults, outputs and exit status. The examples were run on the projects `demo` writes; output that changes from run to run (timestamps, how long generation took) will differ.

- [Building and running it](#building-and-running-it)
- [General behaviour](#general-behaviour)
- [demo, demo3d, demonest, demosheets, new](#demo-demo3d-demonest-demosheets-new)
- [post](#post)
- [sim](#sim)
- [acceptance](#acceptance)
- [calibrate timing, rotary, ladder](#calibrate-timing-rotary-ladder)
- [calibrate fit](#calibrate-fit)
- [machine](#machine)
- [tools](#tools)
- [template save](#template-save)
- [template apply](#template-apply)
- [nest](#nest)
- [import](#import)
- [rebind](#rebind)
- [save](#save)
- [flip](#flip)
- [What the CLI can't do](#what-the-cli-cant-do)

## Building and running it

```bash
swift build -c release --product nativecam-cli   # about a minute from clean; release matters, debug is far slower
.build/release/nativecam-cli post job.nativecam -o job.tap
```

`swift run -c release nativecam-cli …` works too, but it checks the build each time. In scripts, build once and call `.build/release/nativecam-cli`. The examples below write it as `nativecam-cli`.

## General behaviour

- **Exit status.** 0 on success. 1 when the command refuses or fails, with the reason on **stderr**: bad arguments, a file it can't read or write, a project from a newer format, `post` finding an error, a calibration program that can't be made. Issues and results go to **stdout**.
- **No arguments** prints a short usage line and exits 0. It lists only some commands; this page lists them all. An unknown command prints `unknown command <name>` and exits 1.
- **Options** are read by name from anywhere after the command (`-o out.tap` or `--air-cut 1`). An option given without its value is ignored, and so is an unknown option, so check spelling: `--airc-cut 1` cuts at full depth without a word. `import`, `rebind` and `save` are stricter: they refuse an unknown option or one missing its value.
- **Lengths on the command line** are in the units the command names: the G-code's units (`post --air-cut`, `calibrate`) or the project's display units (`nest`). Lengths inside project files are always millimetres (see [Project format](project-format.md#units)).
- **Issue lines** look like `[severity] <toolpath>: <message>` for the job's checks, and `[severity] G-code: <message>` for the export checks on the file. The severities are `info`, `warning` and `error`. See [Verifying output](verification.md#reading-posts-checks).
- **Reading a project** fails with `Can't read project <path>: <reason>` and exit 1. The reason comes from Swift's JSON decoder and doesn't name the field ("The data couldn’t be read because it is missing."), so compare your file's keys with a file the CLI wrote. See [Project format](project-format.md#when-a-project-wont-load).

## demo, demo3d, demonest, demosheets, new

```text
nativecam-cli demo|demo3d|demonest|demosheets|new <out.nativecam>
```

Writes a project, overwriting `<out.nativecam>` if it exists, prints `Wrote <out>` and exits 0. Without a path it prints the usage to stderr and exits 1.

| Command | Project |
|---|---|
| `demo` | The demo sign: 24 × 18 × 0.75 in Baltic birch, the text "AVID" V-carved, a plaque pocketed, four holes drilled and the sign cut out with tabs |
| `demo3d` | The 3D relief medallion: a mesh roughed (`rough3D`), finished with a ball nose (`finish3D`) and cut out |
| `demonest` | Shelf parts on the `Parts` layer, for [nesting](#nest) |
| `demosheets` | Shelf parts, frames and coasters: more than one sheet's worth, with parts that fit in other parts' holes |
| `new` | An empty project on the default machine (Avid PRO6060, Mach4, inches), with the default 24 × 18 × 0.75 in plywood |

They're the safe starting point for a project of your own: every required key is present and the tools are real ones from the starter library.

```text
$ nativecam-cli demo sign.nativecam
Wrote sign.nativecam
```

The rotary demos (the pawn and the table leg) aren't CLI commands. They're in [`examples/`](../../examples/) with the G-code they post. Their blanks leave **Held in chuck** (`stock.rotary.chuckGrip`) unset, since it's how the human holds the blank, so `post` refuses them until it's entered; their G-code is what they post with it at 0 (the length starting at the jaw face).

## post

```text
nativecam-cli post <project.nativecam> [-o out.tap] [--air-cut height] [--sheet out.html] [--report out.html] [--csv out.csv] [--labels out.html [--label-template 2x4|1x2-5/8|4x6]] [--rebind] [--force]
```

With a `--restart-*` flag it writes a restart file instead: see [Restart files](#restart-files). With `--group` or `--toolpaths` it writes a file for part of the job: see [Part of the job](#part-of-the-job-a-group-or-chosen-toolpaths).

Generates the toolpaths, runs the job's checks, posts the file for the project's machine, reads the file back with the export checks (`GCodeCheck`: against the controller, the toolpaths and the machine), prints every issue and, unless there's an error, writes the file.

| Argument | Default | Meaning |
|---|---|---|
| `<project>` | required | The project to post |
| `-o out` | the project's path | Where to write. Only the stem is used: the extension is always the controller's (`.tap` for Avid Mach4, `.nc`, `.ngc`, `.cnc` or `.sbp`), so `-o job.gcode` writes `job.tap` on Mach4 |
| `--air-cut h` | off | Raises every Z, safe height and park height by `h`, in the G-code's units, with X and Y unchanged. The file is named `<stem> (air cut).<ext>`, with `-o` too (a stem already ending in ` (air cut)` doesn't get it twice). `h` must be above zero, or it exits 1 |
| `--rebind` | off | First has every toolpath that finds its vectors by layer or kind (`vectorSelection`) look again, as Recalculate All does, and prints what changed (lines starting `Rebind:`). Only in memory: the project file isn't saved. Without it, `post` cuts exactly the `shapeIDs` the file lists |
| `--sheet out.html` | none | Also writes the printable setup sheet (see [Workflows](workflows.md#8-read-the-setup-sheet-and-run-time-estimate)). It's written before the error check, so it's written even when the G-code isn't |
| `--report out.html` | none | Also writes the nest report: each part cut free with its ID (`2-07`: sheet 2, seventh in reading order from the sheet's front-left corner), name, size and area, counts by name, each sheet's yield and leftover strip (6 in or more across), and the closed shapes that aren't parts, with why. Written only when the G-code is, from the same job, so its file names match. Refused (exit 1, nothing written) with `--air-cut`, `--restart-*`, `--group` or `--toolpaths`. A rotary job prints `No parts on a rotary job` and writes nothing |
| `--csv out.csv` | none | Also writes the parts list: `sheet,id,name,width_in,height_in,area_in2,inside_of,file,status` (`width_mm,height_mm,area_m2` in a metric project), one row per part, then the shapes not counted with no ID and `not cut out`, `off the sheet` or `partly cut free`. Written and refused as `--report` is |
| `--labels out.html` | none | Also writes a page of part labels to print at 100 %, one per part cut free: its ID, name, size, sheet, material, the part's outline and where it was on the sheet, and, when the project's `labelSettings.qrCode` is true, a QR code of `NativeCAM · <project> · sheet k of n · <id> · <name>`. Written and refused as `--report` is. Prints `Part labels -> <path> (<n> on <template> labels)` |
| `--label-template t` | the project's, else `2x4` | The label stock: `2x4` (2" × 4", 10 per Letter sheet), `1x2-5/8` (30 per Letter sheet) or `4x6` (a roll). Only with `--labels`; anything else exits 1 |
| `--side A\|B` | both | A two-sided job only: writes that side's file(s). The job's checks still cover both sides, and an error on either side refuses it. Refused (exit 1) on a one-sided job and with `--restart-*`, `--group` or `--toolpaths` |
| `--force` | off | Writes the file in spite of errors. **An agent never passes it** (see [AGENTS.md](../../AGENTS.md#hard-safety-rules)) |

**Files.** Usually one: `<stem>.<ext>`. More when the job needs them, named after the stem:

- One per tool when the controller can't stop for a tool change (Grbl without a sender that pauses, RichAuto, ShopBot without a tool changer): `<stem> 1 of 2 - T5.nc`, `<stem> 2 of 2 - T1.nc`
- One per sheet on a job nested onto several: `<stem> - sheet 1 of 2.tap`
- One per tile on a tiled job: `<stem> - tile 1 of 3.tap`

A side, sheet or tile with nothing to cut gets no file, and the others keep their numbers: on a tiled job the info line says so (`Export saves 2 files (tile 3 has nothing to cut, so no file)`), and the setup sheet's page for that tile says `Nothing to cut: no file`.
- One per side on a two-sided job: `<stem> - side A of 2.tap`, `<stem> - side B of 2.tap` (see [flip](#flip))

**Stdout.** The job's issues, then the export checks' issues, then `Setup sheet -> <path>` when asked, then with `--report` or `--csv` the parts summary and `Nest report -> <path>`, `Parts list -> <path>`, then a summary line and the run-time estimate. The parts summary counts only parts cut free, and names what isn't counted:

```text
Parts: 19 on 2 sheets (yield 61.3 %); not cut out: 1; off the sheet: 1
```

The summary line and the estimate:

```text
Generated <n> toolpaths in <s>s, <lines> lines -> <file>[, <file>…]
Estimated run time: H:MM:SS (cutting …, rapids …, tool changes/pauses …; distance/feed alone: …)
  <toolpath name>: H:MM:SS
```

There's one line per toolpath. On an indexed rotary job, each angle is its own toolpath (`Mortise @ 90°`).

**Exit status.** 0 when the file was written. 1 when the project can't be read, the machine has no post (`NativeCAM can't write G-code for Mach3 yet…`), a job with no errors has nothing to cut anywhere (`Nothing to cut, so there's no G-code to save.`, or `… on either side`, `… on any sheet`, `… in any tile`; no file, not even a header), or the job's checks or the export checks found an **error**. It then writes no G-code and ends with:

```text
Not written: the job has 1 error. Fix the errors above, or pass --force to write it anyway.
```

Errors include a program larger than the machine's travel in X, Y or Z (`[error] G-code: The program moves 78.0541 in in X, retracts and park included, 16.6791 in more than the machine's 61.3750 in of X travel.`) a 2.5D cut deeper than the bit's stickout, and a holder collision: the bit's shank, the collet nut or the spindle into the model, the material, a clamp or the rotary's parts, with the shortest stickout that clears (see [Verifying output](verification.md#reading-posts-checks)). With `--force`, `post` prints the same errors, then `Writing it anyway (--force): …`, writes the file and exits 0; only the human may ask for that. Warnings and infos never stop it.

**Example.** The demo sign on the default machine:

```text
$ nativecam-cli post sign.nativecam -o sign.tap
[info] Drill mounting holes: Cuts through the material (0.0200 in into the spoilboard).
[info] Cut out sign: Cuts through the material (0.0200 in into the spoilboard).
Generated 4 toolpaths in 0.01s, 893 lines -> sign.tap
Estimated run time: 0:06:54 (cutting 0:05:30, rapids 0:00:24, tool changes/pauses 0:01:00; distance/feed alone: 0:06:26)
  V-carve title: 0:01:26
  Pocket plaque: 0:02:18
  Drill mounting holes: 0:00:19
  Cut out sign: 0:01:48
```

The same project with the machine set to Grbl in millimetres (`"controller": {"family": "grbl"}`, `"model": "custom"`, `"outputUnits": "mm"`), so each tool gets its own file:

```text
$ nativecam-cli post grbl.nativecam
[info] Drill mounting holes: Cuts through the material (0.0200 in into the spoilboard).
[info] Cut out sign: Cuts through the material (0.0200 in into the spoilboard).
[info] Grbl can't stop for a tool change here, so this job is saved as 2 files, one per tool. Change the bit and re-zero Z before running each. (If the program that sends your files pauses on M6, name it under Machine ▸ Sends files with.)
Generated 4 toolpaths in 0.01s, 896 lines -> grbl 1 of 2 - T5.nc, grbl 2 of 2 - T1.nc
…
```

An error, here two tools given the same number, refuses the file:

```text
$ nativecam-cli post relief.nativecam -o relief.tap
Not written: the job has 1 error. Fix the errors above, or pass --force to write it anyway.
[error] Rest finish: Uses T7 for 1/8" Ball Nose, but “Finish relief” just before it uses T7 for 1/4" Ball Nose. No tool change is written between them, so this would cut with the 1/4" Ball Nose. Give each bit its own tool number.
$ echo $?
1
```

The `Not written` line goes to stderr, so in a terminal it can show before the issues, which go to stdout.

A project with no toolpaths posts a short, valid program with `Generated 0 toolpaths` and exits 0, so check the count.


### Restart files

```text
nativecam-cli post <project.nativecam> --restart-toolpath n [--restart-pass p] [--restart-exact] [--restart-no-stop]
                   [--restart-file n] [--restart-from running.tap] [--air-cut height] [-o out.tap] [--force]
nativecam-cli post <project.nativecam> --restart-line N [same options]
```

Writes a restart: the rest of the job from part way through, for after a broken bit, a power cut or an E-stop. Any `--restart-*` flag switches `post` to this mode. See [Restarting a job partway through](../using-nativecam.md#restarting-a-job-partway-through) for what the file does.

| Argument | Default | Meaning |
|---|---|---|
| `--restart-toolpath n` | required without `--restart-line` | The toolpath, from 1, in the file's run order: its toolpaths that cut anything, as the Avid header's `Toolpaths:` list numbers them |
| `--restart-pass p` | the toolpath's start | Pass `p`, from 1. A pass begins where the tool lifts to the plunge height or above |
| `--restart-line N` | none | The cutting move on line `N` of the full file, from 1 as a text editor counts, or the next one after it. Replaces `--restart-toolpath` |
| `--restart-exact` | off | Restart at the move itself with a feed straight down at the plunge rate, rather than at the start of its pass. Refused when the feed down would cut material |
| `--restart-no-stop` | off | Leave out the stop (`M00`) over the restart point |
| `--restart-file n` | 1 | On a tiled, multi-sheet or split-per-tool job, which file was running, from 1 |
| `--restart-from file` | none | The file that was running. Its `Created` stamp goes in the header, and it's an **error** if this project no longer writes the same program |
| `--air-cut h` | off | An air cut of the restart |
| `--sheet` | | Not allowed with a restart. Post the full job for its setup sheet |

**File.** `<stem> (restart at toolpath n pass p)<the full file's suffix>.<ext>`, for example `sign (restart at toolpath 2 pass 2).tap`. An exact restart adds where it resumes, `<stem> (restart at toolpath n pass p, exact line L)…` (pass 1 shows as `pass 1` here, though a snapped restart of pass 1 is just `(restart at toolpath n)`) (`move M`, the toolpath's move from 1, when you gave a toolpath and pass rather than a line), so it never overwrites the snapped restart of the same pass.

**Stdout.** The restart's header lines, indented, then the checks, then:

```text
Restart: <n> toolpaths, <lines> lines -> <file>
Estimated run time of the restart: H:MM:SS
```

**Exit status.** 1 with `Restart refused: …` for:

- a point past the end;
- a calibration program;
- a rotary job on an imported Vectric post;
- an exact plunge into material;
- an approach the simulation shows rapiding through material.

`--force` doesn't override a refusal. 1 with `Not written: the job has N errors…` when the job has an error, exactly when a plain `post` refuses it (#410): checked before the restart is worked out, so no restart of a job with a refused toolpath is written, whichever toolpath or line it starts at. 1 with `Not written: …` too when the restart's own checks or the export checks find an error, as for a normal `post`. A spin-up dwell of 0 s is a warning. The file's first spin-up keeps the machine's setting; the stop above the restart point dwells at least 3 s whatever it is.

**An agent may write a restart file. Running it is the human's,** as for every file (see [AGENTS.md](../../AGENTS.md#hard-safety-rules)). Hand it over with its header, every warning, and the line the human said the controller showed. Never guess the line or the pass: ask the human where the job stopped.

### Part of the job: a group or chosen toolpaths

```text
nativecam-cli post <project.nativecam> --group name [--full-retract] [--air-cut height] [--sheet out.html] [-o out.tap] [--force]
nativecam-cli post <project.nativecam> --toolpaths 1,3,Name [same options]
```

Writes a file for part of the job, as **Export Group…** and **Export Selected Toolpaths…** do in the app: a toolpath group (`toolpathGroups` in the project, see [Project format](project-format.md#toolpath-groups-and-hiding)), or toolpaths named by their number in the run order (from 1, `project.operations`), their id or their exact name, separated by commas.

The file is the full job cut down, never the toolpaths generated on their own. Later toolpaths are generated against what the earlier ones cut, so the file's moves, links included, are exactly the full file's for those toolpaths. That means it **assumes the included toolpaths that run before its last one were already cut**: a link can rapid down to just above a floor an earlier pocket cleared, and a rest pass cuts only what the earlier one left. Its header and its checks name each such toolpath.

| Argument | Default | Meaning |
|---|---|---|
| `--group name` | none | The group, by name or id. Exits 1 when no group or more than one has the name, listing the groups |
| `--toolpaths list` | none | Toolpaths by number, id or name. Not with `--group` |
| `--full-retract` | off | Generates the whole job again with every link going up to safe Z (`retractMode` `full`) for this file only, then cuts that down, so no link relies on the earlier toolpaths' cuts. The project isn't changed |
| `--air-cut h` | off | An air cut of the part, as for `post`: the file is `<stem> (air cut).<ext>` (`Sign - Finish (air cut).tap`, or `part (air cut).tap` with `-o part.tap`) and its first line is the `AIR CUT` comment, above the part's header |
| `--sheet out.html` | none | The part's own setup sheet: its toolpaths, the tool to load first, and what it assumes was cut |
| `-o out` | `<project> - <group>` | The stem to write. With `--toolpaths`, the default is `<project> - <toolpath name>` for one toolpath and `<project> - selected` for more |

**Air cuts and real cuts never share a name.** Every `post` path (the whole job, part of it, a restart) exits 1 and writes nothing, not even the setup sheet, when an air cut would replace a file that has no `AIR CUT` line at the top (it may be the real cut), or when a real cut's name says "air cut". Move the old file or pick another `-o`; don't delete the human's files to get past it.

Toolpaths that aren't included in the output (`"enabled": false`) are left out with an info line. Hidden ones (`"hidden": true`) are included: hiding is display only. A tile or sheet with none of the part's toolpaths gets no file. On a tiled job the registration holes stay only when the part starts at the job's first toolpath.

**Stdout.** The header lines, indented, then the job's issues and the part's checks (`[warning] Part of the job: …`), then:

```text
Part of the job: <n> toolpaths, <lines> lines -> <file>[, <file>…]
Estimated run time of the part: H:MM:SS
```

**Exit status.** 1 for no such group or toolpath, a part with nothing to cut (every toolpath of it turned off), a calibration program, or an error in the job's checks or the file's, as for `post`. Warnings, including the "assumes these were already cut" one, don't stop it.

**Example.** `Tests/CAMCoreTests/Fixtures/projects/toolpath-groups-v1.nativecam`, the demo sign in groups "Clear" and "Finish":

```text
$ nativecam-cli post "Grouped sign.nativecam" --group Finish
[info] Drill mounting holes: Cuts through the material (0.0200 in into the spoilboard).
[info] Cut out sign: Cuts through the material (0.0200 in into the spoilboard).
  PART OF Grouped sign: group “Finish”
  Cuts 2 V-carve title (T5)
  Assumes already cut: 1 Pocket plaque (T1)
  Links stay low over cleared material: cut those first
[warning] Part of the job: This file assumes these were already cut: 1 Pocket plaque (T1). Its links stay low over the material they clear, so cut them first, or export it retracting fully between cuts.
Part of the job: 1 toolpath, 463 lines -> Grouped sign - Finish.tap
Estimated run time of the part: 0:01:28
```

The file opens with its own tool change (`T5M6`), as every NativeCAM file does. **Hand over the warning with the file:** the human must cut the earlier toolpaths first, or ask for `--full-retract`. Never pass `--full-retract` to hide the warning without saying so; it changes every link in the file.

## sim

```text
nativecam-cli sim <project.nativecam | file.tap|.nc|.gcode|.ngc|.cnc|.txt|.sbp> [--side A|B|both] [--png out.png] [--cell mm] [--heights out.bin] [--no-arcs] [--rebind]
                  [--project p.nativecam] [--deviation] [--deviation-png out.png] [--deviation-report out.json]
                  [--tolerance x] [--against model|allowance] [--fail-on-gouge]
```

Simulates material removal on a heightmap and prints what it found.

| Argument | Default | Meaning |
|---|---|---|
| `<input>` | required | A project, or a G-code or ShopBot file from any program. The extension decides which: anything other than those listed is read as a project |
| `--side A\|B\|both` | `both` | Two-sided projects only: which side to simulate ([Two-sided jobs](#two-sided-jobs)). On a one-sided project or a G-code file it's refused |
| `--png out.png` | none | Writes the heightmap as a PNG. On a wrapped rotary job it's the blank unrolled. On a two-sided job with both sides, it's Both Sides, with a PNG per side beside it |
| `--cell mm` | automatic | The grid's cell size in millimetres. Smaller is finer and slower |
| `--heights out.bin` | none | Writes the heightmap as little-endian binary: Int32 columns, Int32 rows, Float64 cell size, Float64 origin x, Float64 origin y, then columns × rows Float32 heights (mm, Z = 0 at the material top) |
| `--no-arcs` | off | Projects only: posts without arc fitting (`outputArcs` off) before simulating |
| `--rebind` | off | Projects only: rebinds in memory first, as `post --rebind` does, and prints what changed. A G-code file with it is refused |
| `--project p.nativecam` | none | G-code files only: the project the file was posted from. It supplies the material block, its bits by number (before the starter library's) and, for the deviation map, the model and the 2.5D design. A project input with it is refused |
| `--deviation` | off | Compares the simulated stock with the 3D model and the 2.5D design and prints the summary ([Deviation map](#deviation-map)). Every flag below turns it on too |
| `--deviation-png out.png` | none | Writes the deviation map: the stock tinted blue where material is left and red where it's gouged, with a legend |
| `--deviation-report out.json` | none | Writes the summary and the worst places as JSON, lengths in mm |
| `--tolerance x` | 0.004 in / 0.1 mm | The band either side of the model that counts as on target, in the project's units. Never below what the cells can show for the bits used: a finer one is refused |
| `--against model\|allowance` | `model` | `allowance` compares with the model grown by the largest 3D roughing allowance all round (square to its surface, as roughing leaves it), to check a roughing pass |
| `--fail-on-gouge` | off | Exits 1 when any gouge goes beyond the tolerance |

**A project** is generated as `post` would generate it, and played at its run-time estimate's pace. **A G-code file** is read with `--project`'s block and bits when given, or else with the default project's settings: the 24 × 18 × 0.75 in sheet, the Avid Mach4 dialect, and the starter library's tools by number (an unknown number gets T1). A job on other material is simulated on the wrong block. Its job time is the simulator's own timing of the moves, without the estimate's planner model. Tapping and boring cycles are read as Avid Mach4 runs them. Words it can't read come out as `[warning]` lines.

**A rotary file** (#342) needs `--project` with its rotary project, and is then simulated round the blank as the project is: moves that turn the blank as they cut (A words on feed moves, in G93 inverse time or per minute) carve the blank all the way round, and indexed moves (A turned between cuts, or a blank turned by hand at each `Turn the blank to …` stop) are cut into the face at their angle. The rotary axis's letter, **Reversed** and an axis along Y come from the project. The file doesn't say which a move is, so each tool's moves are split at every rapid that turns the blank, and each part is judged by what it does: a feed that turns the blank is wrapped, one off the axis centreline is indexed, and the rest follow their neighbours (or the project's face angles). Removed volumes match the project's simulation; the job time is the file's own timing (G93 moves take what their F word says), and per-minute rotary feeds on the Grbl family are timed as linear moves, so roughly. Without `--project`, or with a flat one, a file with A words gets a `[warning]` and is simulated as if the blank never turned.

**Stdout**, on a flat job:

```text
$ nativecam-cli sim sign.nativecam --png sign.png --heights sign.bin
Simulated 850 steps on a 1826x1370 grid (0.33 mm cells) in 0.02s
Removed 410.7 cm³ of material; job time 0:06:54
Wrote sign.bin
Wrote sign.png
```

On a rotary job, each face is reported on its own (their removals overlap, so they aren't added up):

```text
$ nativecam-cli sim indexed.nativecam
Simulated 136 steps on a 1524x254 grid (0.20 mm cells) in 0.00s
Rotary blank, job time 0:00:37:
  Face at 0°: removed 4.8 cm³ below the face
  Face at 90°: removed 4.8 cm³ below the face
  Face at 180°: removed 4.8 cm³ below the face
  Face at 270°: removed 4.8 cm³ below the face
$ nativecam-cli sim wrapped.nativecam
Simulated 591 steps on a 1271x798 grid (0.20 mm cells) in 0.88s
Rotary blank, job time 0:00:25:
  Wrapped toolpaths: removed 2.0 cm³ all the way round (heights and PNG show the sheet unrolled)
```

When a rapid move cuts material it adds `[error] <n> rapid move(s) cut through material`, and for a project whose holder collision checks fail `[error] <n> holder collision check(s) failed (<e> error(s)): nativecam-cli post lists them` (`[warning]` when none is an error), but **the exit status stays 0**. Search stdout for `[error]`. A file it can't read exits 1 (`Can't read <path>`, or `G-code error: …`). The 3D rotary demos take tens of seconds.

### Two-sided jobs

On a two-sided project ([`flip`](#flip)) each side is simulated in its own frame, as its file is cut: side A from the full blank, then side B on the board turned over. Side B's starting grid has side A's through-cuts already empty, mapped through the board; side A's partial cuts are on the face that's now down, so they don't show on it. `--side A` simulates side A only, `--side B` side A first (for side B's start) and reports side B only, and `--side both`, the default, reports both and what they remove together:

```text
$ nativecam-cli sim job.nativecam --png job.png
Two-sided job: side A, then the board turned over top to bottom, about X, then side B, which starts with side A's through-cuts already empty.
Side A: simulated 429 steps on a 1937x1291 grid (0.24 mm cells) in 0.44s; removed 41.7 cm³; time 0:01:41
Side B: simulated 353 steps on a 1937x1291 grid (0.24 mm cells) in 0.45s; removed 41.8 cm³; time 0:01:14
Both sides: removed 76.2 cm³ in all; job time 0:02:55
Wrote job.png (both sides: side A above, side B's cuts below, lined up with side A)
Wrote job - side A of 2.png (side A, in its own frame)
Wrote job - side B of 2.png (side B, in its own frame)
```

"In all" counts a cell both sides cut once, so it's less than the two sides added up where their cuts overlap through the board. With both sides, `--png` writes **Both Sides**: side A from above on top, a dark band, and side B's cuts below, mapped into side A's frame so each lines up with side A above it (side B as if seen through the board from side A). Where the two sides' cuts meet through the board, both halves show a hole. `"<png> - side A of 2.png"` and `"- side B of 2.png"` are each side in its own frame; side B's shows side A's through-cuts. `--heights` writes one file per side, named the same way. With `--side A` or `--side B`, `--png` and `--heights` write that side's grid to the path as given. Rapids through material are reported per side (`[error] Side B: <n> rapid move(s) cut through material`). The deviation map compares one side at a time: with `--side both` any deviation flag exits 1 with `pass --side A or --side B`.

### Deviation map

`--deviation` (or any deviation flag) compares the simulated stock with the design the job's toolpaths cut to, cell by cell. Positive values are material left; negative ones are gouges. What's compared on a flat job:

- **The model**, wherever it covers a cell. Every toolpath's cuts count against it, a 2.5D one's too.
- **The model's base**, inside a Selected vectors or Whole material boundary and off the model, where the 3D toolpaths cut down to it.
- **The material round the model** with Boundary: Model outline, within the bit's radius and the margin of the model's outline. It must stay uncut, so only gouges count there.

- **The 2.5D design**, wherever no 3D toolpath reaches, for gouges only. A profile's part (inside an outside profile) and a band beside a pocket, a hole or a groove (the bit's diameter, at least 2 mm) must stay at the top. Nothing may go deeper than the cut depth in a profile's kerf, an "On" cut's groove, a pocket or a drilled hole. A drilled hole's design is its drawn circle, never the bit: a bit wider than the hole cuts a ring past it into the band that must stay at the top, a gouge (`post` warns of it too), and a hole drilled at a point, with no drawn size, isn't compared. A V-carve (an inlay pocket or plug too) and a prism are followed down their slopes: the depth at each cell is worked out from its distance to the drawn outline and the V-bit's angle (a V-carve's walls rise from the flat depth to the outline; a prism rises from its depth at the outline to its ridge, its inside corners valleys along their bisectors), never from the toolpath, so nothing may go below that, and a band 2 mm wide beside them must stay at the top. A chamfer and an edge profile are their bit swept along the line the design puts its axis on (a V-bit's tip `width` out from a top-edge chamfer's vector, a form bit's pilot on the edge), the highest material left at each distance being where the bit is narrower than that distance, so any profile is followed, an ogee's included; a sharp-cornered V-bit chamfer's faces are mitred at its corners, as a prism's. A profile whose bit is wider above its tip than the offset it rides at (a form bit, riding the line with its pilot) is its bit swept along the tool centre's path the same way, its tip at the cut depth, judged on the part's side; a negative allowance is measured from none, so it still shows. An edge profile judges only the part, not the waste its passes' leads and the cut-out cross. A flute (ball, bull nose, V or tapered ball) is its bit swept along the vector with the tip at the ramped depth, found exactly on each straight piece; one that follows a 3D model measures its depth from the drop-cutter's surface, never below the map's own reading of the model under the bit (so a drop-cutter that read low can't take the target down with the toolpath), and its groove replaces the model's target under it (so it isn't a gouge in the relief), or, where nothing else is compared (a model no 3D toolpath cuts), is a 2.5D target of its own. Where toolpaths overlap, the deepest cut wins. Not judged: flutes cut with a flat end mill, form or dovetail bit, half a cell each side of every vertical designed wall (a posted file's arcs can put a wall a hair from the drawn line), a dogbone's or T-bone's corner, and a prism's or sharp chamfer's corner too sharp to mitre (under about 11°). On a V-bit's slope the tolerance's floor grows by 0.01 mm over the tangent of its half angle, and with a form bit by 0.01 mm: what a hair's horizontal difference reads as. A chamfer's, edge profile's or flute's bit is allowed 0.02 mm more reach than designed (the outline's flattening and the arc fitting), since where a profile meets the surface steeply a thousandth of a millimetre sideways reads as a tenth straight down.

Off the model, cells a 2.5D toolpath of the project cuts by design (the cut-out's kerf, a pocket beside the relief) aren't compared against the model. A job with no 3D model is compared with its 2.5D design alone, and the summary says `Deviation vs 2.5D design (gouges only)`. Rotary jobs are covered under [On a rotary blank](#on-a-rotary-blank). Jobs nested onto several sheets and jobs with nothing to judge (no 3D model and no 2.5D toolpath it can judge: rounding, mouldings, or flutes cut with a flat end mill) can't be compared yet. Any deviation flag on one of them exits 1 with `nothing to compare: …`, so a script never takes silence for a pass. A G-code file needs `--project` to supply the model.

```text
$ nativecam-cli sim relief.nativecam --deviation --fail-on-gouge
Simulated 20185 steps on a 889x635 grid (0.20 mm cells) in 0.58s
Removed 101.5 cm³ of material; job time 0:08:26
Deviation vs model on 0.20 mm cells (tolerance ±0.0040 in; gouges narrower than about 0.0157 in may not show, and show no deeper than they are)
  Compared 309422 cells: 93.9% within tolerance, 6.1% left, 0.0% gouged
  Gouge: none beyond tolerance
  Left: 2 place(s) beyond tolerance; most 0.0734 in at X 5.3031 Y 4.0276 in, 1.165 in², cut deepest by "Finish relief" move 7776
  Not compared: 43495 cells off the model that 2.5D toolpaths cut by design
```

With a gouge, the summary gives each place beyond the tolerance, worst first, with its depth, where it is, its area, and the toolpath and move that cut deepest there (and the file's line, for a G-code file):

```text
  [warning] Gouge: 1 place(s) beyond tolerance; worst at least 0.0191 in at X 5.9409 Y 3.2795 in, 0.008 in², cut deepest by "Segment 2 (T7)" move 3449 (line 6003)
[error] 1 gouge(s) beyond the tolerance (--fail-on-gouge)
```

How to read it:

- **A gouge is at least as deep as shown.** The simulation can only leave a cell higher than the true cut, so cells hide a gouge narrower than about two of them, or read it shallower. They don't invent one. Pass a smaller `--cell` to look closer.
- **Material left** is the sum of everything a bit can't reach (a ball's radius in a corner, a groove narrower than a tapered ball's tip) and of the cells' own coarseness.
- **Steep surfaces.** The value is the vertical difference times the slope's cosine, an estimate of the distance across the surface, so a wall a hair off doesn't read as millimetres. Cells steeper than 80° are counted on a `Steep` line and flagged `steep` in the report. They're still compared.
- **The tolerance's floor.** A cell centre can be 0.7 of a cell from where a bit's tip passed, which leaves the bit's profile height there standing, and arcs are simulated as chords. The tolerance can't go below those two.
- **Who cut it.** `cut deepest by "<toolpath>" move <n>` names the move that brings its bit lowest at the worst cell. On a wrapped job that reach is measured round the axis, with the simulation's own geometry (#400): a bit pointing at the axis reaches further round the blank at depth than its radius on the sheet, so a deep, narrow bit isn't passed over for a wider one that also came near.
- **A design conflict.** When the toolpath that cut deepest cut to its own design there, and the design it went below is another toolpath's, the spot says so (#404): `…, cut deepest by "Roundover" move 58: a design conflict, "Roundover" cuts to its own design here, below what "Cut out panel" designs`. A shallow profile round a panel that a deeper roundover has already cut reads like this. It's still a gouge (the part isn't left as the other toolpath designs it) and `--fail-on-gouge` still exits 1: change one of the two designs. Flat and wrapped jobs, not an indexed face.
- **A drawn part's top is kept** (#403): a closed shape no toolpath cuts, with a pocket or V-carve cut inside it, keeps its whole top, as `post` holds other toolpaths' bits clear of it ([Using NativeCAM](../using-nativecam.md#tabs-and-start-points)).
- **Without any deviation flag,** `sim` prints exactly what it always has.

`--deviation-report` writes the same as JSON (`against`: `model`, `model + allowance`, either with ` and 2.5D design`, or `2.5D design`; on a rotary blank, every design compared joined by ` and `: `model` or `model + allowance`, `turned profile`, `rounding`, `2.5D design`, such as `turned profile and rounding` (#355); a report with faces joins its sections' with `; `; `design`, the cells judged against the 2.5D design, left out when there are none; `cellSize`, `tolerance`, `toleranceFloor`, the cell counts, the `bands` from gouge beyond 4× the tolerance to left beyond 4×, and up to 10 `gouges` and 10 `leftovers`, each with `x`, `y`, `deviation`, `area`, `cells`, `steep`, `toolpath`, `move` and `line`, and `conflict`, the other toolpath's name, on a design conflict).

#### On a rotary blank

On a rotary job (#250), `--deviation` compares the simulation round the blank, laid flat as its unrolled sheet: X along the blank, and A round it with A0 in the middle. Each cell is compared by its distance from the axis:

- **3D rotary roughing and finishing:** the model's outside along the ray from the axis, grown by the allowance all round with `--against allowance`. A ray that doesn't close round the model (where the axis isn't inside it) isn't compared and is counted. Nor is the stretch where the cutter reaches past the model's ends.
- **Turned Profile:** the drawn profile itself, not the slightly larger surface the cutter follows. Spans drawn on the blank's surface are gouges only, against the blank as entered, so a square pommel never reads as left. Never grown by the allowance (#355): a Turned Profile's finish always runs with its roughing, so the stock is finished. `--against allowance` on a job whose only roughing is a Turned Profile's is refused with exit 1, and on a job with 3D rotary roughing too it adds the allowance to the model only.
- **Rounding:** its diameter, over the stretch its cutter's centre covers, where no model or profile is the target.
- **Where designs overlap,** the outermost is the target, whatever the order of the toolpaths, and the blank as entered is the only limit. So a Rounding cut smaller than the model or the drawn profile, or a second profile drawn lower, shows as a gouge, named.
- **The stubs and the rest of the blank:** gouges only. Inside the chuck's jaws nothing is compared.
- **Wrapped profiles, pockets, drilled holes, flutes, chamfers and edge profiles:** each is judged against its own bit's envelope round the axis, gouges only. A drilled hole's design is its drawn circle, never the bit: a bit wider than the hole cuts a ring past it, a gouge, and a hole with no drawn size (a point) leaves its toolpath not compared. A flute that follows a model is never designed below the model's own surface under the bit's centre, read by the map's ray cast, whatever the generator's drop-cutter reads.
  - **How the target is built:** the bit is stamped, with the simulation's own shape, along a tip path worked out from the drawing:
    - a profile: the outline offset by the bit's radius, plus a positive allowance and a finishing pass's;
    - a pocket: the area inset by the bit's radius;
    - a hole: its centre;
    - a flute: its ramps and depth, following its model when it does;
    - a chamfer: the drawn edge offset by the bevel's width (and each overcut lap) to the chosen side, at the depth its width and start depth set, with a V-bit; with sharp corners the tip is mitred and rises along each valley's bisector, as on a flat job. With a form bit, its axis is placed by the width;
    - an edge profile: each pass's axis off the drawn edges it profiles (the outside, the holes, or both), at its depth.
  - **Why not the flat design:** round the axis a bit reaches a little past the flat design's wall, and a ball or V flute, a chamfer's V-bit or an edge profile's form bit cuts deeper than the flat slope rule says. The flat design would read these as gouges on a correct job (down to 7.3 mm on a roundover).
  - **Where designs overlap:** every wrapped cut is stamped on whatever the other designs keep (a turned profile, a model, a Rounding, the blank), so a flute grooves a finished leg only within its own envelope, whatever the order of the toolpaths. A flute over a model stays two-sided.
  - **Not compared:**
    - half a cell at each wall's edge, as on a flat job;
    - the band past a profile's toolpath on the waste side, where its leads may go (`leadCells` in the JSON);
    - the waste side of an edge profile's edges, where its passes' leads and entries go (`edgeWasteCells` in the JSON). There the edge profile has no say, as on a flat job.

    Both bands leave out only cells no other toolpath designs: a neighbouring part, its cut, or the material kept along its walls, as the flat map reads them, stays compared, so a bit or lead cutting into it is a gouge.
  - **Not judged:** wrapped V-carves and prisms, and a pocket or inside profile narrower than its bit. The cells their cutter reaches aren't compared, and are counted and named (`excludedCut` and `wrappedNotJudged` in the JSON).
  - **A wrapped job of only those** is refused, with exit 1.
- **Indexed faces** (toolpaths at an index angle): each face is compared on its own grid, as a flat job is, against the design of that face's own toolpaths (profiles, pockets, holes, V-carves and the rest, and a 3D model on the face). A face with nothing the map judges (a flute cut with a flat end mill, say) isn't compared, and the report says which faces and how many toolpaths (`uncomparedFaces` and `indexedToolpaths` in the JSON).

The slope correction is radial: the difference times how square the surface is to the ray. Spots give X along the blank, as the G-code gives it, and the angle: `at X 4.9900 in A60.0°`. The JSON adds `a` (degrees) to each spot, and `hidden`, `nearEnds` and `jaws` counts. The PNG is the unrolled blank.

A job with indexed faces gets one report with a section per grid: `Round the blank:` first (when anything is compared there), then `Face at 90°:` and so on, each with its own counts and spots, under a first line that gives the gouges on every grid together. A spot on a face gives the face's own design X and Y and the face: `at X 2.1654 Y 1.0000 in on the face at 90°`. The JSON's counts and spots are all the sections' together, each spot on a face with `face` (its index angle, degrees), and `sections` holds each grid's own report. The PNG stacks a labelled strip per grid, each a pixel per cell of its own grid, over one legend. `--fail-on-gouge` exits 1 on a gouge on any grid.

**Where a pass round the blank meets a face** (#378): a Turned Profile, a Rounding or a 3D rotary toolpath is judged round the blank against its own design, over the faces' cuts too, so a pass that cuts below its design over a face is a gouge in `Round the blank:`. When the design round the blank removes a face's cut, entirely or in part, that's a design conflict, not a gouge: the cut isn't on the part as drawn. Each face toolpath it happens to gets its own line, under the sections, when at least 1% of its cut, and at least 10 cells, is removed (the cut's rim, a cell wide, isn't counted):

```text
[warning] Design conflict: "Pin holes" on the face at 90° — the turning removes this cut entirely; it cuts nothing
[warning] Design conflict: "Panel" on the face at 0° — the rounding removes 9% of this cut
```

The JSON lists them in `faceConflicts`, each with `face`, `toolpath`, `share` (0–1) and `by` (what's cut round the blank). A conflict doesn't make `--fail-on-gouge` exit 1. `post` doesn't warn of a face cut that's entirely in air yet (#393).

What it can't tell you:
- **The A axis.** It compares NativeCAM's own A convention, so it doesn't check that A turns the way your machine does, or that **Reversed** is set right. Jog A positive before a wrapped job, as always.
- **Across faces.** Each face's grid holds only its own toolpaths' cuts. A cut one face's toolpaths make into another face's part isn't on that face's grid, so it isn't seen there (`post` warns when one face's cut meets another's, #360). The report says so on every job with faces, a clean one included.
- **Not yet compared:**
  - what wrapped V-carves and prisms cut;
  - a 3D toolpath on an indexed face.

A posted rotary file is compared as the project is (`sim file.tap --project job.nativecam --deviation`, #342), simulated round the blank. Its worst spots name the project's toolpaths, without the file's line numbers.

```text
$ nativecam-cli sim baluster.nativecam --deviation
Deviation vs the turned profile on 0.20 mm cells (tolerance ±0.0040 in; …)
  Compared 1115604 cells: 91.4% within tolerance, 8.6% left, 0.0% gouged
  Gouge: none beyond tolerance
  Not compared: 101346 in the chuck's jaws
  Stubs, and spans drawn on the blank's surface, count gouges only. The map compares NativeCAM's own A convention: …
```

The deviation map only reads the toolpaths. It never changes G-code, and `post` doesn't run it.

## acceptance

```text
nativecam-cli acceptance [machine.nativecam] [--controller family] [--sender name] [--units inch|mm] [--tool-change m6|pause|atc] [-o stem]
```

Writes the acceptance test program for a controller: a square, circles from 1 to 50 mm radius in all four quadrants, a helix, a 3-second dwell and two tool changes, in scrap 0.5 mm deep. **The human runs it,** in check mode where the controller has one, then as an air cut, then in scrap. See [Trying a new controller safely](../controllers.md#trying-a-new-controller-safely).

| Argument | Default | Meaning |
|---|---|---|
| `machine.nativecam` | the default machine (Avid PRO6060, Mach4, inches) | Use this project's machine. Only the machine is read |
| `--controller f` | the machine's | `mach4`, `grbl`, `grblHAL`, `fluidNC`, `carbideMotion`, `linuxCNC`, `masso`, `centroid`, `buildbotics`, `openSBP`, `richAuto` (and `mach3`, `uccnc`, `planetCNC`, `winCNC`, which have no post, so it exits 1). `mach4` is Avid's Mach4 profile: it keeps the machine's model, so on an Avid machine it writes exactly what leaving `--controller` out writes, and over a project on another controller it writes the Avid Mach4 program. Every other name also sets the machine model to Custom. Names are case-sensitive |
| `--sender s` | none | The program that sends files to a Grbl-family controller, such as `gSender`. It decides whether `M6` can stop for a tool change |
| `--units u` | the machine's | `mm`; **any other value means inches** |
| `--tool-change t` | the machine's | `m6`, `pause` (M0) or `atc`; other values are ignored |
| `-o stem` | `acceptance-<dialect id>` | The output stem; the extension is the controller's |

It checks the program as [`post`](#post) checks a job: the job checks that apply to its toolpaths (machine travel, the bit's stickout and cutting length, spindle range, maximum feed, rapids into the material, tool numbers) and the export checks on each file, errors first. Chip-load advice is left out: the program's feeds are fixed so every controller runs the same moves. On a machine smaller than the full-size program (290 × 155 mm, parked 25 mm up), it's fitted first: the layout scaled to 80, 60 or 40%, and on a short Z axis a 5 mm park and clearance and a shorter stickout, each listed as an `[info]` line. Tell the human the stickout to set (see [Trying a new controller safely](../controllers.md#trying-a-new-controller-safely)). Then it prints `<post name> acceptance test -> <file>` for each file. A post that writes one file per tool writes three: `acceptance-grbl 1 of 3 - T1.nc`, `… 2 of 3 - T2.nc` and `… 3 of 3 - T1.nc`. **An error writes nothing and exits 1** (`Not written: the acceptance test has N errors for this machine`), as does a controller with no post; there's no `--force`. Warnings are printed and the file is written, so report them.

```text
$ nativecam-cli acceptance
Avid CNC Mach4 acceptance test -> acceptance-avid-mach4.tap
$ nativecam-cli acceptance --controller grbl --sender gSender --units mm -o grbl-test
[warning] G-code: Line 14: Whether M6 stops for the tool change depends on the program sending the file. Make sure yours pauses on M6. (2 more lines like this.)
Grbl via gSender acceptance test -> grbl-test.nc
```

## calibrate timing, rotary, ladder

```text
nativecam-cli calibrate timing|rotary|ladder [project.nativecam] [--controller c] [--sender s] [--units inch|mm] [-o stem]
    timing: [--window WxH] [--air height]
    ladder: [--tool n] [--material kind] [--depth d] [--rungs n] [--step-rpm]
```

Writes a calibration program for the project's machine, or for the default Avid PRO6060 on Mach4 without a project. **The human runs it on the machine and times it.** The project is the first argument ending in `.nativecam`. `--controller`, `--sender` and `--units` work as for [`acceptance`](#acceptance). Lengths are in the G-code's units.

| Program | What it does | Files |
|---|---|---|
| `timing` | The timing suite: lines, squares, arcs, segments, a zig-zag, rapids, a helix and an F-change line, each run for about 40 s in the air. `--window WxH` is the area it moves over (24x24 in or 600x600 mm by default; bigger than the travel is refused). `--air h` is the height above the material (1 in or 25 mm, never below 25 mm) | `stem.<ext>`, the recording sheet `stem.html`, the times file `stem-times.csv` |
| `rotary` | The rotary check: a turn in inverse time (`G93`) and rapid turns of 360° and 720° | as for `timing` |
| `ladder` | A chip-load ladder: rungs cut at rising feeds, for judging the chip by ear and eye. `--tool n` comes from the project's toolpaths or the starter library (T1 by default). `--material` is `plywood`, `hardwood`, `softwood`, `mdf`, `laminatedParticle`, `softPlastic` or `hardPlastic` (the project's, or `hardwood`). It also takes `--depth d`, `--rungs n` (7) and `--step-rpm` | `stem.<ext>` and `stem.html` (no times file) |

The stem defaults to `calibration-timing`, `calibration-rotary` and `calibration-ladder`. A program that can't be made, or that fails its own checks, is refused with `Not written: <reason>` and exit 1. On a Z axis too short for the ladder parked an inch up with the bit's stickout, the ladder is fitted first: a 5 mm park and clearance, a shorter stickout and, if need be, thinner scrap, printed as an `[info] Fitted to the machine's Z travel: set the bit to stick out …` line and given in its setup lines, so in the file's header and on the recording sheet. Tell the human the stickout to set: with the bit out further, the park can be past the top of the Z travel. On a machine too slow for the thickest rungs, the top rung is capped at its highest feed and the rest spread up to it, printed as `[info] The top rung is capped at the machine's highest feed of …`, with where it lands against the chart. A machine with room for fewer than three rungs at the spindle's lowest speed is refused (`Not written: At 6000 RPM, the spindle's lowest speed, the machine's highest feed of 1000 mm/min is 0.083 mm/tooth …`).

```text
$ nativecam-cli calibrate timing
Avid Mach4 timing suite -> calibration-timing.tap
Recording sheet -> calibration-timing.html
Times file -> calibration-timing-times.csv
  line-1  Line at 100 in/min: 2x, about 57.7 s
  …
  fchange-alternating  F-change line, two feeds: 3x, about 51.0 s
Moves take about 0:17:13, plus the stops
$ nativecam-cli calibrate ladder --material plywood --rungs 5
Avid Mach4 chip-load ladder -> calibration-ladder.tap
Recording sheet -> calibration-ladder.html
  Rung 1: 93.6 in/min at 13000 RPM, 0.0036 in/tooth, below the chart
  …
  Rung 5: 327.6 in/min at 13000 RPM, 0.0126 in/tooth, above the chart
Moves take about 0:00:16
$ nativecam-cli calibrate timing --window 100x100
Not written: The 100 × 100 in window is bigger than the machine's 61.375 × 61.375 in of travel. Make it smaller in Calibration Programs (or with --window).
```

The times file is CSV. `#` lines are comments, then `program`, `controller`, `units` and the program's settings, then a `section,count,name,estimate_s,measured_s` table. The human fills in `measured_s`.

## calibrate fit

```text
nativecam-cli calibrate fit <times.csv> [more-times.csv …] [project.nativecam] [--apply] [-o out.nativecam]
```

Fits the machine's X/Y acceleration, Z acceleration, Z rapid rate, corner tolerance and (from the rotary check) turn speed to the measured times. It prints each value before and after, each section's error before and after, and the F-change and `G93` verdicts. Without a project it fits the default Avid PRO6060.

- A times file with no `measured_s` filled in is refused: `Not fitted: No times have been entered yet.`, exit 1.
- Without `--apply` it changes nothing and says `Nothing changed: add --apply to write these values into the project's machine.`
- `--apply` writes the fitted values, each marked `measured` in the machine's `provenance`, into the project **in place** unless `-o` names another file. It needs a project.

**An agent never fills in `measured_s` and never applies a fit of times nobody measured** (see [AGENTS.md](../../AGENTS.md#hard-safety-rules)). Only a times file the human returned after timing the program on the machine may be fitted, and even then pass `-o`:

```text
$ nativecam-cli calibrate fit calibration-timing-times.csv shop.nativecam --apply -o shop-fitted.nativecam
Fitted Timing suite times for PRO6060 (5 × 5 ft), Avid Mach4:
  X/Y acceleration: 50.0 in/s² -> …
  …
Applied x/y acceleration, z acceleration, z rapid rate, corner tolerance (junction deviation) to shop-fitted.nativecam
```

## surface

```text
nativecam-cli surface [project.nativecam] [--area bed|WxH] [--inset x] [--bit n] [--stepover 50] [--depth d] [--passes n]
    [--along x|y] [--one-way] [--overshoot x] [--clamp-overshoot] [--clearance z] [--board t]
    [--controller c] [--sender s] [--units inch|mm] [-o file] [--no-air-cut]
```

Writes a spoilboard surfacing program for the project's machine, or for the default Avid PRO6060 on Mach4 without a project, plus an air-cut copy raised 1 in (25 mm), named `<file> (air cut).<ext>` as every air cut is (`board (air cut).tap` with `-o board.tap`). It's the counterpart of **File ▸ Surface Spoilboard…** ([Surfacing the spoilboard](../using-nativecam.md#surfacing-the-spoilboard)). **The human runs it, air cut first.** The project only lends its machine and tools and isn't changed. `--controller`, `--sender` and `--units` work as for [`acceptance`](#acceptance). Lengths are in the G-code's units.

| Option | Default | Rules |
|---|---|---|
| `--area` | `bed`: the travel less `--inset` (1/4 in or 6 mm) on each side | `WxH` is a board. Every move keeps `--inset` clear of the travel's limits: a board, or its lines with their overshoot, that would come nearer is refused |
| `--bit n` | the starter surfacing bit, T8 (1-1/4") | a surfacing bit or flat end mill from the project's toolpaths or the starter library. Its feed and RPM are used; a feed above the machine's highest is refused |
| `--stepover` | 50 (percent of the bit) | 10 to 90; a warning above 80 |
| `--depth` | 0.02 in or 0.5 mm per pass | at most min(flute length, 1/8 in or 3 mm); a warning above 1/16 in or 1.5 mm |
| `--passes` | 1 | 1 to 20; the total no deeper than the flutes, a warning above 1/8 in |
| `--along` | `x` | lines along X or Y |
| `--one-way` | zig-zag | every line climb, with a retract between: for reading tram |
| `--overshoot` | the bit's radius + 1/8 in (3 mm) | none on the whole bed: its lines stop on the area's edges. `--clamp-overshoot` shortens a board's to keep the margin, with a warning, instead of refusing |
| `--clearance` | 0.5 in or 12 mm | every rapid stays at or above it |
| `--board t` | none | the spoilboard's thickness: refused when less than 1/2 in (12 mm) would be left |

The program's first line is `(Z ZERO: TOP OF THE SPOILBOARD {touch plate on the board})`. XY zero is the area's front-left corner (for the whole bed, the inset in from the front-left limits of travel). The spindle dwells at least 3 s before the first contact, whatever the machine's spin-up dwell. A custom board plunges in free air past its edge; the whole bed ramps in over at least twice the bit's diameter. The file is checked with the same read-back as `post`, plus its own: every cut at exactly −k × the depth, the lowest point at the total depth, no rapid below the clearance, the program's whole extent at least the inset inside the travel (by span on a board; by position on the whole bed, zeroed the inset in from the front-left limits). Both files must pass, or nothing is written. The names are checked before anything is written, as `post --air-cut`'s are: a program whose name says “air cut” (`-o "board (air cut).tap"`, with or without `--no-air-cut`) is refused, and so is an air cut that would replace a file without an `AIR CUT` line at the top, which may be a real cut. Both exit 1 with `Not written: …`. An earlier air cut is replaced.

```text
$ nativecam-cli surface
Avid Mach4 spoilboard surfacing -> surface-spoilboard-61x61in.tap
Air cut (Z raised 1 in) -> surface-spoilboard-61x61in (air cut).tap
  60.875 × 60.875 in, 99 lines along X 0.621 in apart, both ways (zig-zag), 1 x 0.02 in = 0.02 in deep
  1-1/4" Surfacing Bit: 150 in/min, 12000 RPM; overshoot 0 in, entry: ramp of 2.5 in
  Z ZERO: TOP OF THE SPOILBOARD (touch plate on the board)
  XY ZERO: the front-left corner of the area, 0.25 in in from the front-left limits of travel: …
Estimated run time: 0:40:53
$ nativecam-cli surface --area 60x24
Not written: With the 0.75 in overshoot at each end, the lines run 61.5 in in X, more than the 60.875 in of travel left with 0.25 in kept clear of each limit. Shorten the overshoot to 0.437 in or make the area smaller.
$ nativecam-cli surface --area 12x12 --one-way --stepover 90 --depth 0.01
[warning] A stepover of 90% is above 80%: fine for reading tram, but it can leave ridges.
Avid Mach4 spoilboard surfacing -> surface-spoilboard-12x12in.tap
…
```

Warnings print as `[warning] …` and the file is still written: report them with it. The human must clear the bed (every clamp off, every screw head below the cut), zero Z on the board's top and run the air cut first, watching both far corners for a soft-limit stop. Where the PRO6060 homes and where its soft limits sit hasn't been checked, and no surfacing program has run on a real machine yet: say so when you hand the files over.

## machine

```text
nativecam-cli machine <settings file> [--apply project.nativecam [-o out.nativecam]]
```

Reads machine limits from a controller's own settings and prints each value with where it came from. The file can be a Grbl or grblHAL `$$` dump, Mach4's `Machine.ini`, a LinuxCNC INI, a FluidNC `config.yaml` or a Fusion 360 `.mch`. The format is worked out from the contents. `--apply` writes every value it found (and the controller family, which also sets the model to Custom) into the project's machine, **in place** unless `-o` names another file. Values for a rotary axis the project's machine doesn't have are skipped, with a note.

```text
$ nativecam-cli machine grbl-settings.txt
Grbl $$ settings
  Controller: Grbl
  X travel: 31.496 in  ($130 X max travel (mm))
  Y travel: 31.496 in  ($131 Y max travel (mm))
  Z travel: 3.937 in  ($132 Z max travel (mm))
  Rapid X/Y: 197 in/min  (the lower of $110 and $111 max rate (mm/min))
  Rapid Z: 59 in/min  ($112 Z max rate (mm/min))
  Max cutting feed: 197 in/min  (the lower of $110 and $111 max rate (mm/min), which caps cutting feeds too)
  Acceleration X/Y: 19.7 in/s²  (the lower of $120 and $121 acceleration (mm/s²))
  Acceleration Z: 7.9 in/s²  ($122 Z acceleration (mm/s²))
  Corner tolerance: 0.000 in  ($11 junction deviation (mm))
  Max RPM: 24000 RPM  ($30 max spindle speed)
  Note: Soft limits are off ($20=0), so Grbl won't stop a move past the travel. NativeCAM's export check still compares the job with the travel.
$ nativecam-cli machine grbl-settings.txt --apply shop.nativecam -o shop-grbl.nativecam
…
Applied to shop-grbl.nativecam
```

Values print in the project's display units with `--apply`, otherwise in the file's units. A file it can't read exits 1 (`Can't read <path>: <reason>`). The settings must come from the human's own controller: don't write a `$$` dump or `Machine.ini` from guesses.

## tools

```text
nativecam-cli tools <library.tools | .vtdb | .json> [-o out.json]
```

Reads a Fusion 360 (`.tools`), Vectric (`.vtdb`) or NativeCAM (`.json`) tool library and prints what came across: the count by shape, what was skipped and why, and which values were estimated. `-o` saves it as a NativeCAM library (`{"tools": [...]}`), numbered T1, T2, … in order, for `template apply --tools`. A file it can't read exits 1.

```text
$ nativecam-cli tools Tests/CAMCoreTests/Fixtures/router-bit-feeds/form-bit-library.json -o lib.json
NativeCAM tool library: 4 tools, 0 skipped
  Dovetail: 1
  End Mill: 1
  Form: 2
  estimated: cutting length for 0, feed rate for 0, some value for 0
Wrote 4 tools to lib.json
```

The tools a project uses are copied into each toolpath (`operations[].tool`), so a library is only needed for `template apply`.

## template save

```text
nativecam-cli template save <project.nativecam> -o <out.nativecamtemplate> [--no-setup]
```

Saves the project's toolpaths, with their tools and settings and (unless `--no-setup`) its job setup, as a toolpath template. The template's name is the file's name. It prints how each toolpath will find its vectors. A toolpath with no `vectorSelection` gets one worked out from its shapes: `Text`, `Circles` and so on, or `Selected vectors` when there's no rule that fits. `-o` is required.

```text
$ nativecam-cli template save sign.nativecam -o Sign.nativecamtemplate
Saved 4 toolpaths to Sign.nativecamtemplate (format 1)
  V-carve title: Text
  Pocket plaque: Selected vectors
  Drill mounting holes: Circles
  Cut out sign: Selected vectors
```

A `Selected vectors` toolpath finds nothing when the CLI applies the template, because the CLI has no selection. Give such toolpaths a layer rule before saving (see [Project format](project-format.md#how-a-toolpath-finds-its-shapes)).

## template apply

```text
nativecam-cli template apply <template.nativecamtemplate> <project.nativecam> [-o out.nativecam | --in-place]
    [--setup] [--tools library.json] [--create-layers | --skip-missing]
```

Adds a template's toolpaths to a project and binds each one to the shapes its rule finds. It matches each tool to a library (the starter library unless `--tools`) and prints what each toolpath found.

| Argument | Default | Meaning |
|---|---|---|
| `-o out` | `<project> + <template>.nativecam` beside the project, then `… 2.nativecam` and so on if that's taken | Where to write |
| `--in-place` | off | Overwrite the project. Not with `-o` |
| `--setup` | off | Also use the template's job setup (material thickness, origin, heights; never the material's width and height or a rotary blank) |
| `--tools lib.json` | the starter library | The library its tools are matched against (shape, flute direction, diameter, angle, tip and corner radius; not numbers or names) |
| `--create-layers` | off | Make the layers the template's rules need and the design lacks, empty |
| `--skip-missing` | off | Leave out each toolpath whose layers are all missing. Not with `--create-layers` |

When the design lacks a layer the template needs and neither flag is given, it writes nothing and exits 1, naming the layers. Bad flag combinations are refused before anything is read.

```text
$ nativecam-cli template apply sign-layers-v1.nativecamtemplate board.nativecam -o x.nativecam
The design has no layers “V-Carve”, “Pocket”, “Holes”, “Cut Out”, which the template's toolpaths find their vectors on. Pass --create-layers to make them (empty, so vectors can be put on them later) or --skip-missing to leave out those toolpaths.
$ nativecam-cli template apply Sign.nativecamtemplate sign.nativecam -o applied.nativecam
  V-carve title: Text: 1 vector
  Pocket plaque: Selected vectors: 0 vectors, added empty
  Drill mounting holes: Circles: 4 vectors
  Cut out sign: Selected vectors: 0 vectors, added empty
  T5 60° V-Bit 1/2": in the library
  T1 1/4" Upcut End Mill: in the library
Material 0.7500 in; 2 toolpaths found no vectors
Wrote applied.nativecam (format 1)
```

Without `-o` the `Wrote` line prints the absolute path. Toolpaths that found no vectors are still added. `post` then warns about each one (`No vectors on layer “Pocket”…`) and cuts nothing for it, so read the `found no vectors` count.

## nest

```text
nativecam-cli nest <project.nativecam> [-o out.nativecam | --in-place] [--spacing x] [--margin x] [--turns none|90|N]
    [--grain] [--seconds s] [--seed n] [--evaluations n] [--sheets n] [--sheet-size WxH] [--no-holes] [--svg preview.svg]
```

Nests every part onto the sheet, as **Toolpaths ▸ Nest Parts…** does, and writes the project with the parts moved. A part is a closed shape (with its holes and what's cut inside it) that a toolpath cuts out. Shapes made only of open vectors, or cutting across the material, stay where they are. See [Nesting parts](../using-nativecam.md#nesting-parts).

| Argument | Default | Meaning |
|---|---|---|
| `-o out` / `--in-place` | `<project> nested.nativecam` beside it | Where to write; pass one, not both |
| `--spacing x` | twice the cut-out bit's diameter plus 1/8 in (3 mm in a metric job), so a neighbour's cut never reaches a part's tabs | The gap between parts, in the project's display units. It isn't saved in the project |
| `--margin x` | the spacing | The gap to the sheet's edges |
| `--turns` | `90` | `none`, `90`, or a number of evenly spaced turns (1–72) |
| `--grain` | off | Keep parts along the grain |
| `--seconds s` | 5 | How long to search |
| `--evaluations n` | none | Try exactly `n` layouts instead of searching for a time. With the same `--seed`, it gives the same layout every time. **Use it in scripts and tests** |
| `--seed n` | 1 | The search's random seed |
| `--sheets n` | 10, or the job's sheet count if more | Most sheets to use. When parts are left over it suggests `--sheets n+1` |
| `--sheet-size WxH` | the job's | The size of every sheet after the first, in display units, such as `48x96` |
| `--no-holes` | off | Keep parts out of other parts' holes |
| `--svg file` | none | Draws the layout, the sheets side by side |

Rotary jobs, and jobs with nothing to nest, are refused with exit 1.

```text
$ nativecam-cli nest demosheets.nativecam --evaluations 200 --seed 1 -o nested.nativecam
Nested 19 of 19 parts in 0.3 s (200 layouts tried), spacing 0.6250 in, edge margin 0.6250 in
On 2 sheets: sheet 1 8 parts, sheet 2 11 parts
In other parts' holes: Bracket 3 in Frame 2, Coaster 1 in Frame 1, Coaster 2 in Frame 2, Coaster 3 in Frame 1, Coaster 4 in Frame 1
Parts fill 57% of the 44.5181 in of the last sheet they use (61% of all the sheets' area)
Wrote nested.nativecam
$ nativecam-cli nest demosheets.nativecam --evaluations 100 --sheets 1 --no-holes -o one.nativecam
Nested 6 of 19 parts in 0.1 s (100 layouts tried), spacing 0.6250 in, edge margin 0.6250 in
Parts fill 75% of the 47.3746 in of the sheet they use (74% of the sheet)
  Didn't fit, stays where it is: Tray
  …
  Didn't fit, moved beside the sheet: Shelf 1
  13 parts didn't fit on 1 sheet; pass --sheets 2 to use another sheet
Wrote one.nativecam
```

Parts that don't fit still exit 0, so read the `Nested x of y` line. Posting a job nested onto several sheets writes one file per sheet.

## import

```text
nativecam-cli import <project.nativecam> <file>… (-o out.nativecam | --in-place) [--units in|mm] [--layer name]
    [--keep-coords | --center | --at x,y] [--sheet n] [--depth d | --true-size] [--up z|y]
```

Adds vector files (`.dxf`, `.svg`, `.pdf`, `.ai`) and 3D models (`.stl`, `.obj`, `.3mf`, `.ply`, `.usdz`, `.usd`, `.usda`, `.usdc`) to a project, as **File ▸ Import** does, through the same code: one shape per layer (named `<file> – <layer>` when the file has more than one), DXF points as a separate `… points` shape of 1 mm circles for a Drill toolpath, and each model centred, scaled down to 90% of the material if it's larger, and carved no deeper than the material less 0.02 in (on a rotary blank, laid along the axis). Then every toolpath that finds its vectors by layer or kind (`vectorSelection`) picks them up. Toolpaths whose vectors were chosen by hand are never touched. Several files are imported in the order given.

| Argument | Default | Meaning |
|---|---|---|
| `<project>` | required | The project to add to |
| `<file>…` | at least one | The files to import |
| `-o out` / `--in-place` | **one is required** | Where to write: `-o` a new file, or `--in-place` to overwrite the project. Both together, neither, or `-o` naming the project itself are refused |
| `--units in\|mm` | none | The unit of a file that carries none: a DXF without `$INSUNITS`, STL, OBJ or PLY. **A DXF without `$INSUNITS` is refused without it.** A mesh without it is read in millimetres. A file that states its unit keeps it, with a warning if `--units` says otherwise. SVG and PDF always use their own units (an SVG without physical units is read at 96 px per inch, with a warning) |
| `--layer name` | the file's layers | Puts every imported vector shape (not 3D models) on this layer, for a toolpath or template that finds its vectors there |
| `--keep-coords` | the default | Keep the file's coordinates. **A drawing that doesn't then lie on the material is refused**, with its extent and the material's |
| `--center` | off | Centre each drawing on the material, as the app does with one that doesn't fit |
| `--at x,y` | off | Put each drawing's bounding-box lower-left corner at x,y, in the project's display units |
| `--sheet n` | 1 | On a job nested onto several sheets, the sheet the shapes go on and are placed against |
| `--depth d` | in proportion to the model's size | A model's carved depth, in display units. Deeper than the material less 0.02 in is refused |
| `--true-size` | off | Place each model at its **true size**: scale 1 and carved to its own height, however it compares with the material. Use it for a part whose real dimensions matter (a mortise's depth, a hole's diameter). A model thicker than the material warns (set the material at least as thick); one larger than the material warns as any drawing does. Not with `--depth`. On a rotary blank it doesn't apply (warned) |
| `--up z\|y` | the importer's guess (Z for STL and 3MF, Y for OBJ, PLY and USD) | A model's up axis |

Only one of `--keep-coords`, `--center` and `--at` may be given. They place drawings; models are always centred. Nothing is written until every file has been imported, so a refusal (exit 1) leaves no file behind: an unreadable or unsupported file, a file with no usable vectors, a unitless DXF without `--units`, a drawing off the material, a `--depth` too deep, `--depth` with `--true-size`, an unknown option.

For each file it prints the unit it read the file in and why (`as the file says`, `from --units`, or `assumed`), the importer's notes as `[warning]` lines (units guessed, paths left open, duplicates removed, entities skipped), each shape added with its layer, size, extent and paths (`… open` when some paths aren't closed: a profile or pocket needs closed ones), and how it was placed. **A drawing under 1% of the material's size, or larger than the material, warns**: that's usually the wrong unit, and the warning names the other one. Then it prints every toolpath whose vectors changed, the toolpaths kept as chosen by hand, and the file written with its format.

```text
$ nativecam-cli import target.nativecam cli-two-layers-inch.dxf cli-points.dxf -o two.nativecam
cli-two-layers-inch.dxf: inches, as the file says
  Added “cli-two-layers-inch – Profile” on layer “Profile”: 6.0000 × 4.0000 in from (2.0000, 2.0000) to (8.0000, 6.0000), 1 closed path
  Added “cli-two-layers-inch – Pocket” on layer “Pocket”: 2.0000 × 2.0000 in from (4.0000, 3.0000) to (6.0000, 5.0000), 1 closed path
  Kept the file's coordinates
cli-points.dxf: inches, as the file says
  Added “cli-points points” on layer “Holes”: 4.0394 × 2.0394 in from (2.9803, 2.9803) to (7.0197, 5.0197), 4 closed paths
  Kept the file's coordinates
Toolpaths whose vectors changed:
  Pocket (Layer “Pocket”): 0 → 1 vector (1 added)
  Drill holes (Layer “Holes”): 0 → 1 vector (1 added)
  Cut out part (Layer “Profile”): 0 → 1 vector (1 added)
Kept as chosen by hand: Hand-picked V-carve (1 vector)
Wrote two.nativecam (format 1)
$ nativecam-cli import target.nativecam cli-no-units.dxf -o x.nativecam
Not written: cli-no-units.dxf has no $INSUNITS in its header, so its unit is unknown. Pass --units in or --units mm to say what it was drawn in.
$ nativecam-cli import target.nativecam cli-off-material.dxf -o x.nativecam
cli-off-material.dxf: inches, as the file says
  Added “cli-off-material” on layer “Profile”: 4.0000 × 3.0000 in from (30.0000, 30.0000) to (34.0000, 33.0000), 1 closed path
Not written: cli-off-material.dxf doesn't fit on the material in the file's coordinates. The drawing runs from (30.0000, 30.0000) to (34.0000, 33.0000) in; the material is 24.0000 × 18.0000 in from (0, 0). Pass --center to centre it on the material, or --at x,y to put its lower-left corner there.
```

These files are the test fixtures in `Tests/CAMCoreTests/Fixtures/import`, imported into `projects/cli-import-target.nativecam`; their full output is in `Fixtures/golden/cli-*.txt`. A toolpath whose rule finds nothing still has no vectors (`0 → 0` isn't printed: nothing changed), and `post` then warns about it, so check each toolpath you expected to pick up the import is in the list.

## from-model

```text
nativecam-cli from-model <project.nativecam> (-o out.nativecam | --in-place) [--model name] [--outline]
    [--slices d1,d2,…] [--section] [--floors] [--holes] [--hole-size inscribed|vertex] [--clearance x]
    [--bit n] [--drill-bit n] [--vectors-only]
```

2.5D from a 3D model (#180): vectors that **follow a flat 3D model**, and toolpaths on them that can't cut into it. With none of `--outline`, `--slices`, `--floors` or `--holes` it makes the outline, the floors and the holes.

- **Outline** (`--outline`, or the default when no feature flag is given: `--slices`, `--floors` or `--holes` alone leave it out): the model's outline from above, exact, kept `--clearance` clear (0.01 mm, or 0.0004 in, by default; in display units). Unless `--vectors-only`, an outside profile through the material round it (0.02 in into the spoilboard, tabs on) with `--bit n` (a tool in the project, or the starter library; T1 by default). Through holes in the outline are cut out too.
- **Slices** (`--slices d1,d2,…`, depths below the material top in display units): at each depth, the area with nothing of the model above it, kept the same clearance clear. Cut round a slice to its depth for a part thicker than the bit. No toolpaths are made for slices.
- `--section` adds the true cross-section at each slice depth, as a reference vector. Where the model overhangs it (an undercut), it warns with the area: cut round the slice, not the section.
- **Floors** (`--floors`): each flat floor below the model's top (faces within 0.5° of flat, within 0.01 mm of each other), as the area a pocket may clear at it, kept the clearance clear of the model, and a **Pocket** to the floor's highest point with `--bit`. A deeper floor inside one is part of it (a stepped pocket). The pocket's depth **follows the model** (`followsModel`). A blind round hole's own floor is drilled, not pocketed. A floor too narrow for the bit gets no pocket (`Not pocketed: …`, once). It warns when a floor isn't quite flat (what's left standing), when parts of it are too narrow for the bit, when flat areas face down (not cut) and when faces are nearly flat (left standing), and notes that inside corners keep the bit's radius.
- **Holes** (`--holes`): round holes straight along Z (8 sides or more, every corner within max(0.01 mm, 0.5%) of a circle), grouped by size and depth, cut at the **inscribed** size (the largest circle inside the facets; `--hole-size vertex` for the circle through their corners; a group whose facets are coarse enough that the gouge check would refuse that gets no toolpath, with `Not drilled: … Use --hole-size inscribed`) less the clearance. Each group gets a **Drill**: plunged with `--drill-bit n` when it's 0.95 to 1 × the hole, else bored on a helix with `--bit` when the hole is at least 1.05 × the bit, else plunged with `--bit` if it fits, else **listed and not drilled**. Blind holes' depths follow the model; through holes go 0.02 in into the spoilboard. A counterbore is two holes. Openings that aren't holes (a hexagon socket, a slanted hole) are listed with why.

New toolpaths go before the model's cut-out, floors shallowest first, then holes. The shapes go on layers `From model · Outline`, `From model · Slice <depth>`, `From model · Section <depth>`, `From model · Floor <depth>` and `From model · Holes Ø<d> × <depth>` (or `through`). They follow the model: move, turn, scale it or change its depth and they're worked out again (on reading, saving and generating), and so are the toolpaths on them. Running `from-model` again keeps the features already made, with their IDs and toolpaths, and adds the new ones. A slice remembers the depth it was made at. When the model changes depth the slice moves with it; running `from-model` again with that depth in `--slices` moves it back (`Moved (with its toolpaths) …`, naming the toolpaths that now cut that cross-section again) rather than adding a second. A slice still where it was made never moves: asking for another depth adds a slice. All the model's shapes keep one clearance: running it again gives every one the `--clearance` asked for (0.01 mm when none is), and says which changed. A derived shape's name and layer follow its depth when the model changes depth (not names changed by hand), and toolpaths that find their vectors by that layer follow too. A derived shape moved, turned or scaled in the file is put back where its model has it, and `post` says so (`[info] … was put back where the model has it`): move the model instead. Two toolpaths on the same model's derived shapes aren't checked against each other as parts (both keep clear of the model and are checked against it).

It prints the model's size as placed against its true size and the material, with a warning when it's scaled, carved shallower than its true height or a different thickness from the material (import it with `import --true-size` for a part's real dimensions), then each shape added or kept, and each toolpath added. Refused (exit 1, nothing written): no 3D model, several and no `--model`, a model on the rotary blank, a slice outside the model, `--section` without `--slices`.

```text
$ nativecam-cli from-model block.nativecam --outline --slices 0.25 --section -o derived.nativecam
“test-block” is 7.8740 × 3.1496 × 0.7480 in as placed; its true size is 7.8740 × 3.1496 × 0.7480 in; the material is 0.7500 in thick
Added “test-block outline” on layer “From model · Outline”: 2 loops, 7.8760 × 3.1516 in from (8.0620, 7.4242); the cut keeps 0.0004 in clear of the model
Added “test-block slice 0.2500 in down” on layer “From model · Slice 0.2500 in”: 4 loops, 7.8760 × 3.1516 in from (8.0620, 7.4242); the cut keeps 0.0004 in clear of the model
Added “test-block section 0.2500 in down” on layer “From model · Section 0.2500 in”: 4 loops, 7.8740 × 3.1496 in from (8.0630, 7.4252)
Added toolpath “Cut out test-block”: an outside profile through the material with T1 1/4" Upcut End Mill, tabs on
…
Wrote derived.nativecam (format 37)
```

Floors and holes, the cabinet side with the 1/8" bit (its 5 mm shelf-pin holes bored on a helix):

```text
$ nativecam-cli from-model cab.nativecam --bit 2 -o cab-d.nativecam
…
Added “cabinet-side floor 0.2500 in down” on layer “From model · Floor 0.2500 in”: 1 loop, 24.0000 × 12.0000 in from (0.0000, 3.0000), 0.2500 in deep; the cut keeps 0.0004 in clear of the model
Added “cabinet-side holes Ø0.1952 in × 0.5000 in” on layer “From model · Holes Ø0.1952 in × 0.5000 in”: 3 holes at the inscribed size, cut at Ø0.1932 in to keep 0.0004 in clear of the walls
Added toolpath “Pocket floor 0.2500 in down”: a pocket 0.2500 in deep with T2 1/8" Upcut End Mill, following the model's depth
Added toolpath “Bore holes Ø0.1952 in × 0.5000 in”: holes bored on a helix with T2 1/8" Upcut End Mill, 0.5000 in deep, following the model's depth
…
Wrote cab-d.nativecam (format 38)
```

With the 1/4" bit alone the shelf-pin holes are listed instead: `[warning] Not drilled: 3 holes Ø0.1952 in × 0.5000 in: no bit fits a 0.1932 in hole (T1 0.2500 in). Add a smaller bit (--drill-bit).`

**Toolpaths on derived vectors are checked against the model** when they're generated, kind by kind:

| Kinds | What happens |
|---|---|
| Profile, pocket, drill, V-carve, fluting, prism, moulding | Checked: the bit's real shape is dropped on the model's triangles along every cutting move (links, leads and ramps too). More than 0.01 mm into the model is an error (`Cuts up to about 0.2500 in into the 3D model …`, the overcut found, not the wall's height), and `post` refuses the file; more than 0.002 mm is a warning |
| 3D roughing, 3D finishing | Checked the same way, but these cut the model's own surface (the derived shape only bounds them), so they're allowed their path tolerance and the arc-fitting tolerance on top: 0.03 mm on Avid's Mach4 profile |
| Chamfer, edge profile | Not checked: their job is to shape the part's edge. `post` says so (`[info] Not checked against the 3D model …`) |
| Rounding, 3D rotary roughing and finishing, Turned Profile | Refused on derived vectors: they can't be checked (derived vectors are flat) |
| Any kind with a form or dovetail bit | Refused: its shape can't be dropped on the model |

`sim --deviation` compares such a job with the model, gouges only. `post` warns when a model with derived shapes goes below the material's bottom (the part would come out thinner than the model), and the setup sheet lists each toolpath that follows a model, what's checked and the over-size. A floor or holes that are no longer in the model (it changed) leave their shape empty, and the toolpath on it is an error. A project with a derived outline or slices is format 37; with floors, holes or a depth that follows the model, 38.

## rebind

```text
nativecam-cli rebind <project.nativecam> (-o out.nativecam | --in-place)
```

Recalculate All's vector binding: every toolpath that finds its vectors by layer or kind looks again, and gets exactly what its rule finds now. Use it after editing the JSON (moving shapes to another layer, adding or removing shapes). It prints each toolpath whose vectors changed, with how many were added and removed, says when a toolpath is left with none, and names the toolpaths kept as chosen by hand (no `vectorSelection`, or `selection`), which it never changes. With nothing to change it says `No changes` and **still writes the output**, so a script can rely on the file being there. `-o` or `--in-place` is required, as for `import`.

```text
$ nativecam-cli rebind cli-unbound.nativecam -o bound.nativecam
Toolpaths whose vectors changed:
  Pocket (Layer “Pocket”): 0 → 1 vector (1 added)
  Drill holes (Layer “Holes”): 0 → 1 vector (1 added)
  Cut out part (Layer “Profile”): 1 → 1 vector (1 added, 1 removed)
Kept as chosen by hand: Hand-picked V-carve (1 vector)
Wrote bound.nativecam (format 1)
$ nativecam-cli rebind bound.nativecam -o again.nativecam
No changes: every toolpath that finds its vectors by layer or kind already has them.
Kept as chosen by hand: Hand-picked V-carve (1 vector)
Wrote again.nativecam (format 1)
```

`post --rebind` and `sim --rebind` do the same in memory, without saving.

## save

```text
nativecam-cli save <project.nativecam> (-o out.nativecam | --in-place) [--rebind]
```

Reads the project and writes it again, so `formatVersion` is the oldest format that can hold it (see [Project format](project-format.md#format-versions)), keys are sorted, and depths are fitted to the material as on any load. Use it after a hand edit. It prints the format the file said and the one written. `--rebind` rebinds first, as `rebind` does. `-o` or `--in-place` is required.

```text
$ nativecam-cli save cli-hand-edited-v1.nativecam -o saved.nativecam
Format 1 → 28
Wrote saved.nativecam (format 28)
$ nativecam-cli save saved.nativecam --in-place
Format 28, unchanged
Wrote saved.nativecam (format 28)
```

None of `import`, `rebind` and `save` writes G-code, sends anything to a machine or takes `--force`.

## flip

```text
nativecam-cli flip <project.nativecam> (-o out.nativecam | --in-place) [--axis x|y] [--dowel d] [--depth d] [--offset e] [--limit l]
                   [--copy-to-other-side <shape id or name>… [--mirrored-text]]
```

Two-sided machining: the board is cut on side A, turned over onto dowels, and cut on side B (see [Project format](project-format.md#two-sides-flip) and [Workflows](workflows.md#two-sided-jobs)). It writes a new project; `-o` or `--in-place` is required.

| Argument | Meaning |
|---|---|
| `--axis x` | Turns two sides on, the board turned over top to bottom (about a line along X). Copies side A's clamps and keep-outs to side B at the same machine place |
| `--axis y` | The same, turned over left to right (about a line along Y). On a job that's already two-sided it changes the turn |
| `--dowel d` | The dowel holes' diameter (default 1/4") |
| `--depth d` | How far the holes go into the spoilboard (default 1/4") |
| `--offset e` | How far in from the edges the holes go (default 1") |
| `--limit l` | How deep into the spoilboard before it's an error (default 1/4"). Don't raise it without the human's spoilboard thickness |
| `--copy-to-other-side s…` | Puts a copy of each shape (by id or unique name) on the other side, where it lines up through the board, and prints the copy's id and place. Text reads the right way from the back; `--mirrored-text` makes it a mirror image (vectors) instead. A 3D model or a spiral can't be mirrored, nor a shape derived from a model (it follows its model: copy the model and run `from-model` on the copy); each is skipped, with a line saying so. Toolpaths aren't copied: give the copy a toolpath with `"side": "b"` in the JSON |

Lengths are in the project's units, or with `in` or `mm` after them (`--dowel 6mm`). Without `--axis`, a one-sided job is refused. A rotary job, a tiled job, or one nested onto several sheets is refused (exit 1, nothing written) with the reason, as `post` would refuse it: `Not written: Two sides can't be combined with a rotary blank: …`.

```text
$ nativecam-cli flip sign.nativecam --axis x --offset 0.5 -o flip.nativecam
Two sides on, turned over top to bottom, about X.
Dowels: 0.2500 in, 0.2500 in into the spoilboard (limit 0.2500 in), 0.5000 in in from the edges.
Wrote flip.nativecam (format 33)
$ nativecam-cli flip flip.nativecam --copy-to-other-side "Plaque pocket" -o copied.nativecam
Dowels: 0.2500 in, 0.2500 in into the spoilboard (limit 0.2500 in), 0.5000 in in from the edges.
Copied “Plaque pocket” (side A) to side B as <id>, at X 12.0000, Y 13.0000.
Wrote copied.nativecam (format 33)
```

`post` on a two-sided job writes a file per side and prints the registration holes:

```text
[info] Registration holes: Side A bores 4 holes of 0.2500 in first, 0.2500 in into the spoilboard, at X 0.5000, Y 0.5000; …
[info] Two sides: side A, then the board turned over top to bottom, about X, then side B. Export saves 2 files, one per side, and a setup sheet with a cover page and a page for each side.
Generated 6 toolpaths in 0.36s, 1277 lines -> job - side A of 2.tap, job - side B of 2.tap
```

Side B's file starts with `M05`, a stop whose message names the turn (`Side B of 2, spindle off: turn the board over top to bottom, about X, the side A face down. Fit dowels in the 4 holes. Don't zero X or Y. Re-zero Z on the new top. Then resume.`), `M00`, then its first `T#M6`.

`sim` on a two-sided job simulates each side, side B starting with side A's through-cuts: see [Two-sided jobs](#two-sided-jobs).

`post` also looks through the board, on both sides simulated on a coarse grid (about 250,000 cells):

- `Side B: meets through the board at X …, Y … (X …, Y … on side A), over about …: with side A's “…” from the other face it cuts the whole …` (a warning, on side B's toolpath). Side A's cut from the top and side B's from the bottom add up to the board's thickness where neither goes through on its own: a hole nobody drew. **Where it's at a through-cut's tabs it's an error** (`… so the tabs are cut through and the part comes free`): the part would break loose mid-cut, so `post` refuses it. Make the tabs thicker than the board the other side's cut leaves, make that cut shallower, or move the tabs. Never `--force` it.
- `Side B: comes within … of side A's “…” at …` (a warning). The two leave less than the meeting tolerance, `flip.thicknessTolerance` (default 0.02 in, or 0.5 mm in a millimetre job): a board that much thinner than its nominal thickness would have a hole. Ask the human to measure the board; don't change the thickness to make it go away.
- `Side B: cuts through where side A's “…” cut through, at …` (info). A hole cut from both faces, usually on purpose.
- `Side A: is bounded to the whole material, so side A leaves no flat face for the board to sit on …` (a warning, on a side A 3D toolpath), or `Side A leaves less than a frame … wide (one bit diameter) at full thickness round the outline …` (a warning). Side B lies on side A's face: without a flat frame round the outline it rocks on the dowels.

Locations are in side B's coordinates first, then side A's. Up to three places are listed per pair of toolpaths, biggest first.

## What the CLI can't do

- **Edit a project.** There are no `set` or `add` commands. Edit the JSON (see [Project format](project-format.md)), then `rebind` and `save` it. Toolpaths are added by JSON or `template apply`.
- **Map several of a file's layers onto others.** `import --layer` puts every vector shape on one layer; to keep a file's layers apart, import it as it is and match the toolpaths' rules to its layer names.
- **Send a file to a machine.** Nothing in NativeCAM does, by design. `post` and `sim` never write the project; `post` is the only command that writes a program for the job.
