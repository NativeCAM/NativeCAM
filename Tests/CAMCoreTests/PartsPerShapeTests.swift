import Foundation
import Testing
@testable import CAMCore

/// A profile skips the parts of another toolpath that cuts one of its own shapes (a rough and its finish, a chamfer on a
/// cut-out), but only along that shared shape: the other toolpath's other shapes stay protected (#310).
@Suite struct PartsPerShapeTests {
    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "310A0000-0000-4000-8000-%012d", n))! }
    /// The starter 1/4" end mill, fed at the chip load the chart asks for in MDF, so the fixtures say only what they're for.
    static let endMill: Tool = {
        var t = ToolLibrary.starter.tool(number: 1)!
        t.cutting.feedRate = 9246
        return t
    }()
    static let vBit = ToolLibrary.starter.tool(number: 6)! // 90° V-bit

    /// S, 50 mm square; T, 30 mm square, its left wall 5 mm right of S's (closer than the 1/4" bit's reach from S's wall).
    static let s = DesignShape(id: id(1), name: "S", kind: .rectangle(width: 50, height: 50, cornerRadius: 0), position: Vec2(60, 75))
    static let t = DesignShape(id: id(2), name: "T", kind: .rectangle(width: 30, height: 30, cornerRadius: 0), position: Vec2(85 + 5 + 15, 75))

    static func profile(_ n: Int, _ name: String, _ shapes: [DesignShape], depth: Double = 10, allowance: Double = 0) -> CAMOperation {
        CAMOperation(id: id(n), name: name, kind: .profile(ProfileParams(side: .outside, direction: .climb, depth: DepthSettings(cutDepth: depth),
                                                                         allowance: allowance)),
                     shapeIDs: shapes.map(\.id), tool: endMill)
    }

    static func pocket(_ n: Int, _ name: String, _ shapes: [DesignShape]) -> CAMOperation {
        CAMOperation(id: id(n), name: name, kind: .pocket(PocketParams(depth: DepthSettings(cutDepth: 3))), shapeIDs: shapes.map(\.id), tool: endMill)
    }

    static func job(_ name: String, _ ops: [CAMOperation]) -> Project {
        let stock = Stock(width: 200, height: 150, thickness: 19, materialName: "MDF", clearanceHeight: 10, plungeHeight: 2, materialKind: .mdf)
        var machine = MachineProfile.avidPRO6060
        machine.outputUnits = .mm
        return Project(name: name, displayUnits: .mm, stock: stock, machine: machine, shapes: [s, t], operations: ops)
    }

    /// The fixtures: the issue's case (B pockets S and T, A profiles S), the control with T in a toolpath of its own, a rough
    /// and its finish on S, and a chamfer on the cut-out's shape.
    static let cases: [String: (project: Project, refused: Bool)] = [
        "parts-shared-shape-310": (job("Shared shape (#310)", [pocket(10, "B: pocket S and T", [s, t]), profile(11, "A: round S", [s])]), true),
        "parts-shared-shape-control-310": (job("T on its own (#310 control)", [pocket(10, "B: pocket S", [s]), pocket(12, "C: pocket T", [t]),
                                                                                profile(11, "A: round S", [s])]), true),
        "parts-rough-finish-310": (job("Rough and finish on S (#310 control)", [profile(13, "Rough S", [s], allowance: 0.5),
                                                                                 profile(14, "Finish S", [s])]), false),
        "parts-chamfer-310": (job("Chamfer on the cut-out (#310 control)", [
            CAMOperation(id: id(16), name: "Chamfer S", kind: .chamfer(ChamferParams(side: .inside, edge: .bottom, width: 2)), shapeIDs: [s.id],
                         tool: vBit),
            profile(15, "Cut out S", [s], depth: 19.5),
        ]), false),
    ]

    @Test(arguments: ["parts-shared-shape-310", "parts-shared-shape-control-310", "parts-rough-finish-310", "parts-chamfer-310"])
    func onlyTheSharedShapeIsExempt(_ name: String) throws {
        let (made, refused) = try #require(Self.cases[name])
        let p = try GoldenPostTests.savedProject(name, make: { made })
        #expect(p == made)
        let job = CAMEngine.generate(p)
        let hit = job.issues.contains { $0.severity == .error && $0.message.contains("so it cuts into that part") }
        #expect(hit == refused, "\(name): \(job.issues.map(\.message))")
        if refused {
            // It's T's part that's named, and only T's.
            #expect(job.issues.contains { $0.message.contains("comes within") && ($0.message.contains("“B: pocket S and T”") || $0.message.contains("“C: pocket T”")) },
                    "\(job.issues.map(\.message))")
        }
    }

    /// The shared shape's part and the rest are separate: B's band splits into one along S and one along T.
    @Test func theBandSplitsAlongTheSharedShape() throws {
        let (p, _) = try #require(Self.cases["parts-shared-shape-310"])
        let parts = ProtectedRegions(p, flattenTolerance: 0.01, arcTolerance: 0.005).parts.filter { $0.operation == Self.id(10) }
        #expect(Set(parts.map(\.shapeIDs)) == [[Self.id(1)], [Self.id(2)]], "\(parts.map(\.shapeIDs))")
        // A toolpath with no shared shape keeps one part.
        let (q, _) = try #require(Self.cases["parts-shared-shape-control-310"])
        #expect(ProtectedRegions(q, flattenTolerance: 0.01, arcTolerance: 0.005).parts.filter { $0.operation == Self.id(12) }.count == 1)
    }
}
