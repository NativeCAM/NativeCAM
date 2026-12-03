import Foundation
import Testing
@testable import CAMCore

/// Nothing NativeCAM adds to a job goes after the cut-out that frees its part (#345): from-model run again without
/// --outline, Add Toolpath, a template, an inlay pair. Each new toolpath goes before the earliest toolpath that frees it.
@Suite struct BeforeTheCutOutTests {
    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "345A0000-0000-4000-8000-%012d", n))! }
    static let endMill = ToolLibrary.starter.tool(number: 1)! // 1/4"
    static let eighth = ToolLibrary.starter.tool(number: 2)! // 1/8"

    static func runsAfter(_ p: Project) -> [String] {
        CAMEngine.generate(p).issues.filter { $0.message.contains("has cut its part free") }.map { "\($0.operation ?? ""): \($0.message)" }
    }

    /// A 200 × 150 mm board cut out through 19 mm MDF, with a 60 × 40 mm recess and a 10 mm hole inside it.
    static func board() -> Project {
        let board = DesignShape(id: id(1), name: "Board", kind: .rectangle(width: 200, height: 150, cornerRadius: 0), position: Vec2(125, 100), layer: "Cut out")
        let recess = DesignShape(id: id(2), name: "Recess", kind: .rectangle(width: 60, height: 40, cornerRadius: 0), position: Vec2(90, 100), layer: "Pocket")
        let hole = DesignShape(id: id(3), name: "Hole", kind: .circle(radius: 5), position: Vec2(180, 100), layer: "Holes")
        let cutOut = CAMOperation(id: id(10), name: "Cut out board", kind: .profile(ProfileParams(depth: .through(19))), shapeIDs: [board.id], tool: endMill)
        let stock = Stock(width: 250, height: 200, thickness: 19, materialName: "MDF", clearanceHeight: 10, plungeHeight: 2, materialKind: .mdf)
        return Project(name: "Board", displayUnits: .mm, stock: stock, machine: .avidPRO6060, shapes: [board, recess, hole], operations: [cutOut])
    }

    static func index(_ p: Project, _ name: String) -> Int? { p.operations.firstIndex { $0.name == name } }

    @Test func addToolpathGoesBeforeTheCutOut() {
        var p = Self.board()
        let k = p.addOperation(CAMOperation(name: "Pocket recess", kind: .pocket(PocketParams(depth: DepthSettings(cutDepth: 6))),
                                            shapeIDs: [Self.id(2)], tool: Self.endMill))
        #expect(k == 0 && p.operations.map(\.name) == ["Pocket recess", "Cut out board"])
        #expect(Self.runsAfter(p).isEmpty)
        // One that nothing frees (a pocket outside the board) still goes at the end.
        p.shapes.append(DesignShape(id: Self.id(4), name: "Outside", kind: .circle(radius: 5), position: Vec2(240, 190)))
        _ = p.addOperation(CAMOperation(name: "Drill outside", kind: .drill(DrillParams(depth: 3)), shapeIDs: [Self.id(4)], tool: Self.endMill))
        #expect(p.operations.last?.name == "Drill outside")
    }

    @Test func aTemplateGoesBeforeACutOutAlreadyThere() {
        let template = ToolpathTemplate(name: "Holes and recess", operations: [
            CAMOperation(name: "Pocket", kind: .pocket(PocketParams(depth: DepthSettings(cutDepth: 6))), shapeIDs: [], tool: Self.endMill,
                         vectorSelection: .layers(["Pocket"])),
            CAMOperation(name: "Drill", kind: .drill(DrillParams(depth: 10)), shapeIDs: [], tool: Self.endMill, vectorSelection: .layers(["Holes"])),
        ])
        let applied = template.apply(to: Self.board(), library: .starter)
        #expect(applied.project.operations.map(\.name) == ["Pocket", "Drill", "Cut out board"], "\(applied.project.operations.map(\.name))")
        #expect(Self.runsAfter(applied.project).isEmpty)
    }

    @Test func anInlayGoesBeforeTheCutOut() throws {
        var p = Self.board()
        let added = p.addInlay(InlayPairSettings(vBit: ToolLibrary.starter.tool(number: 5)!, clearanceTool: Self.endMill), shapes: [Self.id(2)])
        let pair = try #require(added)
        let cut = try #require(Self.index(p, "Cut out board"))
        #expect(try #require(Self.index(p, pair.pocket.name)) < cut, "\(p.operations.map(\.name))")
    }

    /// The issue's repro: the cabinet side made with the 1/4" bit (its 5 mm shelf-pin holes no bit fits), then
    /// `from-model --holes` again with the 1/8" bit. The bore goes before the cut-out, and nothing runs after it.
    static func rerun() throws -> Project {
        var p = try FromModelLiveTests.job("cabinet-side.3mf", units: .inch)
        p.deriveFromModel(FromModelLiveTests.id(2), DeriveRequest(outline: true, floors: true, holes: true, tool: Self.endMill))
        let r = p.deriveFromModel(FromModelLiveTests.id(2), DeriveRequest(outline: false, holes: true, tool: Self.eighth))
        // Fixed IDs, so the saved fixture reads back the same.
        var n = 20
        for old in p.shapes.map(\.id) + p.operations.map(\.id) where old != FromModelLiveTests.id(2) {
            let new = Self.id(n)
            n += 1
            for i in p.shapes.indices where p.shapes[i].id == old { p.shapes[i].id = new }
            for i in p.operations.indices {
                if p.operations[i].id == old { p.operations[i].id = new }
                p.operations[i].shapeIDs = p.operations[i].shapeIDs.map { $0 == old ? new : $0 }
            }
        }
        _ = r
        p.name = "from-model run again for its holes (#345)"
        return p
    }

    @Test func fromModelRunAgainGoesBeforeTheCutOut() throws {
        let p = try GoldenPostTests.savedProject("rerun-before-cutout-345", make: { try! Self.rerun() })
        #expect(p == (try Self.rerun()))
        let names = p.operations.map(\.name)
        let bore = try #require(names.firstIndex { $0.hasPrefix("Bore holes") })
        let cut = try #require(names.firstIndex { $0.hasPrefix("Cut out") })
        #expect(bore < cut && cut == names.count - 1, "\(names)")
        #expect(Self.runsAfter(p).isEmpty, "\(Self.runsAfter(p))")
    }
}
