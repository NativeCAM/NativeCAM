# Material corner fixtures

Fixtures for 3D finishing with **Boundary: Model outline** keeping every bit its radius from the uncut material round
the model (#214), used by `MaterialCornerTests`. The material used to be seen only as points at the finishing grid's
cell centres, so at a convex corner of it a ball came up to half a cell diagonal too close and nicked the corner; and a
lead-in ramp beside a deep wall of it could cut into the wall. Each test measures, by brute force against the material's
edges, how far any finishing move reaches into the material while the tip is below the material top.

- `sunk-cross.stl`: a cross 100 mm across with arms 40 mm wide, on a 2.5 mm grid: a dome 6 mm high in the middle falling
  to 2 mm at the arms' ends, with walls and a flat bottom (written by `MaterialCornerTests.crossSTL` in update mode,
  never replaced). Placed 3 mm below the face of a 150 mm panel, the panel has four convex corners of material poking in
  between the arms. Finished inside its outline with a 1/4" ball, a 1/4" flat end mill and a tapered ball, in raster
  and constant-scallop passes, no move comes inside the bit's reach of the panel (before the fix: 0.46 mm with the ball
  and the flat, 0.06 mm with the tapered ball, all at the reflex corners). Golden:
  `material-corners-sunk-cross-mm.tap` (the ball's raster, Avid Mach4).

The tests also check the moulding catalog's picture frame (`MouldingCatalogTests.frameProject`, the
`moulding-frame-inch` golden: 0.36 mm into its opening's corners before) and the three website frames in
`../step-flicker`, whose passes #208 steadies along a wall's knife edge (the flipped and outside frames' lead-in ramps
came 0.99 mm into the wood round the frame before).
