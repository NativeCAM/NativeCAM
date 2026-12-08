# Edge-profile edge cases

Projects for the edge cases of the Edge Profile toolpath (#84), written by NativeCAM for `EdgeProfileCatalogTests` (run
it with `NATIVECAM_UPDATE_GOLDENS=1` to write a missing one; existing ones are never replaced). Each test asserts what
NativeCAM does with its project:

- `tabs-reached-after-cut-out.nativecam`: a 1/2" cove 0.7" deep run after a through cut-out whose 1/8" tabs reach up to
  0.645" below the top. Checks warns that it reaches the tabs, and Optimize Run Order puts it before the cut-out.
- `inside-corner-sharper.nativecam`: a 1/4" roundover round a board with a square notch in its top edge. The notch's two
  inside corners are sharper than the bit can follow, which Checks notes as information; the edge is still profiled.
- `dovetail-refused.nativecam`: an edge profile with a 1/2" dovetail. Refused, saying it's a dovetail bit and to use a
  Profile toolpath, and nothing is posted for it.
- `hole-too-small.nativecam`: a 3/8" cove round a board's outside and two holes, one 0.4" across, too small for its
  1/2" pilot. That hole is skipped with a warning; the other hole and the outside are cut.

For `EdgeProfilePartsTests` (#399): an 80 × 50 mm panel with a 1-1/2" roundover (the stepped form bit of
`projects/edge-profile-v18`) and a 30 × 50 mm Part B beside it with a 16 × 30 mm recess pocketed 3 mm deep. Flat ones
are 38 mm thick; wrapped ones go round a 76 mm blank.

- `roundover-into-part-10.nativecam` and `roundover-into-part-10-wrapped.nativecam`: B 10 mm from the panel. The
  roundover's bit reaches the recess's part: refused, naming the panel, the recess and the gap.
- `roundover-past-uncut-part-20.nativecam`: B 20 mm away. The bit reaches B's drawn outline but not the recess. B is cut
  by no toolpath, but its recess is pocketed inside it, so it's a drawn part (#403): refused, naming B and the recess.
  (Until #403 it wasn't refused.)
- `roundover-into-cut-out-part-20.nativecam`: the same, with B cut out by its own profile: refused, naming that cut.
- `roundover-clear-of-part-40.nativecam` and `roundover-clear-of-part-40-wrapped.nativecam`: B 40 mm away: not refused.
