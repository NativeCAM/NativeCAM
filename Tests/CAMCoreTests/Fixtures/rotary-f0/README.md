# Rotary start hints and F0 (#288, #289), Offset roughing at the shoulder (#295)

`RotaryStartAndF0Tests` and `RotaryOffsetShoulderTests` load these.

| File | What it covers |
|---|---|
| `table-leg-moved-offset.nativecam` | The demo table leg moved 1 in along a 1 in longer bar (279.4 mm), roughed in the Offset pattern, nothing held in the chuck. It posted a move with F0.0 (#289). |
| `table-leg-moved-offset-held.nativecam` | The same with 1 in held in the chuck |

## What each fix changed

- **After #293:** both fixtures post with no F0 and no errors. They were not clean, though: the Offset roughing left the bar's corners standing at the shoulder, and the finish warned that it cut 0.3603 in deep in one pass with a 1/4" ball nose (#295).
- **Since #295:** the finish's deepest cut stays within its stepdown, with no overload warning. Both fixtures still warn that the rotary axis's turn speed slows the feed near the axis, because it isn't set in these projects.
