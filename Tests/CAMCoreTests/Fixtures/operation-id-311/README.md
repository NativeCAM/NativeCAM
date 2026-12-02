# Every toolpath belongs to its operation (#311)

Projects for `ToolpathOperationIDTests`. A toolpath that a generator builds beside an operation's own toolpath must carry the operation's ID (`Toolpath.operationID`). Examples are a V-carve's flat clearing and a moulding's or turned profile's roughing. Exporting part of the job, nesting's clamp margins, the collision checks, the setup sheet and the app all find a toolpath's operation by that ID. Each fixture is written once by the tests in update mode and never replaced.

Both are `vcarve-detail/flat-clear` on a 125 × 70 mm board, cut out through 19 mm stock with a 1/4" end mill (T1), on a 600 × 400 mm sheet. That fixture is the sign "NC", a 30° point and a star, V-carved with a 90° V-bit (T6) to a 1 mm flat that a 1/8" end mill (T2) clears, then sharpened by a 60° detail V-bit (T7).

| File | What it is |
|---|---|
| `vcarve-group.nativecam` | The V-carve in a group, "Sign", and the cut-out outside it. Exporting the group writes T2, T6 and T7. Before #311 it had no T2 and no flat clearing. Its export is `golden/operation-id-311-vcarve-group.tap` |
| `vcarve-clamp.nativecam` | The board beside a 40 mm clamp (safe Z 50 mm), every bit out 1-1/2" in the default ER20 nut. The 1/8" end mill's nut reaches furthest past its edge, so it sets the clamp's margin. Before #311 the margin was the cut-out bit's, 1.5875 mm less |
