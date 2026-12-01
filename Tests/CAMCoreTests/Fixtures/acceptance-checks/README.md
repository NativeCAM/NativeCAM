# Acceptance test checks (#233)

Machines for `AcceptanceCheckTests`: Save Acceptance Test… and `nativecam-cli acceptance` check the program as every
other export does, refusing it on an error and reporting its warnings.

| File | Machine | Expected |
|---|---|---|
| `travel-too-small.nativecam` | Custom, X travel 200 mm | Refused before #237. Now fitted: the layout scaled to 60% (circles 1, 5, 6, 15 and 30 mm) and written, with an info line saying so. |
| `travel-far-too-small.nativecam` | Custom, X travel 100 mm | Refused (#237): even the 40% layout moves 116 mm in X, past the travel, which `GCodeCheck` finds. The CLI exits 1 and writes nothing. |
| `slow-spindle.nativecam` | Custom, VFD spindle 6,000–12,000 RPM | Written, with three warnings: each toolpath's 16,000–18,000 RPM is outside the spindle's range. |

The five catalogue machines the full-size program doesn't fit (#237) get it fitted to their travel, posted for their
catalogue controller in `golden/acceptance-small-<catalogue id>.tap` (`-1` to `-3` for one file per tool): the Nomad 3
and xsTECH scaled to 60%, the xsTECH, 3018-PROVer V2, FoxAlien 4040-XE and Maslow 4 parked 5 mm up with a shorter
stickout (`AcceptanceCheckTests.smallMachinesGetAFittedProgram`).
