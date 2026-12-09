import Foundation
import Testing
@testable import CAMCore

/// #411: an edge profile, chamfer or outside profile shapes its own part, so a shape drawn on that part's face (a
/// decorative border, a label outline) isn't another part, though a pocket or V-carve is cut inside it. What the pocket
/// or V-carve cuts is still held by its own band, so a bit that reaches it is still refused. Saved projects in
/// `Fixtures/drawn-parts` (listed in its README); the sign ones are the tryout's fp4d and fp4j.
struct SignPartsTests {
    static func fixture(_ name: String) throws -> Project {
        try Project.decode(Data(contentsOf: DrawnPartTests.folder.appendingPathComponent(name + ".nativecam")))
    }

    static func errors(_ job: JobResult) -> [String] { job.issues.filter { $0.severity == .error }.map(\.message) }

    /// fp4d, fp4j and the chamfer and cut-out forms: refused before #411 for the drawn border or label, now posted.
    @Test(arguments: ["sign-border-inside-roundover", "sign-label-inside-roundover", "sign-border-inside-chamfer",
                      "sign-cut-out-past-border"])
    func aShapeDrawnOnTheSignIsNotAnotherPart(_ name: String) throws {
        let p = try Self.fixture(name)
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(job.issues)")
        // The border or label is still a drawn part, for any other toolpath that reaches it.
        let drawn = ProtectedRegions.drawnParts(p, operations: p.operations, flattenTolerance: 0.05).map(\.shape.name)
        #expect(drawn.contains("Border") || drawn.contains("Label"), "\(drawn)")
    }

    /// The same signs with the pocket or carving within the bit's reach: refused for what it cuts, not for the line
    /// drawn round it.
    @Test(arguments: [("sign-pocket-in-roundover-reach", "Roundover", "the part “Recess” cuts"),
                      ("sign-carving-in-roundover-reach", "Roundover", "the part “V-carve” cuts"),
                      ("sign-carving-in-chamfer-reach", "Chamfer", "the part “V-carve” cuts")])
    func whatTheInnerToolpathCutsIsStillRefused(_ name: String, _ toolpath: String, _ part: String) throws {
        let job = CAMEngine.generate(try Self.fixture(name))
        let tp = try #require(job.toolpaths.first { $0.name == toolpath })
        let errors = tp.errors ?? []
        #expect(errors.contains { $0.contains(part) }, "\(job.issues)")
        #expect(!errors.contains { $0.contains("drawn round") }, "\(errors)")
    }

    /// A drawn part in a hole another toolpath cuts through the frame isn't on the frame's face: it stays a part to the
    /// frame's roundover. (The roundover is refused for the hole's wall first, so this is checked on the regions.)
    @Test func aDrawnPartInAHoleOfThePartStaysAPart() throws {
        let p = try Self.fixture("frame-part-in-hole-roundover")
        let roundover = try #require(p.operations.first { $0.name == "Roundover" })
        let shapes = p.shapes(for: roundover)
        let regions = ProtectedRegions(p, flattenTolerance: 0.01, arcTolerance: 0.005)
        let outline = ProtectedRegions.ownPart(roundover, project: p, shapes: shapes, flattenTolerance: 0.01)
        #expect(!outline.isEmpty)
        let kept = regions.excluding(roundover.id, angle: nil, shapes: Set(shapes.map(\.id)), outline: outline)
        #expect(kept.parts.contains { $0.drawn == "Part B" })
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).contains { $0.contains("Refused") }, "\(job.issues)")
    }

    /// On the fp4d sign the border is excluded for the roundover, and only for it: a pocket's or an inside profile's
    /// own part is never the sign's face.
    @Test func onlyAToolpathShapingThePartsEdgeOwnsItsFace() throws {
        let p = try Self.fixture("sign-border-inside-roundover")
        let roundover = try #require(p.operations.first { $0.name == "Roundover" })
        let shapes = p.shapes(for: roundover)
        let outline = ProtectedRegions.ownPart(roundover, project: p, shapes: shapes, flattenTolerance: 0.01)
        let regions = ProtectedRegions(p, flattenTolerance: 0.01, arcTolerance: 0.005)
        #expect(regions.parts.contains { $0.drawn == "Border" })
        #expect(!regions.excluding(roundover.id, angle: nil, shapes: Set(shapes.map(\.id)), outline: outline).parts.contains { $0.drawn == "Border" })
        for kind: OperationKind in [.pocket(PocketParams(depth: DepthSettings(cutDepth: 3))),
                                    .profile(ProfileParams(side: .inside, depth: DepthSettings(cutDepth: 3))),
                                    .profile(ProfileParams(side: .on, depth: DepthSettings(cutDepth: 3)))] {
            var op = roundover
            op.kind = kind
            #expect(ProtectedRegions.ownPart(op, project: p, shapes: shapes, flattenTolerance: 0.01).isEmpty, "\(kind)")
        }
    }

    /// fp4d posted in mm on Grbl and on OpenSBP: the same, whatever the units and the post.
    @Test(arguments: ["grbl", "openSBP"])
    func theSignPostsInMMOnOtherControllers(_ family: String) throws {
        var p = try Self.fixture("sign-border-inside-roundover")
        p.machine = p.machine.onController(family)
        p.machine.outputUnits = .mm
        p.displayUnits = .mm
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(job.issues)")
    }

    /// The #399 roundover round a 120 × 100 mm panel with a border drawn 2 mm inside it and a 10 mm recess pocketed in
    /// the middle, flat and wrapped: the roundover crosses the border, as asked, and isn't refused. With the recess 5 mm
    /// from the edge instead, inside the bit's 26 mm reach, it is.
    @Test(arguments: [false, true])
    func aBorderOnAPanelIsNotAPartFlatOrWrapped(_ wrapped: Bool) throws {
        func panel(recessAt offset: Double) throws -> JobResult {
            var p = try EdgeProfilePartsTests.job(gap: 40, wrapped: wrapped)
            let roundover = try #require(p.operations.first { $0.name == "Roundover" })
            let centre = Vec2(150, p.stock.height / 2)
            let panel = EdgeProfilePartsTests.rect("Panel", 120, 100, at: centre, corner: 8)
            let border = EdgeProfilePartsTests.rect("Panel border", 116, 96, at: centre, corner: 6)
            let recess = EdgeProfilePartsTests.rect("Panel recess", 10, 10, at: centre + Vec2(0, offset))
            p.shapes = [panel, border, recess]
            var r = roundover
            r.shapeIDs = [panel.id]
            p.operations = [r, CAMOperation(name: "Panel recess", kind: .pocket(PocketParams(depth: DepthSettings(cutDepth: 2))),
                                            shapeIDs: [recess.id], tool: ToolLibrary.starter.tool(number: 1)!)]
            #expect(ProtectedRegions.drawnParts(p, operations: p.operations, flattenTolerance: 0.05).map(\.shape.name) == ["Panel border"])
            return CAMEngine.generate(p)
        }
        let clear = try panel(recessAt: 0)
        #expect(!(clear.toolpaths.first { $0.name == "Roundover" }?.errors ?? []).contains { $0.contains("Refused") }, "\(clear.issues)")
        let reached = try panel(recessAt: 40)
        let errors = reached.toolpaths.first { $0.name == "Roundover" }?.errors ?? []
        #expect(errors.contains { $0.contains("the part “Panel recess” cuts") }, "\(reached.issues)")
    }
}
