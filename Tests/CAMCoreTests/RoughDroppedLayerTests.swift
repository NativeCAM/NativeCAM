import Foundation
import Testing
@testable import CAMCore

/// No 3D roughing layer is left unroughed anywhere without a warning, and a 3D finish says when it meets more material
/// than the roughing before it leaves by design (#365). Fixtures (`Fixtures/rough3d-dropped`): a floor 6 mm down with a
/// 6 mm wide trench to 12 mm along it, too narrow for the 1/4" end mill below the floor, roughed with each clearing;
/// the same finished with a 1/8" ball that does fit the trench; and the control, roughed with a 1/8" end mill that
/// reaches the trench.
struct RoughDroppedLayerTests {
    static let folder = GoldenPostTests.fixtures.appendingPathComponent("rough3d-dropped")
    typealias Catalog = Rough3DAdaptiveCatalogTests

    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "365D0000-0000-4000-8001-%012d", n))! }

    /// Loads a fixture. Update mode writes a missing one from `make`, but never replaces one.
    static func fixture(_ name: String, make: () -> Project) throws -> Project {
        let url = folder.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    /// The trench: 6 mm wide (|y| ≤ 3 about the model's centre), 12 mm down, in a floor 6 mm down, inside a rim.
    static func trench() -> DesignShape {
        let mesh = Catalog.heightField(id(1), width: 40, height: 30, n: 80, m: 60) { u, v in
            let x = 40 * u - 20, y = 30 * v - 15
            if abs(x) > 18 || abs(y) > 13 { return 16 }
            return abs(y) <= 3 ? 4 : 10
        }
        return DesignShape(id: id(2), name: "Trench", kind: .model(ModelSpec(mesh: mesh, depth: 16)), position: Vec2(40, 30))
    }

    static var eighthBall: Tool {
        var t = ToolLibrary.starter.tool(number: 7)!
        t.id = id(9)
        t.number = 11
        t.name = "1/8\" Ball Nose"
        t.diameter = 0.125.inch
        return t
    }

    static func job(_ name: String, clearing: Rough3DClearing, roughTool: Tool = Catalog.quarter, rest: Tool? = nil,
                    finish: Bool = false) -> Project {
        let shape = trench()
        var ops = [CAMOperation(id: id(3), name: "Rough the trench", kind: .rough3D(Rough3DParams(allowance: 0.5, clearing: clearing)),
                                shapeIDs: [shape.id], tool: roughTool)]
        if let rest {
            ops.append(CAMOperation(id: id(5), name: "Rest roughing", kind: .rough3D(Rough3DParams(allowance: 0.5)),
                                    shapeIDs: [shape.id], tool: rest))
        }
        if finish {
            ops.append(CAMOperation(id: id(4), name: "Finish the trench", kind: .finish3D(Finish3DParams(stepoverFraction: 0.2)),
                                    shapeIDs: [shape.id], tool: eighthBall))
        }
        return Catalog.project(name, shape: shape, ops: ops, units: .mm)
    }

    /// The trench's centre line, design XY.
    static let centre = Vec2(40, 30)

    /// The 1/4" end mill fits the floor but not the trench below it: each clearing warns, naming a spot in the trench and
    /// the depths it isn't roughed between, and still roughs the floor.
    @Test(arguments: [Rough3DClearing.offset, .raster, .adaptive])
    func aLayerTheBitDoesntFitIsNamed(_ clearing: Rough3DClearing) throws {
        let p = try Self.fixture("trench-\(clearing.rawValue)") { Self.job("A trench too narrow for the bit (\(clearing.rawValue))", clearing: clearing) }
        let job = CAMEngine.generate(p)
        #expect(!job.hasErrors, "\(job.issues.map(\.message))")
        let tp = try #require(job.toolpaths.first)
        let found = tp.warnings.filter { $0.contains("doesn't fit at every layer") }
        #expect(found.count == 1, "\(tp.warnings)")
        let w = try #require(found.first)
        #expect(w.contains("1 spot isn't roughed"), "\(w)")
        let deepest = try #require(tp.cuttingExtents).min.z
        #expect(deepest > -6 - 1e-6, "the bit went into the trench, to \(deepest)")
        #expect(deepest < -3.5, "the floor wasn't roughed")
        // The spot itself, from the engine's own list.
        let spots = try Self.spots(p)
        #expect(spots.count == 1)
        let s = try #require(spots.first)
        #expect(abs(s.point.y - Self.centre.y) < 3, "\(s.point)")
        #expect(s.left > 6, "\(s.left) mm left over the target")
    }

    /// The control: a 1/8" end mill reaches the trench, so nothing is dropped and no warning is given.
    @Test func aBitThatFitsDropsNothing() throws {
        let p = try Self.fixture("trench-eighth") {
            Self.job("A trench the bit fits", clearing: .offset, roughTool: ToolLibrary.starter.tool(number: 2)!, finish: true)
        }
        let job = CAMEngine.generate(p)
        #expect(!job.hasErrors, "\(job.issues.map(\.message))")
        let all = job.toolpaths.flatMap(\.warnings)
        #expect(!all.contains { $0.contains("doesn't fit at every layer") || $0.contains("This finish cuts") }, "\(all)")
        #expect(try Self.spots(p).isEmpty)
        #expect(try #require(job.toolpaths.first?.cuttingExtents).min.z < -11)
    }

    /// The 1/8" ball fits the trench the roughing left: the finish warns that it meets the trench's full depth, more than
    /// a layer and the allowance, and where.
    @Test func theFinishSaysWhatItMeets() throws {
        let p = try Self.fixture("trench-finish") { Self.job("A finish into the unroughed trench", clearing: .offset, finish: true) }
        let job = CAMEngine.generate(p)
        #expect(!job.hasErrors, "\(job.issues.map(\.message))")
        let finish = try #require(job.toolpaths.last)
        let found = finish.warnings.filter { $0.contains("This finish cuts") }
        #expect(found.count == 1, "\(finish.warnings)")
        // Measured on the material before and after the finish: the trench is 8 mm below the roughing's first layer.
        let before = Fixture.simulate([try #require(job.toolpaths.first)], stock: p.stock, cell: 0.5)
        let after = Fixture.simulate(job.toolpaths, stock: p.stock, cell: 0.5)
        let e = try #require(FinishStock.expected(before: p.operations[1], in: p))
        let x = try #require(FinishStock.excess(before: before, after: after, expected: e))
        #expect(x.depth > 7, "\(x.depth)")
        #expect(abs(x.at.y - Self.centre.y) < 3, "\(x.at)")
    }

    /// A smaller rest roughing after the 1/4" one reaches the trench before the finish (#371): the first roughing's
    /// warning becomes a note naming it, and the finish meets nothing it shouldn't.
    @Test func aLaterRoughingThatReachesTheSpotsTurnsTheWarningIntoANote() throws {
        let p = try Self.fixture("trench-rest") {
            Self.job("A smaller rest roughing reaches the trench", clearing: .offset, rest: ToolLibrary.starter.tool(number: 2)!, finish: true)
        }
        let job = CAMEngine.generate(p)
        #expect(!job.hasErrors, "\(job.issues.map(\.message))")
        let first = try #require(job.toolpaths.first)
        #expect(!first.warnings.contains { $0.contains("doesn't fit at every layer") }, "\(first.warnings)")
        let note = try #require(first.notes?.first { $0.contains("doesn't fit at every layer") })
        #expect(note.contains("'Rest roughing' roughs them after it"), "\(note)")
        #expect(job.issues.contains { $0.severity == .info && $0.message == note && $0.operation == first.name })
        #expect(!job.issues.contains { $0.severity == .warning && ($0.message.contains("doesn't fit at every layer") || $0.message.contains("This finish cuts")) },
                "\(job.issues.map(\.message))")
        #expect(job.toolpaths.allSatisfy { $0.droppedCheck == nil })
    }

    /// A later roughing with the same 1/4" bit reaches nothing more, so the warning stays, and so does the finish's.
    @Test func aLaterRoughingThatDoesntReachThemKeepsTheWarning() throws {
        let p = try Self.fixture("trench-rest-same-bit") {
            Self.job("A rest roughing with the same bit", clearing: .offset, rest: Catalog.quarter, finish: true)
        }
        let job = CAMEngine.generate(p)
        let first = try #require(job.toolpaths.first)
        let w = try #require(first.warnings.first { $0.contains("doesn't fit at every layer") })
        #expect(w.contains("Add a 3D roughing with a smaller bit after this one, before the finish, or use a smaller bit for this roughing; a second roughing re-cuts the whole area, so it may take longer."), "\(w)")
        #expect(job.issues.contains { $0.severity == .warning && $0.message.contains("This finish cuts") }, "\(job.issues.map(\.message))")
    }

    /// The demo relief: nothing is dropped and the finish meets nothing it shouldn't, though one floor cell at the foot
    /// of a steep slope (X 142.1 Y 97.9 mm) reads 6.4 mm of stock straight down. That's the skin every layer keeps
    /// beside a wall (#365 first took it for a dropped layer): the finish check counts only stock wider than the skin.
    @Test func theDemoReliefIsQuiet() throws {
        let p = try InvariantSweep.project("deviation/relief.nativecam")
        #expect(try Self.spots(p).isEmpty)
        let job = CAMEngine.generate(p)
        let all = job.toolpaths.flatMap(\.warnings)
        #expect(!all.contains { $0.contains("doesn't fit at every layer") || $0.contains("This finish cuts") }, "\(all)")
    }

    /// The engine's dropped spots for the job's first toolpath, a 3D roughing.
    static func spots(_ p: Project) throws -> [Model3DGenerator.DroppedSpot] {
        let op = p.operations[0]
        guard case let .rough3D(params) = op.kind else { return [] }
        let tool = op.tool
        var w: [String] = []
        let s = try #require(Model3DGenerator.setup(
            shapes: p.shapes(for: op), boundary: params.boundary, margin: params.boundaryMargin ?? Rough3DParams.autoMargin(tool: tool),
            tool: tool, stock: p.stock, preferredCell: max(0.2, min(1.0, tool.diameter / 10)), warnings: &w))
        let target = Model3DGenerator.roughTargets(s, allowance: params.allowance)
        let deepest = Double(try #require(target.filter { $0.isFinite }.min()))
        let layers = Model3DGenerator.roughLayers(s, target: target, deepest: deepest, params: params, tool: tool)
        return Model3DGenerator.droppedSpots(layers, setup: s, target: target, tool: tool, arcTolerance: 0.005) { _ in [] }
    }
}
