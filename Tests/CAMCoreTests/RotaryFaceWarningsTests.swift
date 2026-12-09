import Foundation
import Testing
@testable import CAMCore

/// Two `post` warnings on indexed rotary jobs. Fixtures in `Fixtures/rotary-indexed` (listed in its README).
///
/// - #393: an indexed toolpath whose whole cut a pass round the blank removes (`RotaryIndex.removedByRoundIssues`).
/// - #361: a wall left thinner than 1 mm between cuts from two faces that don't meet (`RotaryIndex.thinWalls`).
struct RotaryFaceWarningsTests {
    typealias B = RotaryBreakthroughTests

    static func inAir(_ p: Project) -> [JobIssue] {
        CAMEngine.generate(p).issues.filter { $0.message.contains("won't have this feature") }
    }

    static func walls(_ p: Project) -> [JobIssue] {
        CAMEngine.generate(p).issues.filter { $0.message.hasPrefix("Leaves a wall") }
    }

    // MARK: #393

    /// The baluster's pin holes ending above the turned neck (`deviation/rotary/baluster-pin-holes-in-air`, the fixture
    /// as it was before #392), the turning first.
    static func holesInAir() throws -> Project {
        try B.fixture("baluster-holes-in-air") { try RotaryDeviationTests.copy("deviation/rotary/baluster-pin-holes-in-air") }
    }

    /// The same holes drilled before the turning: they cut wood, and the turning then cuts it all away.
    static func holesBeforeTurning() throws -> Project {
        try B.fixture("baluster-holes-before-turning") {
            var p = try RotaryDeviationTests.copy("deviation/rotary/baluster-pin-holes-in-air")
            guard let k = p.operations.firstIndex(where: { if case .drill = $0.kind { true } else { false } }) else { throw B.Missing() }
            p.operations.insert(p.operations.remove(at: k), at: 0)
            return p
        }
    }

    /// The holes on the turned shoulder, 10 mm into it (`deviation/rotary/baluster-pin-holes`, #392): they cut.
    static func holesInShoulder() throws -> Project {
        try B.fixture("baluster-holes-in-shoulder") { try RotaryDeviationTests.copy("deviation/rotary/baluster-pin-holes") }
    }

    @Test func holesTheTurningAlreadyRemovedCutOnlyAir() throws {
        let p = try Self.holesInAir()
        let hits = Self.inAir(p)
        #expect(hits.map(\.operation) == ["Pin holes @ 0°", "Pin holes @ 90°", "Pin holes @ 180°", "Pin holes @ 270°"], "\(hits)")
        #expect(hits.allSatisfy { $0.severity == .warning && $0.message.hasPrefix("Cuts only air: the turning before it") })
        // The deviation map says the same of the same toolpaths (#378): the check is shared.
        #expect(!CAMEngine.generate(p).hasErrors)
    }

    @Test func holesDrilledBeforeTheTurningAreRemovedByIt() throws {
        let hits = Self.inAir(try Self.holesBeforeTurning())
        #expect(hits.count == 4, "\(hits)")
        #expect(hits.allSatisfy { $0.message.hasPrefix("Everything it cuts is removed by the turning after it") }, "\(hits)")
    }

    @Test func holesThatCutTheShoulderAreQuiet() throws {
        #expect(Self.inAir(try Self.holesInShoulder()).isEmpty)
    }

    /// A job with only faces, or only round passes, has nothing to compare.
    @Test func facesAloneAreQuiet() throws {
        #expect(Self.inAir(try B.drill40()).isEmpty)
        var p = try Self.holesInAir()
        p.operations.removeAll { if case .drill = $0.kind { true } else { false } }
        #expect(Self.inAir(p).isEmpty)
    }

    /// Exported on their own (a group, or chosen toolpaths), the holes are still checked against the whole job, turning
    /// included: `JobSubset` generates all of it.
    @Test func theHolesExportedAloneAreStillWarned() throws {
        let p = try Self.holesInAir()
        let drill = try #require(p.operations.first { if case .drill = $0.kind { true } else { false } })
        let out = try JobSubset.make(p, request: .toolpaths([drill.id], in: p))
        #expect(out.job.issues.filter { $0.message.contains("won't have this feature") }.count == 4, "\(out.job.issues.map(\.message))")
    }

    // MARK: #361

    /// The 0° drill against the 180° pin hole: they meet at 38.1 mm, so 37.6 mm leaves about half a millimetre.
    static func drillWallHalf() throws -> Project { try B.fixture("drill-thin-wall-37-6") { try B.drilledFrom0(37.6) } }
    /// 36 mm leaves about 2 mm: enough.
    static func drillWall2() throws -> Project { try B.fixture("drill-wall-36") { try B.drilledFrom0(36) } }

