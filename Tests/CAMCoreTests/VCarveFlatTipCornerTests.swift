import Foundation
import Testing
@testable import CAMCore

/// #279: a V-carve with a flat-tipped V-bit rose to each convex corner in one straight 3D move. Along it the bit's flat
/// reached past the outline while the tip was still below the top, nicking the corner's top edge: up to 0.27 mm deep on
/// a 20° turn with a 60° bit and a 0.5 mm tip. A pointed bit was fine.
///
/// The job is `Fixtures/projects/vcarve-flat-tip-corners-v1.nativecam`: rows of regular polygons of circumradius 18 mm,
/// whose corners turn 15°, 20°, 30°, 45° and 60°, carved with no flat depth. The bottom row is cut with a 90° V-bit with
/// a 0.8 mm flat tip, the middle row with a 60° V-bit with a 0.5 mm tip, and the top row with a pointed 90° V-bit.
/// Output is in mm, with no arcs.
struct VCarveFlatTipCornerTests {
    static let cutting = CuttingData(spindleRPM: 18000, feedRate: 2000, plungeRate: 500, stepdown: 3, stepoverFraction: 0.1)
    static let sides = [24, 18, 12, 8, 6]
    static let circumradius = 18.0

    struct Bit: Sendable {
        let row: Int
        let angle: Double
        let tip: Double
        var tool: Tool {
            Tool(number: 70 + row, name: tip > 0 ? "\(Int(angle))° V-bit, \(tip) mm flat" : "\(Int(angle))° V-bit, pointed",
                 shape: .vBit, diameter: 12.7, fluteLength: 12, includedAngle: angle, tipDiameter: tip, cutting: cutting)
        }
    }

