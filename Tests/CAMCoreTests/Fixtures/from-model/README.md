# 2.5D-from-a-model fixtures

Meshes for the sections engine behind 2.5D toolpaths from a 3D model (#180): a model's shadow above any height, its
slices, its flat floors and the regions a pocket may clear at each, and its round holes. They're written by
`FromModelSectionsTests` (run it with `NATIVECAM_UPDATE_GOLDENS=1` to write a missing one; existing ones are never
replaced). Each test asserts what NativeCAM does with its file, and every one is checked against the shadow lemma by
brute force (a vertical line against every triangle finds nothing above a point outside the shadow).

Binary STL in mm unless said otherwise:

- `apron-mortises.stl`: a table apron 600 × 100 × 19 mm with two 40 × 10 mm mortises 12 mm deep, square inside corners.
  One floor level with two regions, each the mortise less the 0.01 mm clearance. A region grown 0.3 mm (a planted gouge)
  is caught by the same check that passes the real one.
- `faceted-holes.stl`: a plate 210 × 30 × 19 mm. Through holes of 6, 8 and 12 mm at 12, 24 and 64 facets (vertex and
  inscribed diameters both reported); a blind 10 mm hole 10 mm deep; an 8 mm hole through with a 14 mm counterbore 6 mm
  deep (two holes); a hexagon socket (not a hole: six sides); an 8 mm hole slanted 5° (not drilled). Drilling at the
  facets' corner circle instead of the inscribed one is caught as cutting the walls.
- `draft-pocket.stl`: a pocket whose walls are drafted 2°. Its region is the floor, not the wider top: the draft stays.
- `nearly-flat.stl`: a pocket floor tilted 0.2° over 100 mm (0.35 mm). Not a floor, and reported as nearly flat.
- `faceted-floor.stl`: a floor whose corners scatter ±3 µm, as a CAD export can leave one. One level, cut at its highest
  corner, reported as left up to 0.006 mm.
- `overhang-lip.stl`: a pocket under a 3 mm lip. The floor's region is the opening, never under the lip; the lip's
  underside faces down (listed); the slice below the lip reports 396 mm² of undercut.
- `dovetail-undercut.stl`: a dovetail slot whose long sides flare outward going down. The slice reports the undercut.
- `open-mesh.stl`: the apron with no bottom and one end missing. Its shadow is still the whole apron; its cross-section
  reports chains that don't close.
- `test-block.stl`: the acceptance block, 200 × 80 × 19 mm: a 40 × 10 mm mortise 12 mm deep, a 6 mm dado 6 mm deep
  across it (an open pocket), an 8 mm hole through and a 10 mm hole 10 mm deep.
- `big-disc.stl`: a 720-sided disc of R 300 mm, 3/4" thick. File ▸ Import fits it to 24 × 18" material at scale 0.686
  (the size notes warn); `import --true-size` places it at scale 1 and says it doesn't fit.
- `apron-yup.obj`: the apron written Y up. Placed with Y up, it's the apron laid flat.
- `apron-inch.obj`: the apron modelled in inches with no unit, so read as millimetres it's 25.4 times too small. The
  size notes warn that it's far thinner than the material.
- `cabinet-side.3mf` (`unit="inch"`): a cabinet side 24 × 12 × 3/4" with two dados 3/4" wide and 1/4" deep, a rebate
  3/8" × 3/8" along the back edge (open pockets) and three 5 mm shelf-pin holes 1/2" deep.

Goldens: `golden/from-model-sections-*.txt` (the analysis of each, in the project's units) and
`golden/cli-import-true-size*.txt` (`nativecam-cli import --true-size`).

Part 2 (`FromModelLiveTests`), shapes derived from a model that follow it (format 37):

- `projects/t16-outline-v37.nativecam`: the test block in inches with its derived outline, a slice 6 mm down and its
  section, the outline's cut-out and a profile round the slice. It must keep loading and posting the same bytes
  (`golden/decoded-t16-outline-v37.tap`).
- `golden/t16-apron-outline-mm.tap`: the apron's derived outline cut out, in mm.
- `golden/cli-from-model-test-block.txt` and `golden/cli-from-model-refusals.txt`: `nativecam-cli from-model`, and each
  refusal (no model, two models and no `--model`, a slice below the model, `--section` without `--slices`).
- Planted gouges, built by the test: an inside profile on the outline, a pocket of a slice deeper than the slice, the
  cut-out with a −0.3 mm allowance, and a straight move passing a corner 0.001 mm inside the bit's radius exactly between
  two samples. The gouge gate finds each, and the job's errors block posting. The inside profile is also posted from the
  command line (refused, exit 1), and `sim --deviation --fail-on-gouge` flags it (exit 1).

Part 3 (`FromModelFloorsHolesTests`), floors as pockets and holes as drills, depths that follow the model (format 38):

- `projects/t16-from-model-v38.nativecam`: the cabinet side in inches with its outline, both floors (dados and rebate)
  as pockets, and its three shelf-pin holes plunged with a 3/16" drill (`golden/decoded-t16-from-model-v38.tap`).
- `golden/t16-apron-floors-mm.tap`: the apron's mortises pocketed and the apron cut out, in mm.
- `golden/t16-holes-helical.tap`: the faceted plate's holes bored on a helix with a 1/8" bit, the counterbore as two.
- `golden/cli-from-model-cabinet.txt` and `golden/cli-from-model-holes.txt`: `nativecam-cli from-model` with floors and
  holes, and holes at the vertex size, listing the hexagon socket, the slanted hole and the hole no bit fits.
- Every derived toolpath on eight of the meshes passes the gouge gate; planted gouges (a pocket 0.5 mm below its floor,
  holes bored at the vertex size, a hole's circle grown 0.3 mm by hand) are refused.
