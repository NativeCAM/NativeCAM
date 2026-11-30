# Acceptance test checks (#233)

Machines for `AcceptanceCheckTests`: Save Acceptance Test… and `nativecam-cli acceptance` check the program as every
other export does, refusing it on an error and reporting its warnings.

| File | Machine | Expected |
|---|---|---|
| `travel-too-small.nativecam` | Custom, X travel 200 mm | Refused: the square and circles are larger than the work area, and `GCodeCheck` finds the program past the X travel. The CLI exits 1 and writes nothing. |
| `slow-spindle.nativecam` | Custom, VFD spindle 6,000–12,000 RPM | Written, with three warnings: each toolpath's 16,000–18,000 RPM is outside the spindle's range. |
