import Foundation
import simd
import Testing
@testable import CAMCore

/// The CAM test catalog for 2.5D from a 3D model, part 1 (#180): the sections engine. A model's shadow above any height
/// (`ModelSections.shadow`), its slices, flat floors with the regions a pocket may clear, and round holes with their
/// diameters and depths (`ModelFeatures`), and placing a model at its true size (`ImportOptions.trueSize`).
///
/// The meshes are written by the generators below into `Fixtures/from-model` (run with `NATIVECAM_UPDATE_GOLDENS=1` to
/// write a missing one; existing ones are never replaced), as binary STL, OBJ and 3MF, and read back through the
/// importers. Each is described in `Fixtures/from-model/README.md`.
struct FromModelSectionsTests {
    static let dir = GoldenPostTests.fixtures.appendingPathComponent("from-model")
    typealias Tri = MeshImportTests.Tri

    // MARK: Building meshes

    /// A triangle from Double corners.
    static func tri(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> Tri {
        (SIMD3<Float>(a), SIMD3<Float>(b), SIMD3<Float>(c))
    }

    /// A closed box over `rect` from z = 0 to `top`, outward-facing.
    static func box(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, top: Double) -> [Tri] {
        let c = [Vec2(x0, y0), Vec2(x1, y0), Vec2(x1, y1), Vec2(x0, y1)]
        func p(_ k: Int, _ z: Double) -> SIMD3<Double> { SIMD3(c[k % 4].x, c[k % 4].y, z) }
        var t: [Tri] = [tri(p(0, top), p(1, top), p(2, top)), tri(p(0, top), p(2, top), p(3, top)),
                        tri(p(0, 0), p(2, 0), p(1, 0)), tri(p(0, 0), p(3, 0), p(2, 0))]
        for k in 0..<4 { t += [tri(p(k, top), p(k, 0), p(k + 1, 0)), tri(p(k, top), p(k + 1, 0), p(k + 1, top))] }
        return t
    }

    /// One ring of a hole or pocket: its outline about `centre` (distance from it along each angle) at heights `z`.
    struct Ring {
        var centre: Vec2
        var radius: (Double) -> Double
        var corners: [Double]
        var z: (Vec2) -> Double
    }

    /// A regular `n`-gon with its corners at `r` from `centre`, the first at angle `phase`.
    static func polygon(_ centre: Vec2, n: Int, r: Double, phase: Double = 0, z: @escaping (Vec2) -> Double) -> Ring {
        let step = 2 * Double.pi / Double(n)
        return Ring(centre: centre, radius: { a in
            var t = (a - phase).truncatingRemainder(dividingBy: step)
            if t < 0 { t += step }
            return r * cos(step / 2) / cos(t - step / 2)
        }, corners: (0..<n).map { phase + step * Double($0) }, z: z)
    }

    /// An axis-aligned rectangle with half-sizes `hx` × `hy` about `centre`.
    static func rect(_ centre: Vec2, hx: Double, hy: Double, z: @escaping (Vec2) -> Double) -> Ring {
        Ring(centre: centre, radius: { a in min(hx / max(1e-15, abs(cos(a))), hy / max(1e-15, abs(sin(a)))) },
             corners: [atan2(hy, hx), atan2(hy, -hx), atan2(-hy, -hx), atan2(-hy, hx)], z: z)
    }

    /// A closed block over `x0…x1 × y0…y1`, `top` high, with a hole or pocket down through `rings` (top first, each
    /// star-shaped about its centre). It ends in a floor (the last ring's, fanned from its centre) or goes through.
    static func tile(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, top: Double, rings: [Ring], through: Bool,
                     extraAngles: Int = 0) -> [Tri] {
        let c = Vec2((x0 + x1) / 2, (y0 + y1) / 2), hx = (x1 - x0) / 2, hy = (y1 - y0) / 2
        let outer = rect(c, hx: hx, hy: hy) { _ in top }
        var angles: [Double] = outer.corners
        for r in rings { angles += r.corners }
        for k in 0..<extraAngles { angles.append(2 * Double.pi * Double(k) / Double(extraAngles)) }
        func wrap(_ a: Double) -> Double {
            let w = a.truncatingRemainder(dividingBy: 2 * Double.pi)
            return w < 0 ? w + 2 * Double.pi : w
        }
        angles = angles.map(wrap).sorted()
        var unique: [Double] = []
        for a in angles where unique.last.map({ a - $0 > 1e-9 }) ?? true { unique.append(a) }
        if let f = unique.first, let l = unique.last, f + 2 * .pi - l < 1e-9 { unique.removeLast() }
        func points(_ r: Ring) -> [SIMD3<Double>] {
            unique.map { a in
                let p = r.centre + Vec2(cos(a), sin(a)) * r.radius(a)
                return SIMD3(p.x, p.y, r.z(p))
            }
        }
        let n = unique.count
        var t: [Tri] = []
        func add(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) {
            if simd_length(simd_cross(b - a, c - a)) > 1e-12 { t.append(tri(a, b, c)) }
        }
        // Strips from ring a down to ring b (or across, a step): the solid lies away from the rings' centres.
        func strip(_ a: [SIMD3<Double>], _ b: [SIMD3<Double>]) {
            for i in 0..<n {
                let j = (i + 1) % n
                add(a[i], a[j], b[j])
                add(a[i], b[j], b[i])
            }
        }
        let topEdge = points(outer)
        let bottomEdge = topEdge.map { SIMD3($0.x, $0.y, 0) }
        let ringPoints = rings.map(points)
        strip(topEdge, ringPoints[0])
        for k in 0..<(ringPoints.count - 1) { strip(ringPoints[k], ringPoints[k + 1]) }
        let last = rings[rings.count - 1], lastPoints = ringPoints[ringPoints.count - 1]
        if through {
            strip(lastPoints, bottomEdge)
        } else {
            let f = SIMD3(last.centre.x, last.centre.y, last.z(last.centre))
            for i in 0..<n { add(f, lastPoints[i], lastPoints[(i + 1) % n]) }
            let b = SIMD3(c.x, c.y, 0)
            for i in 0..<n { add(b, bottomEdge[(i + 1) % n], bottomEdge[i]) }
        }
        for i in 0..<n {
            let j = (i + 1) % n
            add(topEdge[i], bottomEdge[i], bottomEdge[j])
            add(topEdge[i], bottomEdge[j], topEdge[j])
        }
        return t
    }

    static func flat(_ z: Double) -> (Vec2) -> Double { { _ in z } }

    /// The apron: 600 × 100 × 19 mm with two 40 × 10 mm mortises 12 mm deep, square inside corners.
    static func apronTriangles() -> [Tri] {
        func mortise(_ x0: Double) -> [Tri] {
            let c = Vec2(x0 + 50, 50)
            return tile(x0, 0, x0 + 100, 100, top: 19,
                        rings: [rect(c, hx: 20, hy: 5, z: flat(19)), rect(c, hx: 20, hy: 5, z: flat(7))], through: false)
        }
        return box(0, 0, 150, 100, top: 19) + mortise(150) + box(250, 0, 350, 100, top: 19) + mortise(350)
            + box(450, 0, 600, 100, top: 19)
    }

    /// The faceted-holes plate: seven 30 mm tiles, 19 mm thick.
    static func holesTriangles() -> [Tri] {
        var t: [Tri] = []
        func at(_ k: Int) -> Vec2 { Vec2(30 * Double(k) + 15, 15) }
        func cell(_ k: Int, _ rings: [Ring], through: Bool) {
            t += tile(30 * Double(k), 0, 30 * Double(k) + 30, 30, top: 19, rings: rings, through: through)
        }
        // Through holes: 6 mm at 12 facets, 8 mm at 24, 12 mm at 64.
        cell(0, [polygon(at(0), n: 12, r: 3, z: flat(19)), polygon(at(0), n: 12, r: 3, z: flat(0))], through: true)
        cell(1, [polygon(at(1), n: 24, r: 4, z: flat(19)), polygon(at(1), n: 24, r: 4, z: flat(0))], through: true)
        cell(2, [polygon(at(2), n: 64, r: 6, z: flat(19)), polygon(at(2), n: 64, r: 6, z: flat(0))], through: true)
        // A blind 10 mm hole, 10 mm deep.
        cell(3, [polygon(at(3), n: 32, r: 5, z: flat(19)), polygon(at(3), n: 32, r: 5, z: flat(9))], through: false)
        // An 8 mm hole through, with a 14 mm counterbore 6 mm deep.
        cell(4, [polygon(at(4), n: 32, r: 7, z: flat(19)), polygon(at(4), n: 32, r: 7, z: flat(13)),
                 polygon(at(4), n: 32, r: 4, z: flat(13)), polygon(at(4), n: 32, r: 4, z: flat(0))], through: true)
        // A hexagon socket 8 mm deep: not a hole.
        cell(5, [polygon(at(5), n: 6, r: 5, z: flat(19)), polygon(at(5), n: 6, r: 5, z: flat(11))], through: false)
        // An 8 mm hole slanted 5° along X, through: not straight along Z.
        let lean = 19 * tan(5 * Double.pi / 180)
        cell(6, [polygon(at(6), n: 24, r: 4, z: flat(19)), polygon(at(6) + Vec2(lean, 0), n: 24, r: 4, z: flat(0))], through: true)
        return t
    }

    /// A pocket 30 × 20 mm at the top, 10 mm deep, its walls drafted 2°.
    static func draftTriangles() -> [Tri] {
        let c = Vec2(30, 30), d = 10 * tan(2 * Double.pi / 180)
        return tile(0, 0, 60, 60, top: 19, rings: [rect(c, hx: 15, hy: 10, z: flat(19)),
                                                   rect(c, hx: 15 - d, hy: 10 - d, z: flat(9))], through: false)
    }

    /// A pocket 100 × 30 mm whose floor rises 0.2° along X: not a floor.
    static func nearlyFlatTriangles() -> [Tri] {
        let c = Vec2(70, 30), slope = tan(0.2 * Double.pi / 180)
        let floor: (Vec2) -> Double = { p in 9 + (p.x - c.x) * slope }
        return tile(0, 0, 140, 60, top: 19, rings: [rect(c, hx: 50, hy: 15, z: flat(19)), rect(c, hx: 50, hy: 15, z: floor)],
                    through: false)
    }

    /// A pocket 40 × 30 mm, 8 mm deep, whose floor's corners scatter ±3 µm (as some CAD exports leave a flat face).
    static func facetedFloorTriangles() -> [Tri] {
        let c = Vec2(30, 30)
        let floor: (Vec2) -> Double = { p in
            let h = sin(p.x * 12.9898 + p.y * 78.233) * 43758.5453
            return 11 + 0.003 * (2 * (h - h.rounded(.down)) - 1)
        }
        return tile(0, 0, 60, 60, top: 19, rings: [rect(c, hx: 20, hy: 15, z: flat(19)), rect(c, hx: 20, hy: 15, z: floor)],
                    through: false, extraAngles: 48)
    }

    /// A pocket 30 × 30 mm at the top under a 3 mm lip, 36 × 36 mm below it, its floor 13 mm down.
    static func overhangTriangles() -> [Tri] {
        let c = Vec2(40, 40)
        return tile(0, 0, 80, 80, top: 19, rings: [rect(c, hx: 15, hy: 15, z: flat(19)), rect(c, hx: 15, hy: 15, z: flat(16)),
                                                   rect(c, hx: 18, hy: 18, z: flat(16)), rect(c, hx: 18, hy: 18, z: flat(6))],
                    through: false)
    }

    /// A dovetail slot: 40 × 16 mm at the top, its long sides flaring to 40 × 24 mm at its floor 12 mm down.
    static func dovetailTriangles() -> [Tri] {
        let c = Vec2(40, 30)
        return tile(0, 0, 80, 60, top: 19, rings: [rect(c, hx: 20, hy: 8, z: flat(19)), rect(c, hx: 20, hy: 12, z: flat(7))],
                    through: false)
    }

    /// The acceptance test block: 200 × 80 × 19 mm with a 40 × 10 mm mortise 12 mm deep, a 6 mm dado 6 mm deep across
    /// it, an 8 mm hole through and a 10 mm hole 10 mm deep.
    static func testBlockTriangles() -> [Tri] {
        box(0, 0, 20, 80, top: 19)
            + tile(20, 0, 70, 80, top: 19, rings: [rect(Vec2(45, 40), hx: 20, hy: 5, z: flat(19)),
                                                   rect(Vec2(45, 40), hx: 20, hy: 5, z: flat(7))], through: false)
            + box(70, 0, 100, 80, top: 19) + box(100, 0, 106, 80, top: 13) + box(106, 0, 130, 80, top: 19)
            + tile(130, 0, 160, 80, top: 19, rings: [polygon(Vec2(145, 40), n: 32, r: 4, z: flat(19)),
                                                     polygon(Vec2(145, 40), n: 32, r: 4, z: flat(0))], through: true)
            + tile(160, 0, 200, 80, top: 19, rings: [polygon(Vec2(180, 40), n: 32, r: 5, z: flat(19)),
                                                     polygon(Vec2(180, 40), n: 32, r: 5, z: flat(9))], through: false)
    }

    /// The cabinet side, in inches: 24 × 12 × 0.75 with two dados 3/4 wide and 1/4 deep across it, a rebate 3/8 wide
    /// and 3/8 deep along its back edge, and three 5 mm shelf-pin holes 1/2 deep.
    static func cabinetTriangles() -> [Tri] {
        let xs = [0, 1.5, 2.5, 3.5, 4.5, 5.5, 6.5, 7.6, 8.35, 15.65, 16.4, 24], ys = [0, 1.5, 2.5, 11.625, 12]
        let dados: Set<Int> = [7, 9], holes: Set<Int> = [1, 3, 5]
        var t: [Tri] = []
        for i in 0..<(xs.count - 1) {
            for j in 0..<(ys.count - 1) {
                let (x0, x1, y0, y1) = (xs[i], xs[i + 1], ys[j], ys[j + 1])
                if j == 3 {
                    t += box(x0, y0, x1, y1, top: 0.375)
                } else if dados.contains(i) {
                    t += box(x0, y0, x1, y1, top: 0.5)
                } else if j == 1 && holes.contains(i) {
                    let c = Vec2((x0 + x1) / 2, (y0 + y1) / 2), r = 2.5 / 25.4
                    t += tile(x0, y0, x1, y1, top: 0.75, rings: [polygon(c, n: 24, r: r, z: flat(0.75)),
                                                                polygon(c, n: 24, r: r, z: flat(0.25))], through: false)
                } else {
                    t += box(x0, y0, x1, y1, top: 0.75)
                }
            }
        }
        return t
    }

    // MARK: Writing fixture files

    static func obj(_ tris: [Tri], map: (SIMD3<Float>) -> SIMD3<Float> = { $0 }, comment: String) -> Data {
        var index: [SIMD3<Float>: Int] = [:]
        var verts = "", faces = ""
        func id(_ p: SIMD3<Float>) -> Int {
            if let k = index[p] { return k }
            let k = index.count + 1
            index[p] = k
            let q = map(p)
            verts += "v \(q.x) \(q.y) \(q.z)\n"
            return k
        }
        for t in tris { faces += "f \(id(t.0)) \(id(t.1)) \(id(t.2))\n" }
        return Data("# \(comment)\n\(verts)\(faces)".utf8)
    }

    static func threeMF(_ tris: [Tri], unit: String) -> Data {
        var index: [SIMD3<Float>: Int] = [:]
        var verts = "", faces = ""
        func id(_ p: SIMD3<Float>) -> Int {
            if let k = index[p] { return k }
            let k = index.count
            index[p] = k
            verts += "<vertex x=\"\(p.x)\" y=\"\(p.y)\" z=\"\(p.z)\"/>\n"
            return k
        }
        for t in tris { faces += "<triangle v1=\"\(id(t.0))\" v2=\"\(id(t.1))\" v3=\"\(id(t.2))\"/>\n" }
        let model = MeshImportTests.model(unit: unit, resources: "<object id=\"1\" type=\"model\"><mesh><vertices>\n\(verts)</vertices>"
                                          + "<triangles>\n\(faces)</triangles></mesh></object>", build: "<item objectid=\"1\"/>")
        return MeshImportTests.zip([("[Content_Types].xml", Data(MeshImportTests.contentTypes.utf8), false),
                                    ("_rels/.rels", Data(MeshImportTests.rels().utf8), false),
                                    ("3D/3dmodel.model", Data(model.utf8), false)])
    }

    /// Writes a fixture in update mode when it's missing (never replaced), and returns its URL.
    static func fixture(_ name: String, make: () -> Data) -> URL {
        let url = dir.appendingPathComponent(name)
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? make().write(to: url, options: .atomic)
        }
        return url
    }

