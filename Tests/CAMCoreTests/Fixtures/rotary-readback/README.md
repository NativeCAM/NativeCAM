# Rotary read-back fixtures

Saved projects for simulating a posted rotary file round the blank (#342, `GCodeProgram.readBack`), written by
`RotaryReadBackTests` (run it with `NATIVECAM_UPDATE_GOLDENS=1` to write a missing one; existing ones are never
replaced). Each job is posted, the file read back with its project, and both simulated: the removed volume round the
blank and on each face must match within 0.5%, with the same rapids through material. The test also posts, as they are,
`turned-profile/baluster-round`, `deviation/rotary/pawn`, `pawn-along-y`, `baluster-pin-holes`,
`deviation/wrapped/wrapped-sign`, `profile-leads`, `rotary-indexed/pockets-meet-at-corner` and
`deviation/indexed/square-bar-faces` (turned by hand).

- `pawn-reversed.nativecam`: the demo pawn (a Rounding, then a 3D rotary finish) on an axis marked Reversed, a valid
  job on A. The test also drives it by B words (set in code: `post`'s check refuses a B axis so far, so it isn't saved
  that way). The file's values are the pawn's angles negated; read back with the project's letter and direction, it
  simulates as the project does. Read with the default letter, a B file turns nothing.
