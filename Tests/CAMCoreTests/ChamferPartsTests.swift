import Foundation
import Testing
@testable import CAMCore

/// #405: a chamfer whose bit reaches the part another toolpath cuts gouges it. Refused, naming both and the gap, as a
/// profile's (#190) and an edge profile's (#399) cut is. Flat and wrapped, V-bit and form bit. Saved projects in
/// `Fixtures/chamfer-parts` (listed in its README).
struct ChamferPartsTests {
    static let folder = GoldenPostTests.fixtures.appendingPathComponent("chamfer-parts")

    static func saved(_ name: String, make: () throws -> Project) throws -> Project {
        let url = folder.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    static let vBit = ToolLibrary.starter.tool(number: 6)!  // 90° V-bit 1/2"

    static func cove() throws -> Tool {
        try #require(try RotaryDeviationTests.copy("projects/chamfer-v19").operations.first { $0.name == "Cove chamfer" }).tool
    }

    /// `EdgeProfilePartsTests.job` (a panel, and Part B `gap` mm right of it with a pocketed recess) with the roundover
    /// replaced by a chamfer round the panel: `tool`, top edge, outside, `width` wide. `cutOutB` cuts B out instead of
    /// leaving it a drawn part.
    static func job(gap: Double, wrapped: Bool, tool: Tool, width: Double, cutOutB: Bool = false) throws -> Project {
        var p = try EdgeProfilePartsTests.job(gap: gap, wrapped: wrapped, cutOutB: cutOutB)
        let panel = try #require(p.shapes.first { $0.name == "Panel" })
        p.operations[0] = CAMOperation(name: "Chamfer", kind: .chamfer(ChamferParams(side: .outside, edge: .top, width: width)),
                                       shapeIDs: [panel.id], tool: tool)
        return p
    }

    static let cases: [(name: String, gap: Double, wrapped: Bool, form: Bool, cutOutB: Bool, refused: String?)] = [
        // A 5 mm V-bit chamfer reaches 10 mm out at the top: the pocketed recess (and B, a drawn part) 3 mm away.
        ("vbit-into-part-3", 3, false, false, false, "Part B"),
        ("vbit-into-part-3-wrapped", 3, true, false, false, "Part B"),
        ("vbit-into-cut-out-part-3", 3, false, false, true, "Cut out B"),
        ("vbit-clear-of-part-20", 20, false, false, false, nil),
        ("vbit-clear-of-part-20-wrapped", 20, true, false, false, nil),
        // A 3 mm cove chamfer with the form bit of `projects/chamfer-v19`.
        ("cove-into-part-1", 1, false, true, false, "Part B"),
        ("cove-clear-of-part-20", 20, false, true, false, nil),
    ]

    @Test(arguments: cases.indices) func aChamferIntoAnotherPartIsRefused(_ k: Int) throws {
        let (name, gap, wrapped, form, cutOutB, refused) = Self.cases[k]
        let p = try Self.saved(name) {
            try Self.job(gap: gap, wrapped: wrapped, tool: form ? try Self.cove() : Self.vBit, width: form ? 3 : 5, cutOutB: cutOutB)
        }
        let job = CAMEngine.generate(p)
        let tp = try #require(job.toolpaths.first { $0.name == "Chamfer" })
        #expect(!tp.isEmpty)
        let errors = (tp.errors ?? []).filter { $0.contains("Refused: the chamfer round") }
        if let part = refused {
            #expect(errors.contains { $0.contains("“Panel”") && $0.contains("“\(part)”") && $0.contains("cuts into that part") },
                    "\(name): \(job.issues)")
            #expect(job.hasErrors)
        } else {
            #expect(errors.isEmpty, "\(name): \(errors)")
        }
    }

    /// A chamfer on the recess's own floor edge (bottom edge, inside the pocket) and one round B's cut-out, on the same
    /// shapes as the pocket and the profile: neither is refused for the part it bevels.
    @Test func aChamferOnTheShapesAnotherToolpathCutsIsNotRefused() throws {
        var p = try EdgeProfilePartsTests.job(gap: 20, wrapped: false, cutOutB: true)
        p.operations.removeAll { $0.name == "Roundover" }
        let recess = try #require(p.shapes.first { $0.name == "Recess" })
        let b = try #require(p.shapes.first { $0.name == "Part B" })
        p.operations.append(CAMOperation(name: "Floor chamfer",
                                         kind: .chamfer(ChamferParams(side: .inside, edge: .bottom, width: 1, startDepth: 3)),
                                         shapeIDs: [recess.id], tool: Self.vBit))
        p.operations.append(CAMOperation(name: "Edge chamfer", kind: .chamfer(ChamferParams(side: .inside, edge: .top, width: 2)),
                                         shapeIDs: [b.id], tool: Self.vBit))
        let job = CAMEngine.generate(p)
        for name in ["Floor chamfer", "Edge chamfer"] {
            let tp = try #require(job.toolpaths.first { $0.name == name })
            #expect(!(tp.errors ?? []).contains { $0.contains("Refused: the chamfer round") }, "\(name): \(tp.errors ?? [])")
        }
    }
}