    static let files: [String: @Sendable () -> Data] = [
        "apron-mortises.stl": { MeshImportTests.binarySTL(apronTriangles(), header: "NativeCAM test apron 600x100x19 mm, two mortises, mm") },
        "faceted-holes.stl": { MeshImportTests.binarySTL(holesTriangles(), header: "NativeCAM test faceted holes plate 210x30x19 mm") },
        "draft-pocket.stl": { MeshImportTests.binarySTL(draftTriangles(), header: "NativeCAM test pocket with 2 degree draft, mm") },
        "nearly-flat.stl": { MeshImportTests.binarySTL(nearlyFlatTriangles(), header: "NativeCAM test pocket floor tilted 0.2 degree, mm") },
        "faceted-floor.stl": { MeshImportTests.binarySTL(facetedFloorTriangles(), header: "NativeCAM test floor scattered 3 um, mm") },
        "overhang-lip.stl": { MeshImportTests.binarySTL(overhangTriangles(), header: "NativeCAM test pocket under a 3 mm lip, mm") },
        "dovetail-undercut.stl": { MeshImportTests.binarySTL(dovetailTriangles(), header: "NativeCAM test dovetail slot, mm") },
        "test-block.stl": { MeshImportTests.binarySTL(testBlockTriangles(), header: "NativeCAM acceptance block 200x80x19 mm") },
        "open-mesh.stl": {
            let open = apronTriangles().filter { t in
                !([t.0, t.1, t.2].allSatisfy { $0.z == 0 } || [t.0, t.1, t.2].allSatisfy { $0.x == 600 })
            }
            return MeshImportTests.binarySTL(open, header: "NativeCAM test apron with no bottom or end, mm")
        },
        "big-disc.stl": {
            ModelOutlineCatalogTests.discSTL(radius: 300, sides: 720, thickness: 19.05, header: "NativeCAM test disc R 300 mm, mm")
        },
        // Y up: file (x, z, −y) for the part's (x, y, z).
        "apron-yup.obj": { obj(apronTriangles(), map: { SIMD3($0.x, $0.z, -$0.y) }, comment: "NativeCAM test apron, Y up, mm") },
        // Modelled in inches, written with no unit: read as millimetres it's 25.4 times too small.
        "apron-inch.obj": { obj(apronTriangles(), map: { $0 / 25.4 }, comment: "NativeCAM test apron in inches, no unit") },
        "cabinet-side.3mf": { threeMF(cabinetTriangles(), unit: "inch") },
    ]

