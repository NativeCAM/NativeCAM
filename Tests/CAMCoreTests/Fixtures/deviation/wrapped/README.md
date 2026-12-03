# Deviation map on wrapped 2.5D toolpaths (#250 PR 2b)

Projects for `RotaryWrappedDeviationTests`. Each compares a wrapped rotary job's profiles, pockets, drilled holes and flutes against its own bit's envelope round the axis, stamped from the drawing. Most are built on the 50 mm wrapped cylinder of `restart/wrapped-rectangle`.

A fixture that trips a warning lists it in its `.expect` sidecar for the invariant sweep. Every wrapped fixture warns that the turn speed isn't set, and that a deep cut comes out narrower than drawn.

| Fixture | What it is | Covered by |
|---|---|---|
| `wrapped-sign` | Four cuts: a pocket, a raised panel cut round with an outside profile, two drilled holes, and a ball-nose flute with ramps | `aWrappedSignComparesClean`, `aNegativeAllowanceIsFoundAlongTheWall`, `aDentBesideAPocketWallIsFound`, `aFluteCutTooDeepIsFoundAndNamed`, the wrong-toolpath cases (`aToolpathOffsetTooFarInIsAGouge`, `aToolpathWrappedAtTheWrongRadiusIsAGouge`, `aToolpathOneStepDownTooDeepIsAGouge`), and the CLI goldens `golden/deviation-wrapped-sign-cli.txt` and `.json` |
| `drill-wider-sign` | The sign with its two Ø3.2 mm holes drilled with the 1/4" end mill (#381) | `aDrillWiderThanItsHolesIsAGouge` |
| `panel-cut-into` | The sign with its panel cut at a −0.5 mm allowance | `theCommandLineFailsOnAWrappedGouge` (`--fail-on-gouge` exits 1) |
| `small-blank-big-bit` | A 1/2" end mill on a 25 mm blank: a pocket, an inside profile and an outside profile, 5 mm deep. The bit reaches 0.31 mm past the flat design's wall at the surface. | `aBigBitOnASmallBlankComparesClean`, `theTargetStopsWhereTheBitsOwnReachDoes` |
| `deep-flutes` | A 1/4" ball-nose flute 8 mm deep and a 90° V flute 6 mm deep | `deepFlutesCompareClean` |
| `profile-leads` | An outside profile with arc leads and a 25 mm ramp | `aProfileWithLeadsLeavesItsLeadBandOut` |
| `profile-finish` | An outside profile with a 0.5 mm allowance and a finishing pass, and an inside profile with a finishing pass | `finishedProfilesCompareClean` |
| `flute-across-pocket` | A flute crossing a pocket, compared in both orders | `crossingCutsHaveTheSameDesignInEitherOrder` |
| `across-seam` | A pocket and a raised panel drawn across the sheet's seam (A ±180°) | `aDesignAcrossTheSeamComparesClean` |
| `wrap-44-on-50` | A pocket drawn at a 44 mm wrap diameter on the 50 mm blank, with no Rounding first | `aWrapDiameterOtherThanTheBlanksComparesClean` |
| `leg-flutes-first` | `flute-reach/leg-flutes-before-finish`: the leg's flutes cut before its 3D finish. `post` refuses it on purpose. | `legFlutesCutBeforeTheFinishCompareClean` |
| `vcarve-and-pocket` | A pocket and V-carved lettering | `aVCarveIsLeftOutAndNamed` |
| `vcarve-only` | The V-carved lettering alone | `aVCarveAloneIsRefused`, and `DeviationTests.theCommandLineRefusesWhatItCantCompare` |

`deviation/rotary/leg-flutes` (flutes following the leg's model, after its 3D finish) is used by `RotaryDeviationTests.wrappedFlutesAreJudgedAgainstTheirOwnEnvelope`, `aDentBetweenFlutesIsFound` and `aDentBesideAFluteIsFound`.
