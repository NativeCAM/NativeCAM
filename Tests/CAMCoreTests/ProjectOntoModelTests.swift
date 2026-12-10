import Foundation
import Testing
@testable import CAMCore

/// The CAM test catalog for cuts on the line that follow a 3D model's surface (#170, PR 1): lettering engraved onto a
/// domed plaque (`Fixtures/project-onto-model/dome.stl`, written for these tests) after its 3D finish, on a flat job in
/// inches, posted for Avid's Mach4 default, Grbl (mm) and ShopBot's OpenSBP; a name engraved round the turned leg of the
/// flutes catalog on a wrapped rotary job (mm), for Mach4 and LinuxCNC; a saved format-39 project; and saved projects
/// for the edge cases (`Fixtures/project-onto-model`), each test asserting what NativeCAM does with it.
struct ProjectOntoModelTests {
    static let dir = GoldenPostTests.fixtures.appendingPathComponent("project-onto-model")

    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "170D0000-0000-4000-8000-%012d", n))! }

    static let vBit60 = ToolLibrary.starter.tool(number: 5)! // 60° V-bit 1/2"
    static let ball = ToolLibrary.starter.tool(number: 7)! // 1/4" ball nose
    static let endMill = ToolLibrary.starter.tool(number: 1)! // 1/4" end mill

    // MARK: The dome

    /// The domed plaque: 100 mm (X) by 75 mm (Y), 4 mm thick at its edges, its top rising 8 mm to a crown 12 mm above its
    /// bottom, z = 4 + 8·(1 − u²)(1 − v²): sloping up to about 18° along it and 23° across it. mm, in the STL's own frame
    /// (its lower-left corner at the origin).
    static let domeLength = 100.0, domeWidth = 75.0, domeHeight = 12.0
    static func domeTop(_ x: Double, _ y: Double) -> Double {
        let u = (x - domeLength / 2) / (domeLength / 2), v = (y - domeWidth / 2) / (domeWidth / 2)
        return 4 + 8 * (1 - u * u) * (1 - v * v)
    }

    /// The dome as a binary STL, as `dome.stl` was written: a 50 × 36 grid over the top, walls round it and a bottom.
    static func domeSTL() -> Data {
        let nx = 50, ny = 36
        func top(_ i: Int, _ j: Int) -> SIMD3<Float> {
            let x = domeLength * Double(i) / Double(nx), y = domeWidth * Double(j) / Double(ny)
            return SIMD3(Float(x), Float(y), Float(domeTop(x, y)))
        }
        func base(_ p: SIMD3<Float>) -> SIMD3<Float> { SIMD3(p.x, p.y, 0) }
        var tris: [MeshImportTests.Tri] = []
        for i in 0..<nx {
            for j in 0..<ny {
                let a = top(i, j), b = top(i + 1, j), c = top(i + 1, j + 1), d = top(i, j + 1)
                tris += [(a, b, c), (a, c, d)]
            }
        }
        func wall(_ p: SIMD3<Float>, _ q: SIMD3<Float>) { tris += [(p, base(p), base(q)), (p, base(q), q)] }
        for i in 0..<nx {
            wall(top(i + 1, 0), top(i, 0))
            wall(top(i, ny), top(i + 1, ny))
        }
        for j in 0..<ny {
            wall(top(0, j), top(0, j + 1))
            wall(top(nx, j + 1), top(nx, j))
        }
        let o = SIMD3<Float>(0, 0, 0), x = SIMD3<Float>(Float(domeLength), 0, 0)
        let xy = SIMD3<Float>(Float(domeLength), Float(domeWidth), 0), y = SIMD3<Float>(0, Float(domeWidth), 0)
        tris += [(o, xy, x), (o, y, xy)]
        return MeshImportTests.binarySTL(tris, header: "NativeCAM test dome, 100 x 75 mm, 12 mm high, Z up")
    }

    /// The dome read from `dome.stl` (written from `domeSTL()` in update mode when it's missing, never replaced).
    static let domeMesh: MeshModel = {
        let url = dir.appendingPathComponent("dome.stl")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? domeSTL().write(to: url)
        }
        // swiftlint:disable:next force_try
        var mesh = try! STLImporter.importSTL(data: Data(contentsOf: url), name: "Dome").mesh
        mesh.id = id(1)
        return mesh
    }()

    static let domeCentre = Vec2(3.inch, 2.5.inch)
    static let domeStock = Stock(width: 6.inch, height: 5.inch, thickness: 0.75.inch, materialName: "MDF",
                                 clearanceHeight: 0.5.inch, plungeHeight: 0.2.inch)

    static func dome(id shapeID: UUID = id(2)) -> DesignShape {
        DesignShape(id: shapeID, name: "Dome", kind: .model(ModelSpec(mesh: domeMesh, depth: domeHeight)), position: domeCentre)
    }

    /// The dome's top in design coordinates (Z below the material top, which its crown touches).
    static func domeSurface(_ p: Vec2) -> Double {
        domeTop(p.x - domeCentre.x + domeLength / 2, p.y - domeCentre.y + domeWidth / 2) - domeHeight
    }

    /// Lettering on the dome, in design coordinates: an "N" and a "C" as single strokes near the crown, an underline
    /// across the dome's steep flank, and a border rectangle near its edges.
    static func lettering() -> [DesignShape] {
        let c = domeCentre
        func open(_ n: Int, _ name: String, _ pts: [Vec2]) -> DesignShape {
            DesignShape(id: id(n), name: name, kind: .paths([Polyline(pts.map { $0 - pts[0] }, closed: false)]), position: c + pts[0])
        }
        let arc = (0...12).map { k -> Vec2 in
            let a = Double.pi * (0.25 + 1.5 * Double(k) / 12)
            return Vec2(12 + 8 * cos(a), 4 + 8 * sin(a))
        }
        return [
            open(11, "N", [Vec2(-22, -4), Vec2(-22, 12), Vec2(-8, -4), Vec2(-8, 12)]),
            open(12, "C", arc),
            open(13, "Underline", [Vec2(-35, -18), Vec2(35, -18)]),
            DesignShape(id: id(14), name: "Border", kind: .rectangle(width: 84, height: 60, cornerRadius: 4), position: c),
        ]
    }

    static let engraveDepth = 0.02.inch

    /// The dome roughed and finished with 3D toolpaths, then the lettering engraved 0.02 in below its surface with the
    /// 60° V-bit, following it.
    static func domeProject(engraveFirst: Bool = false, finish: Bool = true) -> Project {
        let letters = lettering()
        var ops: [CAMOperation] = []
        if finish {
            ops.append(CAMOperation(id: id(20), name: "Rough dome", kind: .rough3D(Rough3DParams(boundary: .model)),
                                    shapeIDs: [id(2)], tool: endMill))
            ops.append(CAMOperation(id: id(21), name: "Finish dome",
                                    kind: .finish3D(Finish3DParams(stepoverFraction: 0.1, rasterAngle: 0, boundary: .model)),
                                    shapeIDs: [id(2)], tool: ball))
        }
        let engrave = CAMOperation(id: id(22), name: "Engrave lettering",
                                   kind: .profile(ProfileParams(side: .on, depth: DepthSettings(cutDepth: engraveDepth),
                                                                surfaceModelID: id(2))),
                                   shapeIDs: letters.map(\.id), tool: vBit60)
        if engraveFirst { ops.insert(engrave, at: 0) } else { ops.append(engrave) }
        return Project(name: "Domed plaque", displayUnits: .inch, stock: domeStock, machine: .avidPRO6060,
                       shapes: [dome()] + letters, operations: ops)
    }

    /// The engraving alone (no 3D toolpaths), for the geometry tests: quick to generate.
    static func engravingOnly(_ edit: (inout ProfileParams) -> Void = { _ in }) -> Project {
        var p = domeProject(finish: false)
        if case var .profile(q) = p.operations[0].kind {
            edit(&q)
            p.operations[0].kind = .profile(q)
        }
        return p
    }

    // MARK: The turned leg

    /// The flutes catalog's turned leg in its 50 mm wrapped blank, finished with a 3D rotary finish over the middle of its
    /// length, then a name engraved round its taper 0.5 mm below its surface with the 60° V-bit: a stroke along the leg,
    /// one round it and a diagonal.
    static func legProject() -> Project {
        var p = FlutesOnModelCatalogTests.rotaryProject()
        p.name = "Engraved leg"
        var ball = FlutesOnModelCatalogTests.ball
        ball.cutting.spindleRPM = 16000
        var vBit = vBit60
        vBit.cutting.spindleRPM = 16000
        let x0 = FlutesOnModelCatalogTests.legStart + 52
        let top = Double.pi * FlutesOnModelCatalogTests.legBlank.diameter / 2
        let strokes = [
            DesignShape(id: id(51), name: "Along", kind: .paths([Polyline([Vec2(0, 0), Vec2(20, 0)], closed: false)]),
                        position: Vec2(x0, top - 6)),
            DesignShape(id: id(52), name: "Round", kind: .paths([Polyline([Vec2(0, 0), Vec2(0, 24)], closed: false)]),
                        position: Vec2(x0 + 36, top - 12)),
            DesignShape(id: id(53), name: "Diagonal", kind: .paths([Polyline([Vec2(0, 0), Vec2(15, 18)], closed: false)]),
                        position: Vec2(x0 + 52, top - 9)),
        ]
        let finish = CAMOperation(id: id(54), name: "Finish leg",
                                  kind: .rotaryFinish(RotaryFinishParams(stepoverFraction: 0.3, startX: 70, endX: 165, sampleSpacing: 1)),
                                  shapeIDs: [FlutesOnModelCatalogTests.id(4)], tool: ball)
        let engrave = CAMOperation(id: id(55), name: "Engrave name",
                                   kind: .profile(ProfileParams(side: .on, depth: DepthSettings(cutDepth: 0.5),
                                                                surfaceModelID: FlutesOnModelCatalogTests.id(4))),
                                   shapeIDs: strokes.map(\.id), tool: vBit)
        p.shapes = [FlutesOnModelCatalogTests.leg()] + strokes
        p.operations = [finish, engrave]
        return p
    }

    // MARK: Helpers

    static func edgeCase(_ name: String, make: () -> Project) throws -> Project {
        let url = dir.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    static func engraving(_ job: JobResult, _ name: String = "Engrave lettering") throws -> Toolpath {
        try #require(job.toolpaths.first { $0.name == name })
    }

    /// The V-bit's exact drop-cutter on the dome.
    static func domeCutter(_ p: Project) throws -> TriangleDropCutter {
        try #require(TriangleDropCutter(tool: vBit60, allowance: 0,
                                        triangles: Model3DGenerator.triangles(of: p.shapes.filter { $0.modelSpec != nil })))
    }

    /// The deepest and shallowest the feed moves of `tp` go relative to `depth` below the drop-cutter surface, at points
    /// every 0.05 mm: `below` > 0 is that far deeper than asked (a gouge), `above` how far the shallowest feed point on
    /// the model is above the target.
    static func depthBand(_ tp: Toolpath, _ cutter: TriangleDropCutter, depth: Double, ceiling: Double = 0) -> (below: Double, points: Int) {
        let f = FlutesOnModelCatalogTests.feedPoints(tp, step: 0.05)
        var hint: Int32 = -1
        var below = -Double.infinity
        var n = 0
        for q in f.points {
            let z = cutter.z(at: q.xy, hint: &hint)
            guard z.isFinite else { continue }
            n += 1
            below = max(below, min(z, ceiling) - depth - q.z)
        }
        return (below, n)
    }

    // MARK: The dome STL

    @Test func theDomeSTLIsTheDome() {
        let size = Self.dome().modelSpec!.naturalSize
        #expect(abs(size.x - Self.domeLength) < 0.01)
        #expect(abs(size.y - Self.domeWidth) < 0.01)
        #expect(abs(size.z - Self.domeHeight) < 0.01)
        #expect(abs(Self.domeSurface(Self.domeCentre)) < 1e-9)
    }

    // MARK: Depth below the surface

    /// No point of any feed move goes deeper than the cut depth below the V-bit's own drop onto the dome, checked by an
    /// independent drop every 0.05 mm, and the final pass reaches it: the deepest point is within 0.01 mm of it.
    @Test func theEngravingNeverGoesBelowItsDepthUnderTheSurface() throws {
        let p = Self.engravingOnly()
        let job = CAMEngine.generate(p)
        let tp = try Self.engraving(job)
        #expect(!tp.isEmpty)
        #expect((tp.errors ?? []).isEmpty, "\(tp.errors ?? [])")
        let cutter = try Self.domeCutter(p)
        let band = Self.depthBand(tp, cutter, depth: Self.engraveDepth)
        #expect(band.points > 1000)
        #expect(band.below < 0.001, "goes \(band.below) mm below its depth under the surface")
        #expect(band.below > -0.01, "never reaches its depth: \(band.below) mm short at best")
        // The dome falls 8 mm from its crown to its edges, so the engraving's Z follows it.
        let ext = try #require(tp.cuttingExtents)
        #expect(ext.max.z - ext.min.z > 5)
        // Never fitted with arcs.
        #expect(FlutesOnModelCatalogTests.feedPoints(tp).arcs == 0)
    }

    /// With a pass depth half the cut depth, there are two passes, the first half as deep, and still none below.
    @Test func passesAreMeasuredBelowTheSurfaceToo() throws {
        let p = Self.engravingOnly { $0.depth.passDepth = Self.engraveDepth / 2 }
        let tp = try Self.engraving(CAMEngine.generate(p))
        let cutter = try Self.domeCutter(p)
        #expect(Self.depthBand(tp, cutter, depth: Self.engraveDepth).below < 0.001)
        // The underline's first pass is half as deep: its first plunge ends half the depth below the surface there.
        var firstFeedDown: Vec3?
        tp.forEachMotion { s, m in
            if firstFeedDown == nil, m.kind == .feed, abs(s.x - m.end.x) < 1e-9, abs(s.y - m.end.y) < 1e-9, m.end.z < s.z { firstFeedDown = m.end }
        }
        let down = try #require(firstFeedDown)
        let surface = cutter.z(at: down.xy)
        #expect(abs(surface - down.z - Self.engraveDepth / 2) < 0.01, "\(surface - down.z)")
    }

    /// A V-bit and a ball nose: whatever the bit, the depth is measured from where that bit touches the model.
    @Test func aBallNoseIsMeasuredFromItsOwnContact() throws {
        var p = Self.engravingOnly()
        p.operations[0].tool = Self.ball
        let tp = try Self.engraving(CAMEngine.generate(p))
        let cutter = try #require(TriangleDropCutter(tool: Self.ball, allowance: 0,
                                                     triangles: Model3DGenerator.triangles(of: [Self.dome()])))
        #expect(Self.depthBand(tp, cutter, depth: Self.engraveDepth).below < 0.001)
    }

    // MARK: Goldens

    /// The finished dome engraved, posted for Mach4 (inch): no warnings, and the read-back checks pass.
    @Test func domeEngraveMach4Golden() throws {
        try FeedRPMCatalogTests.checkGolden(Self.domeProject(), "project-onto-model-engrave-dome-inch")
        let job = CAMEngine.generate(Self.domeProject())
        let warnings = job.issues.filter { $0.severity == .warning }
        #expect(warnings.isEmpty, "\(warnings.map(\.message))")
    }

    @Test func domeEngraveGrblGolden() throws {
        var p = Self.domeProject()
        ControllerPostTests.controller(.grbl, units: .mm)(&p)
        try FeedRPMCatalogTests.checkGolden(p, "project-onto-model-engrave-dome-grbl-mm")
    }

    @Test func domeEngraveOpenSBPGolden() throws {
        var p = Self.domeProject()
        ControllerPostTests.controller(.openSBP)(&p)
        try FeedRPMCatalogTests.checkGolden(p, "project-onto-model-engrave-dome-opensbp")
    }

    /// The warnings the engraved leg is expected to have: the finish's chip load near the axis, and the wrapped design
    /// coming out narrower down at the leg than at the blank's surface it's drawn on (both true of any name on a turning).
    static let legAllowed = ["Chip load comes down", "wrap radius. A wrapped design is true to size only at the wrap diameter"]

    /// The name round the leg, posted for Mach4 (G93): every feed in inverse time, every move that turns the blank
    /// without cutting at safe Z, and no cut deeper than 0.5 mm below the leg.
    @Test func legEngraveMach4Golden() throws {
        let p = Self.legProject()
        let job = CAMEngine.generate(p)
        let unexpected = job.issues.filter { i in
            i.severity != .info && !i.message.contains("rotary axis turns at most") && !Self.legAllowed.contains { i.message.contains($0) }
        }
        #expect(unexpected.isEmpty, "\(unexpected.map(\.message))")
        let posted = GoldenPostTests.post(p, job.toolpaths)
        try GoldenPostTests.check(posted, golden: "project-onto-model-engrave-wrapped-mm")
        let readBack = GCodeCheck.run(String(decoding: posted, as: UTF8.self), toolpaths: job.toolpaths, project: p, dialect: .avidMach4)
        #expect(readBack.filter { $0.severity != .info }.isEmpty, "\(readBack.map(\.text))")
        let tp = try Self.engraving(job, "Engrave name")
        #expect(!tp.isEmpty)
        // Every rapid that turns the blank does so at the toolpath's safe height, never down at the leg.
        let safe = tp.motions.map(\.end.z).max() ?? 0
        tp.forEachMotion { s, m in
            if m.kind == .rapid, abs(m.end.y - s.y) > 1e-9 {
                #expect(min(s.z, m.end.z) >= safe - 1e-6, "a rapid turns the blank at Z \(min(s.z, m.end.z))")
            }
        }
        let text = String(decoding: GoldenPostTests.post(p, job.toolpaths), as: UTF8.self)
        #expect(text.contains("G93"))
        // Below the leg: the V-bit's rotary drop onto it, less the depth, at every feed point.
        var tris: [Double] = []
        for m in p.shapes where m.modelSpec != nil {
            m.forEachBlankTriangle { a, b, c in tris += [a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z] }
        }
        let rotary = try #require(RotaryDropCutter(tool: tp.tool, allowance: 0, triangles: tris))
        let top = try #require(p.stock.rotary).topRadius, cy = p.stock.originPoint.y
        var worst = -Double.infinity
        for q in FlutesOnModelCatalogTests.feedPoints(tp, step: 0.05).points {
            let touch = rotary.tipRadius(x: q.x, angle: (q.y - cy) / top)
            guard touch.isFinite else { continue }
            worst = max(worst, touch - 0.5 - (top + q.z))
        }
        #expect(worst < 0.001, "goes \(worst) mm below its depth under the leg")
    }

    @Test func legEngraveLinuxCNCGolden() throws {
        var p = Self.legProject()
        ControllerPostTests.controller(.linuxCNC, units: .mm)(&p)
        try FeedRPMCatalogTests.checkGolden(p, "project-onto-model-engrave-wrapped-linuxcnc")
    }

    // MARK: Format 39

    static func savedProject() -> Project {
        var p = engravingOnly()
        p.name = "Engraving on a model (format 39)"
        p.notes = "Saved by format 39 to pin a cut on the line that follows a 3D model's surface."
        return p
    }

    @Test func savedProjectOntoModelDecodesAndPosts() throws {
        let p = try GoldenPostTests.savedProject("project-onto-model-v39", make: Self.savedProject)
        #expect(p.formatVersion == 39)
        #expect(p == Self.savedProject())
        #expect(try Project.decode(p.encoded()) == p)
        try FeedRPMCatalogTests.checkGolden(p, "decoded-project-onto-model-v39")
    }

    /// Format 39 only when a cut on the line or a V-carve follows a model; flutes that follow one stay format 25, and a
    /// cut that doesn't writes no `surfaceModelID` at all.
    @Test func formatThirtyNineOnlyWhenUsed() throws {
        #expect(Self.engravingOnly().formatVersion == 39)
        var plain = Self.engravingOnly { $0.surfaceModelID = nil }
        #expect(plain.formatVersion < 39)
        #expect(!String(decoding: try plain.encoded(), as: UTF8.self).contains("surfaceModelID"))
        plain.operations.append(CAMOperation(name: "V", kind: .vcarve(VCarveParams(surfaceModelID: Self.id(2))), shapeIDs: [], tool: Self.vBit60))
        #expect(plain.formatVersion == 39)
        #expect(FlutesOnModelCatalogTests.flatProject().formatVersion == 25)
        #expect(Project.currentFormatVersion >= 39)
    }

    // MARK: Edge cases and refusals

    /// A line drawn past the dome's edge is cut only where the bit is over the dome, with a warning, and past the edge
    /// nothing goes below the material top.
    @Test func aLineRunningOffTheModelIsTrimmed() throws {
        let p = try Self.edgeCase("runs-off-edge") {
            var p = Self.engravingOnly()
            let line = DesignShape(id: Self.id(30), name: "Long line", kind: .paths([Polyline([Vec2(0, 0), Vec2(160, 0)], closed: false)]),
                                   position: Self.domeCentre + Vec2(-80, 0))
            p.shapes.append(line)
            p.operations[0].shapeIDs = [line.id]
            return p
        }
        let job = CAMEngine.generate(p)
        let tp = try Self.engraving(job)
        #expect(tp.warnings.contains { $0.contains("off the edge of the 3D model") }, "\(tp.warnings)")
        let halfLength = Self.domeLength / 2
        tp.forEachMotion { s, m in
            guard m.kind != .rapid else { return }
            for q in [s, m.end] where abs(q.x - Self.domeCentre.x) > halfLength + 0.01 {
                #expect(q.z >= -1e-6, "cuts at \(q) past the dome's edge")
            }
        }
        #expect(Self.depthBand(tp, try Self.domeCutter(p), depth: Self.engraveDepth).below < 0.001)
    }

    /// Lines not over the model at all aren't cut, with a warning.
    @Test func aLineOffTheModelIsntCut() throws {
        var p = Self.engravingOnly()
        let line = DesignShape(id: Self.id(31), name: "Stray", kind: .paths([Polyline([Vec2(0, 0), Vec2(10, 0)], closed: false)]),
                               position: Vec2(0.2.inch, 0.2.inch))
        p.shapes.append(line)
        p.operations[0].shapeIDs = [line.id]
        let tp = try Self.engraving(CAMEngine.generate(p))
        #expect(tp.isEmpty || tp.cuttingExtents == nil)
        #expect(tp.warnings.contains { $0.contains("isn't over the 3D model") }, "\(tp.warnings)")
    }

    /// The dome's edges within the cut depth of the material's bottom (12.2 mm stock, 6 mm deep): the cut stops at the bottom, with a warning.
    @Test func theCutStopsAtTheMaterialsBottom() throws {
        let p = try Self.edgeCase("bottom-capped") {
            var p = Self.engravingOnly { $0.depth.cutDepth = 6 }
            p.stock.thickness = 12.2
            return p
        }
        let job = CAMEngine.generate(p)
        let tp = try Self.engraving(job)
        #expect(tp.warnings.contains { $0.contains("material's bottom") }, "\(tp.warnings)")
        #expect((tp.cuttingExtents?.min.z ?? 0) >= -p.stock.thickness - 1e-6)
    }

    /// Engraving ordered before the dome's 3D finish: the stock still over the model is a warning; with the bit let out
    /// less than that stock plus the depth, an error, and `post` refuses.
    @Test func uncutStockOverTheModelIsCaught() throws {
        let before = try Self.edgeCase("no-finish-before") { Self.domeProject(engraveFirst: true) }
        let job = CAMEngine.generate(before)
        #expect(job.issues.contains { $0.severity == .warning && $0.message.contains("uncut stock is still over the 3D model") },
                "\(job.issues.map(\.message))")
        let buried = try Self.edgeCase("buried-past-stickout") {
            var p = Self.domeProject(engraveFirst: true)
            p.operations[0].tool.stickout = 0.25.inch
            p.operations[0].tool.fluteLength = 0.2.inch
            return p
        }
        let refused = CAMEngine.generate(buried)
        #expect(refused.issues.contains { $0.severity == .error && $0.message.contains("down through the stock over the 3D model") },
                "\(refused.issues.map(\.message))")
    }

    /// After the rough and finish, the stock the material model still reads over the dome under the lettering is within
    /// the slack, so a correct job isn't warned: what a clean finish leaves.
    @Test func aCleanFinishReadsWithinTheSlack() throws {
        let p = Self.domeProject()
        let job = CAMEngine.generate(p)
        #expect(!job.issues.contains { $0.message.contains("uncut stock") }, "\(job.issues.map(\.message))")
    }

    @Test func refusals() throws {
        let missing = try Self.edgeCase("missing-model") {
            var p = Self.engravingOnly()
            p.shapes.removeAll { $0.id == Self.id(2) }
            return p
        }
        #expect(try Self.engraving(CAMEngine.generate(missing)).errors?.contains { $0.contains("isn't in the job") } == true)
        #expect(missing.templateLine(for: missing.operations[0], units: .inch)?.contains("this cut follows is missing") == true)

        let outside = try Self.edgeCase("outside-profile-refused") {
            Self.engravingOnly { $0.side = .outside }
        }
        #expect(try Self.engraving(CAMEngine.generate(outside)).errors?.contains { $0.contains("Only a cut On the line") } == true)

        let both = try Self.edgeCase("follows-depth-and-surface-refused") {
            Self.engravingOnly { $0.depth.followsModel = true }
        }
        #expect(try Self.engraving(CAMEngine.generate(both)).errors?.contains { $0.contains("Choose one") } == true)

        let vcarve = try Self.edgeCase("vcarve-not-yet") {
            var p = Self.engravingOnly()
            p.operations[0].kind = .vcarve(VCarveParams(surfaceModelID: Self.id(2)))
            p.operations[0].name = "Carve lettering"
            p.operations[0].shapeIDs = [Self.id(14)]
            return p
        }
        let carved = CAMEngine.generate(vcarve)
        #expect(carved.hasErrors)
        #expect(carved.issues.contains { $0.message.contains("V-carving onto a 3D model isn't available") })
    }

    /// An indexed rotary job (cut on faces) is refused, as flutes on a model are.
    @Test func anIndexedRotaryJobIsRefused() throws {
        let p = try Self.edgeCase("indexed-refused") {
            var p = Self.legProject()
            if var blank = p.stock.rotary {
                blank.layout = .faces
                p.stock.setRotary(blank)
            }
            p.operations.removeFirst()
            return p
        }
        let job = CAMEngine.generate(p)
        #expect(job.hasErrors)
        let messages = job.issues.map(\.message) + job.toolpaths.flatMap { ($0.errors ?? []) + $0.warnings }
        #expect(messages.contains { $0.contains("not on a rotary job cut on faces") }, "\(messages)")
    }

    /// A pocket 1.23 mm from the underline, engraved 2 mm deep, on the dome's flank (sloping about 12° across it): on a
    /// flat top the groove would reach 1.15 mm either side and miss it, but up the slope it reaches about 1.31 mm, so it's
    /// refused.
    @Test func aPartWithinTheGroovesReachOnTheSlopeIsRefused() throws {
        var p = Self.engravingOnly { $0.depth.cutDepth = 2 }
        let gap = 1.23
        let pocketShape = DesignShape(id: Self.id(40), name: "Panel", kind: .rectangle(width: 30, height: 10, cornerRadius: 0),
                                      position: Self.domeCentre + Vec2(0, -18 - gap - 5))
        p.shapes.append(pocketShape)
        p.operations[0].shapeIDs = [Self.id(13)]
        p.operations.append(CAMOperation(id: Self.id(41), name: "Pocket panel",
                                         kind: .pocket(PocketParams(depth: DepthSettings(cutDepth: 1))), shapeIDs: [pocketShape.id],
                                         tool: Self.endMill))
        let flatHalfWidth = Self.vBit60.radius(atHeight: 2)
        let reach = try #require(ProjectedEngraving.reach(of: p.operations[0], shapes: [p.shapes.first { $0.id == Self.id(13) }!],
                                                          project: p, tolerance: 0.01))
        #expect(flatHalfWidth < gap - 0.05 && reach > gap + 0.05, "reach \(reach) vs flat \(flatHalfWidth)")
        let job = CAMEngine.generate(p)
        let errors = job.issues.filter { $0.severity == .error }.map(\.message) + job.toolpaths.flatMap { $0.errors ?? [] }
        #expect(errors.contains { $0.contains("Refused: the cut along “Underline”") && $0.contains("“Pocket panel”") }, "\(errors)")
        // Moved 0.2 mm further off, clear of the groove's reach: not refused.
        p.shapes[p.shapes.count - 1].position.y -= 0.2
        let clear = CAMEngine.generate(p)
        #expect(!(clear.issues.map(\.message) + clear.toolpaths.flatMap { $0.errors ?? [] }).contains { $0.contains("Refused: the cut along") })
    }

    /// Two-sided: a cut on side B following a model on side A is an error.
    @Test func aModelOnTheOtherSideIsAnError() throws {
        var p = Self.engravingOnly()
        p.operations[0].side = .b
        let issues = FlipChecks.sideMismatch(p)
        #expect(issues.contains { $0.severity == .error && $0.message.contains("follows the 3D model “Dome” on side A") }, "\(issues.map(\.message))")
    }

    /// The setup sheet's "Following a 3D model" section (#417): how deep below which model, measured which way, that the
    /// finish comes first, and Z zero where this job puts it, as the run order and the G-code header say it.
    static func followingSection(_ p: Project) throws -> String {
        let html = SetupSheet.html(project: p, job: CAMEngine.generate(p), date: GoldenPostTests.date)
        let start = try #require(html.range(of: "<h2>Following a 3D model</h2>"))
        let end = try #require(html.range(of: "</ul>", range: start.upperBound..<html.endIndex))
        return String(html[start.upperBound..<end.lowerBound])
    }

    @Test func theSetupSheetSaysWhatItFollowsWithZeroOnTheMaterialTop() throws {
        let p = Self.engravingOnly()
        #expect(p.stock.zZero == .materialTop && p.stock.rotary == nil)
        let s = try Self.followingSection(p)
        #expect(s.contains("Engrave lettering: cut on the line "))
        #expect(s.contains(" below the surface of “Dome”, measured straight down from where the bit touches it. Cut it after the "
            + "model's 3D finish. Zero Z on the material top: an error in the zero moves every groove that much deeper or "
            + "shallower.</li>"), "\(s)")
    }

    /// Z zero on the spoilboard: the sheet says so, and that the material's thickness matters too, never the material top.
    @Test func theSetupSheetSaysZeroOnTheSpoilboard() throws {
        let p = try Self.edgeCase("sheet-spoilboard-zero") {
            var p = Self.engravingOnly()
            p.stock.zZero = .machineBed
            return p
        }
        #expect(p.stock.zZero == .machineBed && p.stock.rotary == nil)
        let s = try Self.followingSection(p)
        #expect(s.contains(" below the surface of “Dome”, measured straight down from where the bit touches it. Cut it after the "
            + "model's 3D finish. Zero Z on the spoilboard: an error in the zero or in the material's thickness moves every "
            + "groove that much deeper or shallower.</li>"), "\(s)")
        #expect(!s.contains("material top"))
        let gcode = String(decoding: GoldenPostTests.post(p, CAMEngine.generate(p).toolpaths), as: UTF8.self)
        #expect(gcode.contains("Z zero: Spoilboard"))
    }

    /// A wrapped job zeroes Z on the rotation axis and measures depths towards it, never "straight down".
    @Test func theSetupSheetSaysZeroOnTheAxisWhenWrapped() throws {
        let p = try Self.edgeCase("sheet-wrapped") { Self.legProject() }
        #expect(p.stock.rotary?.isWrapped == true)
        let html = SetupSheet.html(project: p, job: CAMEngine.generate(p), date: GoldenPostTests.date)
        let s = try Self.followingSection(p)
        #expect(s.contains("Engrave name: cut on the line "))
        #expect(s.contains(" below the surface of “"))
        #expect(s.contains(", measured towards the rotation axis from where the bit touches it. Cut it after the model's 3D "
            + "finish. Zero Z on the rotation axis: an error in the zero moves every groove that much deeper or shallower.</li>"), "\(s)")
        #expect(!s.contains("straight down") && !s.contains("material top") && !s.contains("spoilboard"))
        #expect(html.contains("zero Z on the rotation axis before starting"))
    }

    /// The deviation map judges the engraving as the flute it cuts: the grooves aren't flagged as gouges into the dome.
    @Test func theDeviationMapJudgesTheGrooveAsDesigned() {
        guard case let .fluting(f) = Self.engravingOnly().operations[0].kind.judgedAs else {
            Issue.record("not judged as a flute")
            return
        }
        #expect(f.surfaceModelID == Self.id(2))
        #expect(f.ramp == .none && abs(f.depth - Self.engraveDepth) < 1e-12)
        // Off the model it's itself.
        #expect(Self.engravingOnly { $0.surfaceModelID = nil }.operations[0].kind.judgedAs
                == Self.engravingOnly { $0.surfaceModelID = nil }.operations[0].kind)
    }

    /// Flutes keep their own wording and rules through the shared surface: a missing model is still a warning on them.
    @Test func flutesStillWarnForAMissingModel() throws {
        var p = FlutesOnModelCatalogTests.flatProject()
        p.shapes.removeAll { $0.modelSpec != nil }
        let tp = try #require(CAMEngine.generate(p).toolpaths.first)
        #expect(tp.warnings.contains { $0.contains("The 3D model these flutes follow isn't in the job") })
        #expect((tp.errors ?? []).isEmpty)
    }
}
