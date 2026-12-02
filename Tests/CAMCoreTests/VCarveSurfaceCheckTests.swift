import Foundation
import Testing
@testable import CAMCore

/// The V-carve surface check (#177, `VCarveSurfaceCheck`): every position of the V-bit on or above the surface it
/// carves. It must stay quiet on every real carve, and catch the gouges planted here: #279's straight rise into a corner,
/// a small plunge into a real carve, a move outside the outline, into an island, and below an earlier pocket.
///
/// Fixtures in `Fixtures/vcarve-surface` (see its README): `star-flat-tip.nativecam` and `star-start-depth.nativecam`,
/// posted to the goldens `golden/vcarve-surface-star-flat-tip.tap` and `golden/vcarve-surface-star-start-depth.tap`.
struct VCarveSurfaceCheckTests {
    static let folder = GoldenPostTests.fixtures.appendingPathComponent("vcarve-surface")
    static let cutting = CuttingData(spindleRPM: 18000, feedRate: 2000, plungeRate: 500, stepdown: 3, stepoverFraction: 0.1)
    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "177C0E00-0000-0000-0000-%012d", n))! }

    static let sixty = Tool(id: id(901), number: 5, name: "60° V-bit, 0.5 mm flat", shape: .vBit, diameter: 12.7, fluteLength: 12,
                            includedAngle: 60, tipDiameter: 0.5, cutting: cutting)
    static let ninety = Tool(id: id(902), number: 6, name: "90° V-bit, 0.8 mm flat", shape: .vBit, diameter: 25.4, fluteLength: 13,
                             includedAngle: 90, tipDiameter: 0.8, cutting: cutting)
    static let endMill = Tool(id: id(903), number: 1, name: "1/4\" end mill", shape: .flatEndMill, diameter: 6.35, fluteLength: 22,
                              cutting: cutting)

    /// A five-pointed star (points 36°) of outer radius `r` about `c`, and a square with a round island.
    static func star(_ c: Vec2, r: Double) -> Polyline {
        let inner = r * 0.381966
        return Polyline((0..<10).map { k in c + Vec2.fromAngle(.pi / 2 + .pi * Double(k) / 5) * (k % 2 == 0 ? r : inner) }, closed: true)
    }

    static func ring(_ c: Vec2, half: Double, island: Double) -> [Polyline] {
        let square = Polyline([c + Vec2(-half, -half), c + Vec2(half, -half), c + Vec2(half, half), c + Vec2(-half, half)], closed: true)
        let hole = Polyline((0..<72).map { c + Vec2.fromAngle(2 * .pi * Double($0) / 72) * island }, closed: true)
        return [square, hole]
    }

    static func machine() -> MachineProfile {
        var m = MachineProfile.avidPRO6060
        m.outputUnits = .mm
        m.outputArcs = false
        return m
    }

    /// The star carved with the 60° bit from the top, and the ring with the 90° bit to a 2 mm flat cleared by an end mill
    /// (the V-bit takes the corners it can't reach).
    static func madeFlatTip() -> Project {
        let s = DesignShape(id: id(1), name: "Star", kind: .paths([star(Vec2(35, 35), r: 25)]), position: Vec2(0, 0))
        let r = DesignShape(id: id(2), name: "Ring", kind: .paths(ring(Vec2(100, 35), half: 22, island: 8)), position: Vec2(0, 0))
        let ops = [
            CAMOperation(id: id(11), name: "V-carve star", kind: .vcarve(VCarveParams()), shapeIDs: [s.id], tool: sixty),
            CAMOperation(id: id(12), name: "V-carve ring", kind: .vcarve(VCarveParams(flatDepth: 2, clearanceTool: endMill)),
                         shapeIDs: [r.id], tool: ninety),
        ]
        return Project(name: "V-carve surface: flat tips", displayUnits: .mm, stock: Stock(width: 140, height: 70, thickness: 19),
                       machine: machine(), shapes: [s, r], operations: ops)
    }

    /// The star carved inside a 4 mm pocket (start depth 4) with the 60° bit, to a 3 mm flat it clears itself in rings.
    static func madeStartDepth() -> Project {
        let pocket = DesignShape(id: id(3), name: "Pocket", kind: .paths([Polyline([Vec2(5, 5), Vec2(65, 5), Vec2(65, 65), Vec2(5, 65)],
                                                                                   closed: true)]), position: Vec2(0, 0))
        let s = DesignShape(id: id(4), name: "Star", kind: .paths([star(Vec2(35, 35), r: 25)]), position: Vec2(0, 0))
        let ops = [
            CAMOperation(id: id(13), name: "Pocket", kind: .pocket(PocketParams(depth: DepthSettings(cutDepth: 4))), shapeIDs: [pocket.id],
                         tool: endMill),
            CAMOperation(id: id(14), name: "V-carve star in the pocket", kind: .vcarve(VCarveParams(flatDepth: 3, startDepth: 4)),
                         shapeIDs: [s.id], tool: sixty),
        ]
        return Project(name: "V-carve surface: start depth", displayUnits: .mm, stock: Stock(width: 70, height: 70, thickness: 19),
                       machine: machine(), shapes: [pocket, s], operations: ops)
    }

    /// Loads a fixture from `Fixtures/vcarve-surface`; update mode writes a missing one, never replaces one.
    static func saved(_ name: String, make: () -> Project) throws -> Project {
        let url = folder.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    static func flatTip() throws -> Project { try saved("star-flat-tip", make: madeFlatTip) }
    static func startDepth() throws -> Project { try saved("star-start-depth", make: madeStartDepth) }

    /// What the check is given for an operation's V-bit toolpath: its regions and the carve's numbers.
    struct Carve {
        var toolpath: Toolpath
        var regions: [Region]
        var start: Double
        var tip: Double
        var t: Double
        var rCap: Double

        func violations(_ tp: Toolpath? = nil, tolerance: Double = VCarveSurfaceCheck.warningTolerance) -> [VCarveSurfaceCheck.Violation] {
            VCarveSurfaceCheck.violations(tp ?? toolpath, regions: regions, start: start, tip: tip, tanHalfAngle: t, rCap: rCap,
                                          step: 0.02, tolerance: tolerance)
        }
    }

    static func carve(_ p: Project, operation index: Int) throws -> Carve {
        let op = p.operations[index]
        guard case let .vcarve(params) = op.kind else { throw CocoaError(.featureUnsupported) }
        let generated = CAMEngine.generate(p, operationIDs: [op.id])
        let tp = try #require(generated.toolpaths.first { $0.id == op.id })
        let loops = p.shapes(for: op).flatMap { $0.polylines(tolerance: 0.01) }.filter(\.isClosed)
        let tool = op.tool
        let t = tool.halfAngleTangent, tip = tool.tipDiameter / 2
        let cap = min(params.carveFlatDepth ?? .infinity, min(tool.taperHeight, tool.fluteLength) - params.carveStartDepth)
        return Carve(toolpath: tp, regions: Region.build(from: loops, fill: .evenOdd), start: params.carveStartDepth, tip: tip, t: t,
                     rCap: tip + cap * t)
    }

    // MARK: Quiet on real carves

    @Test func theFixturesAreSavedAsMade() throws {
        #expect(try Self.flatTip() == Self.madeFlatTip())
        #expect(try Self.startDepth() == Self.madeStartDepth())
    }

    /// Every V-carve in the fixtures posts with no surface-check issue, and every sample is within the warning tolerance
    /// (past the generator's own error) of the surface: none is more than 0.03 mm below it.
    @Test(arguments: [("star-flat-tip", 0), ("star-flat-tip", 1), ("star-start-depth", 1)])
    func realCarvesAreClean(fixture: String, operation: Int) throws {
        let p = try fixture == "star-flat-tip" ? Self.flatTip() : Self.startDepth()
        let c = try Self.carve(p, operation: operation)
        #expect(!((c.toolpath.errors ?? []) + c.toolpath.warnings).contains { $0.contains("below the carving") },
                "\((c.toolpath.errors ?? []) + c.toolpath.warnings)")
        let worst = c.violations(tolerance: 0).map(\.excess).max() ?? 0
        #expect(worst <= VCarveSurfaceCheck.warningTolerance, "\(fixture) op \(operation): \(worst) mm below the surface")
    }

    /// Every saved project in the fixtures with a V-carve, the catalog's included, posts with no surface-check issue,
    /// error or warning. `vcarve-too-deep-321` trips it on purpose (a flat deeper than the V; `VCarveTooDeepTests`).
    @Test func noSavedProjectTripsTheCheck() throws {
        let files = FileManager.default.enumerator(at: GoldenPostTests.fixtures, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "nativecam" && !$0.path.contains("/vcarve-too-deep-321/") }
        var checked = 0
        for url in files {
            guard let data = try? Data(contentsOf: url), String(decoding: data, as: UTF8.self).contains("\"vcarve\""),
                  let p = try? Project.decode(data) else { continue }
            checked += 1
            let issues = CAMEngine.generate(p).issues.filter { $0.message.contains("below the carving") }
            #expect(issues.isEmpty, "\(url.lastPathComponent): \(issues.map(\.message))")
        }
        #expect(checked >= 20)
    }

    @Test func goldens() throws {
        try GoldenPostTests.check(GoldenPostTests.post(try Self.flatTip()), golden: "vcarve-surface-star-flat-tip")
        try GoldenPostTests.check(GoldenPostTests.post(try Self.startDepth()), golden: "vcarve-surface-star-start-depth")
        for p in [try Self.flatTip(), try Self.startDepth()] {
            #expect(!CAMEngine.generate(p).issues.contains { $0.severity == .error }, "\(p.name)")
        }
    }

    // MARK: Planted gouges

    /// A toolpath of straight feeds through `points`, with the carve's tool.
    static func toolpath(_ points: [Vec3], tool: Tool, name: String = "Planted") -> Toolpath {
        Toolpath(id: UUID(), name: name, tool: tool, spindleRPM: 18000, start: Vec3(points[0].xy, 5),
                 motions: points.map { Motion(kind: .feed, end: $0, feed: 1000) }, warnings: [])
    }

    /// #279 as it was: the straight rise from an inscribed circle 2 mm in, on a 20 mm square's corner bisector, to the
    /// corner, with a 90° bit and a 0.8 mm tip. At (s, s) the tip is 0.8·s deep where the flat may go s − 0.4, so where
    /// the centre is a tip radius from both edges, (0.4, 0.4), it's 0.32 mm below the walls: an error. The exact rise
    /// (the knee there, at the top, then the corner) is clean.
    @Test func theOldStraightRiseIsCaught() throws {
        let square = Region(outer: Polyline([Vec2(0, 0), Vec2(20, 0), Vec2(20, 20), Vec2(0, 20)], closed: true))
        let tool = Self.ninety, tip = 0.4, t = 1.0
        func check(_ pts: [Vec3]) -> [VCarveSurfaceCheck.Violation] {
            VCarveSurfaceCheck.violations(Self.toolpath(pts, tool: tool), regions: [square], start: 0, tip: tip, tanHalfAngle: t,
                                          rCap: .infinity, step: 0.02)
        }
        let inscribed = Vec3(2, 2, -1.6)
        let chord = check([inscribed, Vec3(0, 0, 0)])
        let worst = try #require(chord.max { $0.excess < $1.excess })
        #expect(abs(worst.excess - 0.32) < 0.01, "\(worst)")
        #expect(worst.point.xy.distance(to: Vec2(0.4, 0.4)) < 0.05, "\(worst.point)")
        let issue = try #require(VCarveSurfaceCheck.issue(chord, units: .mm, spacing: 0.25))
        #expect(issue.severity == .error)
        #expect(issue.message.hasPrefix("The V-bit goes 0.3"), "\(issue.message)")
        #expect(issue.message.contains("so it would cut past the outline") && issue.message.contains("NativeCAM bug"), "\(issue.message)")
        #expect(!issue.message.contains("other place"), "\(issue.message)")
        // The exact rise: down the bisector to the knee (centre 0.4 mm from both edges, at the top), then to the corner.
        #expect(check([inscribed, Vec3(0.4, 0.4, 0), Vec3(0, 0, 0)]).isEmpty)
    }

    /// The engine's toolpath for the fixture's star with one move planted deeper: 0.05 mm is caught at that move as a
    /// warning, 0.15 mm as an error. Unplanted it's clean.
    @Test(arguments: [(0.05, Severity.warning), (0.15, Severity.error)])
    func aPlungeIntoARealCarveIsCaught(depth: Double, severity: Severity) throws {
        let c = try Self.carve(try Self.flatTip(), operation: 0)
        #expect(c.violations().isEmpty)
        var planted = c.toolpath
        // A feed in the middle of the star's carve, well below the top.
        let candidates = planted.motions.indices.filter { planted.motions[$0].kind == .feed && planted.motions[$0].end.z < -2 }
        let i = try #require(candidates.dropFirst(candidates.count / 2).first)
        planted.motions[i].end.z -= depth
        let found = c.violations(planted)
        let worst = try #require(found.max { $0.excess < $1.excess })
        #expect(worst.excess > depth - 0.01 && worst.excess < depth + 0.03, "\(worst)")
        #expect(worst.point.xy.distance(to: planted.motions[i].end.xy) < 1e-6)
        let issue = try #require(VCarveSurfaceCheck.issue(found, units: .mm, spacing: 0.25))
        #expect(issue.severity == severity, "\(issue.message)")
    }

    /// A coarse sample spacing really does cut past the walls between samples, and the issue says so (and doesn't
    /// call it a bug): the fixture's star at 2 mm.
    @Test func aCoarseSpacingIsBlamedOnTheSpacing() throws {
        var p = try Self.flatTip()
        guard case var .vcarve(params) = p.operations[0].kind else { throw CocoaError(.featureUnsupported) }
        params.sampleSpacing = 2
        p.operations[0].kind = .vcarve(params)
        let issues = CAMEngine.generate(p, operationIDs: [p.operations[0].id]).issues.filter { $0.message.contains("below the carving") }
        let issue = try #require(issues.first)
        #expect(issue.message.contains("sample spacing (2.000 mm) is coarse"), "\(issue.message)")
        #expect(!issue.message.contains("NativeCAM bug"))
    }

    /// Outside the outline, in the ring's round island, and below the start depth outside the star in its pocket: each
    /// gouge is caught. The bit is allowed down to the start depth anywhere (the earlier pocket), and no further.
    @Test func gougesPastTheOutlineAreCaught() throws {
        let ring = try Self.carve(try Self.flatTip(), operation: 1)
        let tool = Self.ninety
        // 0.5 mm outside the square's left edge, 0.3 mm deep.
        #expect(!ring.violations(Self.toolpath([Vec3(77.5, 35, -0.3), Vec3(77.5, 36, -0.3)], tool: tool)).isEmpty)
        // In the island (radius 8 round 100, 35), 1 mm in from its edge, 0.3 mm deep.
        #expect(!ring.violations(Self.toolpath([Vec3(100, 35 + 7, -0.3), Vec3(100.5, 35 + 7, -0.3)], tool: tool)).isEmpty)
        // 3 mm in from the square's left edge, at the 2 mm flat: clean (the 0.4 mm tip may be (3 − 0.4)/1 deep, capped at 2).
        #expect(ring.violations(Self.toolpath([Vec3(81, 35, -2), Vec3(81, 35.5, -2)], tool: tool)).isEmpty)

        let star = try Self.carve(try Self.startDepth(), operation: 1)
        // Outside the star, in the pocket: at the pocket's floor (the start depth, 4 mm) it's fine; 0.3 mm below it isn't.
        #expect(star.violations(Self.toolpath([Vec3(10, 10, -4), Vec3(11, 10, -4)], tool: Self.sixty)).isEmpty)
        #expect(!star.violations(Self.toolpath([Vec3(10, 10, -4.3), Vec3(11, 10, -4.3)], tool: Self.sixty)).isEmpty)
        // Deeper than the flat (4 + 3 mm) in the middle of the star: caught.
        #expect(!star.violations(Self.toolpath([Vec3(35, 35, -7.3), Vec3(35.5, 35, -7.3)], tool: Self.sixty)).isEmpty)
    }

    /// Rapids and dwells aren't cuts, and a toolpath above the start plane is never checked against the outline.
    @Test func rapidsAndTheStartPlaneAreIgnored() throws {
        let square = Region(outer: Polyline([Vec2(0, 0), Vec2(20, 0), Vec2(20, 20), Vec2(0, 20)], closed: true))
        var tp = Self.toolpath([Vec3(-5, -5, 0), Vec3(25, -5, 0)], tool: Self.ninety)
        tp.motions.append(Motion(kind: .rapid, end: Vec3(-5, 10, -3), feed: 0))
        #expect(VCarveSurfaceCheck.violations(tp, regions: [square], start: 0, tip: 0.4, tanHalfAngle: 1, rCap: .infinity,
                                              step: 0.05).isEmpty)
    }
}
