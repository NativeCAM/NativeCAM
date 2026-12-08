import Foundation
import Testing
@testable import CAMCore

/// #403: a drawn part, a closed shape no toolpath cuts with a pocket or V-carve cut inside it, is material that must
/// stay. Another toolpath's bit reaching it is refused, as one reaching a cut-out part is (#190, #399), and the deviation
/// map keeps its whole top. Saved projects in `Fixtures/drawn-parts` (listed in its README).
struct DrawnPartTests {
    static let folder = GoldenPostTests.fixtures.appendingPathComponent("drawn-parts")

    static func saved(_ name: String, make: () throws -> Project) throws -> Project {
        let url = folder.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    static let endMill = ToolLibrary.starter.tool(number: 1)!

    /// `EdgeProfilePartsTests.job` (a panel with a 1-1/2" roundover, Part B `gap` mm right of it with a pocketed recess),
    /// flat or wrapped.
    static func job(gap: Double, wrapped: Bool = false) throws -> Project {
        try EdgeProfilePartsTests.job(gap: gap, wrapped: wrapped)
    }

    static func shape(_ p: Project, _ name: String) throws -> DesignShape {
        try #require(p.shapes.first { $0.name == name })
    }

    // MARK: post

    /// A profile cutting out the panel with a 1/4" end mill 2 mm from B's outline: its bit reaches B, which no toolpath
    /// cuts out but its recess is pocketed in. Refused, naming B and the pocket (the class of #190).
    @Test func aProfileIntoADrawnPartIsRefused() throws {
        let p = try Self.saved("profile-into-drawn-part") {
            var p = try Self.job(gap: 2)
            let panel = try Self.shape(p, "Panel")
            p.operations[0] = CAMOperation(name: "Cut out panel",
                                           kind: .profile(ProfileParams(side: .outside, depth: DepthSettings(cutDepth: 6))),
                                           shapeIDs: [panel.id], tool: Self.endMill)
            return p
        }
        let job = CAMEngine.generate(p)
        let tp = try #require(job.toolpaths.first { $0.name == "Cut out panel" })
        let e = try #require(tp.errors?.first, "\(job.issues)")
        #expect(e.contains("the part “Part B” drawn round what “Recess” cuts") && e.contains("“Panel”"), "\(e)")
    }

    /// The same profile with B 20 mm away: clear of it.
    @Test func aProfileClearOfADrawnPartIsNotRefused() throws {
        var p = try Self.job(gap: 20)
        let panel = try Self.shape(p, "Panel")
        p.operations[0] = CAMOperation(name: "Cut out panel", kind: .profile(ProfileParams(side: .outside, depth: DepthSettings(cutDepth: 6))),
                                       shapeIDs: [panel.id], tool: Self.endMill)
        let job = CAMEngine.generate(p)
        #expect(!job.hasErrors, "\(job.issues)")
    }

    /// A V-carve inside a drawn shape makes it a part too.
    @Test func aVCarveInsideMakesADrawnPart() throws {
        let p = try Self.saved("roundover-into-vcarved-drawn-part") {
            var p = try Self.job(gap: 20)
            let recess = try Self.shape(p, "Recess")
            p.operations[1] = CAMOperation(name: "Carve", kind: .vcarve(VCarveParams()), shapeIDs: [recess.id],
                                           tool: ToolLibrary.starter.tool(number: 6)!)
            return p
        }
        let job = CAMEngine.generate(p)
        let tp = try #require(job.toolpaths.first { $0.name == "Roundover" })
        let e = try #require(tp.errors?.first, "\(job.issues)")
        #expect(e.contains("the part “Part B” drawn round what “Carve” cuts"), "\(e)")
    }

    /// A drawn border round the whole job (the panel and B inside it) outlines the sheet, not a part: the roundover isn't
    /// refused for it, and it isn't a drawn part. B, the innermost shape round the recess, still is.
    @Test func aBorderRoundTheJobIsNotAPart() throws {
        let p = try Self.saved("border-round-the-job") {
            var p = try Self.job(gap: 40)
            p.shapes.append(EdgeProfilePartsTests.rect("Border", 290, 110, at: Vec2(150, p.stock.height / 2)))
            return p
        }
        let drawn = ProtectedRegions.drawnParts(p, operations: p.operations, flattenTolerance: 0.05)
        #expect(drawn.map(\.shape.name) == ["Part B"])
        let job = CAMEngine.generate(p)
        #expect(!job.hasErrors, "\(job.issues)")
    }

    /// A shape no pocket or V-carve cuts inside isn't a part (a construction line, a sketch). Nor is a pocketed shape's
    /// outline drawn round it when that outline is cut out: it's the cut-out's part.
    @Test func onlyAnUncutShapeRoundAPocketIsADrawnPart() throws {
        var p = try Self.job(gap: 20)
        p.operations.removeAll { $0.name == "Recess" }
        #expect(ProtectedRegions.drawnParts(p, operations: p.operations, flattenTolerance: 0.05).isEmpty)
        #expect(!CAMEngine.generate(p).hasErrors)
        var q = try Self.job(gap: 20, wrapped: false)
        let b = try Self.shape(q, "Part B")
        q.operations.append(CAMOperation(name: "Cut out B", kind: .profile(ProfileParams(side: .outside, depth: DepthSettings(cutDepth: 6))),
                                         shapeIDs: [b.id], tool: Self.endMill))
        #expect(ProtectedRegions.drawnParts(q, operations: q.operations, flattenTolerance: 0.05).isEmpty)
    }

    /// A toolpath cutting inside the drawn part (a hole profiled inside B, 1 mm from its edge) cuts it by design: not refused.
    @Test func aCutInsideTheDrawnPartIsNotRefused() throws {
        let p = try Self.saved("hole-inside-drawn-part") {
            var p = try Self.job(gap: 40)
            p.operations.removeAll { $0.name == "Roundover" }
            let hole = DesignShape(name: "Hole", kind: .circle(radius: 4), position: Vec2(190 + 40 + 5, p.stock.height / 2 + 20))
            p.shapes.append(hole)
            p.operations.append(CAMOperation(name: "Hole", kind: .profile(ProfileParams(side: .inside, depth: DepthSettings(cutDepth: 6))),
                                             shapeIDs: [hole.id], tool: Self.endMill))
            return p
        }
        let job = CAMEngine.generate(p)
        #expect(!job.hasErrors, "\(job.issues)")
    }

    // MARK: Deviation map

    /// The map keeps B's whole top, as `post` does: the roundover's gouge in B starts at B's outline (X 210), not a bit's
    /// width from the recess. Flat.
    @Test func theMapKeepsTheDrawnPartsTop() throws {
        let p = try EdgeProfilePartsTests.saved("roundover-past-uncut-part-20") { try Self.job(gap: 20) }
        let design = DeviationTarget.design2D(p)
        let b = try Self.shape(p, "Part B")
        let loops = b.polylines(tolerance: 0.01)
        #expect(design.keep.contains { k in loops.contains { abs($0.area - k.area) < 1e-6 && $0.bounds == k.bounds } })
        let c = try DeviationTests.compare(p)
        let g = try #require(c.report.gouges.first, "\(c.report.lines(units: .mm))")
        #expect(g.toolpath == "Roundover" && g.x < 211 && g.x > 209.5, "\(g)")
    }
}
