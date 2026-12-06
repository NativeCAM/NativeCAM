import Foundation
import Testing
@testable import CAMCore

/// A Drill toolpath whose bit is wider than its drawn holes (#381): the holes come out the bit's size, cutting into the
/// part round them. `post` warns, and the deviation map designs each hole from its drawn circle, never the bit, so the
/// ring past it reads as a gouge (the class rule from #348: a target never sits below the true design).
/// Fixtures: `deviation/drill-wider-2d` (the sign's four mounting holes drawn Ø3.2 mm, drilled with its 1/4" end mill)
/// and `deviation/indexed/drill-wider-faces` (the square bar's pin holes drilled with the 1/4" end mill).
struct DrillWiderThanHoleTests {
    static func wider() throws -> Project {
        try Project.decode(Data(contentsOf: DeviationTests.dir.appendingPathComponent("drill-wider-2d.nativecam")))
    }

    static func widerFaces() throws -> Project {
        try Project.decode(Data(contentsOf: DeviationTests.dir.appendingPathComponent("indexed/drill-wider-faces.nativecam")))
    }

    /// The fixtures are the sign and the square bar with only that changed.
    @Test func theFixturesAreSavedAsMade() throws {
        var sign = try DeviationDesignTests.sign()
        for k in sign.shapes.indices where sign.shapes[k].name.hasPrefix("Mounting hole") { sign.shapes[k].kind = .circle(radius: 1.6) }
        let wider = try Self.wider()
        #expect(wider.shapes == sign.shapes && wider.operations == sign.operations && wider.stock == sign.stock)
        var bar = try RotaryFaceDeviationTests.squareBar()
        let mortise = try #require(bar.operations.first { $0.name == "Mortise" })
        for k in bar.operations.indices where bar.operations[k].name == "Pin holes" { bar.operations[k].tool = mortise.tool }
        let faces = try Self.widerFaces()
        #expect(faces.shapes == bar.shapes && faces.operations == bar.operations && faces.stock == bar.stock)
    }

    /// `post` warns once, naming every hole of that size, the drawn size and the bit's; the sign drilled with a bit its
    /// own holes' size doesn't.
    @Test func postWarnsOfABitWiderThanTheHole() throws {
        let job = CAMEngine.generate(try Self.wider())
        let warnings = job.issues.filter { $0.severity == .warning }.map(\.message).filter { $0.contains("wider than the drawn hole") }
        #expect(warnings.count == 1, "\(warnings)")
        let w = try #require(warnings.first)
        #expect(w.contains("The bit is wider than the drawn hole: Mounting hole 1, Mounting hole 2, Mounting hole 3 and Mounting hole 4"), "\(w)")
        #expect(w.contains("Ø0.1260 in") && w.contains("Ø0.2500 in"), "\(w)")
        let clean = CAMEngine.generate(try DeviationDesignTests.sign())
        #expect(!clean.issues.contains { $0.message.contains("wider than the drawn hole") })
    }

    /// The map reads the ring past each drawn hole as a gouge through the material, named for the drill; the same
    /// holes drilled with a bit their size compare clean.
    @Test func theRingPastTheDrawnHoleIsAGouge() throws {
        let p = try Self.wider()
        let c = try DeviationTests.compare(p)
        #expect(c.report.hasGouge)
        let g = try #require(c.report.gouges.first)
        #expect(g.toolpath == "Drill mounting holes", "\(g)")
        // Each hole: the drawn circle is cut by design, the ring past it, out to the bit's radius, kept.
        let hole = try #require(p.shapes.first { $0.name == "Mounting hole 1" })
        func cell(_ pt: Vec2) -> Int {
            c.target.index(Int(((pt.x - c.target.origin.x) / c.target.cellSize).rounded()),
                           Int(((pt.y - c.target.origin.y) / c.target.cellSize).rounded()))
        }
        let ring = cell(hole.position + Vec2(2.4, 0))
        #expect(c.target.kind[ring] == .part && c.target.z[ring] == 0)
        #expect(c.map.values[ring] < -5, "\(c.map.values[ring])")
        let centre = cell(hole.position)
        #expect(c.target.kind[centre] == .part && c.target.z[centre] < -5)
        #expect(try DeviationTests.compare(DeviationDesignTests.sign()).summary.gouges.isEmpty)
    }

    /// A hole drawn wider than a plunged bit is designed as far as the bit cuts: it sits high, and reads clean.
    @Test func aHoleWiderThanAPlungedBitReadsClean() throws {
        var p = try DeviationDesignTests.sign()
        for k in p.shapes.indices where p.shapes[k].name.hasPrefix("Mounting hole") { p.shapes[k].kind = .circle(radius: 5) }
        let c = try DeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(c.summary.gouges.first.map { "\($0.value) at \($0.point)" } ?? "")")
    }

