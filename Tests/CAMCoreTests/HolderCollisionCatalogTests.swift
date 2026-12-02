import Foundation
import Testing
@testable import CAMCore

/// The CAM test catalog for the holder and machine collision checks (#169): the bit's shank, the collet nut and the
/// spindle against the model, the stock, clamps, the rotary's chuck, the gantry and the Z travel, as saved projects
/// (`Fixtures/holder-collision`), the Checks text of two of them (`golden/holder-*-issues.txt`), a deep relief let out to
/// the suggested stickout posted on Avid's Mach4 default, and a saved format-32 project with its decoded golden.
struct HolderCollisionCatalogTests {
    static let edgeCases = GoldenPostTests.fixtures.appendingPathComponent("holder-collision")

    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "169C0000-0000-4000-8000-%012d", n))! }

    /// Loads an edge-case project. Update mode writes a missing one from `make`, but never replaces one.
    static func edgeCase(_ name: String, make: () -> Project) throws -> Project {
        let url = edgeCases.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: edgeCases, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    /// The issues text, one per line, checked against `golden/<name>.txt` (written in update mode).
    static func checkIssues(_ job: JobResult, golden name: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let text = job.issues.map { "[\($0.severity.rawValue)] \($0.operation.map { $0 + ": " } ?? "")\($0.message)" }
            .joined(separator: "\n") + "\n"
        let url = GoldenPostTests.goldens.appendingPathComponent(name + ".txt")
        if GoldenPostTests.updating {
            if (try? String(contentsOf: url, encoding: .utf8)) != text { try text.write(to: url, atomically: true, encoding: .utf8) }
            return
        }
        let expected = try String(contentsOf: url, encoding: .utf8)
        #expect(expected == text, sourceLocation: sourceLocation)
    }

    // MARK: Builders

    static let lib = ToolLibrary.starter
    static let endMill = lib.tool(number: 1)!   // 1/4" upcut, 1" flutes, 1-1/2" out
    static let ball: Tool = {                   // 1/4" ball nose, 5/8" out
        var t = lib.tool(number: 7)!
        t.fluteLength = 0.5.inch
        t.stickout = 0.625.inch
        return t
    }()

    /// A conical pit 50 mm across and 25 mm deep in high ground 120 mm across, its top at the material's top.
    static let pitRadius = 25.0, pitDepth = 25.0, groundRadius = 60.0
    static var pitMesh: MeshModel {
        var m = revolvedMesh([(0, 0), (Float(pitRadius), Float(pitDepth)), (Float(groundRadius), Float(pitDepth))], segments: 128,
                             id: id(1), name: "Pit")
        m.id = id(1)
        return m
    }

    static func flatStock(thickness: Double = 40) -> Stock {
        Stock(width: 160, height: 160, thickness: thickness, materialName: "MDF", clearanceHeight: 10, plungeHeight: 2, materialKind: .mdf)
    }

    static let pitCentre = Vec2(80, 80)

    /// The pit, roughed with the 1/4" end mill and finished with `finisher`.
    static func deepRelief(_ name: String, finisher: Tool = ball) -> Project {
        let pit = DesignShape(id: id(2), name: "Pit", kind: .model(ModelSpec(mesh: pitMesh, depth: pitDepth)), position: pitCentre)
        let ops = [
            CAMOperation(id: id(3), name: "Rough pit", kind: .rough3D(Rough3DParams(allowance: 0.5)), shapeIDs: [pit.id], tool: endMill),
            CAMOperation(id: id(4), name: "Finish pit", kind: .finish3D(Finish3DParams(stepoverFraction: 0.2)), shapeIDs: [pit.id],
                         tool: finisher),
        ]
        return Project(name: name, displayUnits: .inch, stock: flatStock(), machine: .avidPRO6060, shapes: [pit], operations: ops)
    }

    static func errors(_ job: JobResult) -> [JobIssue] { job.issues.filter { $0.severity == .error } }
    static func holderIssues(_ job: JobResult) -> [JobIssue] {
        job.issues.filter { $0.message.contains("collet nut") || $0.message.contains("shank of") || $0.message.contains("spindle") }
    }
    static func stickoutFix(_ i: JobIssue) -> Double? {
        if case let .setStickout(_, _, to)? = i.fix { return to }
        return nil
    }

    // MARK: Against the model

    /// Where the nut is over the high ground, how far down it can go: the deepest a disc of radius R can sit over
    /// the pit's cone (slope depth / radius) without the ground under its edge, worked out by hand.
    static func nutIntrusion(radius R: Double, stickout: Double) -> Double { pitDepth * R / pitRadius - stickout }

    @Test func theNutHitsTheGroundBesideADeepPit() throws {
        let p = try Self.edgeCase("deep-relief") { Self.deepRelief("Nut over a deep pit") }
        let job = CAMEngine.generate(p)
        let nut = Self.errors(job).filter { $0.message.contains("The collet nut") && $0.operation == "Finish pit" }
        // Against the model, and deeper against the roughing's terraces still on the pit's walls when the finish gets there.
        let model = try #require(nut.first { $0.message.contains("would hit the model") }, "\(job.issues.map(\.message))")
        let terraces = try #require(nut.first { $0.message.contains("material still standing here (not the model)") })
        #expect(nut.count == 2)
        #expect(model.message.contains("default, not measured"))
        // The ball can't reach the cone's very tip, so no more than the hand figure for a point.
        let expected = Self.nutIntrusion(radius: 17.5, stickout: Self.ball.stickout)
        let fix = try #require(Self.stickoutFix(model))
        #expect(fix >= Self.ball.stickout + 2 && fix <= Self.ball.stickout + expected + 2 + 25.4 / 16 + 1e-6)
        #expect(abs((fix / (25.4 / 16)).rounded() - fix / (25.4 / 16)) < 1e-9, "rounded to 1/16\"")
        #expect(try #require(Self.stickoutFix(terraces)) > fix)
        try Self.checkIssues(job, golden: "holder-deep-relief-issues")
    }

    @Test func atTheSuggestedStickoutTheReliefPostsTheSameToolpaths() throws {
        let short = Self.deepRelief("Nut over a deep pit")
        let fix = try #require(Self.errors(CAMEngine.generate(short)).compactMap(Self.stickoutFix).max())
        let p = try Self.edgeCase("deep-relief-long") {
            var ball = Self.ball
            ball.stickout = fix
            return Self.deepRelief("Deep pit at the suggested stickout", finisher: ball)
        }
        #expect(p.operations[1].tool.stickout == fix)
        let job = CAMEngine.generate(p)
        #expect(!job.hasErrors, "\(job.issues.map(\.message))")
        #expect(Self.holderIssues(job).isEmpty, "\(Self.holderIssues(job).map(\.message))")
        // The check never changes a toolpath: the same motions as at the short stickout.
        let before = CAMEngine.generate(short)
        #expect(job.toolpaths.map(\.motions) == before.toolpaths.map(\.motions))
        try GoldenPostTests.check(GoldenPostTests.post(p, job.toolpaths), golden: "holder-deep-relief-long-mach4")
        // The setup sheet lists the stickout the checks found clears, never more than the bit's own here.
        let finish = try #require(job.stickouts.first { $0.number == Self.ball.number })
        #expect(finish.needed <= fix + 1e-9)
        #expect(SetupSheet.html(project: p, job: job).contains("Min stick-out"))
    }

    @Test func aMiniNutClearsAtAShorterStickout() throws {
        let p = try Self.edgeCase("mini-nut") {
            var ball = Self.ball
            ball.holder = .avid3HPMini
            return Self.deepRelief("Deep pit with an ER20 mini nut", finisher: ball)
        }
        #expect(p.formatVersion == MachineLayoutFormat.version)
        let mini = Self.holderIssues(CAMEngine.generate(p)).filter { $0.operation == "Finish pit" }
        let standard = Self.holderIssues(CAMEngine.generate(Self.deepRelief("Nut over a deep pit"))).filter { $0.operation == "Finish pit" }
        // The slimmer nut clears the model outright; only the roughing's terraces are still in its way.
        #expect(!mini.contains { $0.message.contains("would hit the model") }, "\(mini.map(\.message))")
        #expect(mini.allSatisfy { $0.message.contains("ER20 mini nut") })
        let a = try #require(mini.compactMap(Self.stickoutFix).max()), b = try #require(standard.compactMap(Self.stickoutFix).max())
        #expect(a < b)
    }

    @Test func aShankWiderThanTheCutterRubsTheWallsOfANarrowGroove() throws {
        let p = try Self.edgeCase("shank-rub") {
            // An annular groove 5 mm wide and 20 mm deep; the 1/8" ball nose on a 1/4" shank reaches its floor.
            var mesh = revolvedMesh([(0, 20), (20, 20), (20.001, 0), (25, 0), (25.001, 20), (50, 20)], segments: 128, id: Self.id(10),
                                    name: "Groove")
            mesh.id = Self.id(10)
            let groove = DesignShape(id: Self.id(11), name: "Groove", kind: .model(ModelSpec(mesh: mesh, depth: 20)), position: Self.pitCentre)
            var small = Tool(id: Self.id(12), number: 11, name: "1/8\" Ball Nose, 1/4\" shank", shape: .ballNose, diameter: 0.125.inch,
                             shankDiameter: 0.25.inch, fluteLength: 0.5.inch, stickout: 1.25.inch,
                             cutting: CuttingData(spindleRPM: 18000, feedRate: 60.inch, plungeRate: 20.inch, stepdown: 0.125.inch,
                                                  stepoverFraction: 0.15))
            small.notes = "Straight 1/8\" flutes on a 1/4\" shank, no taper"
            let op = CAMOperation(id: Self.id(13), name: "Pencil groove", kind: .finish3D(Finish3DParams(boundary: .vectors, strategy: .pencil)),
                                  shapeIDs: [groove.id], tool: small)
            return Project(name: "Shank in a narrow groove", displayUnits: .mm, stock: Self.flatStock(), machine: .avidPRO6060,
                           shapes: [groove], operations: [op])
        }
        let job = CAMEngine.generate(p)
        let shank = Self.errors(job).filter { $0.message.contains("The shank of") }
        #expect(shank.count == 1, "\(job.issues.map(\.message))")
        #expect(shank.first?.message.contains("A longer stickout doesn't move the shank") == true)
        #expect(shank.first?.fix == nil)
    }

    /// The disc dropped onto the model agrees with the highest triangle under it, worked out point by point.
    @Test func theDiscDropMatchesABruteForceMaximum() throws {
        let p = Self.deepRelief("Nut over a deep pit")
        let model = try #require(CollisionCheck.FlatModel(p))
        let cutter = try #require(model.cutter(35))
        let tris = model.triangles
        for p in [Vec2(80, 80), Vec2(95, 80), Vec2(80, 104), Vec2(60, 61), Vec2(140, 80)] {
            // Densely sample the disc and take the highest model point under it.
            var best = -Double.infinity
            for i in stride(from: 0, to: tris.count, by: 9) {
                let a = SIMD3(tris[i], tris[i + 1], tris[i + 2]), b = SIMD3(tris[i + 3], tris[i + 4], tris[i + 5])
                let c = SIMD3(tris[i + 6], tris[i + 7], tris[i + 8])
                best = max(best, TriangleDropCutter.flatTip(a, b, c, p, radius: 17.5, allowance: 0))
            }
            #expect(abs(cutter.z(at: p) - best) < 1e-6, "at \(p)")
        }
    }

    // MARK: Against the stock

    @Test func uncutStockRoundAModelOutlineIsTheMaterialNotTheModel() throws {
        let p = try Self.edgeCase("uncut-boundary") {
            // A dome sunk 12 mm below the top of a big sheet, finished inside its outline with no roughing.
            var mesh = hemisphereMesh(radius: 30, rings: 24, segments: 48)
            mesh.id = Self.id(20)
            let dome = DesignShape(id: Self.id(21), name: "Dome", kind: .model(ModelSpec(mesh: mesh, depth: 16, topOffset: 12)),
                                   position: Self.pitCentre)
            var ball = Self.ball
            ball.stickout = 0.625.inch
            let op = CAMOperation(id: Self.id(22), name: "Finish dome", kind: .finish3D(Finish3DParams(boundary: .model)),
                                  shapeIDs: [dome.id], tool: ball)
            return Project(name: "Uncut stock round a model outline", displayUnits: .mm, stock: Self.flatStock(), machine: .avidPRO6060,
                           shapes: [dome], operations: [op])
        }
        let job = CAMEngine.generate(p)
        let nut = Self.errors(job).filter { $0.message.contains("The collet nut") }
        #expect(nut.count == 1, "\(job.issues.map(\.message))")
        #expect(nut.first?.message.contains("material still standing here (not the model)") == true)
        #expect(nut.first?.message.contains("rough that material away first") == true || nut.first?.message.contains("Rough that") == true)
        #expect(!job.issues.contains { $0.message.contains("would hit the model") })
    }

    // MARK: Rotary

    /// A spool turned from a 4" blank: collars 90 mm across at each end and a 1" neck between them.
    static func spool(_ name: String, rough: Bool, finishStickout: Double, fixtures: RotaryFixtures? = nil, start: Double = 20) -> Project {
        var stock = Stock(materialName: "Poplar", materialKind: .softwood)
        stock.setRotary(RotaryStock(diameter: 4.inch, length: 220, chuckGrip: 0))
        var machine = MachineProfile.avidPRO6060
        machine.rotary = RotaryAxis(centerHeight: nil)
        machine.rotary?.fixtures = fixtures
        machine.outputUnits = .mm
        var mesh = MeshModel.revolved(name: "Spool", profile: [(0, 45), (60, 45), (60.001, 12.7), (120, 12.7), (120.001, 45), (180, 45)],
                                      segments: 128)
        mesh.id = id(30)
        let spec = ModelSpec(mesh: mesh, depth: 1, rotary: RotaryPlacement(alongAxis: .x))
        let shape = DesignShape(id: id(31), name: "Spool", kind: .model(spec), position: Vec2(start + 90, stock.height / 2))
        var ball = lib.tool(number: 7)!
        ball.stickout = finishStickout
        var ops: [CAMOperation] = []
        if rough {
            var mill = endMill
            mill.stickout = 2.inch
            ops.append(CAMOperation(id: id(32), name: "Rough spool", kind: .rotaryRough(RotaryRoughParams()), shapeIDs: [shape.id], tool: mill))
        }
        ops.append(CAMOperation(id: id(33), name: "Finish spool", kind: .rotaryFinish(RotaryFinishParams(stepoverFraction: 0.3)),
                                shapeIDs: [shape.id], tool: ball))
        return Project(name: name, displayUnits: .mm, stock: stock, machine: machine, shapes: [shape], operations: ops)
    }

    /// The 3D rotary finish cuts its own layers down through the unroughed blank, so the material ahead of the nut is
    /// never more than a layer deep; what the nut hits is the collar beside the neck.
    @Test func theNutHitsTheCollarsBesideANeck() throws {
        let p = try Self.edgeCase("rotary-neck") { Self.spool("Spool neck, not roughed", rough: false, finishStickout: 1.25.inch) }
        let job = CAMEngine.generate(p)
        let nut = Self.errors(job).filter { $0.message.contains("The collet nut") && $0.operation == "Finish spool" }
        #expect(nut.count == 1, "\(job.issues.map(\.message))")
        #expect(nut.first?.message.contains("would hit the model") == true)
        #expect(nut.first?.message.contains("round the blank") == true, "gives X and A, and A within a turn")
        try Self.checkIssues(job, golden: "holder-rotary-neck-issues")
        // Roughed first and let out to what the checks ask for, it's clean.
        let fix = try #require(nut.compactMap(Self.stickoutFix).max())
        let roughed = Self.spool("Spool neck, roughed", rough: true, finishStickout: fix)
        let clean = CAMEngine.generate(roughed)
        #expect(Self.holderIssues(clean).filter { $0.severity == .error }.isEmpty, "\(Self.holderIssues(clean).map(\.message))")
    }

    @Test func aMeasuredChuckIsCheckedAndAnUnmeasuredOneIsSaidSo() throws {
        let p = try Self.edgeCase("chuck") {
            Self.spool("Spool beside a measured chuck", rough: true, finishStickout: 1.25.inch,
                       fixtures: RotaryFixtures(chuckDiameter: 160, chuckLength: 60, headstockTop: 90, headstockLength: 120, noTailstock: true),
                       start: 8)
        }
        #expect(p.formatVersion == MachineLayoutFormat.version)
        let job = CAMEngine.generate(p)
        #expect(job.issues.contains { $0.severity == .error && $0.message.contains("the rotary's chuck") }, "\(job.issues.map(\.message))")
        #expect(!job.issues.contains { $0.message.contains("aren't measured") || $0.message.contains("isn't measured (Machine ▸ Rotary") })
        let unmeasured = CAMEngine.generate(Self.spool("Spool", rough: true, finishStickout: 2.inch))
        #expect(unmeasured.issues.contains { $0.severity == .info && $0.message.contains("chuck, headstock, tailstock centre and tailstock aren't measured") })
        #expect(!unmeasured.issues.contains { $0.message.contains("the rotary's chuck") })
    }

    @Test func safeZOverARaisedRotaryMustBeInReach() throws {
        let p = try Self.edgeCase("z-travel-rotary") {
            var p = Self.spool("Rotary under a measured Z", rough: true, finishStickout: 2.inch)
            p.machine.rotary?.centerHeight = 110
            p.machine.layout = MachineLayout(nutHeightAtZTop: 200)
            return p
        }
        let job = CAMEngine.generate(p)
        #expect(job.issues.contains { $0.severity == .error && $0.message.contains("At its highest (safe Z)") }, "\(job.issues.map(\.message))")
        let unmeasured = CAMEngine.generate(Self.spool("Spool", rough: true, finishStickout: 2.inch))
        #expect(unmeasured.issues.contains { $0.severity == .info && $0.message.contains("height at the top of Z isn't measured") })
    }

    // MARK: Clamps and the gantry

    @Test func theNutHitsATallClampBesideAPocket() throws {
        let p = try Self.edgeCase("clamp") {
            let pocket = DesignShape(id: Self.id(40), name: "Pocket", kind: .rectangle(width: 40, height: 40, cornerRadius: 0),
                                     position: Vec2(60, 80))
            var clamp = DesignShape(id: Self.id(41), name: "Clamp", kind: .rectangle(width: 20, height: 40, cornerRadius: 0),
                                    position: Vec2(100, 80))
            clamp.keepOutHeight = 25
            let op = CAMOperation(id: Self.id(42), name: "Pocket", kind: .pocket(PocketParams(depth: DepthSettings(cutDepth: 15))), shapeIDs: [pocket.id], tool: Self.endMill)
            return Project(name: "Nut over a clamp", displayUnits: .mm, stock: Self.flatStock(thickness: 19), machine: .avidPRO6060,
                           shapes: [pocket, clamp], operations: [op])
        }
        let job = CAMEngine.generate(p)
        let hit = Self.errors(job).filter { $0.message.contains("would hit a clamp") }
        #expect(hit.count == 1, "\(job.issues.map(\.message))")
        #expect(hit.first?.message.contains("Move the clamp") == true)
        // The existing clamp check for the cutter still says nothing: the bit itself stays out of it.
        #expect(!job.issues.contains { $0.message == "Cuts into a clamp / keep-out zone." })
    }

    @Test func tallStockUnderAMeasuredGantry() throws {
        let p = try Self.edgeCase("gantry") {
            var p = Project(name: "Tall stock under the gantry", displayUnits: .mm, stock: Self.flatStock(thickness: 150),
                            machine: .avidPRO6060, shapes: [DesignShape(id: Self.id(50), name: "Hole", kind: .circle(radius: 10), position: Vec2(80, 80))],
                            operations: [])
            p.operations = [CAMOperation(id: Self.id(51), name: "Drill", kind: .drill(DrillParams(depth: 10)), shapeIDs: [Self.id(50)], tool: Self.endMill)]
            p.machine.layout = MachineLayout(gantryClearance: 140)
            return p
        }
        let job = CAMEngine.generate(p)
        #expect(job.issues.contains { $0.severity == .error && $0.message.contains("the gantry would hit it") }, "\(job.issues.map(\.message))")
    }

    // MARK: The format

    static func layoutProject() -> Project {
        var p = Project.demoSign()
        p.name = "Machine layout (format 32)"
        p.machine.layout = MachineLayout(
            spindle: HolderStack(name: "Measured 3 HP", parts: [
                SpindlePart(kind: .nut, diameter: 34, bottom: 0, height: 30),
                SpindlePart(kind: .nose, diameter: 79, bottom: 30, height: 45),
                SpindlePart(kind: .body, diameter: 180, bottom: 75, box: Vec2(106, 144.5)),
                SpindlePart(kind: .dustBoot, diameter: 120, bottom: -10, height: 40),
            ], measured: true),
            clearance: 3, shankClearance: 0.75, gantryClearance: 180, nutHeightAtZTop: 230)
        p.machine.rotary = RotaryAxis(centerHeight: 95)
        p.machine.rotary?.fixtures = RotaryFixtures(chuckDiameter: 125, chuckLength: 55, headstockTop: 80, headstockLength: 150,
                                                    centreDiameter: 30, centreLength: 60, tailstockTop: 70, tailstockLength: 100)
        p.operations[0].tool.overallLength = 2.inch
        p.operations[0].tool.minimumGrip = 0.75.inch
        p.operations[1].tool.holder = .avid3HPMini
        return p
    }

    @Test func aSavedLayoutRoundTripsAndRaisesTheFormat() throws {
        let p = try GoldenPostTests.savedProject("machine-layout-v32", make: Self.layoutProject)
        #expect(p.formatVersion == 32)
        #expect(Project.currentFormatVersion >= 32)
        #expect(p == Self.layoutProject())
        #expect(try Project.decode(p.encoded()) == p)
        #expect(p.machine.layout?.spindle?.isMeasured == true)
        #expect(p.machine.spindleStack.parts.count == 4)
        #expect(p.operations[1].tool.holder == .avid3HPMini)
        // Without them the sign is the format it always was: the defaults aren't written.
        #expect(Project.demoSign().formatVersion < 32)
        let job = CAMEngine.generate(p)
        #expect(!job.hasErrors, "\(job.issues.map(\.message))")
        try GoldenPostTests.check(GoldenPostTests.post(p, job.toolpaths), golden: "decoded-machine-layout-v32")
    }

    @Test func stickoutsRoundUpToASixteenthOrAMillimetre() {
        #expect(CollisionCheck.roundedUp(25.5, units: .mm) == 26)
        #expect(CollisionCheck.roundedUp(26, units: .mm) == 26)
        #expect(abs(CollisionCheck.roundedUp(30.0, units: .inch) - 1.1875.inch) < 1e-9)
        #expect(CollisionCheck.sixteenths(1.375.inch) == "1-3/8\"")
        #expect(CollisionCheck.sixteenths(0.75.inch) == "3/4\"")
        #expect(CollisionCheck.sixteenths(2.inch) == "2\"")
    }

    /// The 2.5D depth > stickout error is unchanged, whatever the holder.
    @Test func theTwoAndAHalfDDepthErrorStays() {
        var p = Project.demoSign()
        p.operations[3].tool.stickout = 0.5.inch
        let job = CAMEngine.generate(p)
        #expect(job.issues.contains { $0.message.hasPrefix("Depth ") && $0.message.contains("so the collet nut would hit the stock") })
    }
}

/// A job's errors other than the holder collision findings (#169) that `expected` names, each of which must be among
/// them: for the tests whose projects the collision checks found a real problem in (a clamp beside a through-cut, a
/// shank in a crease, a finish through unroughed stock), which still check everything else they did.
func errors(of job: JobResult, besides expected: [String], sourceLocation: SourceLocation = #_sourceLocation) -> [JobIssue] {
    let errors = job.issues.filter { $0.severity == .error }
    for e in expected {
        let found = errors.contains { $0.isCollision && $0.message.contains(e) }
        #expect(found, "expected the collision finding '\(e)' in \(errors.map(\.message))", sourceLocation: sourceLocation)
    }
    return errors.filter { issue in !(issue.isCollision && expected.contains { issue.message.contains($0) }) }
}

/// The collision finding the shelf projects saved before #169 have: at the starter's 1-1/2" stickout, the ER20 nut comes
/// down onto the 3/4" clamps beside the through-cuts.
let shelfClampFinding = "would hit a clamp"
