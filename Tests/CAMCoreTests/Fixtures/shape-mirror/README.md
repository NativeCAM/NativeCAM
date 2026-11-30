# Mirrored shapes

The project for the mirrored-shape helper (`DesignShape.mirrored(across:text:)`, `Sources/CAMCore/Model/ShapeMirror.swift`),
shared by two-sided jobs (#175) and mirrored copies (#178). Written by NativeCAM for `ShapeMirrorTests` (run it with
`NATIVECAM_UPDATE_GOLDENS=1` to write it when it's missing; it's never replaced).

- `mirror-shapes.nativecam`: a rounded rectangle (scaled 1.5), a circle, an ellipse, a pentagon, a star, imported-style
  vectors (an L-shaped loop and an open hook) and text, each at 0°, 30°, −75° and 140°. A profile cuts the 30°
  rectangle with two tabs placed by hand, a chosen start, a T-bone corner and a corner left as cut.

The tests mirror every shape across horizontal and vertical lines and check that:
- the outline is the old one reflected;
- closed loops keep their winding;
- mirroring twice gives the shape back;
- text kept readable is moved, not reflected;
- 3D models and spirals are refused;
- tabs, starts and corner choices, a T-bone's wall direction included, land at the mirror image of where they were.
