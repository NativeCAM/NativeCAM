# Part labels and the nest report

Projects for `PartLabelTests` (#179, #225), written by the tests' builders (`PartLabelTests`) in update mode and never
regenerated. A part counts only when its own toolpaths cut its outer outline free all the way round, from outside or
on the line, right through the material along nearly all of it (`NestJob.cutFree`). Every other closed part is listed
with why, never counted.

- `uncut-shapes.nativecam`: two 24" sheets. Sheet 1 has three profiled parts, a closed shape no toolpath cuts, a
  plaque only pocketed, a text shape only V-carved and a part beside the sheet, past its right edge (still profiled).
  Sheet 2 has two profiled parts and one whose only toolpath is turned off. The setup sheet counts 3 and 2, and lists
  the other five: four drawn but not cut out, one off the sheet.
- `onion-skin.nativecam`: a panel cut round 0.020" short of through. Partly cut free, a warning, not counted.
- `tabbed.nativecam`: a panel cut out with four tabs, and #188's lid and divider a bit width apart (their kerfs meet)
  under one tabbed profile. All three are cut free.
- `part-in-hole.nativecam`: a frame whose window is cut free from inside by the same outside profile, with a coaster
  in the window. Two parts, both cut free, the coaster in the frame's hole.

Part IDs and the nest report (`NestReportTests`, #179):

- `shelf-two-sheets.nativecam`: the frames and coasters demo nested onto two 24" × 48" sheets (`nest --evaluations 200
  --seed 1`), plus a plaque on sheet 2 that's only pocketed and a spare apron beside sheet 1 in the cut-out profile.
  19 parts, IDs 1-01 to 1-08 and 2-01 to 2-11, five in frames' holes; one not cut out, one off the sheet. Its report,
  parts list and `post --report` summary are frozen in `golden/part-labels-shelf-report.html`,
  `golden/part-labels-shelf-parts.csv` and `golden/cli-post-report-summary.txt`.
- `one-sheet-parts.nativecam`: the shelf parts demo nested onto its one 48" sheet: IDs 1-nn, a parts section on the
  setup sheet.
- `metric-shelf.nativecam`: the same in millimetres: the report and CSV in mm and m².
- `tiled-parts.nativecam`: five rungs down a 12" × 96" board fed through in Y: IDs 1-01 to 1-05 over the whole board,
  each with the tiles it's cut in.
- `rotary-no-report.nativecam`: the indexed rotary golden job: no report.

Printed labels (`PartLabelPrintTests`, #179) use `shelf-two-sheets.nativecam`: its 19 labels on 2" × 4" Letter sheets
without QR codes (`golden/part-labels-shelf-labels-2x4.html`) and on a 4" × 6" roll with them
(`golden/part-labels-shelf-labels-4x6.html`), dated 2027-01-15 08:00 UTC.
