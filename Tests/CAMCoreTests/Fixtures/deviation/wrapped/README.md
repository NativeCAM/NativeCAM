# Deviation map on wrapped 2.5D toolpaths (#250 PR 2b)

Projects for `RotaryWrappedDeviationTests` and, for chamfers and edge profiles (#379), `RotaryWrappedChamferTests`. Each compares a wrapped rotary job's profiles, pockets, drilled holes, flutes, chamfers and edge profiles against its own bit's envelope round the axis, stamped from the drawing. Most are built on the 50 mm wrapped cylinder of `restart/wrapped-rectangle`.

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
| `chamfer-outside` | A 90° V chamfer, 1/8" wide, round a 40 × 16 mm box, outside its top edge | `comparesClean`, the wrong-toolpath cases (`aChamferTooWideIsAGouge`, `aChamferStartedTooDeepIsAGouge`, `aChamferOnTheWrongSideIsAGouge`, `aChamferMoveDippedIsFoundAndNamed`), and `theCommandLine` (`--fail-on-gouge` exits 0) |
| `chamfer-small-blank` | The box chamfer on a 25 mm blank | `comparesClean` |
| `chamfer-v60` | The box chamfer with a 60° V-bit | `comparesClean` |
| `chamfer-across-seam` | The box chamfer drawn across the sheet's seam | `comparesClean` |
| `chamfer-sharp` | Sharp-cornered chamfers: outside and inside an L, and both sides of a hexagon with a 0.76 mm overcut | `comparesClean`, `sharpCornersAgainstRoundedOnesGougeAtTheCorners` |
| `chamfer-bottom-pocket` | A 3 mm pocket, then a chamfer round its floor's edge (bottom edge, inside) | `comparesClean` |
| `chamfer-cove-form` | A 1/4" round-nose chamfer with the cove form bit of `projects/chamfer-v19`, on a 76 mm blank | `comparesClean` |
| `chamfer-form-bottom-both` | A form-bit chamfer on both sides of a slot's floor edge, which the generator refuses: it cuts nothing | `aFormChamferOnBothSidesOfABottomEdgeCutsNothing` |
| `chamfer-panel-cut-into` | `chamfer-outside` with a panel beside it cut at a −0.5 mm allowance | `theCommandLine` (`--fail-on-gouge` exits 1, naming the panel) |
| `edge-roundover` | A roundover with the stepped form bit of `projects/edge-profile-v18` round a raised panel on a 76 mm blank, one pass, no leads | `comparesClean`, `anEdgeProfileTooDeepIsAGouge`, `anEdgeProfileIntoThePartIsAGouge` |
| `edge-roundover-passes` | The roundover in three passes | `comparesClean` |
| `edge-roundover-holes` | The roundover on a frame's outside and its window's edge | `comparesClean` |
| `edge-roundover-leads` | The roundover with arc leads, its waste side counted and not compared | `comparesClean`, and the CLI goldens `golden/deviation-wrapped-edge-cli.txt` and `-report.json` |
| `edge-roundover-part-b-5`, `-10`, `-15`, `-20` | `edge-roundover` with a 30 × 50 mm Part B 5, 10, 15 or 20 mm right of the panel, a 16 × 30 mm recess in it pocketed 3 mm deep (#398 tryout). The roundover's Ø38 bit cuts into B: its waste side has no say there | `anEdgeProfileIntoANeighbourIsAGouge` (a gouge named on the roundover, all in B) and `theCommandLine` (exit 1 at every gap) |
| `edge-roundover-deep-profile`, `-first` | `edge-roundover` with a 1/4" profile round the panel at a −0.5 mm allowance, 18 mm deep, after the roundover and before it (#400) | `CutAttributionRadialTests.aWrappedGougeIsNamedOnTheToolpathThatMadeIt` (named on the profile in both orders) |
| `edge-roundover-then-profile` | `edge-roundover` with a correct 3 mm outside profile round the panel after it (#404): the roundover cuts below the profile's part | `DesignConflictTests` (a design conflict naming both, still a gouge) |
| `profile-leads-part-b` | `profile-leads`' boss with a Part B and its 8 × 8 mm recess inside the boss's lead band | `aProfilesLeadBandDoesntHideANeighbour` (clean as cut; a dent by B's recess is found) |

`deviation/rotary/leg-flutes` (flutes following the leg's model, after its 3D finish) is used by `RotaryDeviationTests.wrappedFlutesAreJudgedAgainstTheirOwnEnvelope`, `aDentBetweenFlutesIsFound` and `aDentBesideAFluteIsFound`.