    static let bits = [Bit(row: 0, angle: 90, tip: 0.8), Bit(row: 1, angle: 60, tip: 0.5), Bit(row: 2, angle: 90, tip: 0)]

    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "279C0E00-0000-0000-0000-%012d", n))! }

    static func polygon(sides n: Int, centre c: Vec2) -> Polyline {
        Polyline((0..<n).map { k in c + Vec2.fromAngle(.pi / 2 + 2 * .pi * Double(k) / Double(n)) * circumradius },
                 closed: true)
    }

    static func made() -> Project {
        var shapes: [DesignShape] = []
        var ops: [CAMOperation] = []
        for bit in bits {
            var ids: [UUID] = []
            for (i, n) in sides.enumerated() {
                let c = Vec2(25 + 42 * Double(i), 25 + 42 * Double(bit.row))
                let shape = DesignShape(id: id(100 * (bit.row + 1) + n), name: "\(n)-gon", kind: .paths([polygon(sides: n, centre: c)]),
                                        position: Vec2(0, 0))
                shapes.append(shape)
                ids.append(shape.id)
            }
            ops.append(CAMOperation(id: id(bit.row + 1), name: "V-carve row \(bit.row + 1) (\(bit.tool.name))",
                                    kind: .vcarve(VCarveParams()), shapeIDs: ids, tool: bit.tool))
        }
        var machine = MachineProfile.avidPRO6060
        machine.outputUnits = .mm
        machine.outputArcs = false
        return Project(name: "Flat-tip V-carve corners", displayUnits: .mm,
                       stock: Stock(width: 215, height: 135, thickness: 19), machine: machine, shapes: shapes, operations: ops)
    }

    static func saved() throws -> Project {
        try GoldenPostTests.savedProject("vcarve-flat-tip-corners-v1") { made() }
    }

    /// How far the bit's top-surface circle (radius tip + depth·tan α) reaches past the outline, at its worst, sampling
    /// every feed move every 0.02 mm while the tip is below the top. Positive is a nick in the top edge; the deeper parts
    /// of the cone then stay inside the V too, since the outline's distance changes no faster than the bit widens.
    struct Reach: Sendable {
        var worst = -Double.infinity
        var at = Vec2(0, 0)
        var depth = 0.0
        var fromCorner = 0.0
    }

    static func reach(_ tp: Toolpath, tool: Tool, loops: [Polyline]) -> Reach {
        let tip = tool.tipDiameter / 2, t = tool.halfAngleTangent
        var samples: [Vec3] = []
        tp.forEachMotion { s, m in
            guard m.kind == .feed else { return }
            let n = max(1, Int((s.xy.distance(to: m.end.xy) / 0.02).rounded(.up)))
            for k in 0...n { samples.append(s + (m.end - s) * (Double(k) / Double(n))) }
        }
        var r = Reach()
        for p in samples where p.z < -1e-4 {
            let c = p.xy
            guard let loop = loops.min(by: { $0.closestPoint(to: c).distance < $1.closestPoint(to: c).distance }) else { continue }
            let near = loop.closestPoint(to: c).distance
            let signed = loop.contains(c) ? near : -near
            let over = tip + (-p.z) * t - signed
            if over > r.worst {
                r = Reach(worst: over, at: c, depth: -p.z,
                          fromCorner: loop.points.map { $0.distance(to: c) }.min() ?? .infinity)
            }
        }
        return r
    }

    static func carved(_ p: Project, row: Int) throws -> (Toolpath, Tool, [Polyline]) {
        let op = p.operations[row]
        let job = CAMEngine.generate(p, operationIDs: [op.id])
        let tp = try #require(job.toolpaths.first { $0.tool.id == op.tool.id })
        let loops = p.shapes.filter { op.shapeIDs.contains($0.id) }.flatMap { $0.polylines(tolerance: 0.001) }
        return (tp, op.tool, loops)
    }

    @Test func theProjectIsSavedAsMade() throws {
        let p = try Self.saved()
        #expect(try Project.decode(p.encoded()) == p)
        #expect(p.operations.count == 3 && p.shapes.count == 15)
        #expect(p.operations.map(\.tool.tipDiameter) == [0.8, 0.5, 0])
    }

    /// The flat never reaches past the outline below the top, at any corner, with either flat bit; nor does a pointed bit.
    @Test(arguments: [0, 1, 2])
    func theFlatStaysInsideTheOutline(row: Int) throws {
        let (tp, tool, loops) = try Self.carved(try Self.saved(), row: row)
        let r = Self.reach(tp, tool: tool, loops: loops)
        #expect(r.worst.isFinite)
        #expect(r.worst <= 0.002, "row \(row + 1): reaches \(r.worst) mm past the outline at \(r.at), \(r.depth) mm deep, \(r.fromCorner) mm from a corner")
    }

    /// The check isn't blind: the same carve with one corner's rise planted 0.1 mm deeper reaches past the outline by
    /// about 0.1·tan α, at that corner.
    @Test func aPlantedNickIsCaught() throws {
        let (tp, tool, loops) = try Self.carved(try Self.saved(), row: 0)
        let corner = loops[1].points[0] // the 18-gon's top vertex
        var planted = tp
        let i = try #require(planted.motions.firstIndex { $0.kind == .feed && $0.end.xy.distance(to: corner) < 1e-6 && abs($0.end.z) < 1e-9 })
        // The knee before the corner: the last point the tip is at the top before reaching the vertex.
        let k = try #require((0..<i).last { planted.motions[$0].kind == .feed && planted.motions[$0].end.z < -1e-6 })
        planted.motions[k + 1].end.z -= 0.1
        let r = Self.reach(planted, tool: tool, loops: loops)
        #expect(r.worst > 0.05, "\(r.worst)")
        #expect(r.at.distance(to: corner) < 2, "\(r.at)")
    }

    /// The deviation map's V-carve target agrees: the job compares clean, and the same toolpaths with every knee taken
    /// out (each rise into a corner one straight move again, as before #279) show gouges, every one at a corner (within 2.5 mm of a vertex; the shortest edge is 4.7 mm).
    @Test func theDeviationMapSeesTheNickAndItsFix() throws {
        let p = try Self.saved()
        let clean = try DeviationTests.compare(p)
        #expect(clean.summary.gouges.isEmpty, "\(clean.summary.gouges.prefix(3))")

        var chorded = clean.toolpaths
        for i in chorded.indices {
            var kept: [Motion] = []
            let ms = chorded[i].motions
            for j in ms.indices {
                let isKnee = j > 0 && j + 1 < ms.count && ms[j].kind == .feed && abs(ms[j].end.z) < 1e-9
                    && ms[j - 1].end.z < -1e-6 && abs(ms[j + 1].end.z) < 1e-9 && ms[j + 1].kind == .feed
                if !isKnee { kept.append(ms[j]) }
            }
            chorded[i].motions = kept
        }
        let nicked = try DeviationTests.compare(p, toolpaths: chorded)
        #expect(!nicked.summary.gouges.isEmpty)
        let vertices = p.shapes.flatMap { $0.polylines(tolerance: 0.001) }.flatMap(\.points)
        for g in nicked.summary.gouges {
            let off = vertices.map { $0.distance(to: g.point) }.min() ?? .infinity
            #expect(off < 2.5, "gouge \(g.value) at \(g.point), \(off) mm from a corner")
        }
    }
}