    /// A hole with no drawn size (drilled at a rectangle's placement point) has no design: not compared, whatever the bit.
    @Test func aHoleWithNoDrawnSizeIsNotCompared() throws {
        var p = try DeviationDesignTests.sign()
        let k = try #require(p.shapes.firstIndex { $0.name == "Mounting hole 1" })
        p.shapes[k].kind = .rectangle(width: 2, height: 2, cornerRadius: 0)
        let c = try DeviationTests.compare(p)
        let i = c.target.index(Int(((p.shapes[k].position.x - c.target.origin.x) / c.target.cellSize).rounded()),
                               Int(((p.shapes[k].position.y - c.target.origin.y) / c.target.cellSize).rounded()))
        #expect(c.target.kind[i] == .none)
        #expect(c.summary.gouges.isEmpty)
    }

    /// The protected band round each hole is round the drawn circle, not the bit.
    @Test func theProtectedBandIsRoundTheDrawnHole() throws {
        let p = try Self.wider()
        let op = try #require(p.operations.first { $0.name == "Drill mounting holes" })
        let hole = try #require(p.shapes.first { $0.name == "Mounting hole 1" })
        let loops = ProtectedRegions.band(op, shapes: p.shapes(for: op), stock: p.stock, flattenTolerance: 0.01, arcTolerance: 0.005)
        let inner = loops.map { l in l.points.map { $0.distance(to: hole.position) }.max() ?? 0 }.min() ?? 0
        #expect(abs(inner - 1.6) < 0.02, "\(inner)")
    }

    /// On an indexed face the same: `post` warns, and the ring round each pin hole is a gouge on its face.
    @Test func onAnIndexedFaceTheRingIsAGougeToo() throws {
        let p = try Self.widerFaces()
        let job = CAMEngine.generate(p)
        #expect(job.issues.contains { $0.severity == .warning && $0.message.contains("The bit is wider than the drawn hole") })
        let c = try RotaryFaceDeviationTests.compare(p)
        #expect(c.report.hasGouge)
        let g = try #require(c.report.gouges.first)
        #expect(g.toolpath?.contains("Pin holes") == true, "\(g)")
        #expect(try RotaryFaceDeviationTests.compare(RotaryFaceDeviationTests.squareBar()).report.gouges.isEmpty)
    }

    /// On a wrapped job too: `post` warns (the map's wrapped holes are `RotaryWrappedDeviationTests.aDrillWiderThanItsHolesIsAGouge`).
    @Test func onAWrappedJobPostWarnsToo() throws {
        let p = try Project.decode(Data(contentsOf: DeviationTests.dir.appendingPathComponent("wrapped/drill-wider-sign.nativecam")))
        let job = CAMEngine.generate(p)
        #expect(job.issues.contains { $0.severity == .warning && $0.message.contains("The bit is wider than the drawn hole: Hole") })
    }

    /// Holes that share a name are each counted (#388): the wrapped sign's two holes are both named "Hole", and the
    /// warning says there are two, with the plural verb and pronoun; a lone hole of that name is singular.
    @Test func holesThatShareANameAreCounted() throws {
        let p = try Project.decode(Data(contentsOf: DeviationTests.dir.appendingPathComponent("wrapped/drill-wider-sign.nativecam")))
        let warning = try #require(CAMEngine.generate(p).issues.first { $0.message.contains("wider than the drawn hole") }).message
        #expect(warning.contains("drawn hole: Hole ×2 (Ø") && warning.contains(") come out at") && warning.contains("round them."), "\(warning)")
        let tool = try #require(ToolLibrary.starter.tool(number: 1))
        #expect(tool.diameter == 6.35)
        let holes = [DrillGenerator.Hole(center: Vec2(0, 0), diameter: 3.2, name: "Hole"),
                     DrillGenerator.Hole(center: Vec2(10, 0), diameter: 3.2, name: "Pin"),
                     DrillGenerator.Hole(center: Vec2(20, 0), diameter: 3.2, name: "Hole"),
                     DrillGenerator.Hole(center: Vec2(30, 0), diameter: 4, name: "Hole")]
        let lines = DrillGenerator.widerBit(holes, tool: tool, units: .mm)
        #expect(lines.count == 2, "\(lines)")
        #expect(lines.first?.contains("drawn hole: Hole ×2 and Pin (Ø3.200 mm) come out") == true, "\(lines)")
        #expect(lines.last?.contains("drawn hole: Hole (Ø4.000 mm) comes out") == true && lines.last?.contains("round it.") == true, "\(lines)")
    }

    /// The command line: `post` writes the file with the warning, and `sim --deviation --fail-on-gouge` exits 1.
    @Test(.enabled(if: DeviationTests.cliBuilt)) func theCommandLineWarnsAndFailsOnTheGouge() throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("drill-wider-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let post = try CLIImportTests.run(["post", "deviation/drill-wider-2d.nativecam", "-o", "<out>/sign.tap"], out: out)
        #expect(post.status == 0 && post.text.contains("The bit is wider than the drawn hole"), "\(post.text)")
        let sim = try CLIImportTests.run(["sim", "deviation/drill-wider-2d.nativecam", "--deviation", "--fail-on-gouge"], out: out)
        #expect(sim.status == 1, "\(sim.text)")
    }
}
