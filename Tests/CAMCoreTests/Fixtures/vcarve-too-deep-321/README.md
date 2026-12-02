# A V-carve flat deeper than the V (#321)

Projects for `VCarveTooDeepTests`. A flat that's deeper than the V-bit's V can reach is refused by the V-carve surface check (#283), because clearing it, the bit's side cuts into the walls. The error says so and what to change, instead of calling it a NativeCAM bug. Both use a 1/2" 90° V-bit with a 0.030" flat, whose V is 0.235" (5.969 mm) tall. Each is written once by the tests in update mode and never replaced.

| File | What it is |
|---|---|
| `plug-deeper-than-v.nativecam` | `projects/inlay-v6` cut with that bit at a 0.200" pocket depth, as in the issue: the plug is cut 0.2425" deep |
| `flat-deeper-than-v.nativecam` | `vcarve-detail/sign` (no detail bit), plus a 40 × 30 mm panel, carved to a 6.5 mm flat that the V-bit clears itself |