    static func url(_ name: String) -> URL { fixture(name, make: files[name]!) }

    /// The fixture imported at its true size, on material large enough to hold it.
    static func imported(_ name: String, units: LengthUnit = .mm, thickness: Double = 19.05, upAxis: UpAxis? = nil,
                         trueSize: Bool = true) throws -> (Project, DesignShape, ImportedFile) {
        let stock = Stock(width: 700, height: 400, thickness: thickness, materialName: "MDF", clearanceHeight: 10,
                          plungeHeight: 2, materialKind: .mdf)
        var p = Project(name: name, displayUnits: units, stock: stock, machine: .avidPRO6060, shapes: [], operations: [])
        let file = try p.importFile(at: url(name), options: ImportOptions(upAxis: upAxis, trueSize: trueSize))
        let shape = try #require(p.shapes.last)
        return (p, shape, file)
    }

    static func features(_ name: String, units: LengthUnit = .mm, thickness: Double = 19.05, upAxis: UpAxis? = nil) throws -> ModelFeatures {
        let (_, shape, _) = try imported(name, units: units, thickness: thickness, upAxis: upAxis)
        return try #require(ModelFeatures.analyse(shape))
    }

    static let meshes = ["apron-mortises.stl", "faceted-holes.stl", "draft-pocket.stl", "nearly-flat.stl", "faceted-floor.stl",
                         "overhang-lip.stl", "dovetail-undercut.stl", "test-block.stl", "open-mesh.stl", "cabinet-side.3mf",
                         "apron-yup.obj"]

