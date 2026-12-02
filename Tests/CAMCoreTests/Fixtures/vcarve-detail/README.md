# V-carve detail V-bit fixtures (#177)

Projects for `VCarveDetailTests`: a V-carve with a second, finer V-bit (`VCarveParams.detailTool`) that sharpens what the main bit's flat tip leaves. Each is written once by the tests in update mode and never replaced. The design is bold text ("NC", Helvetica-Bold, 20 mm cap height), a 30° point and a five-pointed star, on a PRO6060 in mm with no arcs. The main bit is a 1" 90° V-bit with a 0.8 mm flat (T6), and the detail bit a 1/4" 60° V-bit with a 0.1 mm tip (T7), unless a line says otherwise.

| File | What it is |
|---|---|
| `sign.nativecam` | The sign, no flat depth |
| `flat-clear.nativecam` | The sign to a 1 mm flat cleared by a 1/8" end mill (T2): all three tools |
| `start-depth.nativecam` | The point and the star inside a 6 mm pocket cut with a 1/4" end mill (start depth 6), with a 1/2" 60° detail bit (T8) long enough to reach. The pocket leaves room for the cone, which reaches 6 mm past the outline at the top |
| `three-signs.nativecam` | Three signs side by side sharing T2, T6 and T7, to a 1 mm flat: their detail passes are grouped |
| `two-sided.nativecam` | The sign on side B of a 300 × 200 mm board turned about Y, with a recess on side A |
| `tiled.nativecam` | The sign split into two tiles feeding through in Y |
| `pointed-main.nativecam` | A pointed main bit: nothing for the detail bit to cut (info, no detail toolpath) |
| `same-angle.nativecam` | An 88° detail bit after the 90° main bit (warning) |
| `blunter.nativecam` | A 90° detail bit after a 60° main bit (refused) |
| `not-a-v-bit.nativecam` | An end mill as the detail bit (refused) |
| `zero-tip.nativecam` | The detail bit's tip entered as 0 (warning) |
| `shallow-v.nativecam` | A detail bit whose V is 1 mm tall: held at that depth (info) |
| `shared-number.nativecam` | The detail bit numbered T6, as the main bit is, but a different bit (refused) |
| `inlay.nativecam` | A detail bit on an inlay pocket (refused) |
| `rotary.nativecam` | A detail bit on rotary stock (refused; #281) |
| `naive-detail.tap` | **Planted gouge**: the sign's job with its detail pass at the detail bit's own angle, h = (R − t₂) / tan α₂, as the issue first described it. It goes below the main bit's walls; the surface check and the deviation map both catch it |

Goldens, posted from these fixtures and read back clean:

| File | From |
|---|---|
| `sign-mach4.tap` | `sign`, Avid Mach4 |
| `flat-clear-mach4.tap` | `flat-clear`, Avid Mach4 |
| `sign-setup.html` | `sign`'s setup sheet, with its Detail V-bits section |
| `sign-grbl-*.nc` | `sign` for Grbl, one file per tool |
| `sign-sbp-*.sbp` | `sign` for ShopBot (OpenSBP), one file per tool |
| `start-depth-linuxcnc.ngc` | `start-depth` for LinuxCNC |

The format pair is `projects/vcarve-detail-v35.nativecam` (the `flat-clear` job) and `golden/decoded-vcarve-detail-v35.tap`.
