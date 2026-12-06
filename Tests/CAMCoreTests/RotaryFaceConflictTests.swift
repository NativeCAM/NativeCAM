import Foundation
import Testing
@testable import CAMCore

/// #378: where a rotary job's passes round the blank meet its indexed faces. A pass round the blank that cuts below
/// its own design over a face's cuts reads as a gouge round the blank; a face's cut the round design removes, entirely
/// or in part, is reported as a design conflict, not a gouge (`DeviationFaceConflicts.swift`).
///
/// Fixtures: `deviation/rotary/baluster-pin-holes` (the pin holes on the turned shoulder, cutting into it: #392),
/// `deviation/rotary/baluster-pin-holes-in-air` (the holes as they were, ending above the turned neck),
/// `deviation/rotary/baluster-pin-holes-round-deep` (a Rounding 1 mm inside the drawn shoulder, over the holes),
/// `deviation/indexed/square-bar-rounding-48` (a Rounding through the edges of the faces' V-carved panels) and
/// `deviation/indexed/square-bar-rounding-50-8` (rounded to the bar's inscribed circle).
struct RotaryFaceConflictTests {
    static func balusterPinHoles() throws -> Project { try RotaryDeviationTests.copy("deviation/rotary/baluster-pin-holes") }
    static func inAir() throws -> Project { try RotaryDeviationTests.copy("deviation/rotary/baluster-pin-holes-in-air") }

    /// The baluster with a Rounding 1 mm (radius) inside its drawn shoulder, over the pin holes, run first.
    static func roundDeep() throws -> Project {
        try RotaryDeviationTests.fixture("baluster-pin-holes-round-deep") {
            var p = try balusterPinHoles()
            let tool = try #require(ToolLibrary.starter.tool(number: 1))
            let shoulder = try #require(shoulderRadius(p))
            p.operations.insert(CAMOperation(name: "Round the shoulder", kind: .rounding(RoundingParams(
                finishedDiameter: 2 * (shoulder - 1), startX: 54, endX: 62)), shapeIDs: [], tool: tool), at: 0)
            return p
        }
    }

    /// The square bar rounded to `diameter` before its faces are cut, on a rotary axis the controller drives (a
    /// Rounding turns the blank while it cuts, which can't be done by hand).
    static func squareBar(rounded diameter: Double, name: String) throws -> Project {
        try RotaryFaceDeviationTests.fixture(name) {
            var p = try RotaryFaceDeviationTests.squareBar()
            p.machine.rotary?.turnsByHand = false
            let tool = try #require(ToolLibrary.starter.tool(number: 1))
            p.operations.insert(CAMOperation(name: "Round to \(diameter)", kind: .rounding(RoundingParams(finishedDiameter: diameter,
                passDepth: 3)), shapeIDs: [], tool: tool), at: 0)
            return p
        }
    }

    static func rounding48() throws -> Project { try squareBar(rounded: 48, name: "square-bar-rounding-48") }
    static func rounding508() throws -> Project { try squareBar(rounded: 50.8, name: "square-bar-rounding-50-8") }

    /// The drawn profile's radius at the pin holes' X.
    static func shoulderRadius(_ p: Project) -> Double? {
        guard let op = p.operations.first(where: { if case .turning = $0.kind { true } else { false } }),
              case let .turning(params) = op.kind,
              case let .success(s) = TurningGenerator.surface(op: op, params: params, shapes: p.shapes(for: op), stock: p.stock,
                                                             machine: p.machine),
              let hole = p.shapes.first(where: { $0.name == "Circle" }) else { return nil }
        return s.profile.radius(at: hole.position.x)
    }

    static func holeDepth(_ p: Project) throws -> Double {
        let op = try #require(p.operations.first { $0.name == "Pin holes" })
        guard case let .drill(d) = op.kind else { throw CocoaError(.fileReadCorruptFile) }
        return d.depth
    }

    // MARK: The fixture (#392)