    // MARK: Measuring against the mesh

    /// The highest point of the mesh straight above (or below) `p`, or −∞ where the vertical line misses it.
    static func highest(_ corners: [SIMD3<Double>], at p: Vec2) -> Double {
        var best = -Double.infinity
        var i = 0
        while i + 2 < corners.count {
            let a = corners[i], b = corners[i + 1], c = corners[i + 2]
            i += 3
            let d = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
            guard abs(d) > 1e-12 else { continue }
            let w1 = ((p.x - a.x) * (c.y - a.y) - (p.y - a.y) * (c.x - a.x)) / d
            let w2 = ((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)) / d
            let w0 = 1 - w1 - w2
            guard w0 >= -1e-12, w1 >= -1e-12, w2 >= -1e-12 else { continue }
            best = max(best, w0 * a.z + w1 * b.z + w2 * c.z)
        }
        return best
    }

    /// Points of `regions` on a grid `step` apart, plus every corner of their loops.
    static func samples(_ regions: [Region], step: Double) -> [Vec2] {
        var pts: [Vec2] = []
        for r in regions {
            pts += r.loops.flatMap(\.points)
            let b = r.bounds
            var y = b.min.y + step / 2
            while y < b.max.y {
                var x = b.min.x + step / 2
                while x < b.max.x {
                    if r.contains(Vec2(x, y)) { pts.append(Vec2(x, y)) }
                    x += step
                }
                y += step
            }
        }
        return pts
    }

