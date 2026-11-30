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
