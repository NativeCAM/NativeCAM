import Foundation
import Testing
@testable import CAMCore

/// #250 PR 2a: the deviation map on a rotary job's indexed faces (`DeviationTarget.buildFace`, `DeviationJob`). Each
/// face is compared on its own grid as a flat job is, and the report has a section per grid. Fixtures in
/// `Fixtures/deviation/indexed` (listed in its README); the command line's summary and JSON report are compared with
/// `Fixtures/golden/deviation-indexed-*`.
struct RotaryFaceDeviationTests {
    static let dir = GoldenPostTests.fixtures.appendingPathComponent("deviation/indexed")

    /// The fixture `name`, written from `make` the first time goldens are updated.
    static func fixture(_ name: String, make: () throws -> Project) throws -> Project {
        let url = dir.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    /// A square bar with a pocket, holes and a V-carved panel on each of four faces (`projects/rotary-by-hand-v4`),
    /// held at its jaw face.
    static func squareBar() throws -> Project {
        try fixture("square-bar-faces") { try RotaryDeviationTests.copy("projects/rotary-by-hand-v4").heldAtJawFace() }
    }

    /// The square bar with its pocket, holes and panel on three faces only, and a flute cut by a flat end mill alone on
    /// the face at 270°: nothing there the map judges.
    static func flatFluteAt270() throws -> Project {
        try fixture("square-bar-flat-flute-270") {
            var p = try squareBar()
            for i in p.operations.indices { p.operations[i].indexAngles = [0, 90, 180] }
            guard var op = p.operations.first(where: { if case .pocket = $0.kind { true } else { false } }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            op.id = UUID()
            op.name = "Flat flute"
            op.kind = .fluting(FlutingParams(depth: 2, rampLength: 5))
            op.tool.shape = .flatEndMill
            op.indexAngles = [270]
            p.operations.append(op)
            return p
        }
    }

    struct Compared {
        var job: DeviationJob
        var sections: [DeviationReport]
        var maps: [DeviationMap]
        var report: DeviationReport
    }

    /// Simulates `toolpaths` (the job's by default) and compares every grid with `p`'s design. `edit` changes a face's
    /// simulated grid (by its angle) before it's compared.
    static func compare(_ p: Project, toolpaths given: [Toolpath]? = nil,
                        edit: ((Double, inout HeightGrid) -> Void)? = nil) throws -> Compared {
        let job = CAMEngine.generate(p)
        let toolpaths = given ?? job.toolpaths
        var session = SimulationSession(toolpaths: toolpaths, stock: p.stock, rapidRate: p.machine.rapidRateForEstimates,
                                        turnSpeed: p.machine.rotary?.drivenTurnSpeed)
        session.runToEnd()
        var faces: [(angle: Double, grid: HeightGrid)] = []
        for (i, a) in session.faceAngles.enumerated() {
            var g = session.grid(face: i)
            edit?(a, &g)
            faces.append((a, g))
        }
        // The job's own toolpaths name the moves, as the command line does; a planted move is in `toolpaths`.
        var named = job
        named.toolpaths = toolpaths
        let dj = try DeviationJob.rotary(project: p, job: named, radial: session.radialGrid, faces: faces)
        let floors = dj.sections.map { DeviationMap.toleranceFloor(target: $0.target, toolpaths: $0.toolpaths, cellSize: $0.grid.cellSize) }
        let tolerance = max(DeviationMap.defaultTolerance(p.displayUnits), floors.max() ?? 0)
        var maps: [DeviationMap] = [], reports: [DeviationReport] = []
        for (k, s) in dj.sections.enumerated() {
            let map = DeviationMap(grid: s.grid, target: s.target, tolerance: tolerance)
            maps.append(map)
            reports.append(DeviationReport(map: map, target: s.target, toleranceFloor: floors[k], toolpaths: s.toolpaths, face: s.face))
        }
        let report = DeviationReport(sections: reports, uncomparedFaces: dj.uncomparedFaces,
                                     uncomparedFaceToolpaths: dj.uncomparedFaceToolpaths,
                                     uncomparedRoundToolpaths: dj.uncomparedRoundToolpaths, faceConflicts: dj.faceConflicts)
        return Compared(job: dj, sections: reports, maps: maps, report: report)
    }

    /// Lowers face grid cells within `half` of `p` to `z`.
    static func dent(_ g: inout HeightGrid, at p: Vec2, to z: Float, half: Double = 0.6) {
        for r in 0..<g.rows {
            for c in 0..<g.columns {
                let q = Vec2(g.origin.x + Double(c) * g.cellSize, g.origin.y + Double(r) * g.cellSize)
                if abs(q.x - p.x) <= half && abs(q.y - p.y) <= half { g.heights[g.index(c, r)] = min(g.heights[g.index(c, r)], z) }
            }
        }
    }

    /// A point on the bar's face clear of every cut: the material top beside the pocket (a keep band).
    static func besideThePocket(_ p: Project) throws -> Vec2 {
        let pocket = try #require(p.operations.first { if case .pocket = $0.kind { true } else { false } })
        let box = p.shapes(for: pocket).flatMap { $0.polylines(tolerance: 0.01) }.reduce(Rect2.empty) { $0.union($1.bounds) }
        // 1 mm outside the pocket's left wall, at its middle: inside the keep band (a bit's diameter, at least 2 mm).
        return Vec2(box.min.x - 1, (box.min.y + box.max.y) / 2)
    }

    // MARK: Clean

    /// The four faces as cut: every face compared, no gouge, and the face-overlap limit said on a clean result.
    @Test func theSquareBarsFacesCompareClean() throws {
        let p = try Self.squareBar()
        #expect(DeviationTarget.refusal(for: p) == nil)
        let c = try Self.compare(p)
        #expect(c.job.sections.map(\.face) == [0, 90, 180, 270])
        #expect(c.report.gougeClusters == 0, "\(c.report.lines(units: .mm))")
        #expect(c.report.compared == c.sections.reduce(0) { $0 + $1.compared })
        for s in c.sections { #expect(s.compared > 0 && s.design == s.compared) }
        let text = c.report.lines(units: .mm)
        #expect(text.contains { $0.hasPrefix("Each face is compared with its own toolpaths' design only") })
        #expect(text.contains { $0.contains("doesn't check that A turns the way your machine does") })
        #expect(c.report.indexedToolpaths == nil && c.report.uncomparedFaces == nil)
    }

    // MARK: Gouges

    /// A dent beside the pocket on each face is found on that face, and only there.
    @Test func aDentOnEachFaceIsFoundOnItsFace() throws {
        let p = try Self.squareBar()
        let at = try Self.besideThePocket(p)
        for angle in [0.0, 90, 180, 270] {
            let c = try Self.compare(p) { a, g in if a == angle { Self.dent(&g, at: at, to: -1) } }
            let hit = try #require(c.report.gouges.first, "no gouge planted on face \(angle)")
            #expect(hit.face == angle && hit.deviation < -0.9)
            #expect(abs(hit.x - at.x) < 1 && abs(hit.y - at.y) < 1)
            #expect(c.sections.filter { $0.gougeClusters > 0 }.map(\.face) == [angle])
        }
    }

    /// A plunge added to the 90° face's pocket toolpath shows as a gouge on that face, named with its move.
    @Test func aPlantedPlungeOnAFaceIsFoundAndNamed() throws {
        let p = try Self.squareBar()
        let job = CAMEngine.generate(p)
        let index = try #require(job.toolpaths.firstIndex { $0.indexAngle.map(RotaryIndex.normalized) == 90 && $0.name.contains("Mortise") })
        let at = try Self.besideThePocket(p)
        let (toolpaths, move) = DeviationTests.planted(job.toolpaths, index: index, at: at, z: -2)
        let c = try Self.compare(p, toolpaths: toolpaths)
        let hit = try #require(c.report.gouges.first)
        #expect(hit.face == 90 && hit.toolpath == job.toolpaths[index].name && hit.move == move, "\(hit)")
        #expect(c.report.lines(units: .mm).contains { $0.contains("on the face at 90°") })
    }

    // MARK: What isn't compared

    /// A face with nothing the map judges (a flat end mill's flute) is said, with how many toolpaths cut it; the other
    /// faces are still compared.
    @Test func aFaceWithNothingJudgedIsSaid() throws {
        let p = try Self.flatFluteAt270()
        let c = try Self.compare(p)
        #expect(c.job.sections.map(\.face) == [0, 90, 180])
        #expect(c.report.uncomparedFaces == [270] && (c.report.indexedToolpaths ?? 0) > 0)
        #expect(c.report.lines(units: .mm).contains { $0.hasPrefix("Not compared: what") && $0.contains("on the face at 270°") })
    }

    /// The turned baluster with pin holes on four faces: the turned part round the blank and each face, a section
    /// each, the blank's section first; no indexed toolpath is left uncompared.
    @Test func aTurnedPartWithFacesHasASectionEach() throws {
        let p = try RotaryDeviationTests.copy("deviation/rotary/baluster-pin-holes")
        let c = try Self.compare(p)
        #expect(c.job.sections.map(\.face) == [nil, 0, 90, 180, 270])
        #expect(c.report.indexedToolpaths == nil && c.report.hidden != nil)
        #expect(c.report.gougeClusters == 0, "\(c.report.lines(units: .mm))")
        let text = c.report.lines(units: .mm)
        #expect(text.contains("Round the blank:") && text.contains("Face at 90°:"))
        #expect(!text.contains { $0.contains("indexed-face toolpath") })
    }

    /// A face whose only toolpaths are 3D (a relief roughed and finished on the face at 0°) isn't compared yet, and
    /// says why; the job is refused when nothing else is compared.
    @Test func a3DToolpathOnAFaceIsNotComparedYet() throws {
        var p = try DeviationTests.relief()
        p.stock.rotary = RotaryStock(chuckGrip: 0)
        #expect(DeviationTarget.faceAngles(p) == [0])
        #expect(DeviationTarget.faceHas3D(p, angle: 0) && !DeviationTarget.faceComparable(p, angle: 0))
        #expect(DeviationTarget.refusal(for: p) == .rotary)
        let report = DeviationReport(sections: try Self.compare(Self.squareBar()).sections, uncomparedFaces: [270], faces3D: [270],
                                     uncomparedFaceToolpaths: 2)
        #expect(report.lines(units: .mm).contains { $0.contains("a 3D toolpath on a face isn't compared yet, nor anything else on that face: 270°") })
    }

    /// The operations a face is compared with are the ones whose toolpaths the job put on that face, as the simulation
    /// carves them: the rule worked out from kinds and angles (`refusal(for:)` has no job) agrees on every rotary fixture
    /// with faces.
    @Test func eachFacesOperationsAreTheOnesItsToolpathsComeFrom() throws {
        let names = ["deviation/indexed/square-bar-faces", "deviation/indexed/square-bar-flat-flute-270",
                     "deviation/rotary/baluster-pin-holes", "projects/rotary-by-hand-v4"]
        for name in names {
            let p = try RotaryDeviationTests.copy(name)
            let job = CAMEngine.generate(p)
            let angles = Set(job.toolpaths.filter { $0.wrapDiameter == nil && !$0.isEmpty }.map { RotaryIndex.normalized($0.indexAngle ?? 0) })
            #expect(Set(DeviationTarget.faceAngles(p)) == angles, "\(name)")
            for a in angles {
                let fromToolpaths = Set(DeviationTarget.faceToolpaths(job.toolpaths, angle: a).filter { !$0.isEmpty }.map(\.sourceOperationID))
                let byRule = Set(try #require(DeviationTarget.faceProject(p, angle: a)).operations.map(\.id))
                #expect(fromToolpaths == byRule, "\(name) at \(a)°")
            }
        }
    }

    /// Round the blank, a spot is named only from the wrapped toolpaths: an indexed toolpath's face XY isn't the
    /// unrolled sheet's.
    @Test func theBlanksSectionNamesOnlyWrappedToolpaths() throws {
        let p = try RotaryDeviationTests.copy("deviation/rotary/baluster-pin-holes")
        let c = try Self.compare(p)
        let round = try #require(c.job.sections.first { $0.face == nil })
        #expect(!round.toolpaths.isEmpty && round.toolpaths.allSatisfy { $0.wrapDiameter != nil })
    }

    // MARK: The picture

    /// The PNG stacks a labelled strip per grid over one legend; a job on one grid draws exactly as before.
    @Test func thePictureHasAStripPerGrid() throws {
        let c = try Self.compare(Self.squareBar())
        let strips = zip(c.job.sections, c.maps).map { (label: Optional("Face at \($0.face ?? 0)"), grid: $0.grid, map: $1) }
        let image = try #require(DeviationImage.cgImage(strips: strips, units: .mm, legend: ["a", "b", "c"]))
        let rows = c.job.sections.reduce(0) { $0 + $1.grid.rows + DeviationImage.stripLabelHeight }
        #expect(image.height == rows + DeviationImage.legendHeight + 11)
        let one = try #require(DeviationImage.cgImage(grid: c.job.sections[0].grid, map: c.maps[0], units: .mm, legend: ["a", "b"]))
        #expect(one.height == c.job.sections[0].grid.rows + DeviationImage.legendHeight)
    }

    // MARK: The command line

    @Test(.enabled(if: CLIImportTests.cliBuilt)) func theSummaryAndReportOfTheSquareBarsFaces() throws {
        _ = try Self.squareBar()
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("indexed-deviation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let t = try CLIImportTests.run(["sim", "deviation/indexed/square-bar-faces.nativecam", "--deviation", "--fail-on-gouge",
                                        "--deviation-report", "<out>/f.json", "--deviation-png", "<out>/f.png"], out: out)
        #expect(t.status == 0, "\(t.text)")
        try CLIImportTests.checkText(DeviationTests.scrubbed(t.text), golden: "deviation-indexed-faces-cli.txt")
        try CLIImportTests.checkText(String(decoding: Data(contentsOf: out.appendingPathComponent("f.json")), as: UTF8.self),
                                     golden: "deviation-indexed-faces.json")
        #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("f.png").path))
    }
}
