import Foundation
import Testing
@testable import CAMCore

/// #288: the Start a rotary toolpath offers (its inspector's hint) is the start the engine takes, clear of the chuck's
/// jaw face, so typing it in is never refused. #289: a 3D rotary roughing over the model never posts an F0 move.
struct RotaryStartAndF0Tests {
    static let fixtures = GoldenPostTests.fixtures.appendingPathComponent("rotary-f0")

    static func edgeCase(_ name: String, make: () -> Project) throws -> Project {
        let url = fixtures.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    static func inJaws(_ job: JobResult) -> [JobIssue] {
        job.issues.filter { $0.severity == .error && $0.message.hasPrefix("Cuts inside the chuck") }
    }

    // MARK: #288

    /// With an inch of the blank in the chuck, each rotary toolpath's offered Start (the jaw face plus the cutter's
    /// radius, or the model's end if that's further) is where it starts by default, and typed in it posts; the old hint
    /// (the cutter's radius from the blank's end) is refused.
    @Test func theOfferedStartIsTheEnginesAndIsNeverRefused() throws {
        // Rounding.
        var rounding = ChuckGripTests.rounding("Rounding", grip: 1.inch)
        let blank = try #require(rounding.stock.rotary)
        let r = rounding.operations[0].tool.radius
        let offered = blank.firstCutterCentre(toolRadius: r)
        #expect(abs(offered - (1.inch + r)) < 1e-9)
        let byDefault = try #require(CAMEngine.generate(rounding).toolpaths.first?.cuttingExtents)
        #expect(abs(byDefault.min.x - offered) < 1e-6, "\(byDefault.min.x) vs \(offered)")
        if case var .rounding(p) = rounding.operations[0].kind { p.startX = offered; rounding.operations[0].kind = .rounding(p) }
        #expect(Self.inJaws(CAMEngine.generate(rounding)).isEmpty)
        if case var .rounding(p) = rounding.operations[0].kind { p.startX = r; rounding.operations[0].kind = .rounding(p) }
        #expect(!Self.inJaws(CAMEngine.generate(rounding)).isEmpty, "the old hint is refused")

        // 3D rotary roughing and finishing, the model starting inside the jaws: the offer is the jaw face side.
        var spool = ChuckGripTests.spool("Spool", grip: 1.inch, start: 8)
        let extent = try #require(spool.shapes.first?.rotaryExtent)
        for i in spool.operations.indices {
            let t = spool.operations[i].tool
            let start = max(extent.minX, blank.firstCutterCentre(toolRadius: t.radius))
            switch spool.operations[i].kind {
            case var .rotaryRough(p): p.startX = start; spool.operations[i].kind = .rotaryRough(p)
            case var .rotaryFinish(p): p.startX = start; spool.operations[i].kind = .rotaryFinish(p)
            default: break
            }
        }
        let job = CAMEngine.generate(spool)
        #expect(Self.inJaws(job).isEmpty, "\(job.issues.map(\.message))")
        let defaults = CAMEngine.generate(ChuckGripTests.spool("Spool", grip: 1.inch, start: 8))
        #expect(zip(job.toolpaths, defaults.toolpaths).allSatisfy { $0.cuttingExtents?.min.x == $1.cuttingExtents?.min.x },
                "typed in, the offer cuts where the default does")
    }

    // MARK: #289

    /// The demo table leg moved an inch along a bar an inch longer, roughed in the Offset pattern: it wrote a 0.005 mm
    /// move along the blank with no turn at 1 mm/min (F0.0 in inches), which the read-back refused. Now it posts clean,
    /// with an inch held in the chuck as well as with none.
    @Test func theMovedTableLegRoughsInOffsetsWithoutAnF0() throws {
        func moved(grip: Double) -> Project {
            var p = Project.demoTableLeg()
            p.name = "Table leg moved 1 in, offset roughing"
            var blank = p.stock.rotary!
            blank.length = 279.4
            blank.chuckGrip = grip
            p.stock.setRotary(blank)
            for i in p.shapes.indices where p.shapes[i].name == "Leg" { p.shapes[i].position.x = 152.4 }
            for i in p.operations.indices {
                if case var .rotaryRough(r) = p.operations[i].kind { r.pattern = .offset; p.operations[i].kind = .rotaryRough(r) }
            }
            return p
        }
        for (name, grip) in [("table-leg-moved-offset", 0.0), ("table-leg-moved-offset-held", 25.4)] {
            let p = try Self.edgeCase(name) { moved(grip: grip) }
            let job = CAMEngine.generate(p)
            let gcode = String(decoding: GoldenPostTests.post(p, job.toolpaths), as: UTF8.self)
            let zero = Self.zeroFeeds(gcode)
            #expect(zero.isEmpty, "\(name): \(zero.prefix(3))")
            let checks = GCodeCheck.run(gcode, toolpaths: job.toolpaths, project: p, dialect: .avidMach4).filter { $0.severity == .error }
            #expect(checks.isEmpty, "\(name): \(checks.map(\.text).prefix(3))")
            let over = RotaryTurnSpeedTests.turnRates(RotaryTurnSpeedTests.feedMoves(gcode)).filter { $0.rate > RotaryAxis.nominalTurnSpeed + 1 }
            #expect(over.isEmpty, "\(name): \(over.prefix(3).map(\.line))")
        }
    }

    /// Lines whose F word is zero.
    static func zeroFeeds(_ gcode: String) -> [Substring] {
        gcode.split(whereSeparator: \.isNewline).filter { line in
            guard !line.hasPrefix("(") else { return false }
            return line.split(separator: " ").contains { $0.hasPrefix("F") && (Double($0.dropFirst()) ?? 1) == 0 }
        }
    }

    /// No golden file or example posts a feed of zero.
    @Test func noPostedFileHasAZeroFeed() throws {
        var found: [String] = []
        for (name, gcode) in try RotaryTurnSpeedTests.postedFiles() {
            found += Self.zeroFeeds(gcode).prefix(2).map { "\(name): \($0)" }
        }
        #expect(found.isEmpty, "\(found.prefix(5))")
    }
}
