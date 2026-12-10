# Drawn parts (#403)

Projects for `DrawnPartTests`, written by NativeCAM in update mode (`NATIVECAM_UPDATE_GOLDENS=1`; existing ones are never
replaced). A drawn part is a closed shape no toolpath cuts, with a pocket or V-carve cut inside it: the material it
outlines must stay, so another toolpath's bit reaching it is refused, as one reaching a cut-out part is (#190, #399).
Each is `EdgeProfilePartsTests.job`: an 80 × 50 mm panel and a 30 × 50 mm Part B beside it with a 16 × 30 mm recess
pocketed 3 mm deep, flat, 38 mm thick.

- `profile-into-drawn-part.nativecam`: the panel cut out with a 1/4" end mill instead of a roundover, B 2 mm away. The
  bit reaches B's outline: refused, naming “Part B” and “Recess”.
- `roundover-into-vcarved-drawn-part.nativecam`: the roundover with B 20 mm away and the recess V-carved instead of
  pocketed (the starter 90° V-bit): B is still a drawn part, and the roundover is refused.
- `border-round-the-job.nativecam`: B 40 mm away and a 290 × 110 mm border drawn round the whole job. The border is
  round shapes another toolpath cuts as parts (the panel's edge profile), so it outlines the sheet, not a part: not
  refused, and B is the only drawn part.
- `hole-inside-drawn-part.nativecam`: no roundover; a Ø8 mm hole profiled inside B, 1 mm in from its edges. A cut inside
  the drawn part is its own: not refused.

## Shapes drawn on a sign (#411)

Projects for `SignPartsTests` and `ExportRefusalTests`. The first two are the #409 tryout's fp4d and fp4j, saved by
`nativecam-cli save`; the rest are made from them. Each is a 400 × 250 mm sign ("Sign outline", 12 mm corners) on
19 mm Baltic birch, inch. An edge profile, chamfer or outside profile shapes the sign, so a shape drawn on its face
isn't another part to it; what a pocket or V-carve cuts there still is.

- `sign-border-inside-roundover.nativecam` (fp4d): a 1-1/2" roundover, a border drawn 10 mm inside the edge, "CABIN"
  V-carved inside it. Posts (refused from #409 until #411).
- `sign-label-inside-roundover.nativecam` (fp4j): the roundover, a 100 × 30 mm label outline 10 mm in from the top edge
  with a 60 × 10 mm pocket inside it. Posts.
- `sign-border-inside-chamfer.nativecam`: fp4d with a 5 mm top-edge chamfer inside the edge (the starter 90° V-bit)
  instead of the roundover, and the border 3 mm in. Posts.
- `sign-cut-out-past-border.nativecam`: fp4d cut out by an outside profile (1/4" end mill) at −1 mm allowance, the
  border 0.5 mm in: the #190 profile check. Posts.
- `sign-pocket-in-roundover-reach.nativecam`: fp4j with the label 5 mm and its pocket 8 mm from the top edge, inside
  the roundover's reach: refused for “Recess”, not for the label.
- `sign-carving-in-roundover-reach.nativecam`: fp4d with an 8 × 40 mm mark V-carved 4 mm from the right edge: refused
  for “V-carve”.
- `sign-carving-in-chamfer-reach.nativecam`: the chamfer sign with a 6 × 40 mm mark V-carved 3 mm from the right edge:
  refused for “V-carve”.
- `frame-part-in-hole-roundover.nativecam`: the sign as a frame, a 380 × 230 mm hole cut through by an inside profile,
  and a drawn 60 × 30 mm Part B with a pocket in the hole, 8 mm from its wall. B isn't on the frame's face, so it stays a
  part to the roundover (the roundover is refused for the hole's wall first; `SignPartsTests` checks B on the regions).
