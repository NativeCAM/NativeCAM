import Foundation

/// How deep a 3D finish really cuts (#365), read from the job's material model just before and just after it, not from
/// what its roughing meant to leave: 3D roughing that can't reach a layer somewhere (a band or valley narrower than its
/// bit) leaves the finish more than a layer and its allowance there, to take in one pass.
///
/// Flat jobs only, untiled (a rotary or tiled job's material is kept another way), and only after a 3D roughing earlier in
/// the job, which sets what's expected: up to one of its layers (terraces) plus its allowance over the finished surface.
/// The thin skin every roughing layer keeps beside a steep wall (its allowance and `Model3DGenerator.wallMargin`) stands
/// up to the wall's height over the floor at its foot by design, as does a bit's corner, so only a cut wider than that
/// skin counts.
enum FinishStock {
    /// What the 3D roughing before a finish leaves by design.
    struct Expected: Equatable {
        /// The deepest layer depth and the largest allowance of the 3D roughing toolpaths before it, mm.
        var layer: Double
        var allowance: Double
        /// How wide the skin beside a steep wall can be: the allowance plus the wall margin, mm.
        var skin: Double
    }

    /// What the enabled 3D roughing toolpaths before `op` in `project` leave; nil when `op` isn't a 3D finish this checks
    /// (rest finishing takes only what bigger balls left), or no 3D roughing comes before it.
    static func expected(before op: CAMOperation, in project: Project) -> Expected? {
        guard case let .finish3D(f) = op.kind, f.strategy != .rest, project.stock.rotary == nil,
              let index = project.operations.firstIndex(where: { $0.id == op.id }) else { return nil }
        var found: Expected?
        for earlier in project.operations[..<index] where earlier.enabled {
            guard case let .rough3D(r) = earlier.kind else { continue }
            let tool = earlier.tool
            let cell = max(0.2, min(1.0, tool.diameter / 10))
            let e = Expected(layer: max(0.05, r.passDepth ?? tool.cutting.stepdown), allowance: r.allowance,
                             skin: r.allowance + Model3DGenerator.wallMargin(cell: cell))
            found = found.map { Expected(layer: max($0.layer, e.layer), allowance: max($0.allowance, e.allowance), skin: max($0.skin, e.skin)) } ?? e
        }
        return found
    }

    /// The deepest cut `after` shows the finish took, past what `expected` allows (the layer, the allowance and a quarter
    /// of a millimetre) and wider than the skin, and where: `before` and `after` are the material just before and just
    /// after the finish (its links included). The point is in design coordinates, at the finished surface. nil when
    /// there's none.
    static func excess(before: HeightGrid, after: HeightGrid, expected: Expected) -> (depth: Double, at: Vec3)? {
        guard before.heights.count == after.heights.count else { return nil }
        let limit = Float(expected.layer + expected.allowance + 0.25)
        let g = before
        // What the finish took at each cell, and the cells it took more than the limit from.
        var over = [Bool](repeating: false, count: g.heights.count)
        var any = false
        for i in g.heights.indices where before.heights[i] - after.heights[i] > limit { over[i] = true; any = true }
        guard any else { return nil }
        // Only a cut wider than the skin: a cell counts when every cell within the skin's width (and a cell) gave up more
        // than the limit too, and the material's edge is no nearer.
        let reach = Int(((expected.skin + g.cellSize) / g.cellSize).rounded(.up))
        var best: (depth: Float, i: Int)?
        for r in 0..<g.rows {
            for c in 0..<g.columns {
                let i = g.index(c, r)
                guard over[i] else { continue }
                var wide = true
                scan: for dr in -reach...reach {
                    let rr = r + dr
                    for dc in -reach...reach where dr * dr + dc * dc <= reach * reach {
                        let cc = c + dc
                        // Past the material's edge counts as a wall: a bit leaves the same skin there.
                        guard rr >= 0, rr < g.rows, cc >= 0, cc < g.columns, over[g.index(cc, rr)] else { wide = false; break scan }
                    }
                }
                guard wide else { continue }
                let d = before.heights[i] - after.heights[i]
                if best.map({ d > $0.depth }) ?? true { best = (d, i) }
            }
        }
        guard let best else { return nil }
        let c = best.i % g.columns, r = best.i / g.columns
        return (Double(best.depth), Vec3(g.origin.x + Double(c) * g.cellSize, g.origin.y + Double(r) * g.cellSize,
                                         Double(after.heights[best.i])))
    }

    /// The warning for `excess`, in the project's units.
    static func warning(_ excess: (depth: Double, at: Vec3), expected: Expected, project: Project) -> String {
        let u = project.displayUnits
        func len(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
        let w = project.stock.toWork(excess.at)
        return "This finish cuts up to \(len(excess.depth)) deep at X \(u.format(w.x)), "
            + "Y \(u.format(w.y)), Z \(u.format(w.z)) \(u.symbol): more than the 3D roughing before it leaves by design "
            + "(a layer, \(len(expected.layer)), and its allowance, \(len(expected.allowance))), in one pass. "
            + "Rough that spot with a smaller bit first."
    }
}
