import Foundation
import Testing
@testable import CAMCore

/// #294: 3D rotary finishing and roughing of an imported model with vertical walls. Their moves were split only where
/// the middle of a move dipped below the model, measured toward the axis, so a near-vertical move climbing beside a
/// wall could clip the wall's corner by about 0.04 mm between two points. Every feed move is checked here against the
/// model's exact surface (it's a surface of revolution, so the ball's distance to the profile in the plane through the
/// axis is exact), far more finely than the deviation map's 0.1 mm.
struct RotaryWallGuardTests {
    static let fixtures = GoldenPostTests.fixtures.appendingPathComponent("rotary-wall")

    static func edgeCase(_ name: String, make: () -> Project) throws -> Project {
        let url = fixtures.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "294C0000-0000-4000-8000-%012d", n))! }

    /// The candlestick's half-profile (mm): a base, a cove, a stem with a drip ring whose walls are vertical.
    static let profile = TurnedProfileTests.candlestickMM()

    /// The profile revolved into an imported model (720 segments, vertices on the circle) on a 50 mm × 200 mm blank,
    /// finished with the 1/4" ball (and roughed first when `rough`).
    static func candlestick(_ name: String, pattern: RotaryFinishParams.Pattern, rough: Bool) -> Project {
        var stock = Stock(materialName: "Maple", materialKind: .hardwood)
        stock.setRotary(RotaryStock(diameter: 50, length: 200, chuckGrip: 25))
        var machine = MachineProfile.avidPRO6060
        machine.rotary = RotaryAxis()
        machine.outputUnits = .mm
        var mesh = MeshModel.revolved(name: "Candlestick", profile: profile.map { ($0.x, $0.y) }, segments: 720)
        mesh.id = id(1)
        let x0 = profile.first!.x, x1 = profile.last!.x
        let shape = DesignShape(id: id(2), name: "Candlestick", kind: .model(ModelSpec(mesh: mesh, depth: 1, rotary: RotaryPlacement(alongAxis: .x))),
                                position: Vec2((x0 + x1) / 2, stock.height / 2))
        var ops: [CAMOperation] = []
        if rough {
            ops.append(CAMOperation(id: id(3), name: "Rough", kind: .rotaryRough(RotaryRoughParams(allowance: 0)), shapeIDs: [shape.id],
                                    tool: TurnedProfileTests.endMill))
        }
        ops.append(CAMOperation(id: id(4), name: "Finish", kind: .rotaryFinish(RotaryFinishParams(pattern: pattern, stepoverFraction: 0.15)),
                                shapeIDs: [shape.id], tool: TurnedProfileTests.ball))
        return Project(name: name, displayUnits: .mm, stock: stock, machine: machine, shapes: [shape], operations: ops)
    }

    /// The model's exact profile, as a TurnedProfile (the oracle reads its points).
    static func exact(_ p: Project) throws -> TurnedProfile {
        let axis = p.stock.height / 2
        let line = Polyline(profile.map { Vec2($0.x, axis + $0.y) }, closed: false)
        return try TurnedProfile(line, stock: p.stock, tolerance: 0.01)
    }

    /// The deepest any feed move of `tp` goes into the model, square to its surface (negative = into it), mm.
    static func worst(_ tp: Toolpath, profile: TurnedProfile, sheetRadius: Double, flat: Bool, allowance: Double) -> (depth: Double, x: Double) {
        var worst = (depth: Double.infinity, x: 0.0)
        for s in TurnedProfileTests.tipSamples(tp, sheetRadius: sheetRadius, step: 0.01) {
            let d = flat
                ? Self.endMillClearance(profile, x: s.x, r: s.r, R: tp.tool.radius) - allowance
                : TurnedProfileTests.ballClearance(profile, x: s.x, r: s.r, R: tp.tool.radius) - allowance
            if d < worst.depth { worst = (d, s.x) }
        }
        return worst
    }

    /// How far an end mill of radius `R` with its tip at (x, r) stays clear of the part (negative = how deep it goes in):
    /// in the plane through the axis its section is the strip x ± R above r, and a part point inside it is in by the
    /// lesser of its height above the tip and its distance in from the strip's side.
    static func endMillClearance(_ profile: TurnedProfile, x: Double, r: Double, R: Double) -> Double {
        let outline = [Vec2(profile.minX, 0)] + profile.points + [Vec2(profile.maxX, 0)]
        var deepest = 0.0, nearest = Double.infinity
        for i in 1..<outline.count {
            let a = outline[i - 1], b = outline[i]
            guard max(a.x, b.x) > x - R, min(a.x, b.x) < x + R else { continue }
            let n = max(1, Int(((b - a).length / 0.005).rounded(.up)))
            for k in 0...n {
                let q = a + (b - a) * (Double(k) / Double(n))
                let lateral = R - abs(q.x - x)
                if lateral > 0, q.y > r { deepest = max(deepest, min(q.y - r, lateral)) }
                else if lateral > 0 { nearest = min(nearest, r - q.y) }
            }
        }
        return deepest > 0 ? -deepest : min(nearest, 1)
    }

    /// The facets of the 720-gon lie inside the circle by up to r(1 − cos(π/720)), under 0.0003 mm here; the finish may
    /// sag its split tolerance (0.01 mm) below the model between points by design. Beyond that, nothing.
    static let allowed = -(0.01 + 0.0003 + 0.001)

    @Test(arguments: [RotaryFinishParams.Pattern.rings, .spiral, .lines])
    func theFinishNeverClipsAWall(_ pattern: RotaryFinishParams.Pattern) throws {
        let name = "candlestick-\(pattern.rawValue)"
        let p = try Self.edgeCase(name) { Self.candlestick("Candlestick, \(pattern.rawValue)", pattern: pattern, rough: false) }
        let job = CAMEngine.generate(p)
        let finish = try #require(job.toolpaths.last)
        let w = Self.worst(finish, profile: try Self.exact(p), sheetRadius: try #require(p.stock.rotary).topRadius, flat: false, allowance: 0)
        #expect(w.depth >= Self.allowed, "\(name): \(w.depth) mm into the model at X \(w.x)")
    }

    /// Roughed with no allowance first, then finished: neither goes into the model.
    @Test func roughingAndFinishingNeverClipAWall() throws {
        let p = try Self.edgeCase("candlestick-rough-finish") { Self.candlestick("Candlestick, roughed", pattern: .rings, rough: true) }
        let job = CAMEngine.generate(p)
        let prof = try Self.exact(p)
        let top = try #require(p.stock.rotary).topRadius
        for tp in job.toolpaths where !tp.isEmpty {
            let w = Self.worst(tp, profile: prof, sheetRadius: top, flat: tp.tool.shape != .ballNose, allowance: 0)
            #expect(w.depth >= Self.allowed, "\(tp.name): \(w.depth) mm into the model at X \(w.x)")
        }
    }
}
