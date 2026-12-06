import Foundation
import Testing
@testable import CAMCore

/// #250 PR 1: the deviation map on a rotary blank, for 3D rotary toolpaths, Turned Profiles and Rounding
/// (`DeviationTarget.buildRotary`), compared on the rotary simulation's own cells laid flat. Fixtures in
/// `Fixtures/deviation/rotary` (listed in its README); the command line's summary and JSON report are compared with
/// `Fixtures/golden/deviation-rotary-*`.
struct RotaryDeviationTests {
    static let dir = GoldenPostTests.fixtures.appendingPathComponent("deviation/rotary")

    /// The fixture `name`, written from `make` the first time goldens are updated.
    static func fixture(_ name: String, make: () throws -> Project) throws -> Project {
        let url = dir.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    static func copy(_ path: String) throws -> Project {
        try Project.decode(Data(contentsOf: GoldenPostTests.fixtures.appendingPathComponent(path + ".nativecam")))
    }

    static func pawn() throws -> Project { try fixture("pawn") { Project.demoPawn().heldAtJawFace() } }
    static func baluster() throws -> Project { try fixture("baluster") { try copy("turned-profile/baluster-round") } }
    static func tableLeg() throws -> Project { try fixture("table-leg") { try copy("turned-profile/table-leg-square-pommel") } }

    struct Compared {
        var grid: RadialGrid
        var target: DeviationTarget
        var map: DeviationMap
        var summary: DeviationMap.Summary
        var report: DeviationReport
    }

    /// Simulates `toolpaths` (the job's by default) round the blank and compares it with `p`'s design. `edit` changes
    /// the simulated blank before it's compared.
    static func compare(_ p: Project, toolpaths given: [Toolpath]? = nil, against: DeviationTarget.Against = .model,
                        edit: ((inout RadialGrid) -> Void)? = nil) throws -> Compared {
        let job = CAMEngine.generate(p)
        let toolpaths = given ?? job.toolpaths
        var session = SimulationSession(toolpaths: toolpaths, stock: p.stock, rapidRate: p.machine.rapidRateForEstimates,
                                        turnSpeed: p.machine.rotary?.drivenTurnSpeed)
        session.runToEnd()
        var grid = try #require(session.radialGrid)
        edit?(&grid)
        let target = try DeviationTarget.buildRotary(project: p, job: job, grid: grid, against: against)
        let flat = grid.unrolled
        let floor = DeviationMap.toleranceFloor(target: target, toolpaths: toolpaths, cellSize: flat.cellSize)
        let map = DeviationMap(grid: flat, target: target, tolerance: max(DeviationMap.defaultTolerance(p.displayUnits), floor))
        let report = DeviationReport(map: map, target: target, toleranceFloor: floor, toolpaths: toolpaths)
        return Compared(grid: grid, target: target, map: map, summary: map.summary(), report: report)
    }

    /// Lowers the simulated blank to `radius` round (x, degrees) over a few cells.
    static func dent(_ g: inout RadialGrid, x: Double, degrees: Double, to radius: Double, halfWidth: Int = 2) {
        guard let c0 = g.column(at: x) else { return }
        let j0 = g.row(atAngle: degrees * .pi / 180)
        for dj in -halfWidth...halfWidth {
            for dc in -halfWidth...halfWidth {
                let c = c0 + dc, j = (j0 + dj + g.rows) % g.rows
                guard c >= 0, c < g.columns else { continue }
                g.radii[j * g.columns + c] = min(g.radii[j * g.columns + c], Float(radius))
            }
        }
    }

    // MARK: Clean

    /// The baluster as cut: no gouge, and nearly all of it within tolerance (what's left is where a ball can't reach the
    /// foot of a wall). Nothing in the jaws is compared.
    @Test func theTurnedBalusterComparesClean() throws {
        let c = try Self.compare(Self.baluster())
        #expect(c.summary.gouges.isEmpty, "\(c.report.lines(units: .inch))")
        #expect(c.target.excludedCut == 0)
        #expect(Double(c.summary.within) / Double(c.summary.compared) > 0.9)
        let radial = try #require(c.target.radial)
        #expect(radial.jaws > 0)
        #expect(c.report.jaws == radial.jaws)
    }

    /// The target is the drawn profile, not the cutter's surface: at the middle of the bead it's the drawing's radius.
    @Test func aTurnedProfileIsComparedWithTheDrawing() throws {
        let p = try Self.baluster()
        let c = try Self.compare(p)
        let op = p.operations.first { if case .turning = $0.kind { true } else { false } }!
        guard case let .turning(params) = op.kind,
              case let .success(s) = TurningGenerator.surface(op: op, params: params, shapes: p.shapes(for: op), stock: p.stock,
                                                             machine: p.machine) else { Issue.record("no surface"); return }
        let x = (s.profile.minX + s.profile.maxX) / 2
        let col = try #require(c.grid.column(at: x))
        let i = c.target.index(col, c.grid.rows / 3)
        let drawn = try #require(s.profile.radius(at: c.grid.originX + Double(col) * c.grid.cellSize))
        #expect(abs(Double(c.target.z[i]) + c.grid.radius - drawn) < 1e-3)
    }

    /// The table leg's square pommel and its stubs are gouges only: none of the bar's corners read as left.
    @Test func thePommelAndStubsAreGougesOnly() throws {
        let c = try Self.compare(Self.tableLeg())
        #expect(c.summary.gouges.isEmpty)
        #expect(c.target.excludedCut == 0)
        let pommel = 1.5.inch + 0.5...4.3.inch - 0.5
        for (i, v) in c.map.values.enumerated() where !v.isNaN {
            let x = c.grid.originX + Double(i % c.grid.columns) * c.grid.cellSize
            if pommel.contains(x) { #expect(v <= 0, "pommel cell at X \(x) reads \(v) left") }
        }
    }

    /// The #331 measured-blank table leg compares clean too.
    @Test func theMeasuredBlankTableLegComparesClean() throws {
        let p = try Self.fixture("table-leg-2010") { try Self.copy("turned-profile-measured/table-leg-blank-2010") }
        let c = try Self.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(c.report.lines(units: .inch))")
        #expect(c.target.excludedCut == 0)
    }

    // MARK: Gouges

    /// A dent 0.5 mm into the bead is found first, at its X along the blank and its angle.
    @Test func aDentInTheTurnedPartIsFound() throws {
        let p = try Self.baluster()
        let op = p.operations.first { if case .turning = $0.kind { true } else { false } }!
        guard case let .turning(params) = op.kind,
              case let .success(s) = TurningGenerator.surface(op: op, params: params, shapes: p.shapes(for: op), stock: p.stock,
                                                             machine: p.machine) else { Issue.record("no surface"); return }
        let x = (s.profile.minX + s.profile.maxX) / 2
        let drawn = try #require(s.profile.radius(at: x))
        let c = try Self.compare(p) { Self.dent(&$0, x: x, degrees: 60, to: drawn - 0.5) }
        let g = try #require(c.report.gouges.first, "\(c.report.lines(units: .inch))")
        #expect(g.deviation < -0.3)
        #expect(abs(g.x - p.stock.workAlong(x)) < 1)
        #expect(abs((g.a ?? 0) - 60) < 2, "\(g)")
        #expect(c.report.hasGouge)
    }

    /// A dent into the square pommel is a gouge, though the pommel never reads as left.
    @Test func aDentInThePommelIsFound() throws {
        let c = try Self.compare(Self.tableLeg()) { Self.dent(&$0, x: 2.5.inch, degrees: 0, to: 1.inch - 1) }
        let g = try #require(c.report.gouges.first)
        #expect(abs(g.x - (2.5.inch - 0.75.inch)) < 1)
        #expect(abs(g.a ?? 99) < 2)
    }

    /// A finishing move planted 0.5 mm into the bead: found, and the toolpath that made it named.
    @Test func aPlantedFinishMoveIsFoundAndNamed() throws {
        let p = try Self.baluster()
        let job = CAMEngine.generate(p)
        var toolpaths = job.toolpaths
        let k = try #require(toolpaths.lastIndex { !$0.isEmpty })
        var tp = toolpaths[k]
        // The deepest feed point in the middle third of the blank, sent 0.5 mm deeper and back.
        var best: (i: Int, z: Double)?
        let mid = (p.stock.width / 3)...(2 * p.stock.width / 3)
        for (i, m) in tp.motions.enumerated() where m.kind == .feed && mid.contains(m.end.x) {
            if best == nil || m.end.z < best!.z { best = (i, m.end.z) }
        }
        let b = try #require(best)
        let e = tp.motions[b.i].end
        tp.motions.insert(contentsOf: [.feed(Vec3(e.x, e.y, e.z - 0.5), 100), .feed(e, 100)], at: b.i + 1)
        toolpaths[k] = tp
        let c = try Self.compare(p, toolpaths: toolpaths)
        let g = try #require(c.report.gouges.first, "\(c.report.lines(units: .inch))")
        #expect(g.deviation < -0.2)
        #expect(abs(g.x - p.stock.workAlong(e.x)) < 1.5, "\(g) vs X \(e.x)")
        #expect(g.toolpath == tp.name, "\(g)")
    }

    /// `flute-reach/leg-flutes-after-finish` with its flutes' ball let out 1.5" instead of 1", so the collet nut clears the
    /// blank past the leg's foot (#390): a job that posts, with no holder-collision error.
    static func legFlutes() throws -> Project {
        try fixture("leg-flutes") {
            var p = try copy("flute-reach/leg-flutes-after-finish")
            for k in p.operations.indices where p.operations[k].name == "Leg flutes" { p.operations[k].tool.stickout = 38.1 }
            return p
        }
    }

    /// The fluted leg is a job that posts: no errors (#390), so its deviation tests judge a file a person could run.
    @Test func theFlutedLegPosts() throws {
        let p = try Self.legFlutes()
        let job = CAMEngine.generate(p)
        #expect(!job.hasErrors, "\(job.issues.filter { $0.severity == .error }.map(\.message))")
        #expect(p.operations.first { $0.name == "Leg flutes" }?.tool.stickout == 38.1)
    }

    /// A 3D rotary finish with flutes wrapped round it after: the flutes are judged against their own ball's envelope
    /// round the axis (#250 PR 2b), grooved into the leg's target, so a correct job reads clean and nothing is left out.
    @Test func wrappedFlutesAreJudgedAgainstTheirOwnEnvelope() throws {
        let p = try Self.legFlutes()
        let c = try Self.compare(p)
        #expect(c.target.excludedCut == 0)
        #expect(c.target.designCells > 0)
        #expect(c.summary.gouges.isEmpty, "\(c.report.lines(units: .inch))")
        #expect(c.report.against == "model and 2.5D design")
        #expect(!c.report.lines(units: .inch).contains { $0.contains("Not compared") && $0.contains("wrapped") })
    }

    /// A dent between two flutes on the fluted leg is still found: the flutes' design doesn't swallow the circumference.
    @Test func aDentBetweenFlutesIsFound() throws {
        let p = try Self.legFlutes()
        // Flutes 1 and 2 are drawn at sheet Y 13.09 and 39.27 mm; between them is 26.18 mm, at the sheet's radius.
        let blank = try #require(p.stock.rotary)
        let degrees = (26.18 - p.stock.originPoint.y) / (blank.diameter / 2) * 180 / .pi
        let clean = try Self.compare(p)
        let x = 130.0
        let surface = try #require(clean.grid.column(at: x).map { clean.grid.radii[clean.grid.row(atAngle: degrees * .pi / 180) * clean.grid.columns + $0] })
        let c = try Self.compare(p) { Self.dent(&$0, x: x, degrees: degrees, to: Double(surface) - 1) }
        let g = try #require(c.report.gouges.first, "\(c.report.lines(units: .inch))")
        #expect(abs((g.a ?? 999) - degrees) < 3, "\(g) vs \(degrees)°")
    }

    /// The #348 tryout's case: a gouge just beside a flute's groove, where the flute's ball never reaches, is compared
    /// and found. The groove is about ±6.8° at the surface; PR 1's first mask hid about ±11°.
    @Test func aDentBesideAFluteIsFound() throws {
        let p = try Self.legFlutes()
        let clean = try Self.compare(p)
        let g0 = clean.grid
        // Flute 2 is drawn at sheet Y 39.27 mm.
        let flute = (39.269908169872416 - g0.centerY) / g0.radius * 180 / .pi
        let degrees = flute + 9.5, x = 150.0
        let c0 = try #require(g0.column(at: x))
        let surface = Double(g0.radii[g0.row(atAngle: degrees * .pi / 180) * g0.columns + c0])
        let c = try Self.compare(p) { Self.dent(&$0, x: x, degrees: degrees, to: surface - 0.5, halfWidth: 4) }
        let g = try #require(c.report.gouges.first, "\(c.report.lines(units: .mm))")
        #expect(abs((g.a ?? 999) - degrees) < 2, "\(g) vs \(degrees)° (flute at \(flute)°)")
        #expect(g.deviation < -0.3, "\(g)")
        // And nothing round the flutes is left out: since #250 PR 2b the grooves are judged against their design, not
        // masked (PR 1's mask, no wider than the grooves, came to under 23% of the way round).
        #expect(c.target.excludedCut == 0)
    }

    // MARK: A lower target never hides a gouge (#348 tryout)

    /// The pawn rounded to 30 mm, inside its Ø38 mm model: the Rounding cuts into the pawn, and that's a gouge, named.
    /// The model is the target there, not the Rounding's diameter.
    @Test func aRoundingCutInsideTheModelIsAGouge() throws {
        let c = try Self.compare(Self.copy("deviation/rotary/pawn-round-30"))
        let g = try #require(c.report.gouges.first, "\(c.report.lines(units: .mm))")
        #expect(g.deviation < -1, "\(g)")
        #expect(c.report.gouges.contains { $0.toolpath == "Round to 30 mm" }, "\(c.report.gouges)")
    }

    /// The baluster rounded to 40 mm before it's turned: the drawn beads are up to Ø45.7 mm, so the Rounding cuts them
    /// away, and that's a gouge against the drawing.
    @Test func aRoundingCutInsideTheTurnedProfileIsAGouge() throws {
        let c = try Self.compare(Self.copy("deviation/rotary/baluster-round-40"))
        let g = try #require(c.report.gouges.first, "\(c.report.lines(units: .mm))")
        #expect(g.deviation < -1, "\(g)")
        #expect(c.report.gouges.contains { $0.toolpath == "Round to 40 mm" }, "\(c.report.gouges)")
    }

    /// A second Turned Profile with the cove notched 1 mm deeper, run last: the outer drawing is the target, whatever
    /// the order, so the notch is a gouge, named.
    @Test func aLowerSecondProfileRunLastIsAGouge() throws {
        let c = try Self.compare(Self.copy("deviation/rotary/baluster-notched-last"))
        let g = try #require(c.report.gouges.first, "\(c.report.lines(units: .mm))")
        #expect(g.deviation < -0.5, "\(g)")
        #expect(g.toolpath?.hasPrefix("Notched turning") == true, "\(g)")
        let along = g.x
        #expect(along > 86 - 25.4 - 2 && along < 96 - 25.4 + 2, "\(g)")
    }

    /// The fix doesn't flag a Rounding that stays outside the design: the demo pawn's own 1.55" Rounding is clean, and
    /// its end band is said to be near an end of a Rounding, not of a 3D model.
    @Test func aRoundingOutsideTheDesignStaysClean() throws {
        let c = try Self.compare(Self.pawn())
        #expect(c.summary.gouges.isEmpty, "\(c.report.lines(units: .mm))")
        let only = try Self.compare(Self.fixture("pawn-rounding-only") { throw CocoaError(.fileNoSuchFile) })
        #expect(only.report.lines(units: .mm).contains { $0.contains("past the end of a 3D toolpath's model or a Rounding") })
    }

    /// Two Roundings over the same stretch, the second smaller (1.45" after 1.55"): a Rounding is material to take
    /// away, so the smaller is what's meant, and the job compares clean against it.
    @Test func aSecondSmallerRoundingIsTheTarget() throws {
        var p = try Self.fixture("pawn-rounding-only") { throw CocoaError(.fileNoSuchFile) }
        let k = try #require(p.operations.firstIndex { if case .rounding = $0.kind { $0.enabled } else { false } })
        var second = p.operations[k]
        second.id = UUID(uuidString: "176C0000-0000-4000-8000-0000000000C1")!
        second.name = "Round to 1.45\""
        guard case var .rounding(rp) = second.kind else { Issue.record("not a rounding"); return }
        rp.finishedDiameter = 1.45.inch
        second.kind = .rounding(rp)
        p.operations.insert(second, at: k + 1)
        let c = try Self.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(c.report.lines(units: .mm))")
        #expect(c.summary.within > 0)
    }

    // MARK: 3D rotary, Rounding and the axis along Y

    /// The demo pawn (rounding, then a 3D rotary finish) compares with no gouge.
    @Test func theDemoPawnComparesClean() throws {
        let c = try Self.compare(Self.pawn())
        #expect(c.summary.gouges.isEmpty, "\(c.report.lines(units: .inch))")
        #expect(c.target.excludedCut == 0)
        #expect(c.report.against == "model")
    }

    /// With the rotary along Y the comparison is the same, cell for cell.
    @Test func theAxisAlongYComparesTheSame() throws {
        let x = try Self.compare(Self.pawn())
        let y = try Self.compare(Self.fixture("pawn-along-y") {
            var p = try Self.pawn()
            p.machine.rotary?.alignment = .y
            return p
        })
        #expect(x.summary.compared == y.summary.compared)
        #expect(x.summary.gouged == y.summary.gouged && x.summary.left == y.summary.left)
    }

    /// Rounding alone: its diameter, leftover and gouge both counted.
    @Test func roundingAloneComparesWithItsDiameter() throws {
        let p = try Self.fixture("pawn-rounding-only") {
            var p = try Self.pawn()
            for i in p.operations.indices { if case .rounding = p.operations[i].kind {} else { p.operations[i].enabled = false } }
            return p
        }
        let c = try Self.compare(p)
        #expect(c.report.against == "rounding")
        #expect(c.target.excludedCut == 0)
        #expect(c.summary.gouges.isEmpty, "\(c.report.lines(units: .inch))")
        #expect(c.summary.within > 0)
    }

    // MARK: Refusals

    /// A wrapped job of only V-carves has nothing the map judges round the blank (decision P4): refused, with the reason.
    /// One with a pocket is compared (`RotaryWrappedDeviationTests`). A job of indexed faces alone is compared on its faces
    /// (`RotaryFaceDeviationTests`), but not round the blank.
    @Test func aWrappedJobOfOnlyVCarvesIsRefused() throws {
        var p = try Self.copy("restart/wrapped-rectangle")
        #expect(DeviationTarget.refusal(for: p) == nil)
        p.operations[0].kind = .vcarve(VCarveParams())
        p.operations[0].tool = ToolLibrary.starter.tool(number: 5)!
        #expect(DeviationTarget.refusal(for: p) == .rotary)
        #expect(throws: DeviationTarget.Refusal.rotary) {
            _ = try DeviationTarget.buildRotary(project: p, job: CAMEngine.generate(p),
                                                grid: RadialGrid(stock: p.stock, cellSize: nil, maxCells: 10_000))
        }
        let indexed = try Self.copy("projects/rotary-by-hand-v4")
        #expect(DeviationTarget.refusal(for: indexed) == nil)
        #expect(throws: DeviationTarget.Refusal.rotary) {
            _ = try DeviationTarget.buildRotary(project: indexed, job: CAMEngine.generate(indexed),
                                                grid: RadialGrid(stock: indexed.stock, cellSize: nil, maxCells: 10_000))
        }
        #expect(DeviationTarget.Refusal.rotary.description.contains("not wrapped V-carves, prisms, chamfers or edge profiles, or a 3D toolpath on a face yet"))
    }

