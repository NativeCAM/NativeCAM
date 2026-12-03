import Foundation
import Testing
@testable import CAMCore

/// A shape whose loops make more than one region (a derived slice that splits in two, or two closed loops drawn as one
/// vector) names each region in the parts-check refusal, rather than leaving one as "a part" (#320).
@Suite struct RegionNamesTests {
    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "320A0000-0000-4000-8000-%012d", n))! }

    static func square(_ x: Double, _ y: Double, _ w: Double) -> Polyline {
        Polyline([Vec2(x, y), Vec2(x + w, y), Vec2(x + w, y + w), Vec2(x, y + w)], closed: true)
    }

    /// One vector, "Two blocks", of two 40 mm squares 4 mm apart, cut out with the 1/4" end mill: its 6.35 mm reach is
    /// more than the gap.
    static func project() -> Project {
        let shape = DesignShape(id: id(1), name: "Two blocks", kind: .paths([square(0, 0, 40), square(44, 0, 40)]), position: Vec2(30, 30))
        var bit = ToolLibrary.starter.tool(number: 1)!
        bit.cutting.feedRate = 9246 // the MDF chart's chip load, so the fixture says only what it's for
        let op = CAMOperation(id: id(2), name: "Cut out", kind: .profile(ProfileParams(side: .outside, direction: .climb,
                                                                                         depth: DepthSettings(cutDepth: 19.5))),
                              shapeIDs: [shape.id], tool: bit)
        let stock = Stock(width: 200, height: 120, thickness: 19, materialName: "MDF", clearanceHeight: 10, plungeHeight: 2, materialKind: .mdf)
        var machine = MachineProfile.avidPRO6060
        machine.outputUnits = .mm
        return Project(name: "One vector, two regions (#320)", displayUnits: .mm, stock: stock, machine: machine, shapes: [shape],
                       operations: [op])
    }

    @Test func everyRegionIsNamed() throws {
        let p = try GoldenPostTests.savedProject("region-names-320", make: { Self.project() })
        #expect(p == Self.project())
        let error = try #require(CAMEngine.generate(p).issues.first { $0.severity == .error && $0.message.contains("apart") }).message
        #expect(error.contains("“Two blocks (part 1 of 2)”") && error.contains("“Two blocks (part 2 of 2)”") && !error.contains("a part”"),
                "\(error)")
    }

    /// One loop, one region: the name is the shape's alone.
    @Test func aSingleRegionKeepsItsName() {
        let p = Self.project()
        let shape = p.shapes[0]
        let regions = Region.build(from: shape.polylines(), fill: .evenOdd)
        let ctx = GenerationContext(stock: p.stock, machine: p.machine, flattenTolerance: 0.01)
        #expect(ProfileGenerator.regionNames(regions, shapes: [shape], context: ctx) == ["Two blocks (part 1 of 2)", "Two blocks (part 2 of 2)"])
        var one = shape
        one.kind = .paths([Self.square(0, 0, 40)])
        #expect(ProfileGenerator.regionNames(Region.build(from: one.polylines(), fill: .evenOdd), shapes: [one], context: ctx) == ["Two blocks"])
    }
}
