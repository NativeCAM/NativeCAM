import Foundation
import Testing
@testable import CAMCore

/// 3D finishing with **Boundary: Model outline** keeps every bit its radius from the uncut material round the model
/// wherever that material stands above the tip (#214). The material used to be seen only as the finishing grid's cell
/// centres, so at a convex corner of it a ball came up to half a cell diagonal too close and nicked the corner: 0.35 mm
/// into the frame golden's opening, and round a relief sunk into a panel, a gouge in the finished face. Now the drop
/// sees the material's exact edges (`OutlineWalls`, from `ModelSections.outline`), through every step that shapes a pass:
/// the drop, its refinement, the steadying of #208 and the CL map.
///
/// The fixtures (`Fixtures/material-corners`, listed in its README) are a cross-shaped relief sunk into a panel, finished
/// with a ball, a flat end mill and a tapered ball, in raster and constant-scallop passes, with a golden on Avid's Mach4
/// default; and the moulding catalog's picture frame, whose opening has four convex corners of uncut material.
struct MaterialCornerTests {
    static let dir = GoldenPostTests.fixtures.appendingPathComponent("material-corners")

    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "214A0000-0000-4000-8000-%012d", n))! }

    static let ball = ToolLibrary.starter.tool(number: 7)! // 1/4" ball nose
    static let endMill = ToolLibrary.starter.tool(number: 1)! // 1/4" end mill
    static let taperedBall = BitShapeTests.taperedBall(tipRadius: 0.75, perSide: 5, flute: 20, shank: 6.35)

    // MARK: The sunk cross

    /// A cross 100 mm across with arms 40 mm wide, on a 2.5 mm grid: a dome 6 mm high in the middle falling to 2 mm at
    /// the arms' ends, on walls down to a flat bottom. Its outline has four reflex corners, so the panel round it has
    /// four convex corners of material poking in between the arms.
    static func crossSTL() -> Data {
        let n = 40, cell = 2.5, half = 50.0, arm = 20.0
        func inside(_ i: Int, _ j: Int) -> Bool {
            guard i >= 0, j >= 0, i < n, j < n else { return false }
            let x = (Double(i) + 0.5) * cell - half, y = (Double(j) + 0.5) * cell - half
            return abs(x) < arm || abs(y) < arm
        }
        func top(_ i: Int, _ j: Int) -> SIMD3<Float> {
            let x = Double(i) * cell - half, y = Double(j) * cell - half
            return SIMD3(Float(x), Float(y), Float(2 + 4 * cos(x / 100 * .pi) * cos(y / 100 * .pi)))
        }
        func base(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.x, v.y, 0) }
        var tris: [MeshImportTests.Tri] = []
        for i in 0..<n {
            for j in 0..<n where inside(i, j) {
                let a = top(i, j), b = top(i + 1, j), c = top(i + 1, j + 1), d = top(i, j + 1)
                tris += [(a, b, c), (a, c, d), (base(a), base(c), base(b)), (base(a), base(d), base(c))]
                // A wall on each side that borders the outside, facing out.
                if !inside(i, j - 1) { tris += [(a, base(a), base(b)), (a, base(b), b)] }
                if !inside(i + 1, j) { tris += [(b, base(b), base(c)), (b, base(c), c)] }
                if !inside(i, j + 1) { tris += [(c, base(c), base(d)), (c, base(d), d)] }
                if !inside(i - 1, j) { tris += [(d, base(d), base(a)), (d, base(a), a)] }
            }
        }
        return MeshImportTests.binarySTL(tris, header: "NativeCAM test sunk cross, 100 mm, arms 40 mm, dome 2-6 mm, mm")
    }

    /// Loads the cross, writing it in update mode when it's missing (never replaced).
    static let cross: MeshModel = {
        let url = dir.appendingPathComponent("sunk-cross.stl")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? crossSTL().write(to: url, options: .atomic)
        }
        // swiftlint:disable:next force_try
        var mesh = try! STLImporter.importSTL(data: Data(contentsOf: url), name: "sunk-cross.stl").mesh
        mesh.id = id(1)
        return mesh
    }()

    /// The cross sunk 3 mm into a 150 mm square panel, its top 3 mm below the panel's face (the edge of the panel's
    /// material stands 4.4 to 7 mm above the relief round it), finished inside its outline with `tool`.
    static func sunkCross(_ tool: Tool, strategy: Finish3DStrategy = .raster, stepover: Double = 0.2) -> Project {
        let model = DesignShape(id: id(2), name: "Cross", kind: .model(ModelSpec(mesh: cross, upAxis: .z, depth: 6, topOffset: 3)),
                                position: Vec2(75, 75))
        let op = CAMOperation(id: id(3), name: "Finish cross",
                              kind: .finish3D(Finish3DParams(stepoverFraction: stepover, boundary: .model, strategy: strategy)),
                              shapeIDs: [model.id], tool: tool)
        let stock = Stock(width: 150, height: 150, thickness: 19, materialName: "MDF", clearanceHeight: 10, plungeHeight: 2,
                          materialKind: .mdf)
        return Project(name: "Sunk cross", displayUnits: .mm, stock: stock, machine: .avidPRO6060, shapes: [model], operations: [op])
    }

    // MARK: Measuring

    /// The material round the models: the stock less their outlines from above, each loop's points in design XY.
    static func material(_ models: [DesignShape], stock: Stock) -> [Polyline] {
        let b = stock.bounds
        let rect = Polyline([b.min, Vec2(b.max.x, b.min.y), b.max, Vec2(b.min.x, b.max.y)], closed: true)
        return Clipper.difference([rect], minus: models.flatMap { $0.polylines() }, fill: .nonZero)
    }

    /// The bit's radius at `h` above its tip: the widest radius whose profile is no higher than that (`profileHeight`
    /// rises away from the axis), by bisection.
    static func width(_ tool: Tool, at h: Double) -> Double {
        if (tool.profileHeight(atRadius: tool.radius) ?? 0) <= h { return tool.radius }
        var lo = 0.0, hi = tool.radius
        for _ in 0..<60 {
            let m = (lo + hi) / 2
            if (tool.profileHeight(atRadius: m) ?? 0) <= h { lo = m } else { hi = m }
        }
        return lo
    }

    /// The worst a toolpath's feed moves go into the material round the model: at each point every 0.1 mm along them
    /// with the tip below the material top, how far the bit reaches into the material: the less of how far its side at
    /// the height of that top reaches past the material's edge (its radius there less its distance from the edge) and
    /// how far it is below just touching that edge, mm, with where it is. Brute force over the material's edges, independent of the engine's
    /// `OutlineWalls`.
    static func worstIntrusion(_ tp: Toolpath, material loops: [Polyline]) -> (depth: Double, at: Vec3) {
        let tool = tp.tool, R = tool.radius
        var segs: [(Vec2, Vec2)] = []
        for l in loops { for k in 0..<l.segmentCount { segs.append(l.segment(k)) } }
        var pts: [Vec3] = []
        tp.forEachMotion { s, m in
            guard m.kind == .feed else { return }
            let n = max(1, Int((s.distance(to: m.end) / 0.1).rounded(.up)))
            for k in 0...n { pts.append(s + (m.end - s) * (Double(k) / Double(n))) }
        }
        var worst = (depth: -Double.infinity, at: Vec3(0, 0, 0))
        for p in pts where p.z < -1e-6 {
            let q = p.xy
            var best = Double.infinity
            var crossings = 0
            for (a, b) in segs {
                if (a.y > q.y) != (b.y > q.y), a.x + (q.y - a.y) / (b.y - a.y) * (b.x - a.x) > q.x { crossings += 1 }
                if min(a.x, b.x) > q.x + R || max(a.x, b.x) < q.x - R || min(a.y, b.y) > q.y + R || max(a.y, b.y) < q.y - R { continue }
                best = min(best, ModelOutlineCatalogTests.distance(q, toSegment: a, b))
            }
            let into: Double
            if crossings % 2 == 1 {
                into = min(width(tool, at: -p.z) + min(best, R), -p.z)
            } else if best < R {
                // The least of moving it out sideways and lifting it clear.
                into = min(width(tool, at: -p.z) - best, -(tool.profileHeight(atRadius: best) ?? 0) - p.z)
            } else { continue }
            if into > worst.depth { worst = (into, p) }
        }
        return worst
    }

    /// Generates `p`, checks the job, and returns its finish's worst intrusion into the material round its models (the
    /// last toolpath: a moulding roughs first).
    static func intrusion(_ p: Project, models: [DesignShape]? = nil) -> (depth: Double, at: Vec3, moves: Int) {
        let job = CAMEngine.generate(p)
        #expect(!job.hasErrors, "\(job.issues.map(\.message))")
        guard let tp = job.toolpaths.last, !tp.isEmpty else {
            Issue.record("no finishing passes")
            return (0, Vec3(0, 0, 0), 0)
        }
        let w = worstIntrusion(tp, material: material(models ?? p.shapes.filter { $0.modelSpec != nil }, stock: p.stock))
        return (w.depth, w.at, tp.motions.count)
    }

    /// How far the bit's side may come past the material's edge: passes are refined until each move's middle is within
    /// 0.01 mm of the surface, and simplified to that again.
    static let tolerance = 0.02

    // MARK: Tests

    /// The frame golden's opening (`MouldingCatalogTests.frameProject`): before this fix its finish came 0.1111 in from
    /// the corner at (11.5, 2.5) in, 0.35 mm into it, and after #208's steadying ran along the floor round that corner
    /// still 0.111 in from it; now none of its moves comes inside the ball's radius of the opening's corners.
    @Test func theFramesFinishStaysClearOfItsOpeningsCorners() throws {
        let p = MouldingCatalogTests.frameProject()
        let model = try MouldingCatalogTests.surface(p).shape
        let w = Self.intrusion(p, models: [model])
        #expect(w.depth < Self.tolerance, "\(w.depth) mm into the material at \(w.at)")
    }

    /// Each bit shape round the sunk cross's convex corners of panel, in raster passes.
    @Test(arguments: ["ball", "flat", "tapered"])
    func theSunkCrossesFinishStaysClearOfThePanel(_ bit: String) {
        let tool = [("ball", Self.ball), ("flat", Self.endMill), ("tapered", Self.taperedBall)].first { $0.0 == bit }!.1
        let w = Self.intrusion(Self.sunkCross(tool))
        #expect(w.depth < Self.tolerance, "\(bit): \(w.depth) mm into the panel at \(w.at)")
    }

    /// Constant-scallop passes round the cross run along the panel's edge and turn its corners, the passes #208's
    /// steadying moves off a step; none of them comes inside the bit's radius of the panel.
    @Test(arguments: ["ball", "flat", "tapered"])
    func theSunkCrossesSteadiedPassesStayClearOfThePanel(_ bit: String) {
        let tool = [("ball", Self.ball), ("flat", Self.endMill), ("tapered", Self.taperedBall)].first { $0.0 == bit }!.1
        let w = Self.intrusion(Self.sunkCross(tool, strategy: .constantScallop))
        #expect(w.depth < Self.tolerance, "\(bit): \(w.depth) mm into the panel at \(w.at)")
    }

    /// The website's three frames (`Fixtures/step-flicker`), whose passes #208 steadies along a wall's knife edge.
    @Test(arguments: ["frame-flipped", "frame-outside", "frame-inside"])
    func theSteppedFramesFinishesStayClearOfTheMaterial(_ name: String) throws {
        let p = try StepFlickerTests.project(name)
        let job = CAMEngine.generate(p)
        let i = try #require(job.toolpaths.firstIndex { $0.name == "Frame" })
        let op = try #require(p.operations.first { $0.name == "Frame" })
        guard case let .moulding(params) = op.kind else { throw MouldingCatalogTests.Refused() }
        #expect(params.finish.boundary == .model)
        let model = try MouldingGenerator.surface(op: op, params: params, shapes: p.shapes(for: op)).get().shape
        let w = Self.worstIntrusion(job.toolpaths[i], material: Self.material([model], stock: p.stock))
        #expect(w.depth < Self.tolerance, "\(name): \(w.depth) mm into the material at \(w.at)")
    }

    /// The sunk cross finished with the ball, posted for Avid's Mach4 default.
    @Test func theSunkCrossGolden() throws {
        let p = Self.sunkCross(Self.ball, stepover: 0.25)
        let job = CAMEngine.generate(p)
        #expect(!job.hasErrors, "\(job.issues.map(\.message))")
        let data = GoldenPostTests.post(p, job.toolpaths)
        try GoldenPostTests.check(data, golden: "material-corners-sunk-cross-mm")
        let issues = GCodeCheck.run(String(decoding: data, as: UTF8.self), toolpaths: job.toolpaths, project: p, dialect: .avidMach4)
        #expect(issues.filter { $0.severity != .info }.isEmpty, "\(issues.map(\.text))")
    }

    /// The exact walls against brute force at random points round the cross: the same distance to the panel's edge, the
    /// same answer to whether a point is on it.
    @Test func theWallsMatchBruteForce() throws {
        let p = Self.sunkCross(Self.ball)
        let loops = Self.material(p.shapes, stock: p.stock)
        let walls = try #require(OutlineWalls(material: loops, top: 0, tool: Self.ball))
        var rng = SystemRandomNumberGenerator()
        var segs: [(Vec2, Vec2)] = []
        for l in loops { for k in 0..<l.segmentCount { segs.append(l.segment(k)) } }
        var wrongInside = 0, wrongDistance = 0
        for _ in 0..<20_000 {
            let q = Vec2(Double.random(in: -5...155, using: &rng), Double.random(in: -5...155, using: &rng))
            let d = segs.map { ModelOutlineCatalogTests.distance(q, toSegment: $0.0, $0.1) }.min()!
            let inside = segs.reduce(0) { n, s in
                let (a, b) = s
                return n + ((a.y > q.y) != (b.y > q.y) && a.x + (q.y - a.y) / (b.y - a.y) * (b.x - a.x) > q.x ? 1 : 0)
            } % 2 == 1
            if d > 1e-6, walls.contains(q) != inside { wrongInside += 1 }
            let got = walls.edgeDistance(q, within: Self.ball.radius)
            if d < Self.ball.radius - 1e-9 ? abs((got ?? .infinity) - d) > 1e-9 : got != nil { wrongDistance += 1 }
        }
        #expect(wrongInside == 0)
        #expect(wrongDistance == 0)
    }

    /// A large relief (`ModelOutlineCatalogTests`' 254 × 254 grid, 132,000 triangles, its outline wavy all round) sunk
    /// into a panel and finished with the ball inside its outline. Set NATIVECAM_BENCH=1 to print the finish's time with
    /// and without the walls; in normal runs it only checks the walls answer a million queries along its edge quickly.
    @Test func theWallsAreQuickOnALargeRelief() throws {
        let data = MeshImportTests.binarySTL(ModelOutlineCatalogTests.reliefTriangles(254), header: "relief 254")
        var mesh = try STLImporter.importSTL(data: data, name: "relief-254.stl").mesh
        mesh.id = Self.id(20)
        let model = DesignShape(id: Self.id(21), name: "Relief", kind: .model(ModelSpec(mesh: mesh, upAxis: .z, depth: 10, topOffset: 2)),
                                position: Vec2(130, 105))
        let stock = Stock(width: 260, height: 210, thickness: 19, materialName: "MDF", clearanceHeight: 10, plungeHeight: 2,
                          materialKind: .mdf)
        let loops = Self.material([model], stock: stock)
        let walls = try #require(OutlineWalls(material: loops, top: 0, tool: Self.ball))
        let edge = model.polylines()[0]
        let length = edge.length
        let points = (0..<1_000_000).map { k in
            edge.point(atDistance: Double(k) / 1_000_000 * length) + Vec2(sin(Double(k)), cos(Double(k))) * 2
        }
        let clock = ContinuousClock()
        var sum = 0.0
        let took = clock.measure {
            for p in points { sum += max(-10, walls.z(at: p)) }
        }
        #expect(sum.isFinite)
        #expect(took < .seconds(2), "\(took)")
        if ProcessInfo.processInfo.environment["NATIVECAM_BENCH"] == "1" {
            let op = CAMOperation(id: Self.id(22), name: "Finish relief",
                                  kind: .finish3D(Finish3DParams(stepoverFraction: 0.1, boundary: .model, strategy: .raster)),
                                  shapeIDs: [model.id], tool: Self.ball)
            let p = Project(name: "Relief", displayUnits: .mm, stock: stock, machine: .avidPRO6060, shapes: [model], operations: [op])
            var job = CAMEngine.generate(p)
            let finish = clock.measure { job = CAMEngine.generate(p) }
            let w = Self.worstIntrusion(job.toolpaths[0], material: loops)
            print("BENCH large relief: walls 1M queries \(took), whole job \(finish), \(job.toolpaths[0].motions.count) moves, worst \(w.depth) mm")
        }
    }
}
