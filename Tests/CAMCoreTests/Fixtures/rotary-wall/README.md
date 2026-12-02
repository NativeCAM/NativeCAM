# 3D rotary moves beside a vertical wall (#294)

An imported model (the candlestick profile revolved, 720 segments) with vertical walls at its drip ring, on a 50 mm × 200 mm blank. `RotaryWallGuardTests` checks every feed move against the exact surface, square to it, at 0.01 mm steps: nothing may go more than 0.0113 mm into the model (the 0.01 mm split tolerance, the facets and 0.001). Before #294 the finish clipped the wall's corner by 0.040 mm and the roughing (no allowance) by 0.149 mm.

| File | What it covers |
|---|---|
| `candlestick-rings.nativecam` | 3D rotary finishing, Rings (0.040 mm into the wall before) |
| `candlestick-spiral.nativecam` | 3D rotary finishing, Spiral |
| `candlestick-lines.nativecam` | 3D rotary finishing, Along X (0.040 mm before) |
| `candlestick-rough-finish.nativecam` | 3D rotary roughing with no allowance (0.149 mm before), then Rings |
