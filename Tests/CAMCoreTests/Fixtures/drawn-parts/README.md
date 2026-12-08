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
