import Foundation
import Testing
@testable import CAMCore

/// Nest Parts keeps the collet nut and spindle clear of clamps (#240): each clamp's keep-out grows by how far the
/// holder reaches past the bit's edge plus its clearance (`CollisionCheck.clampMargin`, the same probes and clearances
/// the clamp check uses), so a layout it makes passes the #169 checks. The projects are in `Fixtures/nest-clamps`
/// (see its README).
struct NestClampTests {
    static let folder = GoldenPostTests.fixtures.appendingPathComponent("nest-clamps")

    /// Loads a project from `Fixtures/nest-clamps`. Update mode writes a missing one from `make`, but never replaces one.
    static func fixture(_ name: String, make: () throws -> Project) throws -> Project {
        let url = folder.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    static func clampIssues(_ project: Project) -> [JobIssue] {
        CAMEngine.generate(project).issues.filter { $0.message.contains("clamp") && $0.severity != .info }
    }

    /// The issue's shelf (`Fixtures/part-labels/shelf-two-sheets.nativecam`, nested before #240; its 1/4" bits stick out
    /// 1-1/2", so the ER20 nut comes within 2 mm of its 3/4" clamps' tops) nested again, as `NestReportTests` nests.
    static func frozenShelf() throws -> Project { try PartLabelTests.fixture("shelf-two-sheets", make: { fatalError("frozen") }) }

    static func shelfClamped() throws -> Project {
        var p = try NestReportTests.nested(frozenShelf())
        p.name = "Shelf two sheets, clamped"
        return p
    }

    /// The issue's case: the shelf nested before #240 puts a part where the nut hits a clamp, and nesting it again keeps
    /// every part clear. The check is the same both times.
    @Test func theNestedShelfClearsItsClamps() throws {
        let before = try Self.frozenShelf()
        #expect(before.shapes.contains { $0.isKeepOut })
        let errors = Self.clampIssues(before).filter { $0.severity == .error }
        #expect(errors.count == 2)
        #expect(errors.allSatisfy { $0.message.contains("collet nut") })
        let job = try NestJob.prepare(before, selection: [])
        #expect(job.keepOutMargins.count == 2 && job.keepOutMargins.allSatisfy { $0 > 16 })

        // Nested live, and as saved: the clamps are still there, and there's no error or warning about one.
        let live = try Self.shelfClamped()
        #expect(live.shapes.filter { $0.isKeepOut }.count == 2)
        #expect(Self.clampIssues(live).isEmpty, "\(Self.clampIssues(live).map(\.message))")
        let saved = try Self.fixture("shelf-two-sheets-clamped", make: Self.shelfClamped)
        #expect(Self.clampIssues(saved).isEmpty)
        #expect(!CAMEngine.generate(saved).issues.contains { $0.severity == .error })
    }

    /// The default Avid 3 HP's ER20 nut (ø35) with 2 mm of clearance round a 1/4" bit cutting right through, next to
    /// a 3/4" clamp, with the bits out 1-1/2": the clamp grows by 17.5 + 2 − 3.175 mm, and the layout check counts it.
    /// At the demo's own 1-5/8" the nut stays more than 2 mm above the clamps' tops, and nothing grows.
    @Test func aClampGrowsByTheNutPastTheBitAndTheClearance() throws {
        var p = Project.demoNesting()
        #expect(try NestJob.prepare(p, selection: []).keepOutMargins == [0, 0])
        for i in p.operations.indices { p.operations[i].tool.stickout = 1.5.inch }
        let job = try NestJob.prepare(p, selection: [])
        #expect(job.keepOuts.count == 2)
        let bit = try #require(p.operations.first { $0.name == "Cut out parts" }).tool
        let expected = 35.0 / 2 + p.machine.collisionClearance - bit.radius
        #expect(job.keepOutMargins.count == 2)
        for m in job.keepOutMargins { #expect(abs(m - expected) < 1e-9) }
        let clamps = job.obstacles.suffix(2)
        for (k, o) in clamps.enumerated() {
            let grown = o.outlines.bounds, drawn = job.keepOuts[k].bounds
            #expect(abs(grown.width - drawn.width - 2 * expected) < 0.05)
        }
    }

    /// A small project: a 200 × 100 mm panel cut `depth` deep with a 1/4" end mill, and a clamp `height` tall.
    static func panel(depth: Double, clampHeight: Double, holder: HolderStack? = nil) -> Project {
        let panel = Fixture.rect(200, 100, at: Vec2(300, 200))
        var clamp = Fixture.rect(40, 40, at: Vec2(60, 60))
        clamp.keepOutHeight = clampHeight
        var op = CutFixture.profile([panel], depth: DepthSettings(cutDepth: depth, passDepth: 6))
        op.tool.holder = holder
        return Fixture.project(shapes: [panel, clamp], ops: [op], stock: Stock(width: 600, height: 400, thickness: 18))
    }

    /// Nothing above the bit comes down near a low clamp on a shallow cut, and a holder with no parts set up adds
    /// nothing: the clamp stays as drawn, as before #240.
    @Test func noMarginWhereNothingReachesTheClampOrNoHolderIsSetUp() throws {
        let shallow = try NestJob.prepare(Self.panel(depth: 1, clampHeight: 5), selection: [])
        #expect(shallow.keepOutMargins == [0])
        let empty = HolderStack(name: "None", parts: [])
        let project = try Self.fixture("empty-holder", make: { Self.panel(depth: 18.5, clampHeight: 20, holder: empty) })
        let bare = try NestJob.prepare(project, selection: [])
        #expect(bare.keepOutMargins == [0])
        #expect(bare.obstacles.last?.outlines.map(\.points) == [bare.keepOuts[0].oriented(counterClockwise: true).points])
        // The same cut with the machine's default nut does grow the clamp.
        let nut = try NestJob.prepare(Self.panel(depth: 18.5, clampHeight: 20), selection: [])
        #expect(nut.keepOutMargins[0] > 10)
    }

    /// A part placed by hand inside the grown keep-out is what the layout check (`NestJob.check`, `Nesting.violations`)
    /// now reports.
    @Test func theLayoutCheckCountsTheNut() throws {
        let job = try NestJob.prepare(Self.panel(depth: 18.5, clampHeight: 20), selection: [])
        var settings = job.defaultSettings
        settings.edgeMargin = 1
        let part = job.parts[0]
        let pivot = part.bounds.center
        // The panel's left edge one spacing (plus a hair) right of the clamp's right edge: clear before #240, not now.
        let clampRight = job.keepOuts[0].bounds.max.x
        let x = clampRight + max(settings.spacing, part.reach) + 0.1 + part.bounds.width / 2
        let place = Nesting.Placement(pivot: pivot, rotation: 0, position: Vec2(x, 60))
        let problems = Nesting.violations(job.nestingParts, placements: [place], sheet: job.sheet, obstacles: job.obstacles,
                                          settings: settings)
        #expect(problems.contains { $0.contains("obstacle") })
        // Without the margin the same place passes.
        var before = job
        before.keepOutMargins = []
        #expect(Nesting.violations(before.nestingParts, placements: [place], sheet: job.sheet, obstacles: before.obstacles,
                                   settings: settings).isEmpty)
    }
}
