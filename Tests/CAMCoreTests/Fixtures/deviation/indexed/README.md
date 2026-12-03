# Deviation map on indexed faces (#250 PR 2a)

Projects for `RotaryFaceDeviationTests`: each indexed face of a rotary job compared on its own grid, as a flat job is.
A fixture that trips a warning lists it in its `.expect` sidecar for the invariant sweep.

| Fixture | What it is | Covered by |
|---|---|---|
| `square-bar-faces` | `projects/rotary-by-hand-v4` (a square bar with a pocket, holes and a V-carved panel at 0°, 90°, 180° and 270°), held at its jaw face | `theSquareBarsFacesCompareClean`, `aDentOnEachFaceIsFoundOnItsFace`, `aPlantedPlungeOnAFaceIsFoundAndNamed`, `thePictureHasAStripPerGrid`, the CLI goldens `golden/deviation-indexed-faces-cli.txt` and `.json` |
| `square-bar-flat-flute-270` | The square bar with its pocket, holes and panel at 0°, 90° and 180° only, and a flute cut with a flat end mill alone on the face at 270°: nothing there the map judges | `aFaceWithNothingJudgedIsSaid` |
| `drill-wider-faces` | The square bar with its 1/8" pin holes drilled with the 1/4" end mill instead of the 1/8" (#381): `post` warns, and the ring past each hole is a gouge on its face | `DrillWiderThanHoleTests.onAnIndexedFaceTheRingIsAGougeToo` |

`deviation/rotary/baluster-pin-holes` (a Turned Profile plus pin holes on four faces) is used by
`aTurnedPartWithFacesHasASectionEach`.
