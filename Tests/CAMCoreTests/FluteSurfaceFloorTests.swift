import Foundation
import Testing
@testable import CAMCore

/// A flute that follows a flat job's 3D model takes its target depth from the model's surface. Before #377 that surface
/// came only from the generator's drop-cutter (`FlutingGenerator.Surface`), so a drop-cutter that read low would take
/// the target down with the toolpath and hide the gouge. The target now takes the higher of the drop-cutter and the
/// map's own Z-buffer of the model (`DeviationTarget.modelFloor`). The wrapped half is
/// `RotaryWrappedDeviationTests.aSurfaceThatReadsLowDoesntTakeTheTargetDown` (#376).
/// Fixture: `deviation/flute-model-2d` (a flute along the demo relief after its finish).
struct FluteSurfaceFloorTests {
    struct Setup {
        var project: Project
        var op: CAMOperation
        var params: FlutingParams
        var model: DesignShape
        var line: Polyline
        var real: FlutingGenerator.Surface
    }

    static func setup() throws -> Setup {
        let p = try DeviationSlopeTests.load("flute-model-2d.nativecam")
        let op = p.operations[try DeviationDesignTests.op(p, "Flute on the relief")]
        guard case let .fluting(params) = op.kind, let modelID = params.surfaceModelID else { throw Failure.notAModelFlute }
        let model = try #require(p.shapes.first { $0.id == modelID })
        let line = try #require(p.shapes(for: op).filter { $0.modelSpec == nil }.flatMap { $0.polylines(tolerance: 0.01) }.first)
        guard case let .success(real) = FlutingGenerator.Surface.make(modelID: modelID, tool: op.tool, project: p, stock: p.stock) else {
            throw Failure.noSurface
        }
        return Setup(project: p, op: op, params: params, model: model, line: line, real: real)
    }

    enum Failure: Error { case notAModelFlute, noSurface }

    static func deepest(_ pieces: [DeviationTarget.FluteSweep.Piece]) -> Double { pieces.map { max($0.za, $0.zb) }.max() ?? 0 }

    /// The floor is never above where the drop-cutter rests the bit on the real model: it can't make a right flute read
    /// as a gouge. Checked every 0.5 mm along the flute.
    @Test func theFloorIsNeverAboveTheRealSurface() throws {
        let s = try Self.setup()
        let floor = try #require(DeviationTarget.modelFloor(s.model, tool: s.op.tool))
        var checked = 0, worst = -Double.infinity
        let a = s.line.points[0], b = s.line.points[s.line.count - 1]
        let steps = Int(a.distance(to: b) / 0.5)
        for k in 0...steps {
            let q = a.lerp(to: b, Double(k) / Double(max(1, steps)))
            let z = s.real.z(at: q), f = floor(q)
            guard z.isFinite, f.isFinite else { continue }
            worst = max(worst, f - z)
            checked += 1
        }
        #expect(checked > 20)
        // The raster keeps heights as Float: a hair of rounding.
        #expect(worst <= 1e-4, "the floor stands \(worst) mm above the drop-cutter")
    }

    /// With the drop-cutter reading the model 1 mm low, the flute's target stays where the right surface puts it;
    /// without the floor it would follow the low surface down about 1 mm. A right surface's target doesn't move.
    @Test func aSurfaceThatReadsLowDoesntTakeTheTargetDown() throws {
        let s = try Self.setup()
        var triangles = Model3DGenerator.triangles(of: [s.model])
        for k in stride(from: 2, to: triangles.count, by: 3) { triangles[k] -= 1 }
        let lowCutter = try #require(TriangleDropCutter(tool: s.op.tool, allowance: 0, triangles: triangles))
        let low = FlutingGenerator.Surface(name: s.real.name, flat: lowCutter, rotary: nil, flatProbe: s.real.flatProbe, rotaryProbe: nil,
                                           top: 0, centreY: 0)
        let floor = try #require(DeviationTarget.modelFloor(s.model, tool: s.op.tool))
        let right = DeviationTarget.fluteOnModelPieces(s.line, params: s.params, surface: s.real, floor: floor)
        let held = DeviationTarget.fluteOnModelPieces(s.line, params: s.params, surface: low, floor: floor)
        let followed = DeviationTarget.fluteOnModelPieces(s.line, params: s.params, surface: low)
        let plain = DeviationTarget.fluteOnModelPieces(s.line, params: s.params, surface: s.real)
        #expect(!right.isEmpty && !held.isEmpty && !followed.isEmpty)
        // Held within the floor's sampling (0.2 mm cells on the relief's slope).
        #expect(abs(Self.deepest(held) - Self.deepest(right)) < 0.25, "\(Self.deepest(held)) vs \(Self.deepest(right))")
        #expect(Self.deepest(followed) - Self.deepest(right) > 0.9, "\(Self.deepest(followed)) vs \(Self.deepest(right))")
        // Within the raster's Float rounding.
        let moved = zip(plain, right).map { max(abs($0.za - $1.za), abs($0.zb - $1.zb)) }.max() ?? 0
        #expect(plain.count == right.count && moved < 1e-4, "moved \(moved) mm")
    }

    /// End to end: a toolpath cut 1 mm deeper, as one cut from a surface read 1 mm low would be, reads as a gouge in
    /// the relief, named for the flute; the flute as designed still compares clean
    /// (`DeviationSlopeTests.aFluteOnTheModelReplacesTheModelUnderIt`).
    @Test func aFluteCutFromALowSurfaceIsAGouge() throws {
        let s = try Self.setup()
        var wrong = s.project
        let k = try DeviationDesignTests.op(wrong, "Flute on the relief")
        var deeper = s.params
        deeper.depth += 1
        wrong.operations[k].kind = .fluting(deeper)
        let c = try DeviationTests.compare(s.project, toolpaths: CAMEngine.generate(wrong).toolpaths)
        #expect(c.report.hasGouge)
        let g = try #require(c.report.gouges.first)
        #expect(g.toolpath == "Flute on the relief", "\(g)")
    }
}
