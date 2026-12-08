# Chamfers into other parts (#405)

Projects for `ChamferPartsTests`, written by NativeCAM in update mode (`NATIVECAM_UPDATE_GOLDENS=1`; existing ones are
never replaced). Each is `EdgeProfilePartsTests.job` (an 80 × 50 mm panel and a 30 × 50 mm Part B beside it with a
16 × 30 mm recess pocketed 3 mm deep; flat ones 38 mm thick, wrapped ones round a 76 mm blank) with the roundover
replaced by a chamfer round the panel's top edge, outside.

- `vbit-into-part-3.nativecam`, `vbit-into-part-3-wrapped.nativecam`: a 5 mm chamfer with the starter 90° V-bit, B 3 mm
  away. The bit reaches 10 mm out at the top, into B (a drawn part, #403): refused, naming the panel and B.
- `vbit-into-cut-out-part-3.nativecam`: the same with B cut out by its own profile: refused, naming that cut.
- `vbit-clear-of-part-20.nativecam`, `vbit-clear-of-part-20-wrapped.nativecam`: B 20 mm away: not refused.
- `cove-into-part-1.nativecam`: a 3 mm round-nose chamfer with the cove form bit of `projects/chamfer-v19`, B 1 mm away:
  refused.
- `cove-clear-of-part-20.nativecam`: the same, B 20 mm away: not refused.