    // MARK: The command line

    @Test(.enabled(if: CLIImportTests.cliBuilt)) func theSummaryAndReportOfTheTurnedBaluster() throws {
        _ = try Self.baluster()
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("rotary-deviation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let t = try CLIImportTests.run(["sim", "deviation/rotary/baluster.nativecam", "--deviation", "--fail-on-gouge",
                                        "--deviation-report", "<out>/b.json", "--deviation-png", "<out>/b.png"], out: out)
        #expect(t.status == 0, "\(t.text)")
        try CLIImportTests.checkText(DeviationTests.scrubbed(t.text), golden: "deviation-rotary-baluster-cli.txt")
        try CLIImportTests.checkText(String(decoding: Data(contentsOf: out.appendingPathComponent("b.json")), as: UTF8.self),
                                     golden: "deviation-rotary-baluster.json")
        #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("b.png").path))
    }

    /// A rotary G-code file can't be compared until `sim` simulates it round the blank (#342): refused, exit 1.
    @Test(.enabled(if: CLIImportTests.cliBuilt)) func aRotaryGCodeFileIsRefused() throws {
        _ = try Self.baluster()
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("rotary-deviation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let t = try CLIImportTests.run(["sim", "golden/turned-baluster-mach4.tap", "--project", "deviation/rotary/baluster.nativecam",
                                        "--deviation"], out: out)
        #expect(t.status == 1)
        #expect(t.text.contains("#342"), "\(t.text)")
    }
}
