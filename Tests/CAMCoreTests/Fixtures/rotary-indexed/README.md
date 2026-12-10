# Indexed cuts from two faces that meet (#360), leave a thin wall (#361), or a turning removes (#393)

Projects for `RotaryBreakthroughTests`: on an indexed rotary job, a cut from one face that meets another face's cut
inside the blank is warned (`RotaryIndex.breakthroughIssues`). `RotaryFaceWarningsTests` covers two cuts that come within
1 mm without meeting (`RotaryIndex.thinWalls`), and a face's cut a pass round the blank removes entirely
(`RotaryIndex.removedByRoundIssues`). Each lists what it trips in its `.expect` sidecar.

| Fixture | What it is | Covered by |
|---|---|---|
| `drill-past-axis-40` | A 2 in square bar (`projects/rotary-by-hand-v4`) with 12.7 mm pin holes at 180°, drilled 40 mm from 0°: inside the bar, but 1.9 mm into the pin holes | `aDrillPastTheAxisIntoAPinHoleIsWarned` |
| `drill-past-axis-52` | The same, drilled 52 mm: out of the far face and through the pin holes | `aDrillOutOfTheFarFaceIsWarnedBothWays` |
| `drill-short-of-axis-20` | The same, drilled 20 mm: short of the axis, nothing meets | `aDrillShortOfTheAxisIsQuiet` |
| `pockets-meet-at-corner` | Pockets 15 mm deep along the edge the faces at 0° and 90° share | `pocketsOnNeighbouringFacesThatMeetAreWarned` |
| `drill-thin-wall-37-6` | The pin holes at 180°, drilled 37.6 mm from 0°: they'd meet at 38.1 mm, so about 0.5 mm of wall is left | `aDrillStoppingJustShortOfAPinHoleLeavesAThinWall` |
| `drill-wall-36` | The same, drilled 36 mm: about 2 mm left, no warning | `twoMillimetresIsEnough` |
| `pockets-thin-wall-side-faces` | 5 mm deep pockets on the faces at 0° and 90°, each stopping 5.4 mm short of their shared edge: about 0.57 mm of wall under the corner between them | `pocketsEitherSideOfACornerLeaveItThin` |
| `pockets-side-faces-2mm` | The same pockets stopping 6.4 mm short: about 2 mm of wall, no warning | `pocketsEitherSideOfACornerLeaveItThin` |
| `baluster-holes-in-air` | `deviation/rotary/baluster-pin-holes-in-air`: pin holes ending above the turned neck, the turning first. Each face's holes cut only air | `holesTheTurningAlreadyRemovedCutOnlyAir` |
| `baluster-holes-before-turning` | The same with the holes drilled first: the turning after them removes everything they cut | `holesDrilledBeforeTheTurningAreRemovedByIt` |
| `baluster-holes-in-shoulder` | `deviation/rotary/baluster-pin-holes`: the holes 10 mm into the turned shoulder, so they cut. No warning | `holesThatCutTheShoulderAreQuiet` |
