import Foundation
import Testing
@testable import CAMCore

/// #269: a Profile cut with a form bit rides the line with its pilot, and the bit's wider body above shapes the part's
/// edge (a roundover, an ogee). The deviation map's 2.5D target treated every profile as a vertical wall, so that shaping
/// read as a gouge across the part's rim: 5.2 mm deep, 12.7% of the catalog's bit-shapes job. The target is now the bit's
/// profile swept along the tool centre's path, on the part's side.
///
/// Fixtures in `Fixtures/deviation/` (see its README): `form-profile-2d.nativecam`, three parts on a 200 × 100 mm board,
/// cut with the catalog's form bits from `projects/bit-shapes-v15.nativecam`: a 40 mm square with the roundover round
/// its outside, a 40 mm square with the ogee round its outside, and a 50 mm square with a 30 mm hole rounded over from
/// the inside. `form-profile-overcut-2d.nativecam` is the same with the roundover on a −0.5 mm allowance: the part cut
/// into.
struct DeviationFormProfileTests {
    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "269D0000-0000-4000-8000-%012d", n))! }

    static func bits() throws -> (round: Tool, ogee: Tool) {
        let catalog = try Project.decode(Data(contentsOf: GoldenPostTests.fixtures.appendingPathComponent("projects/bit-shapes-v15.nativecam")))
        let round = try #require(catalog.operations.first { $0.name == "Round over" }).tool
        let ogee = try #require(catalog.operations.first { $0.name == "Ogee" }).tool
        return (round, ogee)
    }

    static func profile(_ side: CutSide, depth: Double, allowance: Double = 0) -> OperationKind {
        var p = ProfileParams(side: side, depth: DepthSettings(startDepth: 0, cutDepth: depth))
        p.allowance = allowance
        p.tabs.enabled = false
        p.entry = EntrySettings(kind: .ramp, rampLength: 10) // a form bit's pilot doesn't cut on a plunge
        return .profile(p)
    }

    static func made(allowance: Double) throws -> Project {
        var (round, ogee) = try bits()
        // The chip-load chart's feed for both bits in plywood at 18,000 RPM, so `post` writes the job with no warning.
        round.cutting.feedRate = 4115
        ogee.cutting.feedRate = 4115
        let a = DesignShape(id: id(1), name: "Rounded square", kind: .rectangle(width: 40, height: 40, cornerRadius: 0),
                            position: Vec2(35, 50))
        let b = DesignShape(id: id(2), name: "Ogee square", kind: .rectangle(width: 40, height: 40, cornerRadius: 0),
                            position: Vec2(100, 50))
        let c = DesignShape(id: id(3), name: "Hole", kind: .circle(radius: 15), position: Vec2(165, 50))
        let ops = [
            CAMOperation(id: id(11), name: "Round over", kind: profile(.outside, depth: 6.35, allowance: allowance),
                         shapeIDs: [a.id], tool: round),
            CAMOperation(id: id(12), name: "Ogee", kind: profile(.outside, depth: 7), shapeIDs: [b.id], tool: ogee),
            CAMOperation(id: id(13), name: "Round over the hole", kind: profile(.inside, depth: 6.35), shapeIDs: [c.id], tool: round),
        ]
        var machine = MachineProfile.avidPRO6060
        machine.outputUnits = .mm
        return Project(name: allowance < 0 ? "Form-bit profiles, overcut" : "Form-bit profiles", displayUnits: .mm,
                       stock: Stock(width: 200, height: 100, thickness: 25, materialName: "Plywood"), machine: machine,
                       shapes: [a, b, c], operations: ops)
    }

    static func saved(_ name: String, allowance: Double) throws -> Project {
        let url = DeviationTests.dir.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try made(allowance: allowance).encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    static func clean() throws -> Project { try saved("form-profile-2d", allowance: 0) }
    static func overcut() throws -> Project { try saved("form-profile-overcut-2d", allowance: -0.5) }

    @Test func theFixturesAreSavedAsMade() throws {
        #expect(try Self.clean() == Self.made(allowance: 0))
        #expect(try Self.overcut() == Self.made(allowance: -0.5))
    }

    /// The form-bit profiles compare clean, their rims compared (not left out), and the catalog job #269 was found on too.
    @Test func formBitProfilesCompareClean() throws {
        let catalog = try Project.decode(Data(contentsOf: GoldenPostTests.fixtures.appendingPathComponent("projects/bit-shapes-v15.nativecam")))
        for (name, p) in [("form-profile-2d", try Self.clean()), ("bit-shapes-v15", catalog)] {
            let c = try DeviationTests.compare(p)
            #expect(c.summary.gouges.isEmpty, "\(name): \(c.summary.gouges.first.map { "\($0.value) at \($0.point)" } ?? "")")
        }
        // On the rounded square's rim, 1 mm in from its edge, the target is the roundover's curve, well below the top.
        let p = try Self.clean()
        let c = try DeviationTests.compare(p)
        let (round, _) = try Self.bits()
        let i = DeviationSlopeTests.index(of: c, at: Vec2(35, 31))
        #expect(c.target.kind[i] == .part)
        let radius = try #require(DeviationTarget.bitRadius(round))
        let pilot = ProfileGenerator.effectiveRadius(round, cutDepth: 6.35)
        // The designed depth at that cell's centre, u in from the edge: the tip's depth less the highest the bit is
        // narrower than pilot + u (give or take the 0.02 mm play the target allows the bit's reach).
        let u = c.target.center(i % c.target.columns, i / c.target.columns).y - 30
        func designed(_ rho: Double) -> Double {
            var h = 0.0
            while h < 6.35, radius(h + 0.001) < rho { h += 0.001 }
            return 6.35 - h
        }
        let got = Double(-c.target.z[i])
        #expect(got <= designed(pilot + u - 0.03) + 0.01 && got >= designed(pilot + u) - 0.01,
                "target \(got), designed \(designed(pilot + u)) at \(u) mm in")
        #expect(-c.target.z[i] > 0.1)
    }

    /// A plunge 0.5 mm below the roundover's curve, on the part: caught, named for the profile.
    @Test func aPlungeIntoTheRimIsCaught() throws {
        let p = try Self.clean()
        let clean = try DeviationTests.compare(p)
        let k = try DeviationDesignTests.op(p, "Round over")
        let index = try #require(clean.toolpaths.firstIndex { $0.id == p.operations[k].id })
        let at = Vec2(35, 31.5)
        let z = Double(clean.target.z[DeviationSlopeTests.index(of: clean, at: at)]) - 0.5
        let (toolpaths, move) = DeviationTests.planted(clean.toolpaths, index: index, at: at, z: z)
        let c = try DeviationTests.compare(p, toolpaths: toolpaths)
        let g = try #require(c.report.gouges.first)
        #expect(g.toolpath == "Round over" && g.move == move)
        #expect(Vec2(g.x, g.y).distance(to: at) < p.operations[k].tool.radius + 2 * c.grid.cellSize)
        #expect(g.deviation < -0.2)
    }

    /// The roundover on a −0.5 mm allowance cuts into the part: a gouge all round its rim, named for the profile.
    @Test func aNegativeAllowanceIsCaught() throws {
        let c = try DeviationTests.compare(try Self.overcut())
        let g = try #require(c.report.gouges.first)
        #expect(g.toolpath == "Round over")
        #expect(g.deviation < -0.2)
        #expect(Rect2(x: 13, y: 28, width: 44, height: 44).contains(Vec2(g.x, g.y)), "\(g.x), \(g.y)")
    }
}