    /// Points in `regions` (`step` apart, and their corners) where the mesh stands above `z` by more than `tolerance`:
    /// where a flat cut at `z` over the regions would cut into the model.
    static func gouges(_ f: ModelFeatures, regions: [Region], z: Double, step: Double = 0.25, tolerance: Double = 1e-6) -> [Vec2] {
        samples(regions, step: step).filter { highest(f.corners, at: $0) > z + tolerance }
    }

    // MARK: The shadow lemma, by brute force

    /// Outside the shadow above z₀ the mesh never reaches z₀: checked with a vertical line against every triangle at
    /// random points, on every fixture and at heights through each model. And every corner at z₀ or above lies inside
    /// or on the shadow, and the shadow shrinks as z₀ rises.
    @Test(arguments: meshes)
    func nothingStandsAboveAPointOutsideTheShadow(_ name: String) throws {
        let f = try Self.features(name, units: name.hasSuffix(".3mf") ? .inch : .mm, thickness: name.hasSuffix(".3mf") ? 19.05 : 19.05,
                                  upAxis: name.hasSuffix("yup.obj") ? .y : nil)
        var rng = SplitMix(seed: 180)
        let box = f.outline.bounds.insetBy(-2)
        var previous: [Polyline]?
        var failures: [String] = []
        for k in 0...8 {
            let z0 = f.bottom + (f.top - f.bottom) * Double(k) / 8 - (k == 0 ? 1 : 0)
            let s = f.shadow(above: z0)
            for _ in 0..<400 {
                let p = Vec2(box.min.x + rng.next(0, 1) * box.width, box.min.y + rng.next(0, 1) * box.height)
                guard ModelFeatures.winding(p, s) == 0, ModelOutlineCatalogTests.distance(p, to: s) > 1e-5 else { continue }
                let h = Self.highest(f.corners, at: p)
                if h >= z0 + 1e-6 { failures.append("z0 \(z0): mesh at \(h) above \(p)") }
            }
            for v in f.corners where v.z >= z0 {
                let p = Vec2(v.x, v.y)
                if ModelFeatures.winding(p, s) == 0, ModelOutlineCatalogTests.distance(p, to: s) > 1e-4 {
                    failures.append("z0 \(z0): corner \(v) outside the shadow")
                    break
                }
            }
            if let lower = previous {
                // Each shadow is rounded to Clipper's grid on its own, so they may differ by slivers a fraction of a
                // micron wide; anything wider is growth.
                let grew = Clipper.offset(Clipper.difference(s, minus: lower), delta: -0.0005, join: .miter)
                if !grew.isEmpty { failures.append("z0 \(z0): the shadow grew by \(grew.reduce(0) { $0 + abs($1.signedArea) }) mm²") }
            }
            previous = s
        }
        #expect(failures.isEmpty, "\(failures.prefix(5))")
    }

    /// The shadow below the whole model is its outline (#205), loop for loop.
    @Test func theShadowBelowAModelIsItsOutline() {
        let o = ModelGeometry.oriented(ModelSpec(mesh: ModelOutlineCatalogTests.disc60, upAxis: .z, depth: 12))
        let corners = o.indices.map { SIMD3<Double>(o.positions[Int($0)]) }
        #expect(ModelSections.shadow(corners, above: -.infinity) == o.silhouette)
        #expect(ModelSections.shadow(corners, above: -1) == o.silhouette)
        // Above the top, nothing.
        #expect(ModelSections.shadow(corners, above: 12.001).isEmpty)
    }

    // MARK: Floors

