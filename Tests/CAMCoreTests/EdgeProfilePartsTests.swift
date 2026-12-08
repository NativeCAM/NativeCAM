import Foundation
import Testing
@testable import CAMCore

/// #399: an edge profile whose bit reaches the part another toolpath cuts gouges it. Refused, naming both and the gap,
/// as a profile's cut is (#190). Flat and wrapped. Saved projects in `Fixtures/edge-profile` (listed in its README).
struct EdgeProfilePartsTests {
    static let folder = GoldenPostTests.fixtures.appendingPathComponent("edge-profile")

    static func saved(_ name: String, make: () throws -> Project) throws -> Project {
        let url = folder.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    static func rect(_ name: String, _ w: Double, _ h: Double, at c: Vec2, corner: Double = 0) -> DesignShape {
        DesignShape(name: name, kind: .rectangle(width: w, height: h, cornerRadius: corner), position: c)
    }

    /// The issue's setup: an 80 × 50 mm panel with a 1-1/2" roundover (the stepped form bit of `projects/edge-profile-v18`)
    /// and a 30 × 50 mm Part B `gap` mm right of it, a 16 × 30 mm recess in it pocketed 3 mm deep with the 1/4" end mill.
    /// Flat, 38 mm thick; or `wrapped` round a 76 mm blank.
    static func job(gap: Double, wrapped: Bool, cutOutB: Bool = false) throws -> Project {
        let url = GoldenPostTests.fixtures.appendingPathComponent("projects/edge-profile-v18.nativecam")
        let v18 = try Project.decode(Data(contentsOf: url))
        let roundover = try #require(v18.operations.first { $0.name == "Round over, stepped" })
        var p: Project
        if wrapped {
            p = try RotaryDeviationTests.copy("restart/wrapped-rectangle")
            p.stock.rotary?.diameter = 76
            p.stock.height = .pi * 76
            p.stock.thickness = 38
        } else {
            p = v18
            p.stock.width = 300
            p.stock.height = 120
            p.stock.thickness = 38
        }
        p.shapes = []
        p.operations = []
        let y = p.stock.height / 2
        let panel = rect("Panel", 80, 50, at: Vec2(150, y), corner: 8)
        let b = rect("Part B", 30, 50, at: Vec2(190 + gap + 15, y))
        let recess = rect("Recess", 16, 30, at: Vec2(190 + gap + 15, y))
        p.shapes = [panel, b, recess]
        var e = EdgeProfileParams(edges: .outside)
        e.passCount = 1
        e.leads = nil
        p.operations.append(CAMOperation(name: "Roundover", kind: .edgeProfile(e), shapeIDs: [panel.id], tool: roundover.tool))
        p.operations.append(CAMOperation(name: "Recess", kind: .pocket(PocketParams(depth: DepthSettings(cutDepth: 3))),
                                         shapeIDs: [recess.id], tool: ToolLibrary.starter.tool(number: 1)!))
        if cutOutB {
            let cut = ProfileParams(side: .outside, depth: DepthSettings(cutDepth: 6))
            p.operations.append(CAMOperation(name: "Cut out B", kind: .profile(cut), shapeIDs: [b.id], tool: ToolLibrary.starter.tool(number: 1)!))
        }
        return p
    }

    static let cases: [(name: String, gap: Double, wrapped: Bool, cutOutB: Bool, refused: Bool, part: String)] = [
        ("roundover-into-part-10", 10, false, false, true, "Recess"),
        // B drawn but cut by no toolpath is still the part its recess is pocketed in (#403): the bit reaches its outline,
        // though not the recess. Cut out by its own profile, it's that profile's part.
        ("roundover-past-uncut-part-20", 20, false, false, true, "Part B"),
        ("roundover-into-cut-out-part-20", 20, false, true, true, "Cut out B"),
        ("roundover-clear-of-part-40", 40, false, false, false, ""),
        ("roundover-into-part-10-wrapped", 10, true, false, true, "Recess"),
        ("roundover-clear-of-part-40-wrapped", 40, true, false, false, ""),
    ]

    @Test(arguments: cases.indices) func anEdgeProfileIntoAnotherPartIsRefused(_ k: Int) throws {
        let (name, gap, wrapped, cutOutB, refused, part) = Self.cases[k]
        let p = try Self.saved(name) { try Self.job(gap: gap, wrapped: wrapped, cutOutB: cutOutB) }
        let job = CAMEngine.generate(p)
        let tp = try #require(job.toolpaths.first { $0.name == "Roundover" })
        let errors = tp.errors ?? []
        #expect(!tp.isEmpty)
        #expect(job.hasErrors == refused, "\(name): \(job.issues)")
        if refused {
            let e = try #require(errors.first)
            #expect(errors.count == 1 && e.contains("“Panel”") && e.contains("“\(part)”") && e.contains("cuts into that part"),
                    "\(e)")
        }
    }

    /// Rounding over two parts in one toolpath is fine: neither is another toolpath's part. So is a cut-out along the
    /// panel's own edge (the same shape).
    @Test func itsOwnShapesAndACutOutAlongThemAreNotRefused() throws {
        var p = try Self.job(gap: 40, wrapped: false)
        p.operations.removeAll { $0.name == "Recess" }
        let b = try #require(p.shapes.first { $0.name == "Part B" })
        p.operations[0].shapeIDs.append(b.id)
        let panel = try #require(p.shapes.first { $0.name == "Panel" })
        p.operations.append(CAMOperation(name: "Cut out", kind: .profile(ProfileParams(side: .outside, depth: DepthSettings(cutDepth: 20))),
                                         shapeIDs: [panel.id], tool: ToolLibrary.starter.tool(number: 1)!))
        let job = CAMEngine.generate(p)
        let rounded = try #require(job.toolpaths.first { $0.name == "Roundover" })
        #expect(rounded.errors == nil, "\(rounded.errors ?? [])")
    }
}
