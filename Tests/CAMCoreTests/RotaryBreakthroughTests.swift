import Foundation
import Testing
@testable import CAMCore

/// #360: on an indexed rotary job, a cut from one face that meets another face's cut inside the blank is warned
/// (`RotaryIndex.breakthroughIssues`). Fixtures in `Fixtures/rotary-indexed` (listed in its README).
struct RotaryBreakthroughTests {
    static let dir = GoldenPostTests.fixtures.appendingPathComponent("rotary-indexed")

    /// The fixture `name`, written from `make` the first time goldens are updated.
    static func fixture(_ name: String, make: () throws -> Project) throws -> Project {
        let url = dir.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    struct Missing: Error {}

    /// The 2 in square bar of `projects/rotary-by-hand-v4` with only its 12.7 mm deep pin holes, on the face at 180°.
    static func pinHolesAt180() throws -> Project {
        var p = try RotaryDeviationTests.copy("projects/rotary-by-hand-v4").heldAtJawFace()
        p.operations = p.operations.filter { if case .drill = $0.kind { true } else { false } }
        guard !p.operations.isEmpty else { throw Missing() }
        p.operations[0].indexAngles = [180]
        return p
    }

    /// The pin holes at 180°, and the same holes drilled `depth` deep from the face at 0° with a bit long enough for it.
    static func drilledFrom0(_ depth: Double) throws -> Project {
        var p = try pinHolesAt180()
        var deep = p.operations[0]
        deep.id = UUID()
        deep.name = "Deep drill \(Int(depth)) mm"
        deep.indexAngles = [0]
        guard case var .drill(params) = deep.kind else { throw Missing() }
        params.depth = depth
        deep.kind = .drill(params)
        deep.tool.fluteLength = 60
        deep.tool.stickout = 70
        p.operations.append(deep)
        return p
    }

    static func drill40() throws -> Project { try fixture("drill-past-axis-40") { try drilledFrom0(40) } }
    static func drill52() throws -> Project { try fixture("drill-past-axis-52") { try drilledFrom0(52) } }
    static func drill20() throws -> Project { try fixture("drill-short-of-axis-20") { try drilledFrom0(20) } }

    /// Pockets 15 mm deep along the edge the faces at 0° and 90° share: the face at 0°'s +Y edge is the face at 90°'s
    /// −Y edge (material on the +Y side comes under the tool at a larger A), so the two meet in the corner.
    static func cornerPockets() throws -> Project {
        try fixture("pockets-meet-at-corner") {
            var p = try RotaryDeviationTests.copy("projects/rotary-by-hand-v4").heldAtJawFace()
            guard var pocket = p.operations.first(where: { if case .pocket = $0.kind { true } else { false } }),
                  case var .pocket(params) = pocket.kind else { throw Missing() }
            let side = p.stock.height
            var ops: [CAMOperation] = []
            for (k, (angle, y)) in [(0.0, side - 5), (90.0, 5.0)].enumerated() {
                let shape = DesignShape(name: "Edge \(Int(angle))°", kind: .rectangle(width: 40, height: 10, cornerRadius: 0),
                                        position: Vec2(120, y))
                p.shapes.append(shape)
                pocket.id = UUID()
                pocket.name = "Edge pocket \(k + 1)"
                pocket.shapeIDs = [shape.id]
                pocket.vectorSelection = nil
                pocket.indexAngles = [angle]
                params.depth.cutDepth = 15
                pocket.kind = .pocket(params)
                pocket.tool.fluteLength = 20
                pocket.tool.stickout = 30
                ops.append(pocket)
            }
            p.operations = ops
            return p
        }
    }

    static func breakthroughs(_ p: Project) -> [JobIssue] {
        CAMEngine.generate(p).issues.filter { $0.message.contains("the two cuts meet inside the blank") }
    }

    /// The tryout's case: a 40 mm drill from 0° stays inside the 50.8 mm bar, but goes 14.6 mm past the axis, through
    /// the 12.7 mm of bar under the 180° pin hole's floor and 1.9 mm into the hole.
    @Test func aDrillPastTheAxisIntoAPinHoleIsWarned() throws {
        let p = try Self.drill40()
        let job = CAMEngine.generate(p)
        #expect(!job.issues.contains { $0.message.contains("past the far side") })
        let hits = Self.breakthroughs(p)
        let hit = try #require(hits.first, "\(job.issues.map(\.message))")
        #expect(hits.count == 1 && hit.severity == .warning)
        #expect(hit.operation == "Deep drill 40 mm @ 0°" && hit.message.contains("\"Pin holes @ 180°\" on the face at 180°"))
        // 40 − 25.4 − 12.7 = 1.9 mm, to within a cell or so.
        let mm = try #require(Double(hit.message.split(separator: " ")[1]))
        #expect(abs(p.displayUnits.toMM(mm) - 1.9) < 0.5, "\(hit.message)")
    }

    /// 52 mm comes out of the far face: warned past the far side, as before, and through the pin hole too.
    @Test func aDrillOutOfTheFarFaceIsWarnedBothWays() throws {
        let p = try Self.drill52()
        let job = CAMEngine.generate(p)
        #expect(job.issues.contains { $0.message.contains("past the far side") })
        #expect(Self.breakthroughs(p).count == 1)
    }

    /// 20 mm stops short of the axis: nothing meets, nothing warned.
    @Test func aDrillShortOfTheAxisIsQuiet() throws {
        #expect(Self.breakthroughs(try Self.drill20()).isEmpty)
    }

    /// Side faces meet too: pockets along the edge the faces at 0° and 90° share.
    @Test func pocketsOnNeighbouringFacesThatMeetAreWarned() throws {
        let hits = Self.breakthroughs(try Self.cornerPockets())
        let hit = try #require(hits.first)
        #expect(hits.count == 1 && hit.operation == "Edge pocket 1 @ 0°" && hit.message.contains("on the face at 90°"), "\(hit.message)")
    }

    /// One face alone, or a wrapped job, never warns: through a dowel from one side is fine.
    @Test func oneFaceAloneIsQuiet() throws {
        var p = try Self.drilledFrom0(52)
        p.operations.removeFirst()
        #expect(Self.breakthroughs(p).isEmpty)
    }
}