    /// Pockets 5 mm deep on the faces at 0° and 90°, each 10 mm across and stopping `edge` mm short of the edge the two
    /// faces share. Each one's floor corner nearest that edge is 5 mm under one face and `edge` in from the other, so
    /// past 5 mm the two corners are √2 × (edge − 5 mm) apart under the bar's corner: the wall between them.
    static func cornerPockets(edge: Double, name: String) throws -> Project {
        try B.fixture(name) {
            var p = try RotaryDeviationTests.copy("projects/rotary-by-hand-v4").heldAtJawFace()
            guard var pocket = p.operations.first(where: { if case .pocket = $0.kind { true } else { false } }),
                  case var .pocket(params) = pocket.kind else { throw B.Missing() }
            let half = p.stock.height / 2
            var ops: [CAMOperation] = []
            // The face at 0°'s +Y edge is the face at 90°'s −Y edge.
            for (k, (angle, sign)) in [(0.0, 1.0), (90.0, -1.0)].enumerated() {
                let shape = DesignShape(name: "Near edge \(Int(angle))°", kind: .rectangle(width: 40, height: 10, cornerRadius: 0),
                                        position: Vec2(120, p.stock.bounds.min.y + half + sign * (half - edge - 5)))
                p.shapes.append(shape)
                pocket.id = UUID()
                pocket.name = "Near-edge pocket \(k + 1)"
                pocket.shapeIDs = [shape.id]
                pocket.vectorSelection = nil
                pocket.indexAngles = [angle]
                params.depth.cutDepth = 5
                pocket.kind = .pocket(params)
                pocket.tool.fluteLength = 20
                pocket.tool.stickout = 30
                ops.append(pocket)
            }
            p.operations = ops
            return p
        }
    }

    static func mm(_ issue: JobIssue, _ p: Project) throws -> Double {
        let words = issue.message.split(separator: " ")
        let i = try #require(words.firstIndex(of: "about"))
        return p.displayUnits.toMM(try #require(Double(words[i + 1])))
    }

    @Test func aDrillStoppingJustShortOfAPinHoleLeavesAThinWall() throws {
        let p = try Self.drillWallHalf()
        let hits = Self.walls(p)
        let hit = try #require(hits.first, "\(CAMEngine.generate(p).issues.map(\.message))")
        #expect(hits.count == 1 && hit.severity == .warning)
        #expect(hit.operation == "Deep drill 37 mm @ 0°" && hit.message.contains("\"Pin holes @ 180°\" on the face at 180°"))
        #expect(abs(try Self.mm(hit, p) - 0.5) <= 0.3, "\(hit.message)")
        #expect(B.breakthroughs(p).isEmpty)
    }

    @Test func twoMillimetresIsEnough() throws {
        #expect(Self.walls(try Self.drillWall2()).isEmpty)
    }

    /// Cuts that meet are a breakthrough (#360), never a thin wall as well.
    @Test func cutsThatMeetAreNotAlsoAThinWall() throws {
        let p = try B.drill40()
        #expect(B.breakthroughs(p).count == 1 && Self.walls(p).isEmpty)
        #expect(Self.walls(try B.cornerPockets()).isEmpty)
    }

    /// Side faces: pockets on the faces at 0° and 90° near their shared edge leave a thin wall under the corner.
    @Test func pocketsEitherSideOfACornerLeaveItThin() throws {
        let p = try Self.cornerPockets(edge: 5.4, name: "pockets-thin-wall-side-faces")
        let hits = Self.walls(p)
        let hit = try #require(hits.first, "\(CAMEngine.generate(p).issues.map(\.message))")
        #expect(hits.count == 1 && hit.operation?.hasPrefix("Near-edge pocket") == true && hit.message.contains("on the face at"))
        // √2 × 0.4 mm = 0.57 mm, to within the sampling.
        #expect(abs(try Self.mm(hit, p) - 0.57) <= 0.3, "\(hit.message)")
        #expect(B.breakthroughs(p).isEmpty)
        // 6.4 mm in: √2 × 1.4 mm = 2 mm.
        #expect(Self.walls(try Self.cornerPockets(edge: 6.4, name: "pockets-side-faces-2mm")).isEmpty)
    }

    /// The depth is in the project's units.
    @Test func theWallIsInTheProjectsUnits() throws {
        var p = try Self.drillWallHalf()
        p.displayUnits = .mm
        let hit = try #require(Self.walls(p).first)
        #expect(hit.message.contains(" mm thick") && hit.message.contains("thinner than 1"), "\(hit.message)")
    }
}
