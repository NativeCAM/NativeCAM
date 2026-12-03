# Indexed cuts from two faces that meet (#360)

Projects for `RotaryBreakthroughTests`: on an indexed rotary job, a cut from one face that meets another face's cut
inside the blank is warned (`RotaryIndex.breakthroughIssues`). Each lists what it trips in its `.expect` sidecar.

| Fixture | What it is | Covered by |
|---|---|---|
| `drill-past-axis-40` | A 2 in square bar (`projects/rotary-by-hand-v4`) with 12.7 mm pin holes at 180°, drilled 40 mm from 0°: inside the bar, but 1.9 mm into the pin holes | `aDrillPastTheAxisIntoAPinHoleIsWarned` |
| `drill-past-axis-52` | The same, drilled 52 mm: out of the far face and through the pin holes | `aDrillOutOfTheFarFaceIsWarnedBothWays` |
| `drill-short-of-axis-20` | The same, drilled 20 mm: short of the axis, nothing meets | `aDrillShortOfTheAxisIsQuiet` |
| `pockets-meet-at-corner` | Pockets 15 mm deep along the edge the faces at 0° and 90° share | `pocketsOnNeighbouringFacesThatMeetAreWarned` |
