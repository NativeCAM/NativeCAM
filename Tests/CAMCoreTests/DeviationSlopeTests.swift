import Foundation
import Testing
@testable import CAMCore

/// The deviation map's sloped 2.5D targets (#256): a V-carve's surface (inlay pockets and plugs too), a prism's, a
/// chamfer's, an edge profile's and a flute's, worked out from the drawn vectors and the bit, judged for gouges only. Fixtures in `Fixtures/deviation/` (see its
/// README).
struct DeviationSlopeTests {
    static func load(_ name: String) throws -> Project {
        try Project.decode(Data(contentsOf: DeviationTests.dir.appendingPathComponent(name)))
    }

    static func index(of c: DeviationTests.Compared, at pt: Vec2) -> Int {
        let col = Int(((pt.x - c.target.origin.x) / c.target.cellSize).rounded())
        let row = Int(((pt.y - c.target.origin.y) / c.target.cellSize).rounded())
        return c.target.index(col, row)
    }

    /// The worst (most negative) map value over cells where `include` holds; 0 when there's none.
    static func worst(_ c: DeviationTests.Compared, where include: (Int) -> Bool) -> Float {
        var w: Float = 0
        for i in c.map.values.indices where include(i) && !c.map.values[i].isNaN { w = min(w, c.map.values[i]) }
        return w
    }

    // MARK: Distances

    /// A mitred corner is measured as a mitred offset's level sets are: past a square's corner, the larger of the two
    /// perpendicular distances, not the distance to the corner; on the inner side of a corner, the nearer edge.
    @Test func mitredCornersAreMeasuredAsTheirOffsets() {
        let square = Polyline([Vec2(0, 0), Vec2(10, 0), Vec2(10, 10), Vec2(0, 10)], closed: true)
        var mitred = DeviationTarget.LoopDistance(loops: [square], reach: 20, mitre: true)
        var plain = DeviationTarget.LoopDistance(loops: [square], reach: 20, mitre: false)
        let past = Vec2(13, 14)
        #expect(abs(mitred.distance(past)! - 4) < 1e-9)
        #expect(abs(plain.distance(past)! - 5) < 1e-9)
        let inside = Vec2(8, 9)
        #expect(abs(mitred.distance(inside)! - 1) < 1e-9)
        #expect(abs(plain.distance(inside)! - 1) < 1e-9)
        #expect(mitred.distance(Vec2(50, 50)) == nil)
        // A spike sharper than the mitre limit isn't mitred: it's listed to be left out.
        let spike = Polyline([Vec2(0, 0), Vec2(100, 4), Vec2(0, 8)], closed: true)
        let d = DeviationTarget.LoopDistance(loops: [spike], reach: 5, mitre: true)
        #expect(d.unmitred.contains { $0.distance(to: Vec2(100, 4)) < 1e-9 })
    }

    // MARK: V-carves

