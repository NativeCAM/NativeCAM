# Turned Profile on an oversize blank (#324)

`TurnedProfileOversizeTests` loads these. Each is generated as entered, a blank 2.000 in across, and every feed move
is then held against the same blank 2.010 in across, as real stock often is. Nothing may touch it where the turning
leaves it uncut: the stubs at both ends, and a span drawn on the blank's surface.

| File | What it covers |
|---|---|
| `table-leg-pommel-2010.nativecam` | A 2.000 in square bar with a pommel drawn on its faces, left square (the same project as `turned-profile/table-leg-square-pommel`). Before #324 the finish passed 0.06 mm over the pommel's corners, so a 2.010 in bar had them shaved. |
| `baluster-2010.nativecam` | A 2.000 in round blank turned to a baluster, with stubs at both ends (the same project as `turned-profile/baluster-round`). |

Since #324 the stubs and uncut spans are built 0.1 in past the blank (`TurnedProfile.aboveStock`), so the roughing and
the finish pass at least that far clear of the blank as entered.
