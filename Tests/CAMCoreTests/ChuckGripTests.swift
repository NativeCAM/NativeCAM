import Foundation
import Testing
@testable import CAMCore

/// #284: a rotary blank's length includes the part held in the chuck (`RotaryStock.chuckGrip`). X zero at the chuck end
/// is the jaw face, nothing is cut inside the jaws, and the collision checks put the chuck there. A rotary job won't
/// post until it's entered, since it's a measurement of how the blank is held. Edge cases are saved projects under
/// `Fixtures/chuck-grip/` (see its README).
struct ChuckGripTests {
    static let edgeCases = GoldenPostTests.fixtures.appendingPathComponent("chuck-grip")

    /// Loads an edge-case project. Update mode writes a missing one from `make`, but never replaces one.
    static func edgeCase(_ name: String, make: () -> Project) throws -> Project {
        let url = edgeCases.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: edgeCases, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "284C0000-0000-4000-8000-%012d", n))! }

    static let grip = 1.0.inch
    static let missing = "Enter Held in chuck"
    static let inJaws = "Cuts inside the chuck"

    static func errors(_ job: JobResult) -> [JobIssue] { job.issues.filter { $0.severity == .error } }
    static func jawErrors(_ job: JobResult) -> [JobIssue] { errors(job).filter { $0.message.hasPrefix(inJaws) } }

    /// A 2" square poplar bar, 12" long with `grip` of it in the chuck, rounded with the 1/4" end mill.
    static func rounding(_ name: String, grip: Double?, startX: Double? = nil) -> Project {
        var stock = Stock(materialName: "Poplar", materialKind: .softwood)
        stock.setRotary(RotaryStock(shape: .squareBar, diameter: 2.inch, length: 12.inch, chuckGrip: grip))
        var p = Project(name: name, displayUnits: .inch, stock: stock)
        p.machine.rotary = RotaryAxis()
        p.operations = [CAMOperation(id: id(1), name: "Round bar", kind: .rounding(RoundingParams(finishedDiameter: 1.75.inch, passDepth: 0.25.inch,
                                                                                                    startX: startX)),
                                     shapeIDs: [], tool: ToolLibrary.starter.tool(number: 1)!)]
        return p
    }

    /// The #169 spool (a 3D rotary rough and finish) with `grip` of its 220 mm blank in the chuck.
    static func spool(_ name: String, grip: Double?, start: Double = 20, fixtures: RotaryFixtures? = nil,
                      finishStart: Double? = nil, roughStart: Double? = nil) -> Project {
        var p = HolderCollisionCatalogTests.spool(name, rough: true, finishStickout: 1.25.inch, fixtures: fixtures, start: start)
        p.stock.rotary?.chuckGrip = grip
        for i in p.operations.indices {
            switch p.operations[i].kind {
            case var .rotaryRough(r): r.startX = roughStart; p.operations[i].kind = .rotaryRough(r)
            case var .rotaryFinish(f): f.startX = finishStart; p.operations[i].kind = .rotaryFinish(f)
            default: break
            }
        }
        return p
    }

    // MARK: Not entered

    /// A rotary job with no Held in chuck is refused, once, with what to do; its toolpaths are still made so it can be
    /// looked at. The rotary demos leave it unset (it's how the user holds the blank), so they open refused.
    @Test func aRotaryJobWithoutHeldInChuckIsRefused() throws {
        let p = try Self.edgeCase("grip-unset") { Self.rounding("Rounding, Held in chuck not entered", grip: nil) }
        #expect(p.stock.rotary?.chuckGrip == nil)
        let job = CAMEngine.generate(p)
        let missing = Self.errors(job).filter { $0.message.hasPrefix(Self.missing) }
        #expect(missing.count == 1, "\(job.issues.map(\.message))")
        #expect(missing.first?.operation == nil)
        #expect(missing.first?.message.contains("X zero is the jaw face") == true)
        #expect(!job.toolpaths.filter { !$0.isEmpty }.isEmpty)
        for demo in [Project.demoPawn(), Project.demoTableLeg()] {
            #expect(demo.stock.rotary?.chuckGrip == nil)
            #expect(CAMEngine.generate(demo).issues.contains { $0.severity == .error && $0.message.hasPrefix(Self.missing) })
        }
        // A flat job never asks.
        #expect(!CAMEngine.generate(Project.demoSign()).issues.contains { $0.message.hasPrefix(Self.missing) })
    }

    /// Entered as 0 (the length starts at the jaw face, as every job before #284 was read), the job posts byte for byte
    /// as before and the file's format doesn't rise; the setup sheet adds nothing.
    @Test func heldInChuckOfZeroPostsAsBefore() throws {
        let (p, toolpaths) = GoldenPostTests.rotaryJob(blank: RotaryStock(shape: .squareBar, diameter: 2.inch, length: 12.inch, chuckGrip: 0))
        try GoldenPostTests.check(GoldenPostTests.post(p, toolpaths), golden: "rotary-square-inch")
        let unset = GoldenPostTests.rotaryJob().0
        #expect(p.formatVersion == unset.formatVersion)
        #expect(p.formatVersion < RotaryStock.gripFormatVersion)
        #expect(p.stock.originPoint == unset.stock.originPoint)
    }

    @Test func heldInChuckOutOfRangeIsRefused() {
        for g in [-1.0, 12.inch] {
            let job = CAMEngine.generate(Self.rounding("Bad grip", grip: g))
            #expect(Self.errors(job).contains { $0.message.hasPrefix("Held in chuck") }, "\(g): \(job.issues.map(\.message))")
        }
    }

    // MARK: X zero

    /// X zero at the chuck end is the jaw face, so the blank's chuck end is at X = −grip; the middle is that of the part
    /// out of the jaws, and the tailstock end doesn't move.
    @Test func xZeroAtTheChuckEndIsTheJawFace() {
        var stock = Stock()
        stock.setRotary(RotaryStock(shape: .squareBar, diameter: 2.inch, length: 12.inch, chuckGrip: Self.grip))
        let c = stock.height / 2
        #expect(abs(stock.toWork(Vec3(Self.grip + 50, c, 0)).x - 50) < 1e-9)
        #expect(abs(stock.toWork(Vec3(0, c, 0)).x + Self.grip) < 1e-9)
        stock.xyOrigin = .center
        #expect(abs(stock.originPoint.x - (Self.grip + 12.inch) / 2) < 1e-9)
        stock.xyOrigin = .lowerRight
        #expect(abs(stock.originPoint.x - 12.inch) < 1e-9)
        #expect(RotaryOutput.xZero(stock) == "right end of the blank")
        stock.xyOrigin = .lowerLeft
        #expect(RotaryOutput.xZero(stock) == "jaw face, the left end of the blank out of the chuck")
    }

    /// The indexed golden job with an inch of its blank in the chuck: every X word is an inch less, and the header says
    /// where X zero is and how much is held.
    @Test func theIndexedJobPostsFromTheJawFace() throws {
        let (p, toolpaths) = GoldenPostTests.rotaryJob(blank: RotaryStock(shape: .squareBar, diameter: 2.inch, length: 12.inch,
                                                                         chuckGrip: Self.grip))
        let gcode = String(decoding: GoldenPostTests.post(p, toolpaths), as: UTF8.self)
        #expect(gcode.contains("X ZERO = JAW FACE, THE LEFT END OF THE BLANK OUT OF THE CHUCK"))
        #expect(gcode.contains("HELD IN CHUCK = 1.0000 in OF L"))
        // The slots start 100 mm along the blank: 3.9370 in from its end, 2.9370 in from the jaw face.
        #expect(gcode.contains("X2.937"), "\(gcode.prefix(1500))")
        #expect(!gcode.contains("X3.937"))
        #expect(p.formatVersion == RotaryStock.gripFormatVersion)
        try GoldenPostTests.check(GoldenPostTests.post(p, toolpaths), golden: "rotary-square-grip-inch")
    }

    // MARK: Nothing inside the jaws

    /// A rounding's default start is clear of the jaw face by the cutter's radius; started where it used to start (a
    /// radius from the blank's end), it's refused.
    @Test func aRoundingStartsAtTheJawFace() throws {
        let p = try Self.edgeCase("rounding-grip") { Self.rounding("Rounding, an inch in the chuck", grip: Self.grip) }
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(job.issues.map(\.message))")
        let tp = try #require(job.toolpaths.first)
        let ext = try #require(tp.cuttingExtents)
        #expect(ext.min.x >= Self.grip + tp.tool.radius - 1e-6, "\(ext.min.x)")
        #expect(ext.min.x <= Self.grip + tp.tool.radius + 1, "starts right at the jaw face")
        try GoldenPostTests.check(GoldenPostTests.post(p, job.toolpaths), golden: "rounding-grip-mach4")

        let planted = try Self.edgeCase("rounding-into-jaws") {
            Self.rounding("Rounding started inside the jaws", grip: Self.grip, startX: ToolLibrary.starter.tool(number: 1)!.radius)
        }
        let refused = CAMEngine.generate(planted)
        let jaws = Self.jawErrors(refused)
        #expect(jaws.count == 1 && jaws.first?.operation == "Round bar", "\(refused.issues.map(\.message))")
        #expect(jaws.first?.message.contains("1.0000 in") == true || jaws.first?.message.contains("1 in") == true,
                "\(jaws.first?.message ?? "")")
    }

    /// 3D rotary roughing and finishing default their start to the jaw face (and say the model starts too close to the
    /// chuck), and either one started inside the jaws is refused.
    @Test func threeDRotaryStartsAtTheJawFace() throws {
        let p = Self.spool("Spool, an inch in the chuck", grip: Self.grip, start: 8)
        let job = CAMEngine.generate(p)
        #expect(Self.jawErrors(job).isEmpty, "\(job.issues.map(\.message))")
        #expect(!Self.errors(job).contains { $0.message.hasPrefix(Self.missing) })
        for tp in job.toolpaths where !tp.isEmpty {
            let ext = try #require(tp.cuttingExtents)
            #expect(ext.min.x >= Self.grip + tp.tool.radius - 1e-6, "\(tp.name): \(ext.min.x)")
            #expect(tp.warnings.contains { $0.contains("too close to the chuck end") }, "\(tp.name): \(tp.warnings)")
        }
        let r = ToolLibrary.starter.tool(number: 1)!.radius
        let finish = try Self.edgeCase("rotary-finish-into-jaws") {
            Self.spool("Spool finish started inside the jaws", grip: Self.grip, start: 8, finishStart: 8)
        }
        let finishJob = CAMEngine.generate(finish)
        #expect(Self.jawErrors(finishJob).map(\.operation) == ["Finish spool"], "\(finishJob.issues.map(\.message))")
        let rough = Self.spool("Spool rough started inside the jaws", grip: Self.grip, start: 8, roughStart: r + 1)
        let roughJob = CAMEngine.generate(rough)
        #expect(Self.jawErrors(roughJob).map(\.operation) == ["Rough spool"], "\(roughJob.issues.map(\.message))")
    }

    /// Every other rotary toolpath (indexed 2.5D, wrapped 2.5D, flutes) is held to the same end check: for each saved
    /// rotary fixture, a grip that puts the jaw face just past where its first toolpath cuts refuses that toolpath,
    /// and a grip short of it doesn't.
    @Test func everyKindOfRotaryToolpathIsRefusedInsideTheJaws() throws {
        let names = ["restart/wrapped-rectangle", "restart/wrapped-rounding", "flute-reach/leg-flutes-after-finish"]
        var checked = 0
        for name in names {
            var p = try Project.decode(Data(contentsOf: GoldenPostTests.fixtures.appendingPathComponent(name + ".nativecam")))
            p.stock.rotary?.chuckGrip = 0
            let job = CAMEngine.generate(p)
            #expect(Self.jawErrors(job).isEmpty, "\(name)")
            guard let first = job.toolpaths.first(where: { !$0.isEmpty }), let ext = first.cuttingExtents else { continue }
            // The jaw face 1 mm past the cutter's edge at the toolpath's first cut.
            let face = ext.min.x - first.tool.radius + 1
            guard face > 0 else { continue }
            p.stock.rotary?.chuckGrip = face
            p.operations = p.operations.map { op in
                var op = op
                // Keep each toolpath where it was rather than letting its default start follow the jaw face.
                switch op.kind {
                case var .rounding(r) where r.startX == nil: r.startX = first.tool.radius; op.kind = .rounding(r)
                default: break
                }
                return op
            }
            let refused = CAMEngine.generate(p)
            #expect(Self.jawErrors(refused).contains { $0.operation == first.name || $0.operation?.hasPrefix(first.name) == true },
                    "\(name): \(refused.issues.map(\.message))")
            checked += 1
        }
        let (p, toolpaths) = GoldenPostTests.rotaryJob(blank: RotaryStock(shape: .squareBar, diameter: 2.inch, length: 12.inch,
                                                                         chuckGrip: 100))
        let op = CAMOperation(name: "Slot", kind: .profile(ProfileParams(side: .on, depth: DepthSettings(cutDepth: 3))), shapeIDs: [], tool: toolpaths[0].tool)
        let issues = CAMEngine.validate(toolpaths[0], operation: op, project: p, checkTravel: false)
        #expect(issues.contains { $0.severity == .error && $0.message.hasPrefix(Self.inJaws) }, "indexed: \(issues.map(\.message))")
        #expect(checked >= 2, "\(checked)")
    }

    // MARK: The chuck in the collision checks

    @Test func theChuckRunsBackFromTheJawFace() {
        let f = RotaryFixtures(chuckDiameter: 160, chuckLength: 60, headstockTop: 90, headstockLength: 120, noTailstock: true)
        let solids = f.solids(blankLength: 220, jawFace: 25)
        let chuck = solids.first { $0.name == "chuck" }, head = solids.first { $0.name == "headstock" }
        #expect(chuck?.x0 == -35 && chuck?.x1 == 25)
        #expect(head?.x0 == -155 && head?.x1 == -35)
        #expect(f.solids(blankLength: 220) == f.solids(blankLength: 220, jawFace: 0))
    }

    /// The spool 38 mm along its blank clears a chuck at the blank's end, but with 30 mm of the blank in the chuck the
    /// jaws are 8 mm from the model, and the collet nut hits them: the check finds it at the real jaw face.
    @Test func theHolderIsCaughtAtTheRealJaws() throws {
        let fixtures = RotaryFixtures(chuckDiameter: 160, chuckLength: 60, headstockTop: 90, headstockLength: 120, noTailstock: true)
        let p = try Self.edgeCase("holder-chuck-grip") {
            Self.spool("Spool beside a measured chuck, 30 mm held", grip: 30, start: 38, fixtures: fixtures)
        }
        let job = CAMEngine.generate(p)
        #expect(job.issues.contains { $0.severity == .error && $0.message.contains("the rotary's chuck") }, "\(job.issues.map(\.message))")
        #expect(Self.jawErrors(job).isEmpty)
        let atTheEnd = CAMEngine.generate(Self.spool("Spool, chuck at the blank's end", grip: 0, start: 38, fixtures: fixtures))
        #expect(!atTheEnd.issues.contains { $0.message.contains("the rotary's chuck") }, "\(atTheEnd.issues.map(\.message))")
    }

    // MARK: Format, setup sheet, restarts

    static func savedGripProject() -> Project {
        var p = Self.rounding("Held in chuck (format 34)", grip: Self.grip)
        p.stock.xyOrigin = .center
        return p
    }

    @Test func aSavedGripRoundTripsAndRaisesTheFormat() throws {
        let p = try GoldenPostTests.savedProject("chuck-grip-v34", make: Self.savedGripProject)
        #expect(p.formatVersion == 34)
        #expect(p == Self.savedGripProject())
        #expect(try Project.decode(p.encoded()) == p)
        #expect(p.stock.rotary?.chuckGrip == Self.grip)
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(job.issues.map(\.message))")
        try GoldenPostTests.check(GoldenPostTests.post(p, job.toolpaths), golden: "decoded-chuck-grip-v34")
    }

    @Test func theSetupSheetSaysWhereToZero() throws {
        let p = Self.rounding("Rounding", grip: Self.grip)
        let job = CAMEngine.generate(p)
        let html = SetupSheet.html(project: p, job: job)
        #expect(html.contains("<dt>Held in chuck</dt><dd>1.000 in of its length inside the jaws: zero X at the jaw face"), "\(html.count)")
        #expect(html.contains("X at the jaw face, the left end of the blank out of the chuck"))
        let unset = Self.rounding("Rounding", grip: nil)
        #expect(SetupSheet.html(project: unset, job: CAMEngine.generate(unset)).contains("<dt>Held in chuck</dt><dd class=\"error\">Not entered"))
        let zero = Self.rounding("Rounding", grip: 0)
        #expect(!SetupSheet.html(project: zero, job: CAMEngine.generate(zero)).contains("Held in chuck"))
    }

    /// A restart part way through a wrapped job held in the chuck repeats the full file's moves after the approach,
    /// A and the shifted X included.
    @Test func aRestartFromTheJawFaceMatchesTheFullFile() throws {
        let p = try RestartTests.fixture("wrapped-rectangle") { $0.stock.rotary?.chuckGrip = 5 }
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(job.issues.map(\.message))")
        let r = try RestartTests.restart(p, job: job, Restart.Request(start: .pass(2)))
        #expect(RestartTests.errors(r.issues).isEmpty)
        #expect(RestartTests.sameMovesAfterTheApproach(r, project: p).isEmpty)
    }
}