    /// The apron's mortises: one level 12 mm down with two regions, each the mortise less the clearance all round, and
    /// a flat cut over them at that depth touches nothing.
    @Test func theApronsMortisesAreTwoFloorRegions() throws {
        let f = try Self.features("apron-mortises.stl")
        #expect(f.levels.count == 2, "\(f.levels.map(\.z))")
        let top = try #require(f.levels.last), floor = try #require(f.levels.first)
        #expect(top.isTop && !floor.isTop)
        #expect(abs(floor.z - (f.top - 12)) < 1e-5, "\(floor.z) vs \(f.top - 12)")
        #expect(floor.regions.count == 2)
        let e = f.settings.clearance
        for r in floor.regions { #expect(abs(r.area - (40 - 2 * e) * (10 - 2 * e)) < 1e-4, "\(r.area)") }
        #expect(!floor.open)
        #expect(f.holes.isEmpty, "\(f.holes)")
        #expect(f.downFacing.count == 0 && f.nearlyFlat.count == 0)
        #expect(Self.gouges(f, regions: floor.regions, z: floor.z).isEmpty)
    }

    /// A planted gouge: the same region grown 0.3 mm, or cut 0.5 mm deeper, is caught by the same check, so the check
    /// can tell a region that would cut the model from one that doesn't.
    @Test func aPlantedGougeIsCaught() throws {
        let f = try Self.features("apron-mortises.stl")
        let floor = try #require(f.levels.first)
        let grown = floor.regions.flatMap { $0.offset(by: 0.3) }
        let wall = Self.gouges(f, regions: grown, z: floor.z)
        #expect(wall.count > 100, "\(wall.count)")
        // Deeper than the floor: the floor itself stands above the cut.
        let deeper = Self.samples(floor.regions, step: 0.5).filter { Self.highest(f.corners, at: $0) > floor.z - 0.5 + 1e-6 }
        #expect(!deeper.isEmpty)
        // A hole drilled at the facets' corner circle instead of the inscribed one cuts the walls.
        let h = try Self.features("faceted-holes.stl").holes.first { $0.isHole && $0.sides == 12 }
        let hole = try #require(h)
        let ring = Region(outer: Polyline(Curves.circle(center: hole.centre, radius: hole.vertexDiameter / 2, tolerance: 0.001), closed: true))
        let inscribed = Region(outer: Polyline(Curves.circle(center: hole.centre, radius: hole.inscribedDiameter / 2 - 1e-4, tolerance: 0.001),
                                               closed: true))
        let holes = try Self.features("faceted-holes.stl")
        #expect(!Self.gouges(holes, regions: [ring], z: holes.bottom - 1, step: 0.05).isEmpty)
        #expect(Self.gouges(holes, regions: [inscribed], z: holes.bottom - 1, step: 0.05).isEmpty)
    }

    /// Drafted walls: the floor's region is the floor, not the wider top, so the drafted walls are left standing.
    @Test func aDraftedPocketIsCutAtItsFloorsWidth() throws {
        let f = try Self.features("draft-pocket.stl")
        let floor = try #require(f.levels.first { !$0.isTop })
        let d = 10 * tan(2 * Double.pi / 180), e = f.settings.clearance
        #expect(floor.regions.count == 1)
        #expect(abs((floor.regions.first?.area ?? 0) - (30 - 2 * d - 2 * e) * (20 - 2 * d - 2 * e)) < 1e-3)
        #expect(Self.gouges(f, regions: floor.regions, z: floor.z).isEmpty)
    }

    /// A floor tilted 0.2° rises 0.35 mm across 100 mm: not a floor, and said so.
    @Test func aNearlyFlatFloorIsNotAFloor() throws {
        let f = try Self.features("nearly-flat.stl")
        let onlyTop = f.levels.allSatisfy { $0.isTop }
        #expect(onlyTop, "\(f.levels.map(\.z))")
        #expect(f.nearlyFlat.count > 0)
        #expect(f.report(units: .mm).contains { $0.contains("nearly flat") })
    }

    /// Corners scattered ±3 µm still make one floor, cut at its highest corner and reported as not quite flat.
    @Test func aFacetedFloorIsOneLevel() throws {
        let f = try Self.features("faceted-floor.stl")
        let floors = f.levels.filter { !$0.isTop }
        #expect(floors.count == 1, "\(f.levels.map(\.z))")
        let floor = try #require(floors.first)
        #expect(floor.proud > 0 && floor.proud <= 0.006 + 1e-6, "\(floor.proud)")
        #expect(Self.gouges(f, regions: floor.regions, z: floor.z).isEmpty)
    }

    /// Under a lip: the floor's region is the opening, not the wider pocket under the lip; the lip's underside faces
    /// down; and the slice below the lip says how far the model overhangs it.
    @Test func aLipIsNeverCutUnder() throws {
        let f = try Self.features("overhang-lip.stl")
        let floor = try #require(f.levels.first { !$0.isTop })
        let e = f.settings.clearance
        #expect(abs((floor.regions.first?.area ?? 0) - (30 - 2 * e) * (30 - 2 * e)) < 1e-3)
        #expect(Self.gouges(f, regions: floor.regions, z: floor.z).isEmpty)
        #expect(f.downFacing.count > 0)
        #expect(abs(f.downFacing.area - (36 * 36 - 30 * 30)) < 1e-3, "\(f.downFacing.area)")
        let slice = f.slice(at: f.top - 9)
        #expect(abs(slice.undercutArea - (36 * 36 - 30 * 30)) < 1e-2, "\(slice.undercutArea)")
        #expect(slice.openChains == 0)
    }

    /// A dovetail slot's slice: the section is wider than the shadow; cut at the shadow, the dovetail stays.
    @Test func aDovetailsSliceReportsTheUndercut() throws {
        let f = try Self.features("dovetail-undercut.stl")
        let slice = f.slice(at: f.top - 6)
        // 40 × 4 mm² where the long sides flare; a little less, since the test mesh's walls twist at the slot's ends.
        #expect(slice.undercutArea > 140 && slice.undercutArea < 160 + 1e-2, "\(slice.undercutArea)")
        let floor = try #require(f.levels.first { !$0.isTop })
        #expect(Self.gouges(f, regions: floor.regions, z: floor.z).isEmpty)
    }

    /// An open mesh (no bottom, one end missing): its shadow is still the whole apron, and its cross-section doesn't close.
    @Test func anOpenMeshStillHasItsShadow() throws {
        let f = try Self.features("open-mesh.stl")
        #expect(f.outline.count == 1)
        #expect(abs((f.outline.first?.area ?? 0) - 600 * 100) < 1e-3)
        #expect(f.slice(at: f.top - 3).openChains > 0)
        let floor = try #require(f.levels.first { !$0.isTop })
        #expect(floor.regions.count == 2)
    }

    // MARK: Holes

    /// Each hole's two sizes and what was decided: three faceted through holes, a blind hole, a counterbore (two holes),
    /// a hexagon socket (not a hole) and a slanted hole (not drilled).
    @Test func facetedHolesAreFoundWithTheirSizes() throws {
        let f = try Self.features("faceted-holes.stl")
        func near(_ x: Double) -> ModelFeatures.Hole? { f.holes.first { abs($0.centre.x - (f.outline.bounds.min.x + x)) < 1 } }
        for (k, d, n) in [(0, 6.0, 12), (1, 8.0, 24), (2, 12.0, 64)] {
            let h = try #require(near(30 * Double(k) + 15))
            #expect(h.isHole && h.through && h.sides == n, "\(h)")
            #expect(abs(h.vertexDiameter - d) < 1e-3, "\(h.vertexDiameter)")
            // Within the `Float` rounding of the mesh's corners (the hole sits 260–320 mm from the origin).
            #expect(abs(h.inscribedDiameter - d * cos(.pi / Double(n))) < 2e-4, "\(h.inscribedDiameter)")
            #expect(h.inscribedDiameter <= d * cos(.pi / Double(n)) + 1e-5)
        }
        let blind = try #require(near(105))
        #expect(blind.isHole && !blind.through && abs(blind.bottom - (f.top - 10)) < 1e-5, "\(blind)")
        let bores = f.holes.filter { abs($0.centre.x - (f.outline.bounds.min.x + 135)) < 1 }
        #expect(bores.count == 2, "\(bores)")
        #expect(bores.contains { $0.isHole && abs($0.vertexDiameter - 14) < 1e-3 && abs($0.bottom - (f.top - 6)) < 1e-5 })
        #expect(bores.contains { $0.isHole && $0.through && abs($0.vertexDiameter - 8) < 1e-3 && abs($0.top - (f.top - 6)) < 1e-5 })
        let hex = try #require(near(165))
        #expect(hex.verdict == .tooFewSides(6))
        let slanted = f.holes.filter { abs($0.centre.x - (f.outline.bounds.min.x + 195)) < 2 }
        #expect(!slanted.isEmpty && slanted.allSatisfy { !$0.isHole }, "\(slanted)")
        #expect(f.holes.filter(\.isHole).count == 6)
    }

    // MARK: The acceptance block and the cabinet side

    @Test func theTestBlocksFeatures() throws {
        let f = try Self.features("test-block.stl")
        let floors = f.levels.filter { !$0.isTop }
        // The mortise (and blind hole) 12 and 10 mm down, the dado 6 mm down, open at both ends.
        #expect(floors.count == 3, "\(floors.map(\.z))")
        let dado = try #require(floors.first { abs($0.z - (f.top - 6)) < 1e-5 })
        #expect(dado.open)
        #expect(f.holes.filter(\.isHole).count == 2, "\(f.holes)")
        for level in floors { #expect(Self.gouges(f, regions: level.regions, z: level.z, step: 0.5).isEmpty) }
    }

    @Test func theCabinetSideFromA3MFInInches() throws {
        let (p, shape, file) = try Self.imported("cabinet-side.3mf", units: .inch)
        #expect(file.unit == .inch)
        #expect(abs(shape.scale - 1) < 1e-12)
        let f = try #require(ModelFeatures.analyse(shape))
        let b = f.outline.bounds
        #expect(abs(b.width - 24.inch) < 1e-3 && abs(b.height - 12.inch) < 1e-3)
        let floors = f.levels.filter { !$0.isTop }
        // Dados 1/4 down and the rebate 3/8 down, open at the edges; the pin holes' floor 1/2 down, closed.
        #expect(floors.count == 3, "\(floors.map { $0.z / 25.4 })")
        #expect(floors.filter(\.open).count == 2)
        let pins = f.holes.filter(\.isHole)
        #expect(pins.count == 3)
        #expect(pins.allSatisfy { abs($0.vertexDiameter - 5) < 1e-3 && abs($0.bottom - (f.top - 0.5.inch)) < 1e-4 })
        #expect(ModelFeatures.sizeNotes(shape, stock: p.stock, units: .inch)?.warnings.isEmpty == true)
    }

    // MARK: True size and units

    /// A Y-up OBJ placed with Y up is the apron laid flat.
    @Test func aYUpOBJIsTheApronLaidFlat() throws {
        let f = try Self.features("apron-yup.obj", upAxis: .y)
        #expect(abs(f.outline.bounds.width - 600) < 1e-3 && abs(f.outline.bounds.height - 100) < 1e-3)
        #expect(abs(f.top - f.bottom - 19) < 1e-4)
    }

    /// An apron modelled in inches and read as millimetres is 25.4 times too thin for the material: said so.
    @Test func anInchModelReadAsMillimetresIsWarnedAbout() throws {
        let (p, shape, _) = try Self.imported("apron-inch.obj")
        let notes = try #require(ModelFeatures.sizeNotes(shape, stock: p.stock, units: .mm))
        #expect(notes.warnings.contains { $0.contains("thick but the material is") }, "\(notes.warnings)")
    }

    /// File ▸ Import fits the 600 mm disc to the material and caps its depth; true size doesn't, and the import says it
    /// doesn't fit the material.
    @Test func trueSizePlacesABigDiscUnscaled() throws {
        let stock = Stock(width: 24.inch, height: 18.inch, thickness: 0.75.inch, materialName: "MDF", clearanceHeight: 10,
                          plungeHeight: 2, materialKind: .mdf)
        var fitted = Project(name: "Disc", displayUnits: .inch, stock: stock, machine: .avidPRO6060, shapes: [], operations: [])
        try fitted.importFile(at: Self.url("big-disc.stl"))
        let fit = try #require(fitted.shapes.last)
        #expect(fit.scale < 0.7)
        let notes = try #require(ModelFeatures.sizeNotes(fit, stock: stock, units: .inch))
        #expect(notes.warnings.contains { $0.contains("scaled") }, "\(notes.warnings)")

        var exact = Project(name: "Disc", displayUnits: .inch, stock: stock, machine: .avidPRO6060, shapes: [], operations: [])
        let file = try exact.importFile(at: Self.url("big-disc.stl"), options: ImportOptions(trueSize: true))
        let shape = try #require(exact.shapes.last)
        #expect(shape.scale == 1)
        #expect(abs((shape.modelSpec?.depth ?? 0) - 19.05) < 1e-4)
        #expect(!file.fitsMaterial)
        #expect(file.warnings.isEmpty, "\(file.warnings)")
        #expect(ModelFeatures.sizeNotes(shape, stock: stock, units: .inch)?.warnings.isEmpty == true)

        // At its true 19 mm the test block is thicker than 1/2" material: said on import, and by the size notes.
        let thin = Stock(width: 300, height: 200, thickness: 0.5.inch, materialName: "MDF", clearanceHeight: 10, plungeHeight: 2,
                         materialKind: .mdf)
        var block = Project(name: "Block", displayUnits: .mm, stock: thin, machine: .avidPRO6060, shapes: [], operations: [])
        let thick = try block.importFile(at: Self.url("test-block.stl"), options: ImportOptions(trueSize: true))
        #expect(thick.warnings.contains { $0.contains("more than the material") }, "\(thick.warnings)")
        let blockShape = try #require(block.shapes.last)
        #expect(ModelFeatures.sizeNotes(blockShape, stock: thin, units: .mm)?.warnings.contains { $0.contains("thick but the material") } == true)
    }

    /// Rotary models are refused.
    @Test func aRotaryModelHasNoFeatures() {
        var spec = ModelSpec(mesh: ModelOutlineCatalogTests.disc60, upAxis: .z, depth: 12)
        spec.rotary = RotaryPlacement(longestOf: ModelOutlineCatalogTests.disc60)
        let shape = DesignShape(kind: .model(spec), position: .zero)
        #expect(ModelFeatures.analyse(shape) == nil)
    }

    /// `import --true-size` on the command line: the test block at scale 1 and its own height, the 600 mm disc larger
    /// than the material (said so), and --true-size with --depth refused, writing nothing.
    @Test(.enabled(if: CLIImportTests.cliBuilt)) func importTrueSizeOnTheCommandLine() throws {
        let out = try CommandLineTests.folder()
        defer { try? FileManager.default.removeItem(at: out) }
        let target = "projects/cli-import-target.nativecam"
        let block = try CLIImportTests.run(["import", target, "from-model/test-block.stl", "from-model/big-disc.stl", "--true-size",
                                            "-o", "<out>/block.nativecam"], out: out)
        #expect(block.status == 0, "\(block.text)")
        try CLIImportTests.checkText(block.text, golden: "cli-import-true-size.txt")
        let saved = try Project.decode(Data(contentsOf: out.appendingPathComponent("block.nativecam")))
        let models = saved.shapes.filter { $0.modelSpec != nil }
        #expect(models.count == 2 && models.allSatisfy { $0.scale == 1 })
        #expect(abs((models.first?.modelSpec?.depth ?? 0) - 19) < 1e-4)
        let both = try CLIImportTests.run(["import", target, "from-model/test-block.stl", "--true-size", "--depth", "0.5",
                                           "-o", "<out>/both.nativecam"], out: out)
        #expect(both.status == 1)
        #expect(!FileManager.default.fileExists(atPath: out.appendingPathComponent("both.nativecam").path))
        try CLIImportTests.checkText(both.text, golden: "cli-import-true-size-and-depth.txt")
    }

    // MARK: Goldens

    static func reportText(_ name: String, units: LengthUnit = .mm, upAxis: UpAxis? = nil, slices: [Double] = []) throws -> String {
        let (p, shape, file) = try imported(name, units: units, upAxis: upAxis)
        let f = try #require(ModelFeatures.analyse(shape))
        var lines = ["\(name), read in \(file.unit == .inch ? "inches" : "millimetres")"]
        if let notes = ModelFeatures.sizeNotes(shape, stock: p.stock, units: units) {
            lines.append(notes.info)
            lines += notes.warnings.map { "[warning] " + $0 }
        }
        lines += f.report(units: units)
        for depth in slices {
            let s = f.slice(at: f.top - depth)
            lines.append(String(format: "Slice %@ %@ down: shadow %d loop(s), section %d loop(s), %d open chain(s), undercut %.2f mm²",
                                units.format(depth), units.symbol, s.shadow.count, s.section.count, s.openChains, s.undercutArea))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    @Test(arguments: [("apron-mortises.stl", "from-model-sections-apron.txt"), ("faceted-holes.stl", "from-model-sections-holes.txt"),
                      ("test-block.stl", "from-model-sections-test-block.txt")])
    func reportGoldens(_ name: String, _ golden: String) throws {
        try CLIImportTests.checkText(Self.reportText(name), golden: golden)
    }

    @Test func cabinetGolden() throws {
        try CLIImportTests.checkText(Self.reportText("cabinet-side.3mf", units: .inch), golden: "from-model-sections-cabinet.txt")
    }

    @Test func undercutGolden() throws {
        let text = try Self.reportText("overhang-lip.stl", slices: [2, 9]) + Self.reportText("dovetail-undercut.stl", slices: [6])
            + Self.reportText("draft-pocket.stl") + Self.reportText("nearly-flat.stl") + Self.reportText("faceted-floor.stl")
        try CLIImportTests.checkText(text, golden: "from-model-sections-undercut.txt")
    }

    // MARK: Speed

    /// Shadows at ten heights through a 132k-triangle relief.
    @Test func shadowsOfALargeReliefAreQuick() {
        let tris = ModelOutlineCatalogTests.reliefTriangles(254)
        var corners: [SIMD3<Double>] = []
        corners.reserveCapacity(tris.count * 3)
        for t in tris { corners += [SIMD3<Double>(t.0), SIMD3<Double>(t.1), SIMD3<Double>(t.2)] }
        let clock = ContinuousClock()
        var counts: [Int] = []
        let took = clock.measure {
            for k in 0..<10 { counts.append(ModelSections.shadow(corners, above: 3 + 0.5 * Double(k)).count) }
        }
        print("Ten shadows of a \(tris.count)-triangle relief: \(took)")
        #expect(counts.allSatisfy { $0 > 0 })
        #expect(took < .seconds(10), "\(took)")
    }
}
