import Foundation
import Testing
@testable import CAMCore

/// #331: a pommel drawn on a 2.000 in square bar's faces stays square when the blank is entered at its measured size
/// (2.010 in or 1.990 in), with a warning that the drawing and the blank differ; drawn plainly under the faces, it's
/// turned round, with a warning that the corners go.
struct TurnedProfileMeasuredBlankTests {
    static let dir = GoldenPostTests.fixtures.appendingPathComponent("turned-profile-measured")

    static func load(_ name: String) throws -> Project {
        try Project.decode(Data(contentsOf: dir.appendingPathComponent("\(name).nativecam")))
    }

    /// Simulated cells over the pommel (design X 1.5 in to 4.3 in, a ball's radius and 0.5 mm in from each end) cut more
    /// than 0.002 mm below the blank.
    static func pommelCellsCut(_ p: Project, _ job: JobResult) throws -> Int {
        var session = SimulationSession(toolpaths: job.toolpaths.filter { !$0.isEmpty }, stock: p.stock, rapidRate: 5000, cellSize: 0.5)
        session.runToEnd()
        let grid = try #require(session.radialGrid)
        let ball = TurnedProfileTests.ball.radius
        var cut = 0
        for c in 0..<grid.columns {
            let x = grid.originX + Double(c) * grid.cellSize
            guard x > 1.5.inch + ball + 0.5, x < 4.3.inch - ball - 0.5 else { continue }
            for j in 0..<grid.rows where grid.radii[j * grid.columns + c] < grid.initial[j] - 0.002 { cut += 1 }
        }
        return cut
    }

    @Test(arguments: ["table-leg-blank-2010", "table-leg-blank-1990"])
    func aPommelOnTheDrawnFacesStaysSquareOnAMeasuredBlank(_ name: String) throws {
        let p = try Self.load(name)
        let job = CAMEngine.generate(p)
        let messages = job.issues.map(\.message)
        #expect(TurnedProfileTests.errors(job).isEmpty, "\(messages)")
        #expect(job.issues.contains { $0.severity == .info && $0.message.hasPrefix("Left uncut from X 0.7500 in to 3.5500 in") }, "\(messages)")
        #expect(job.issues.contains { $0.severity == .warning && $0.message.contains("the drawing and the blank you entered differ by 0.0100 in")
            && $0.message.contains("left uncut (square)") }, "\(messages)")
        #expect(try Self.pommelCellsCut(p, job) == 0)
        let s = try TurnedProfileTests.surface(p)
        #expect(s.profile.measuredSpans.count == 1)
        #expect(s.profile.nearFaceRuns.isEmpty)
    }

    /// The control: the pommel drawn 0.050 in under the faces is turned round, as drawn, and warned.
    @Test func aPommelDrawnUnderTheFacesIsTurnedAndWarned() throws {
        let p = try Self.load("table-leg-pommel-under-faces")
        let job = CAMEngine.generate(p)
        let messages = job.issues.map(\.message)
        #expect(TurnedProfileTests.errors(job).isEmpty, "\(messages)")
        #expect(!job.issues.contains { $0.message.hasPrefix("Left uncut") }, "\(messages)")
        #expect(job.issues.contains { $0.severity == .warning && $0.message.contains("0.0500 in under the square bar's faces: it's turned round") },
                "\(messages)")
        #expect(try Self.pommelCellsCut(p, job) > 100)
    }

    /// The drawing at the entered size still reads as it did: the pommel is a surface span, with no new warning.
    @Test func theNominalLegIsUnchanged() throws {
        let p = try Project.decode(Data(contentsOf: TurnedProfileTests.edgeCases.appendingPathComponent("table-leg-square-pommel.nativecam")))
        let s = try TurnedProfileTests.surface(p)
        #expect(s.profile.surfaceSpans.count == 1)
        #expect(s.profile.measuredSpans.isEmpty && s.profile.nearFaceRuns.isEmpty)
        #expect(s.warnings.allSatisfy { !$0.contains("differ by") && !$0.contains("under the square bar's faces") })
    }

    static func profile(_ pts: [Vec2], diameter: Double, shape: RotaryStock.Shape = .squareBar) throws -> TurnedProfile {
        var stock = Stock()
        stock.setRotary(RotaryStock(shape: shape, diameter: diameter, length: 10.inch, chuckGrip: 0.75.inch))
        let line = Polyline(pts.map { Vec2($0.x.inch, stock.height / 2 + $0.y.inch) }, closed: false)
        return try TurnedProfile(line, stock: stock, tolerance: 0.01)
    }

    /// A bead whose top is near the entered faces isn't read as drawn on the surface: only level runs of 3 mm or more
    /// are, so the bead is turned.
    @Test func aBeadTopNearTheFacesIsTurned() throws {
        var pts = [Vec2(1, 0.6)]
        for k in 0...24 {
            let a = Double.pi * Double(k) / 24
            pts.append(Vec2(2 - 0.4 * cos(a), 0.6 + 0.395 * sin(a)))   // peaks at 0.995 in on a 2.010 in bar's 1.005 in faces
        }
        pts.append(Vec2(3, 0.6))
        let p = try Self.profile(pts, diameter: 2.010.inch)
        #expect(p.surfaceSpans.isEmpty, "\(p.surfaceSpans)")
    }

    /// Past the slack, a drawing bigger than the blank is still refused.
    @Test func aProfileWellOverTheBlankIsStillRefused() {
        #expect(throws: TurnedProfile.Refusal.self) {
            _ = try Self.profile([Vec2(1, 1.04), Vec2(4, 1.04), Vec2(4, 0.8), Vec2(8, 0.8)], diameter: 2.inch)
        }
    }

    /// A round blank entered at its measured size keeps a collar drawn on the nominal surface uncut too.
    @Test func aRoundBlankEnteredOversizeKeepsTheCollarUncut() throws {
        let p = try Self.profile([Vec2(1, 0.995), Vec2(3, 0.995), Vec2(3, 0.7), Vec2(8, 0.7)], diameter: 2.010.inch, shape: .cylinder)
        #expect(p.measuredSpans.count == 1)
        #expect(p.nearFaceRuns.isEmpty)
    }
}