    /// The demo sign's V-carved title: compared, clean, and its walls at the design depth (the distance in from the
    /// outline over tan(half angle)) and slope.
    @Test func theSignsTitleIsJudgedAgainstItsCarve() throws {
        let p = try DeviationDesignTests.sign()
        let c = try DeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty)
        let k = try DeviationDesignTests.op(p, "V-carve title")
        let op = p.operations[k]
        guard case let .vcarve(vp) = op.kind else { Issue.record("not a V-carve"); return }
        let t = op.tool.halfAngleTangent
        let outline = p.shapes(for: op).flatMap { $0.polylines(tolerance: 0.01) }.filter(\.isClosed)
        let inside = Model3DGenerator.regionMask(Region.build(from: outline, fill: .evenOdd),
                                                 SurfaceGrid(origin: c.target.origin, cellSize: c.target.cellSize,
                                                             columns: c.target.columns, rows: c.target.rows))
        var walls = 0, wrong = 0, title = 0
        let cap = vp.carveStartDepth + min(vp.carveFlatDepth ?? .infinity, min(op.tool.taperHeight, op.tool.fluteLength))
        for i in c.target.kind.indices where inside[i] {
            title += 1
            guard c.target.kind[i] == .part else { continue }
            let pt = c.target.center(i % c.target.columns, i / c.target.columns)
            let d = outline.map { $0.closestPoint(to: pt).distance }.min()!
            let want = min(vp.carveStartDepth + d / t, cap)
            if want < cap - 0.01 && want > 0.01 {
                walls += 1
                if abs(Double(-c.target.z[i]) - want) > 1e-3 || abs(Double(c.target.cosine[i]) - t / (1 + t * t).squareRoot()) > 1e-4 {
                    wrong += 1
                }
            }
        }
        #expect(title > 1000 && walls > title / 2)
        #expect(wrong == 0)
        // Clean with room to spare: no wall cell reads below half the tolerance.
        #expect(Self.worst(c) { inside[$0] } > -Float(c.map.tolerance) / 2)
        #expect(c.target.slopeFloor > 0 && abs(c.target.slopeFloor - DeviationTarget.slopeError(t)) < 1e-12)
    }

    /// A plunge 0.5 mm below a wall of the title: one gouge, there, named for the V-carve.
    @Test func aVCarveCutTooDeepIsCaught() throws {
        let p = try DeviationDesignTests.sign()
        let clean = try DeviationTests.compare(p)
        let k = try DeviationDesignTests.op(p, "V-carve title")
        let index = try #require(clean.toolpaths.firstIndex { $0.id == p.operations[k].id })
        let t = p.operations[k].tool.halfAngleTangent
        // A point 1 mm in from the title's outline, on its wall.
        let loop = try #require(p.shapes(for: p.operations[k]).flatMap { $0.polylines(tolerance: 0.01) }.first { $0.isClosed })
        var found: Vec2?
        search: for j in 0..<loop.count {
            let a = loop.points[j], b = loop.points[(j + 1) % loop.count]
            guard a.distance(to: b) > 3 else { continue }
            let m = Vec2((a.x + b.x) / 2, (a.y + b.y) / 2), u = (b - a).normalized
            for n in [Vec2(-u.y, u.x), Vec2(u.y, -u.x)] {
                let q = Vec2(m.x + n.x, m.y + n.y)
                let i = Self.index(of: clean, at: q)
                if clean.target.kind[i] == .part, abs(Double(-clean.target.z[i]) - 1 / t) < 0.15 { found = q; break search }
            }
        }
        let at = try #require(found)
        let z = Double(clean.target.z[Self.index(of: clean, at: at)]) - 0.5
        let (toolpaths, move) = DeviationTests.planted(clean.toolpaths, index: index, at: at, z: z)
        let c = try DeviationTests.compare(p, toolpaths: toolpaths)
        #expect(c.summary.gouges.count == 1)
        let g = try #require(c.report.gouges.first)
        // The plunge's cone has the wall's slope, so the gouge is as deep from the plunge out to the outline (1 mm) and a
        // little past it: the worst cell can be anywhere along that.
        #expect(Vec2(g.x, g.y).distance(to: at) < 1 + 0.5 * t + 2 * c.grid.cellSize)
        #expect(g.deviation < -0.2)
        #expect(g.toolpath == "V-carve title" && g.move == move)
    }

    /// An inlay's pocket and its plug (carved round the mirrored design, from the plug's own start depth), each clean.
    @Test func anInlaysPocketAndPlugCompareClean() throws {
        let pair = try Self.load("inlay-2d.nativecam")
        for role in ["pocket", "plug"] {
            var p = pair
            for i in p.operations.indices { p.operations[i].enabled = p.operations[i].name.lowercased().contains(role) }
            #expect(DeviationTarget.refusal(for: p) == nil)
            let c = try DeviationTests.compare(p)
            #expect(c.target.designCells > 10_000, "\(role)")
            #expect(c.summary.gouges.isEmpty, "\(role): \(c.summary.gouges.first.map { "\($0.value) at \($0.point)" } ?? "")")
        }
    }

    // MARK: Prisms

    /// A diamond and a five-pointed star, prism carved: clean, the star's inside corners compared as valleys rising along
    /// their bisectors (not as rounded corners, which would read as a gouge all along each valley).
    @Test func prismsCompareCleanValleysIncluded() throws {
        let p = try Self.load("prism-2d.nativecam")
        let c = try DeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(c.summary.gouges.first.map { "\($0.value) at \($0.point)" } ?? "")")
        let star = p.operations[try DeviationDesignTests.op(p, "Star")]
        let loop = try #require(p.shapes(for: star).flatMap { $0.polylines(tolerance: 0.01) }.first)
        let centre = loop.bounds.center
        // The inside corners are the points nearest the centre; a little in from each along its bisector is compared.
        let inner = loop.points.sorted { $0.distance(to: centre) < $1.distance(to: centre) }.prefix(5)
        for v in inner {
            let u = (centre - v).normalized
            let i = Self.index(of: c, at: Vec2(v.x + 1.5 * u.x, v.y + 1.5 * u.y))
            #expect(c.target.kind[i] == .part)
        }
    }

    /// A plunge 0.5 mm below the star's slope: caught, named for the star.
    @Test func aPrismCutTooDeepIsCaught() throws {
        let p = try Self.load("prism-2d.nativecam")
        let clean = try DeviationTests.compare(p)
        let k = try DeviationDesignTests.op(p, "Star")
        let index = try #require(clean.toolpaths.firstIndex { $0.id == p.operations[k].id })
        let loop = try #require(p.shapes(for: p.operations[k]).flatMap { $0.polylines(tolerance: 0.01) }.first)
        let tipPoint = loop.points.max { $0.distance(to: loop.bounds.center) < $1.distance(to: loop.bounds.center) }!
        let u = (loop.bounds.center - tipPoint).normalized
        let at = Vec2(tipPoint.x + 6 * u.x, tipPoint.y + 6 * u.y)
        let z = Double(clean.target.z[Self.index(of: clean, at: at)]) - 0.5
        let (toolpaths, move) = DeviationTests.planted(clean.toolpaths, index: index, at: at, z: z)
        let c = try DeviationTests.compare(p, toolpaths: toolpaths)
        #expect(c.summary.gouges.count == 1)
        let g = try #require(c.report.gouges.first)
        #expect(Vec2(g.x, g.y).distance(to: at) < 2 * c.grid.cellSize)
        #expect(g.toolpath == "Star" && g.move == move)
    }

    /// The prism fixture you could cut (#266): posts with no warning, and compares clean.
    @Test func theCuttablePrismsCompareClean() throws {
        let p = try Self.load("prism-cut-2d.nativecam")
        let job = CAMEngine.generate(p)
        #expect(job.issues.allSatisfy { $0.severity != .warning && $0.severity != .error }, "\(job.issues)")
        let c = try DeviationTests.compare(p)
        #expect(c.target.designCells > 10_000)
        #expect(c.summary.gouges.isEmpty)
    }

    // MARK: Chamfers and edge profiles

    /// A V-bit's cone swept along a line, its tip 3 mm down: the depth falls off at the half angle from the tip's flat,
    /// and past the cone's reach there's nothing.
    @Test func aSweptConeFallsOffAtItsHalfAngle() {
        let t = tan(30.0 * .pi / 180), rt = 0.5
        let line = Polyline([Vec2(0, 0), Vec2(100, 0), Vec2(100, 1), Vec2(0, 1)], closed: true)
        var sweep = DeviationTarget.Sweep(axis: [line], tipDepth: 3, play: 0) { h in min(6, rt + h * t) }
        #expect(sweep.depth(Vec2(50, -0.3))!.depth == 3)
        let (d, cos) = sweep.depth(Vec2(50, -(rt + 1)))!
        #expect(abs(d - (3 - 1 / t)) < DeviationTarget.Sweep.step + 1e-9 && d >= 3 - 1 / t - 1e-9)
        #expect(abs(cos - t / (1 + t * t).squareRoot()) < 1e-3)
        #expect(sweep.depth(Vec2(50, -(rt + 3 * t + 0.01)))!.depth == 0)
        #expect(sweep.depth(Vec2(50, -20)) == nil)
    }

    /// Chamfers: the catalog's overcut hexagon and cove (round-nose) chamfer, and four squares bevelled on their top and
    /// bottom edges, outside, inside and both sides, with sharp corners and without. All clean; past a sharp top-edge
    /// corner the mitred hip is the target, past a rounded one the cone round the corner.
    @Test func chamfersCompareCleanCornersIncluded() throws {
        let p = try Self.load("chamfer-2d.nativecam")
        let c = try DeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(c.summary.gouges.first.map { "\($0.value) at \($0.point)" } ?? "")")
        for name in ["Square top sharp", "Square top round"] {
            let op = p.operations[try DeviationDesignTests.op(p, name)]
            let corner = try #require(p.shapes(for: op).first).polylines(tolerance: 0.01)[0].bounds.max
            // 1 mm past the corner in X and 0.6 mm in Y: a mitre measures 1 mm from the bevel's edge, a round 1.17 mm.
            let q = Vec2(corner.x + 1, corner.y + 0.6)
            let t = op.tool.halfAngleTangent
            let want = name.hasSuffix("sharp") ? 1.0 / t : (1.0 + 0.36).squareRoot() / t
            let i = Self.index(of: c, at: q)
            #expect(c.target.kind[i] == .part)
            // The cell's centre is within half a cell of q.
            #expect(abs(Double(-c.target.z[i]) - want) < c.grid.cellSize / t, "\(name)")
        }
    }

    /// A plunge 0.5 mm below a square's top-edge bevel: caught, named for its chamfer.
    @Test func aChamferCutTooDeepIsCaught() throws {
        let p = try Self.load("chamfer-2d.nativecam")
        let clean = try DeviationTests.compare(p)
        let k = try DeviationDesignTests.op(p, "Square top sharp")
        let index = try #require(clean.toolpaths.firstIndex { $0.id == p.operations[k].id })
        let square = try #require(p.shapes(for: p.operations[k]).first).polylines(tolerance: 0.01)[0].bounds
        let at = Vec2(square.center.x, square.max.y + 1) // 1 mm out on the bevel, half its width
        let z = Double(clean.target.z[Self.index(of: clean, at: at)]) - 0.5
        let (toolpaths, move) = DeviationTests.planted(clean.toolpaths, index: index, at: at, z: z)
        let c = try DeviationTests.compare(p, toolpaths: toolpaths)
        #expect(c.summary.gouges.count == 1)
        let g = try #require(c.report.gouges.first)
        #expect(g.toolpath == "Square top sharp" && g.move == move)
        #expect(g.deviation < -0.2)
    }

    /// Edge profiles: an ogee round the outside and a cove round the opening (the catalog's roundover project with an
    /// ogee bit), the catalog's roundover itself, and a roundover round an inside corner sharper than its pilot can
    /// follow: all clean. The waste beside them, where the passes' leads and the cut-out cross, isn't theirs to judge.
    @Test func edgeProfilesCompareClean() throws {
        let fixtures = GoldenPostTests.fixtures
        for (name, p) in [("edge-profile-2d", try Self.load("edge-profile-2d.nativecam")),
                          ("edge-profile-v18", try Project.decode(Data(contentsOf: fixtures.appendingPathComponent("projects/edge-profile-v18.nativecam")))),
                          ("inside-corner-sharper", try Project.decode(Data(contentsOf: fixtures.appendingPathComponent("edge-profile/inside-corner-sharper.nativecam"))))] {
            let c = try DeviationTests.compare(p)
            #expect(c.target.designCells > 10_000, "\(name)")
            #expect(c.summary.gouges.isEmpty, "\(name): \(c.summary.gouges.first.map { "\($0.value) at \($0.point)" } ?? "")")
        }
    }

    /// A plunge 0.5 mm below the ogee, on the part: caught, named for the edge profile.
    @Test func anEdgeProfileCutTooDeepIsCaught() throws {
        let p = try Self.load("edge-profile-2d.nativecam")
        let clean = try DeviationTests.compare(p)
        let k = try DeviationDesignTests.op(p, "Ogee, stepped")
        let index = try #require(clean.toolpaths.firstIndex { $0.id == p.operations[k].id })
        let board = try #require(p.shapes(for: p.operations[k]).first).polylines(tolerance: 0.01)[0].bounds
        // On the part, 2 mm in from the bottom edge: on the ogee's curve.
        var at = Vec2(board.center.x, board.min.y + 2)
        if !(clean.target.z[Self.index(of: clean, at: at)] < -0.6) { at = Vec2(board.center.x, board.min.y + 1) }
        let z = Double(clean.target.z[Self.index(of: clean, at: at)]) - 0.5
        let (toolpaths, move) = DeviationTests.planted(clean.toolpaths, index: index, at: at, z: z)
        let c = try DeviationTests.compare(p, toolpaths: toolpaths)
        let g = try #require(c.report.gouges.first)
        #expect(g.toolpath == "Ogee, stepped" && g.move == move)
        // The bit is 20 mm across: its plunge gouges a patch as wide, and the worst cell can be anywhere under it.
        #expect(Vec2(g.x, g.y).distance(to: at) < p.operations[k].tool.radius + 2 * c.grid.cellSize)
        #expect(g.deviation < -0.2)
    }

    // MARK: Flutes

    /// The swept flute on a ramp, found exactly: never shallower than the most a fine sampling of the piece finds, and
    /// no deeper than it by more than the sampling's own error.
    @Test func aFlutesSweepIsExactOnARamp() {
        let r = 3.0
        let ball = { (h: Double) in h >= r ? r : (max(0, r * r - (r - h) * (r - h))).squareRoot() }
        let piece = DeviationTarget.FluteSweep.Piece(a: Vec2(0, 0), b: Vec2(20, 0), za: 0, zb: 4)
        var sweep = DeviationTarget.FluteSweep(pieces: [piece], play: 0, radius: ball)
        for p in [Vec2(10, 1), Vec2(10, 2.5), Vec2(19, 0.5), Vec2(21.5, 1)] {
            var sampled = -Double.infinity
            for k in 0...20_000 {
                let t = Double(k) / 20_000, c = Vec2(20 * t, 0), rho = c.distance(to: p)
                guard rho <= r else { continue }
                sampled = max(sampled, 4 * t - (r - (r * r - rho * rho).squareRoot()))
            }
            let d = sweep.depth(p)!.depth
            #expect(d >= sampled - 1e-4 && d <= sampled + 0.003, "\(p): \(d) vs \(sampled)")
        }
        #expect(sweep.depth(Vec2(10, 3.5)) == nil)
    }

    /// Flutes on a flat job: the catalog's ball-nose flutes (a ramp at the start, from a start depth) and V-bit flutes
    /// with smooth ramps both ends. Clean, and each flute's middle at its full depth.
    @Test func flatFlutesCompareClean() throws {
        let p = try Self.load("flute-2d.nativecam")
        let c = try DeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(c.summary.gouges.first.map { "\($0.value) at \($0.point)" } ?? "")")
        let op = p.operations[try DeviationDesignTests.op(p, "V flutes, smooth")]
        guard case let .fluting(fp) = op.kind else { Issue.record("not flutes"); return }
        let line = try #require(p.shapes(for: op).first).polylines(tolerance: 0.01)[0]
        let mid = line.points[0].lerp(to: line.points[line.count - 1], 0.5)
        let i = Self.index(of: c, at: mid)
        #expect(c.target.kind[i] == .part)
        // The cell's centre is up to half a cell off the line, that much up the V's wall, less the bit's play (the
        // 0.01 mm flattening and 0.01 mm arc fitting it's allowed to reach past the design).
        let off = line.closestPoint(to: c.target.center(i % c.target.columns, i / c.target.columns)).distance
        let play = 0.01 + p.machine.arcFitTolerance
        #expect(abs(Double(-c.target.z[i]) - (fp.startDepth + fp.depth - max(0, off - play) / op.tool.halfAngleTangent)) < 0.005)
    }

    /// A plunge 0.5 mm below a V flute's middle: caught, named for the flutes.
    @Test func aFluteCutTooDeepIsCaught() throws {
        let p = try Self.load("flute-2d.nativecam")
        let clean = try DeviationTests.compare(p)
        let k = try DeviationDesignTests.op(p, "V flutes, smooth")
        let index = try #require(clean.toolpaths.firstIndex { $0.id == p.operations[k].id })
        let line = try #require(p.shapes(for: p.operations[k]).first).polylines(tolerance: 0.01)[0]
        let at = line.points[0].lerp(to: line.points[line.count - 1], 0.5)
        let z = Double(clean.target.z[Self.index(of: clean, at: at)]) - 0.5
        let (toolpaths, move) = DeviationTests.planted(clean.toolpaths, index: index, at: at, z: z)
        let c = try DeviationTests.compare(p, toolpaths: toolpaths)
        #expect(c.summary.gouges.count == 1)
        let g = try #require(c.report.gouges.first)
        #expect(g.toolpath == "V flutes, smooth" && g.move == move)
        // The plunge's cone has the flute's own slope, so the gouge is as deep right across the groove: the worst cell
        // can be anywhere across it.
        guard case let .fluting(fp) = p.operations[k].kind else { return }
        let t = p.operations[k].tool.halfAngleTangent
        #expect(Vec2(g.x, g.y).distance(to: at) < (fp.depth + 0.5) * t + 2 * c.grid.cellSize)
    }

    /// A flute that follows the relief after its finish: the groove replaces the model's target under it (#256), so
    /// it reads as no gouge, and the target along the flute's middle is below the model's surface by about its depth.
    @Test func aFluteOnTheModelReplacesTheModelUnderIt() throws {
        let p = try Self.load("flute-model-2d.nativecam")
        let c = try DeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(c.summary.gouges.first.map { "\($0.value) at \($0.point)" } ?? "")")
        let op = p.operations[try DeviationDesignTests.op(p, "Flute on the relief")]
        guard case let .fluting(fp) = op.kind else { Issue.record("not flutes"); return }
        let line = try #require(p.shapes(for: op).first).polylines(tolerance: 0.01)[0]
        let mid = line.points[0].lerp(to: line.points[line.count - 1], 0.5)
        let i = Self.index(of: c, at: mid)
        #expect(c.target.kind[i] == .model)
        let models = p.shapes.filter { $0.modelSpec != nil }
        let raster = ModelRaster.surface(of: models, over: Rect2(min: c.target.center(i % c.target.columns, i / c.target.columns),
                                                                   max: c.target.center(i % c.target.columns, i / c.target.columns)),
                                         cellSize: c.grid.cellSize)
        let below = Double(raster.heights[0]) - Double(c.target.z[i])
        #expect(below > fp.depth * 0.5, "\(below)")
        // Without the flute's groove the same simulation would gouge the model there.
        var plain = p
        plain.operations[try DeviationDesignTests.op(p, "Flute on the relief")].kind = .fluting({ var q = fp; q.surfaceModelID = nil; q.startDepth = 0; return q }())
        let target = try DeviationTarget.build(project: plain, job: CAMEngine.generate(plain), grid: c.grid)
        #expect(target.z[i] > c.target.z[i] + Float(fp.depth * 0.5))
    }

    /// Flutes that follow a model no 3D toolpath cuts, running off its start, end and edge (the catalog's fixtures):
    /// the grooves are compared as a 2.5D design, gouges only, and clean.
    @Test func flutesOnAnUncutModelCompareClean() throws {
        for name in ["runs-off-start", "runs-off-end", "runs-off-edge"] {
            let p = try Project.decode(Data(contentsOf: GoldenPostTests.fixtures.appendingPathComponent("flutes-on-model/\(name).nativecam")))
            let c = try DeviationTests.compare(p)
            #expect(c.target.designCells > 1000, "\(name)")
            #expect(c.summary.gouges.isEmpty, "\(name)")
        }
    }

    // MARK: The command line

    /// The posted sign with a dip 0.02" below the title's floor written into the file: `--fail-on-gouge` exits 1 and
    /// names the dip's line.
    @Test(.enabled(if: DeviationTests.cliBuilt)) func aDipInThePostedTitleIsNamedByLine() throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("deviation-slope-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let post = try CLIImportTests.run(["post", "deviation/sign-2d.nativecam", "-o", "<out>/sign.tap"], out: out)
        #expect(post.status == 0, "\(post.text)")
        var lines = try String(contentsOf: out.appendingPathComponent("sign.tap"), encoding: .utf8).components(separatedBy: "\n")
        let start = try #require(lines.firstIndex { $0.hasPrefix("(Toolpath: V-carve title") })
        // A feed move along the carve's floor (a line with no Z word), at the depth the last Z word set.
        func depth(_ line: String) -> Double? {
            guard let r = line.range(of: "Z-") else { return nil }
            return Double(line[r.upperBound...].prefix { "0123456789.".contains($0) })
        }
        let k = try #require(lines.indices.first { $0 > start && lines[$0].hasPrefix("G01 X") && !lines[$0].contains("Z") })
        let z = try #require((start..<k).reversed().lazy.compactMap { depth(lines[$0]) }.first)
        lines.insert(contentsOf: [String(format: "G01 Z-%.4f", z + 0.02), String(format: "G01 Z-%.4f", z)], at: k + 1)
        try lines.joined(separator: "\n").write(to: out.appendingPathComponent("dip.tap"), atomically: true, encoding: .utf8)
        let t = try CLIImportTests.run(["sim", "<out>/dip.tap", "--project", "deviation/sign-2d.nativecam", "--fail-on-gouge"], out: out)
        #expect(t.status == 1, "\(t.text)")
        #expect(t.text.contains("(line \(k + 2))"), "\(t.text)")
        #expect(t.text.contains("[error] 1 gouge(s) beyond the tolerance"), "\(t.text)")
        let prism = try CLIImportTests.run(["sim", "deviation/prism-2d.nativecam", "--fail-on-gouge"], out: out)
        #expect(prism.status == 0, "\(prism.text)")
        // The prisms you could cut (#266) post with no warning; the posted file compares clean.
        let cut = try CLIImportTests.run(["post", "deviation/prism-cut-2d.nativecam", "-o", "<out>/prism.tap"], out: out)
        #expect(cut.status == 0 && !cut.text.contains("[warning]") && !cut.text.contains("[error]"), "\(cut.text)")
        let posted = try CLIImportTests.run(["sim", "<out>/prism.tap", "--project", "deviation/prism-cut-2d.nativecam", "--fail-on-gouge"], out: out)
        #expect(posted.status == 0, "\(posted.text)")
        for f in ["chamfer-2d", "edge-profile-2d", "flute-2d"] {
            let r = try CLIImportTests.run(["sim", "deviation/\(f).nativecam", "--fail-on-gouge"], out: out)
            #expect(r.status == 0, "\(r.text)")
        }
    }
}
