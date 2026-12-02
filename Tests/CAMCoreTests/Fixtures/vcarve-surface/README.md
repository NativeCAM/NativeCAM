# V-carve surface check fixtures

Fixtures for the V-carve surface check (#177, `VCarveSurfaceCheck`): every position of a V-carve's bit on or above the
walls it carves. Used by `VCarveSurfaceCheckTests`, which writes them in update mode and never replaces them. Output is
in mm, with no arcs.

- `star-flat-tip.nativecam`: a five-pointed star (36° points, reflex inside corners, 25 mm to its points) carved from
  the top with a 60° V-bit with a 0.5 mm flat tip, its middle capped by the bit's V; and a 44 mm square with a round
  island (radius 8 mm) carved with a 90° V-bit with a 0.8 mm flat tip to a 2 mm flat, cleared by a 1/4" end mill, the
  V-bit taking the corners the end mill can't reach. Both carves are within 0.03 mm of their walls everywhere. Posted
  to `../golden/vcarve-surface-star-flat-tip.tap`. The tests plant gouges in it: a plunge 0.05 mm (a warning) and
  0.15 mm (an error) into the star's carve, moves outside the square and into its island, and the star at a 2 mm
  sample spacing, which really does cut past the walls between samples and is blamed on the spacing.
- `star-start-depth.nativecam`: the same star carved inside a 60 mm square pocket 4 mm deep (start depth 4 mm) to a
  3 mm flat the V-bit clears itself in rings. Posted to `../golden/vcarve-surface-star-start-depth.tap`. The tests
  plant moves at the pocket's floor outside the star (allowed), 0.3 mm below it (caught) and below the flat (caught).
