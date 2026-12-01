# Nest Parts and the collet nut (#240)

Projects for `NestClampTests`. Nest Parts grows each clamp's keep-out by how far the collet nut, the spindle or the
bit's shank reaches past the bit's edge, plus its clearance (`CollisionCheck.clampMargin`: the same parts and the
same 2 mm clearance as #169's clamp check), wherever that part comes within its clearance of the clamp's top.

- `shelf-two-sheets-clamped.nativecam`: `part-labels/shelf-two-sheets.nativecam` (nested before #240, its 1/4" bits
  out 1-1/2", two 3/4" clamps) nested again (`nest --evaluations 200 --seed 1`, up to 10 sheets). The old layout has
  two collet-nut-against-clamp errors; this one has no clamp error or warning.
- `empty-holder.nativecam`: a 200 × 100 mm panel cut right through beside a 20 mm clamp, with a tool holder that has
  no parts. Nothing is known above the bit, so the clamp isn't grown: parts keep clear as they did before #240.