    /// The baluster's pin holes now sit on its turned shoulder and end well inside it; the in-air copy is the fixture
    /// as it was, its holes ending above the turned neck. Otherwise the two are the same job.
    @Test func thePinHolesCutIntoTheTurnedPart() throws {
        let p = try Self.balusterPinHoles()
        let blank = try #require(p.stock.rotary)
        let shoulder = try #require(Self.shoulderRadius(p))
        let bottom = blank.radius - (try Self.holeDepth(p))
        #expect(bottom < shoulder - 5, "hole bottom at radius \(bottom), shoulder \(shoulder)")
        let air = try Self.inAir()
        let neck = try #require(Self.shoulderRadius(air))
        let airBottom = blank.radius - (try Self.holeDepth(air))
        #expect(airBottom > neck, "the in-air holes end at radius \(airBottom), neck \(neck)")
        var moved = air
        for k in moved.shapes.indices where moved.shapes[k].name == "Circle" { moved.shapes[k].position.x = 58.42 }
        #expect(moved.shapes == p.shapes && moved.operations == p.operations && moved.stock == p.stock)
    }

    /// Correct: no gouge and no conflict.
    @Test func theBalusterWithPinHolesIsClean() throws {
        let c = try RotaryFaceDeviationTests.compare(Self.balusterPinHoles())
        #expect(c.report.gougeClusters == 0, "\(c.report.lines(units: .mm))")
        #expect(c.job.faceConflicts.isEmpty, "\(c.job.faceConflicts)")
        #expect(c.report.faceConflicts == nil)
    }

    // MARK: Design conflicts

