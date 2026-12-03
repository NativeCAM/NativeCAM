import Foundation

/// Cuts from different faces of an indexed rotary job that meet inside the blank (#360).
///
/// Cutting past the axis is fine on its own (a hole through a dowel). What isn't seen anywhere else is a cut from one
/// face meeting another face's cut: a 40 mm drill from the face at 0° on a 2 in bar stays inside the bar, but breaks
/// into the face at 180°'s blind pin hole, so the material between two features the design keeps is gone. Each face's
/// own checks, and the deviation map's face grids, only ever see one face.
///
/// So each face is carved on its own grid from its own toolpaths, as the simulation does (`SimulationSession.faces`),
/// whatever kind they are: drills, pockets, profiles, V-carves, chamfers. Every point a face's cuts removed inside the
/// blank is then turned to each other face (a point a distance v across the face and h above the axis is at the blank's
/// angle α + atan2(v, h), the convention `RotaryWrap` documents), and if that face's cuts removed it too, the two cuts
/// meet there. Each pair of toolpaths that meet is warned once, on the one that cuts deeper from its own face (the one
/// that reached across), with the deepest their cuts overlap along one face's column: a warning, not an error, since a joint cut from two faces (a through mortise) meets on purpose.
///
/// Wrapped and turning passes meeting a face's cut aren't checked here: the turned surface is designed to meet the faces.
extension RotaryIndex {
    /// The grid the faces are carved on, mm: overlaps shallower than about this aren't resolved, so they aren't warned.
    static let breakthroughCell = 0.25
    /// Cells shared by the faces' grids at most, for a long or thick blank.
    static let breakthroughCells = 4_000_000

    static func breakthroughIssues(_ project: Project, toolpaths: [Toolpath]) -> [JobIssue] {
        guard let blank = project.stock.rotary, !blank.isWrapped else { return [] }
        let u = project.displayUnits
        func fmt(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
        var angles: [Double] = []
        var byFace: [[Int]] = []
        for (i, tp) in toolpaths.enumerated() where tp.wrapDiameter == nil && !tp.isEmpty {
            let a = normalized(tp.indexAngle ?? 0)
            if let k = angles.firstIndex(of: a) { byFace[k].append(i) } else { angles.append(a); byFace.append([i]) }
        }
        guard angles.count >= 2 else { return [] }

        let stock = project.stock
        var faceStock = stock
        faceStock.thickness = blank.radius + blank.outerRadius
        let cell = max(breakthroughCell,
                       (max(stock.width * stock.height, 1) * Double(angles.count) / Double(breakthroughCells)).squareRoot())
        let grids: [HeightGrid] = byFace.map { indices in
            var sim = MaterialSimulator(stock: faceStock, cellSize: cell)
            for i in indices {
                let tp = toolpaths[i]
                tp.forEachMotion { s, m in sim.apply(m, from: s, tool: tp.tool) }
            }
            return sim.grid
        }
        let attribution = byFace.map { CutAttribution(toolpaths: $0.map { toolpaths[$0] }) }
        // The axis is under the middle of the face (y = diameter / 2), a radius below its top.
        let centreY = stock.bounds.min.y + stock.height / 2
        let top = blank.radius
        let step = cell / 2

        func removed(_ g: HeightGrid, x: Double, y: Double, z: Double) -> Bool {
            let c = Int(((x - g.origin.x) / g.cellSize).rounded()), r = Int(((y - g.origin.y) / g.cellSize).rounded())
            guard c >= 0, r >= 0, c < g.columns, r < g.rows else { return false }
            return Double(g.heights[g.index(c, r)]) < z - 1e-6
        }

        /// The deepest overlap found for each pair of toolpaths (job indices, the lower first).
        var worst: [Int: [Int: Double]] = [:]
        for a in angles.indices {
            let g = grids[a]
            for r in 0..<g.rows {
                for c in 0..<g.columns {
                    let floor = Double(g.heights[g.index(c, r)])
                    guard floor < -step else { continue }
                    let x = g.origin.x + Double(c) * g.cellSize, y = g.origin.y + Double(r) * g.cellSize
                    let v = y - centreY
                    var overlap = [Double](repeating: 0, count: angles.count)
                    var at = [Vec2?](repeating: nil, count: angles.count)
                    var z = floor + step / 2
                    while z < 0 {
                        defer { z += step }
                        let h = top + z
                        let radius = (v * v + h * h).squareRoot()
                        let phi = angles[a] + atan2(v, h) * 180 / .pi
                        // Only material that's there: off a round blank's top line, the face's grid is air.
                        guard radius <= blank.surfaceRadius(atDegrees: phi) + 1e-6 else { continue }
                        for b in angles.indices where b != a {
                            let psi = (phi - angles[b]) * .pi / 180
                            let yb = centreY + radius * sin(psi), zb = radius * cos(psi) - top
                            if removed(grids[b], x: x, y: yb, z: zb) {
                                overlap[b] += step
                                if at[b] == nil { at[b] = Vec2(x, yb) }
                            }
                        }
                    }
                    for b in angles.indices where overlap[b] > cell + 1e-9 {
                        guard let pa = attribution[a].deepest(at: Vec2(x, y)), let q = at[b],
                              let pb = attribution[b].deepest(at: q) else { continue }
                        let i = byFace[a][pa.toolpath], j = byFace[b][pb.toolpath]
                        let (lo, hi) = (min(i, j), max(i, j))
                        if overlap[b] > worst[lo]?[hi] ?? 0 { worst[lo, default: [:]][hi] = overlap[b] }
                    }
                }
            }
        }
        func deepest(_ i: Int) -> Double { -(toolpaths[i].cuttingExtents?.min.z ?? 0) }
        func face(_ i: Int) -> Double { normalized(toolpaths[i].indexAngle ?? 0) }
        var issues: [JobIssue] = []
        for lo in worst.keys.sorted() {
            guard let row = worst[lo] else { continue }
            for hi in row.keys.sorted() {
                guard let depth = row[hi] else { continue }
                // Named on the cut that reached across: the deeper from its own face (the earlier one on a tie).
                let (by, into) = deepest(hi) > deepest(lo) + 1e-9 ? (hi, lo) : (lo, hi)
                issues.append(JobIssue(.warning, "Breaks \(fmt(depth)) into \"\(toolpaths[into].name)\" on the face at "
                    + "\(label(face(into))): the two cuts meet inside the blank, so the material between them is gone. Fine for a "
                    + "joint cut from both faces; otherwise make one of them shallower.", operation: toolpaths[by].name))
            }
        }
        return issues
    }
}
