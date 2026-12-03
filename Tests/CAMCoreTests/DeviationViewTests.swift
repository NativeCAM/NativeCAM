import Foundation
import Testing
@testable import CAMCore

/// What the app's Compare view (#172) reads from the engine: why a job can't be compared, before simulating, and the
/// target packed for the GPU, which must give the shader exactly `DeviationMap`'s value in every cell.
struct DeviationViewTests {
    @Test func theCompareToggleSaysWhyAJobCantBeCompared() throws {
        #expect(DeviationTarget.refusal(for: try DeviationTests.relief()) == nil)
        // The demo sign has no model, but its profile, pocket and holes are a 2.5D design to judge.
        #expect(DeviationTarget.refusal(for: Project.demoSign()) == nil)
        // A relief wrapped round a blank: a wrapped job's 2.5D and flat 3D toolpaths aren't compared yet (#250 PR 2b).
        var rotary = try DeviationTests.relief()
        rotary.stock.rotary = RotaryStock(chuckGrip: 0)
        rotary.stock.rotary?.layout = .wrapped
        #expect(DeviationTarget.refusal(for: rotary) == .rotary)
        // A 3D toolpath that's turned off doesn't count.
        var off = try DeviationTests.relief()
        for k in off.operations.indices { off.operations[k].enabled = false }
        #expect(DeviationTarget.refusal(for: off) == .nothing)
        // A saved 3D rotary finish is compared (#250, from the command line: the app's Compare still refuses rotary,
        // in `DeviationTarget.appRefusal`), and so is a job of indexed faces alone, on its faces (#250 PR 2a).
        let saved = try Project.decode(Data(contentsOf: GoldenPostTests.fixtures.appendingPathComponent("projects/rotary-finish-v7.nativecam")))
        #expect(DeviationTarget.refusal(for: saved) == nil)
        let indexed = try Project.decode(Data(contentsOf: GoldenPostTests.fixtures.appendingPathComponent("projects/rotary-by-hand-v4.nativecam")))
        #expect(DeviationTarget.refusal(for: indexed) == nil)
    }

    /// The shader's formula on the packed target, cell by cell, against `DeviationMap`: model and surround cells, with
    /// a gouge planted in the surround so the clamp at 0 is exercised.
    @Test func thePackedTargetGivesTheShaderTheMapsOwnValues() throws {
        let p = MaterialCornerTests.sunkCross(MaterialCornerTests.ball)
        let clean = try DeviationTests.compare(p)
        let (toolpaths, _) = DeviationTests.planted(clean.toolpaths, index: 0, at: Vec2(96, 96), z: -0.5)
        let c = try DeviationTests.compare(p, toolpaths: toolpaths)
        let packed = c.target.packed()
        #expect(packed.count == c.grid.heights.count)
        var mismatched = 0, surround = 0, compared = 0, uncompared = 0
        for i in packed.indices {
            let t = packed[i], expected = c.map.values[i]
            guard t.x.isFinite else {
                uncompared += 1
                if !expected.isNaN || c.target.kind[i] != .none { mismatched += 1 }
                continue
            }
            compared += 1
            if t.y < 0 { surround += 1 }
            if (t.y < 0) != c.target.kind[i].gougeOnly { mismatched += 1 }
            var d = (max(c.grid.heights[i], c.grid.floorZ) - t.x) * abs(t.y)
            if t.y < 0 { d = min(d, 0) }
            if d != expected { mismatched += 1 }
        }
        #expect(mismatched == 0)
        #expect(surround > 0)
        #expect(compared == c.summary.compared)
        #expect(uncompared > 0)
        // The planted gouge reads the same through the packed target.
        #expect(c.map.values.contains { $0 < -0.4 })
    }

    /// The probe's reading at every cell centre is the map's own value there, and it's nil where nothing is compared.
    @Test func theProbeReadsTheMapsOwnValueAtEachCell() throws {
        let p = MaterialCornerTests.sunkCross(MaterialCornerTests.ball)
        let clean = try DeviationTests.compare(p)
        let (toolpaths, _) = DeviationTests.planted(clean.toolpaths, index: 0, at: Vec2(96, 96), z: -0.5)
        let c = try DeviationTests.compare(p, toolpaths: toolpaths)
        var mismatched = 0, read = 0, deepest: DeviationTarget.Reading?
        for r in 0..<c.grid.rows {
            for col in 0..<c.grid.columns {
                let i = c.target.index(col, r)
                // A hair off the centre still reads that cell.
                let at = c.target.center(col, r) + Vec2(0.3 * c.grid.cellSize, -0.3 * c.grid.cellSize)
                let reading = c.target.reading(at: at, grid: c.grid)
                if let reading {
                    read += 1
                    if reading.column != col || reading.row != r || reading.value != c.map.values[i] || reading.steep != c.map.steep[i] {
                        mismatched += 1
                    }
                    if reading.value < deepest?.value ?? 0 { deepest = reading }
                } else if !c.map.values[i].isNaN {
                    mismatched += 1
                }
            }
        }
        #expect(mismatched == 0)
        #expect(read == c.summary.compared)
        let worst = try #require(deepest)
        #expect(worst.kind == .surround)
        #expect(worst.vertical == worst.height - worst.target)
        #expect(worst.value < -0.4)
        #expect(c.target.reading(at: Vec2(-50, -50), grid: c.grid) == nil)
    }
}