    /// Holes that end above the turned neck cut nothing: each face's holes are named, entirely removed, by the turning.
    /// It's not a gouge.
    @Test func holesTheTurningRemovesAreAConflict() throws {
        let c = try RotaryFaceDeviationTests.compare(Self.inAir())
        #expect(c.report.gougeClusters == 0, "\(c.report.lines(units: .mm))")
        let conflicts = c.job.faceConflicts
        #expect(conflicts.map(\.face) == [0, 90, 180, 270], "\(conflicts)")
        #expect(conflicts.allSatisfy { $0.entire && $0.toolpath == "Pin holes" && $0.by == "the turning" }, "\(conflicts)")
        let text = c.report.lines(units: .mm)
        #expect(text.contains("[warning] Design conflict: \"Pin holes\" on the face at 90° — the turning removes this cut entirely; it cuts nothing"),
                "\(text)")
        let json = try JSONDecoder().decode(DeviationReport.self, from: c.report.json())
        #expect(json.faceConflicts?.count == 4 && json.faceConflicts?.first?.share == 1)
    }

    /// A Rounding through the edges of the faces' V-carved panels removes part of each: named with the share, under 100%.
    @Test func aRoundingThroughAPanelIsAPartConflict() throws {
        let c = try RotaryFaceDeviationTests.compare(Self.rounding48())
        #expect(c.report.gougeClusters == 0, "\(c.report.lines(units: .mm))")
        let parts = c.job.faceConflicts.filter { !$0.entire }
        #expect(!parts.isEmpty, "\(c.job.faceConflicts)")
        #expect(parts.allSatisfy { $0.share >= FaceConflict.threshold && $0.share < 0.999 && $0.by == "the rounding" })
        let p = try #require(parts.first)
        #expect(c.report.lines(units: .mm).contains("[warning] Design conflict: \"\(p.toolpath)\" on the face at "
            + "\(RotaryIndex.label(p.face)) — the rounding removes \(Int((p.share * 100).rounded()))% of this cut"))
    }

    /// The square bar's faces alone, and rounded only at its corners: no conflict.
    @Test func noConflictWhereNothingRoundMeetsAFacesCut() throws {
        #expect(try RotaryFaceDeviationTests.compare(RotaryFaceDeviationTests.squareBar()).job.faceConflicts.isEmpty)
        let corners = try RotaryFaceDeviationTests.compare(Self.squareBar(rounded: 56, name: "square-bar-rounding-56"))
        #expect(corners.job.faceConflicts.isEmpty, "\(corners.job.faceConflicts)")
        #expect(corners.report.gougeClusters == 0, "\(corners.report.lines(units: .mm))")
    }

    /// Under the threshold isn't reported; the line rounds the share, and its verb agrees with what's cut round the blank.
    @Test func theLineAndTheThreshold() {
        let c = FaceConflict(face: 90, toolpath: "Pocket", share: 0.537, by: "the rounding")
        #expect(c.line == "\"Pocket\" on the face at 90° — the rounding removes 54% of this cut")
        #expect(FaceConflict(face: 0, toolpath: "Holes", share: 1, by: "the turning").line.hasSuffix("removes this cut entirely; it cuts nothing"))
        #expect(FaceConflict(face: 0, toolpath: "Holes", share: 1, by: "the passes round the blank").line
            == "\"Holes\" on the face at 0° — the passes round the blank remove this cut entirely; it cuts nothing")
        #expect(FaceConflict.threshold == 0.01 && FaceConflict.minimumCells == 10)
    }

    /// A cut's rim, the cells beside its wall or edge, isn't counted (#396 tryout: a one-cell rim row read as a 3%
    /// conflict): a ray straight down the face meets the floor of a 10 mm pocket a cell in from its wall, but not on
    /// its edge row.
    @Test func theRimOfACutIsNotCounted() {
        let n = 41, cell = 0.5
        var z = [Float](repeating: 0, count: n * n)
        for r in 10...30 { for c in 10...30 { z[r * n + c] = -3 } }
        let t = DeviationTarget(columns: n, rows: n, cellSize: cell, origin: Vec2(0, -10), z: z,
                                cosine: [Float](repeating: 1, count: n * n), kind: [DeviationTarget.Kind](repeating: .part, count: n * n),
                                against: .model, excludedCut: 0, designCells: n * n, hasModel: false, tools: [], slopeFloor: 0)
        func at(column c: Int) -> Double? {
            DeviationTarget.faceCutRadius(t, x: Double(c) * cell, theta: 0, alpha: 0, outer: 25, top: 25, centreY: 0)
        }
        #expect(at(column: 20).map { abs($0 - 22) < 1e-9 } == true, "\(String(describing: at(column: 20)))")
        #expect(at(column: 11).map { abs($0 - 22) < 1e-9 } == true)
        #expect(at(column: 10) == nil, "the pocket's edge column is its rim")
        #expect(at(column: 9) == nil, "outside the pocket: the face's top")
    }

    /// Rounded just past the inscribed circle (Ø52), the bar's corners come off over a thin edge of each panel: under
    /// the minimum, not reported.
    @Test func aSliverAtACutsEdgeIsNotAConflict() throws {
        var p = try RotaryFaceDeviationTests.squareBar()
        p.machine.rotary?.turnsByHand = false
        p.operations.insert(CAMOperation(name: "Round to 52", kind: .rounding(RoundingParams(finishedDiameter: 52, passDepth: 3)),
                                         shapeIDs: [], tool: try #require(ToolLibrary.starter.tool(number: 1))), at: 0)
        let c = try RotaryFaceDeviationTests.compare(p)
        #expect(c.job.faceConflicts.allSatisfy { $0.share >= FaceConflict.threshold }, "\(c.job.faceConflicts)")
        #expect(c.job.faceConflicts.isEmpty, "\(c.job.faceConflicts)")
    }

    // MARK: A pass round the blank that cuts too deep over a face

    /// The square bar rounded to its inscribed circle, with the Rounding's toolpath generated 1 mm (radius) too deep:
    /// right over the faces' pockets, a gouge round the blank, named, so `--fail-on-gouge` exits 1.
    @Test func aRoundingTooDeepOverAFaceIsAGouge() throws {
        let p = try Self.rounding508()
        var wrong = p
        let k = try #require(wrong.operations.firstIndex { if case .rounding = $0.kind { true } else { false } })
        guard case var .rounding(r) = wrong.operations[k].kind else { return }
        r.finishedDiameter = 50.8 - 2
        wrong.operations[k].kind = .rounding(r)
        let c = try RotaryFaceDeviationTests.compare(p, toolpaths: CAMEngine.generate(wrong).toolpaths)
        #expect(c.report.hasGouge)
        let round = try #require(c.sections.first { $0.face == nil })
        let g = try #require(round.gouges.first, "\(c.report.lines(units: .mm))")
        #expect(g.deviation < -0.8, "\(g)")
        #expect(g.toolpath == "Round to 50.8", "\(g)")
        #expect(c.sections.filter { $0.face != nil }.allSatisfy { $0.gougeClusters == 0 })
    }

    /// The baluster turned from a profile drawn 1 mm lower over its shoulder, where the pin holes are: a gouge round the
    /// blank at the holes' X.
    @Test func aTurningTooDeepOverAFaceIsAGouge() throws {
        let p = try Self.balusterPinHoles()
        var wrong = p
        let k = try #require(wrong.shapes.firstIndex { $0.name == "Profile" })
        guard case var .paths(paths) = wrong.shapes[k].kind else { return }
        for i in paths.indices {
            for j in paths[i].points.indices where paths[i].points[j].x > 50 && paths[i].points[j].x < 67 { paths[i].points[j].y -= 1 }
        }
        wrong.shapes[k].kind = .paths(paths)
        let c = try RotaryFaceDeviationTests.compare(p, toolpaths: CAMEngine.generate(wrong).toolpaths)
        #expect(c.report.hasGouge)
        let round = try #require(c.sections.first { $0.face == nil })
        let g = try #require(round.gouges.first, "\(c.report.lines(units: .mm))")
        #expect(g.deviation < -0.8, "\(g)")
        #expect(abs(g.x - p.stock.workAlong(58.42)) < 9, "\(g)")
    }

    /// From a project: a Rounding 1 mm inside the drawn shoulder, over the pin holes, is a gouge round the blank.
    @Test func aRoundingInsideTheShoulderIsAGouge() throws {
        let c = try RotaryFaceDeviationTests.compare(Self.roundDeep())
        let round = try #require(c.sections.first { $0.face == nil })
        let g = try #require(round.gouges.first, "\(c.report.lines(units: .mm))")
        #expect(g.deviation < -0.8 && g.toolpath == "Round the shoulder", "\(g)")
        #expect(c.job.faceConflicts.isEmpty, "\(c.job.faceConflicts)")
    }

    // MARK: The command line

    /// `sim --deviation --fail-on-gouge` exits 1 on the Rounding inside the shoulder; the in-air holes print their
    /// conflicts (golden) and exit 0, and the JSON lists them.
    @Test(.enabled(if: CLIImportTests.cliBuilt)) func theCommandLine() throws {
        _ = try Self.roundDeep()
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("face-conflicts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let deep = try CLIImportTests.run(["sim", "deviation/rotary/baluster-pin-holes-round-deep.nativecam", "--deviation",
                                           "--fail-on-gouge"], out: out)
        #expect(deep.status == 1 && deep.text.contains("cut deepest by \"Round the shoulder\""), "\(deep.text)")
        let air = try CLIImportTests.run(["sim", "deviation/rotary/baluster-pin-holes-in-air.nativecam", "--deviation", "--fail-on-gouge",
                                          "--deviation-report", "<out>/a.json"], out: out)
        #expect(air.status == 0, "\(air.text)")
        try CLIImportTests.checkText(DeviationTests.scrubbed(air.text), golden: "deviation-indexed-conflicts-cli.txt")
        let json = try JSONDecoder().decode(DeviationReport.self, from: Data(contentsOf: out.appendingPathComponent("a.json")))
        #expect(json.faceConflicts?.map(\.face) == [0, 90, 180, 270])
    }
}
