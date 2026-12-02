import Foundation
import Testing
@testable import CAMCore

/// A V-carve whose flat is deeper than the bit's V reaches (#321): an inlay plug cut deeper than S + C allows, or a flat
/// depth below the V. Clearing that flat, the bit's side cuts into the walls, and the V-carve surface check (#283)
/// refuses it, rightly. Its error used to call that "a NativeCAM bug"; it now says the flat is deeper than the V and what
/// to change. Fixtures in `Fixtures/vcarve-too-deep-321` (see its README).
struct VCarveTooDeepTests {
    static let folder = GoldenPostTests.fixtures.appendingPathComponent("vcarve-too-deep-321")

    static func fixture(_ name: String, make: () throws -> Project) throws -> Project {
        let url = folder.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    /// The issue's bit: a 1/2" 90° V-bit with a 0.030" flat, whose V is (12.7 − 0.762) / 2 = 5.969 mm (0.235") tall.
    static let flatNinety: Tool = {
        var t = Tool(id: UUID(uuidString: "3210D000-0000-4000-8000-000000000001")!, number: 3, name: "1/2\" 90° V-bit, 0.030\" flat",
                     shape: .vBit, diameter: 12.7, fluteLength: 12, includedAngle: 90, tipDiameter: 0.762,
                     cutting: CuttingData(spindleRPM: 18000, feedRate: 2540, plungeRate: 635, stepdown: 3, stepoverFraction: 0.1))
        t.stickout = 1.5.inch
        return t
    }()

    /// `projects/inlay-v6` with both sides cut by `flatNinety` at a pocket depth of `depth` mm.
    static func inlay(pocketDepth depth: Double) throws -> Project {
        var p = try GoldenPostTests.savedProject("inlay-v6") { fatalError("frozen") }
        for i in p.operations.indices {
            guard case var .vcarve(v) = p.operations[i].kind, let inlay = v.inlay else { continue }
            p.operations[i].tool = flatNinety
            if inlay.role == .plug { v.inlay?.pocketDepth = depth } else { v.flatDepth = depth }
            p.operations[i].kind = .vcarve(v)
        }
        return p
    }

    /// `vcarve-detail/sign` with no detail bit, plus a 40 × 30 mm panel, carved by `flatNinety` to a 6.5 mm flat the
    /// V-bit clears itself, on 200 mm wide stock.
    static func deepFlat() throws -> Project {
        var p = try VCarveDetailTests.fixture("sign")
        p.name = "Flat deeper than the V"
        p.operations[0].tool = flatNinety
        guard case var .vcarve(v) = p.operations[0].kind else { fatalError("not a V-carve") }
        v.detailTool = nil
        v.flatDepth = 6.5
        p.operations[0].kind = .vcarve(v)
        // A panel wide enough for the flat: the sign's strokes are too narrow to reach it.
        let panel = DesignShape(id: UUID(uuidString: "3210D000-0000-4000-8000-000000000002")!, name: "Panel",
                                kind: .rectangle(width: 40, height: 30, cornerRadius: 0), position: Vec2(160, 35))
        p.shapes.append(panel)
        p.operations[0].shapeIDs.append(panel.id)
        p.stock.width = 200
        return p
    }

    static func surfaceErrors(_ p: Project) -> [String] {
        CAMEngine.generate(p).issues.filter { $0.severity == .error && $0.message.contains("below the carving's walls") }.map(\.message)
    }

    /// The issue's case: a 0.200" pocket depth cuts the plug 0.2425" deep, under the V's 0.235". It's still refused, now
    /// saying why and what to change; nothing calls it a NativeCAM bug.
    @Test func aPlugDeeperThanTheVSaysSo() throws {
        let p = try Self.fixture("plug-deeper-than-v") { try Self.inlay(pocketDepth: 0.2.inch) }
        let errors = Self.surfaceErrors(p)
        #expect(errors.count == 1, "\(errors)")
        let e = try #require(errors.first)
        #expect(e.contains("The plug is cut 0.2425 in deep, but the bit's V reaches only 0.2350 in below the material top"), "\(e)")
        #expect(e.contains("Use a smaller pocket depth or surface clearance, or a V-bit with a taller V."), "\(e)")
        #expect(!e.contains("NativeCAM bug"))
        #expect(CAMEngine.generate(p).hasErrors)
    }

    /// The same pair at 4.5 mm: the plug fits inside the V, and there's no surface error.
    @Test func aPlugInsideTheVHasNone() throws {
        let p = try Self.inlay(pocketDepth: 4.5)
        #expect(Self.surfaceErrors(p).isEmpty)
    }

    /// An ordinary V-carve to a flat deeper than its V: the same reason, with a flat depth to change.
    @Test func aFlatDeeperThanTheVSaysSo() throws {
        let p = try Self.fixture("flat-deeper-than-v", make: Self.deepFlat)
        let errors = Self.surfaceErrors(p)
        #expect(!errors.isEmpty)
        for e in errors {
            #expect(e.contains("The flat bottom is 6.500 mm deep, but the bit's V reaches only 5.969 mm below the material top"), "\(e)")
            #expect(e.contains("Use a shallower flat depth, or a V-bit with a taller V."), "\(e)")
            #expect(!e.contains("NativeCAM bug"))
        }
    }

    /// A real generator error still says it's NativeCAM's: a carve inside its V that goes below the walls.
    @Test func aGougeInsideTheVIsStillNativeCAMs() throws {
        let found = [VCarveSurfaceCheck.Violation(point: Vec3(10, 10, -2), excess: 0.5)]
        let issue = try #require(VCarveSurfaceCheck.issue(found, units: .mm, spacing: 0.25))
        #expect(issue.severity == .error)
        #expect(issue.message.contains("This is a NativeCAM bug"))
    }
}
