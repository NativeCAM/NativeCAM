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
/// Two cuts that come close without meeting leave a thin wall between them (#361), which may break out while cutting or
/// in use. From the same grids, each point on a face cut's floor and walls looks for another face's cut within
/// `thinWall`; each pair of toolpaths whose cuts come closer than that, and don't meet (or meet by no more than a cell,
/// which the breakthrough check doesn't resolve), is warned once with the thinnest wall found. Only material inside the
/// blank counts as a wall, so two cuts open to the air on either side of a round blank's surface don't warn.
///
/// Wrapped and turning passes meeting a face's cut aren't checked here: the turned surface is designed to meet the faces.
extension RotaryIndex {
    /// The grid the faces are carved on, mm: overlaps shallower than about this aren't resolved, so they aren't warned.
    static let breakthroughCell = 0.25
    /// Cells shared by the faces' grids at most, for a long or thick blank.
    static let breakthroughCells = 4_000_000
    /// A wall between two faces' cuts thinner than this is warned (#361), mm. A fixed thickness, not the bit's
    /// diameter: whether a wall survives depends on how thick it is and the wood, not on the cutter that made it.
    static let thinWall = 1.0

    static func breakthroughIssues(_ project: Project, toolpaths: [Toolpath], wall: Double = thinWall) -> [JobIssue] {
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
        /// The cut that reaches across, named first: the deeper from its own face (the earlier one on a tie).
        func ordered(_ lo: Int, _ hi: Int) -> (by: Int, into: Int) { deepest(hi) > deepest(lo) + 1e-9 ? (hi, lo) : (lo, hi) }
        var issues: [JobIssue] = []
        for lo in worst.keys.sorted() {
            guard let row = worst[lo] else { continue }
            for hi in row.keys.sorted() {
                guard let depth = row[hi] else { continue }
                let (by, into) = ordered(lo, hi)
                issues.append(JobIssue(.warning, "Breaks \(fmt(depth)) into \"\(toolpaths[into].name)\" on the face at "
                    + "\(label(face(into))): the two cuts meet inside the blank, so the material between them is gone. Fine for a "
                    + "joint cut from both faces; otherwise make one of them shallower.", operation: toolpaths[by].name))
            }
        }

        // Thin walls (#361): the walls the sampling can resolve, so not on a grid coarsened past half the threshold.
        guard cell <= wall / 2 + 1e-9 else {
            issues.append(JobIssue(.info, "Walls left thin between cuts from different faces aren't checked on a blank this "
                + "big: the check's grid (\(fmt(cell))) is too coarse to measure a \(fmt(wall)) wall."))
            return issues
        }
        let walls = thinWalls(blank: blank, angles: angles, grids: grids, cell: cell, centreY: centreY, top: top, limit: wall) {
            a, p, b, q -> (Int, Int)? in
            guard let pa = attribution[a].deepest(at: p), let pb = attribution[b].deepest(at: q) else { return nil }
            let i = byFace[a][pa.toolpath], j = byFace[b][pb.toolpath]
            return (min(i, j), max(i, j))
        }
        for lo in walls.keys.sorted() {
            guard let row = walls[lo] else { continue }
            for hi in row.keys.sorted() where worst[lo]?[hi] == nil {
                guard let left = row[hi] else { continue }
                let (by, into) = ordered(lo, hi)
                let thickness = left < cell ? "less than \(fmt(cell))" : "about \(fmt(left))"
                issues.append(JobIssue(.warning, "Leaves a wall \(thickness) thick between it and \"\(toolpaths[into].name)\" on the "
                    + "face at \(label(face(into))): thinner than \(fmt(wall)), it may break out while cutting or in use. Make one of "
                    + "them shallower or move it, unless the wall is meant to be that thin.",
                    operation: toolpaths[by].name))
            }
        }
        return issues
    }

    /// The thinnest wall, mm, between each pair of toolpaths' cuts from different faces that come within `limit` of
    /// each other inside the blank, keyed by the pair `pair` names (job indices, the lower first) from a face, a point
    /// on that face's grid, the other face, and the point on its grid. 0 where the two cuts touch.
    ///
    /// Each point on a face cut's surface (a column's floor, and its sides where a neighbouring column is shallower,
    /// every cell up to the top) looks outwards, nearest first, for a point inside the blank that another face's grid
    /// has removed, with a straight line between them through the blank (its midpoint inside it): the wall between.
    static func thinWalls(blank: RotaryStock, angles: [Double], grids: [HeightGrid], cell: Double, centreY: Double, top: Double,
                          limit: Double = thinWall, pair: (Int, Vec2, Int, Vec2) -> (Int, Int)?) -> [Int: [Int: Double]] {
        // Offsets in a face's frame (along X, across, up), nearest first, out to the threshold, a cell apart.
        let n = Int((limit / cell).rounded(.up))
        var offsets: [(dx: Double, dv: Double, dh: Double, d: Double)] = []
        for i in -n...n {
            for j in -n...n {
                for k in -n...n {
                    let o = (dx: Double(i) * cell, dv: Double(j) * cell, dh: Double(k) * cell)
                    let d = (o.dx * o.dx + o.dv * o.dv + o.dh * o.dh).squareRoot()
                    if d <= limit + 1e-9 { offsets.append((o.dx, o.dv, o.dh, d)) }
                }
            }
        }
        offsets.sort { $0.d < $1.d }

        func floorAt(_ g: HeightGrid, _ c: Int, _ r: Int) -> Double? {
            guard c >= 0, r >= 0, c < g.columns, r < g.rows else { return nil }
            return Double(g.heights[g.index(c, r)])
        }
        func removed(_ g: HeightGrid, x: Double, y: Double, z: Double) -> Bool {
            let c = Int(((x - g.origin.x) / g.cellSize).rounded()), r = Int(((y - g.origin.y) / g.cellSize).rounded())
            guard let f = floorAt(g, c, r) else { return false }
            return f < z - 1e-6
        }
        func inside(_ v: Double, _ h: Double, face alpha: Double) -> Bool {
            let radius = (v * v + h * h).squareRoot()
            return radius <= blank.surfaceRadius(atDegrees: alpha + atan2(v, h) * 180 / .pi) + 1e-6
        }
        // Each face's cut, as a box on its own grid (x, across, the deepest floor), to skip faces far from a point.
        struct Box { var x: ClosedRange<Double>; var v: ClosedRange<Double>; var floor: Double }
        let boxes: [Box?] = grids.map { g in
            var x0 = Double.infinity, x1 = -Double.infinity, v0 = Double.infinity, v1 = -Double.infinity, f = 0.0
            for r in 0..<g.rows {
                for c in 0..<g.columns {
                    let h = Double(g.heights[g.index(c, r)])
                    guard h < -1e-6 else { continue }
                    let x = g.origin.x + Double(c) * g.cellSize, v = g.origin.y + Double(r) * g.cellSize - centreY
                    x0 = min(x0, x); x1 = max(x1, x); v0 = min(v0, v); v1 = max(v1, v); f = min(f, h)
                }
            }
            return x0 <= x1 ? Box(x: x0...x1, v: v0...v1, floor: f) : nil
        }

        var thinnest: [Int: [Int: Double]] = [:]
        for a in angles.indices {
            let g = grids[a]
            let others = angles.indices.filter { $0 != a && boxes[$0] != nil }
            guard !others.isEmpty else { continue }
            // The other faces' rotation from this one: a point (v, h) here is (v cos δ + h sin δ, h cos δ − v sin δ) there.
            let turns = others.map { b -> (b: Int, c: Double, s: Double) in
                let d = (angles[a] - angles[b]) * .pi / 180
                return (b, cos(d), sin(d))
            }
            for r in 0..<g.rows {
                for c in 0..<g.columns {
                    guard let floor = floorAt(g, c, r), floor < -1e-6 else { continue }
                    let x = g.origin.x + Double(c) * g.cellSize, y = g.origin.y + Double(r) * g.cellSize
                    let v = y - centreY
                    // The faces whose cut is near enough this column to matter.
                    let near = turns.filter { t in
                        guard let box = boxes[t.b] else { return false }
                        return x >= box.x.lowerBound - limit - cell && x <= box.x.upperBound + limit + cell
                    }
                    guard !near.isEmpty else { continue }
                    // The column's surface: its floor, and up its sides where a neighbour is shallower.
                    let sides = [(c - 1, r), (c + 1, r), (c, r - 1), (c, r + 1)].map { floorAt(g, $0.0, $0.1) ?? 0 }
                    var heights = [floor]
                    var up = (floor / cell).rounded(.down) * cell + cell
                    while up < 0 {
                        if sides.contains(where: { $0 >= up }) { heights.append(up) }
                        up += cell
                    }
                    for z in heights {
                        let h = top + z
                        guard inside(v, h, face: angles[a]) else { continue }
                        for t in near {
                            guard let box = boxes[t.b] else { continue }
                            let vb = v * t.c + h * t.s, hb = h * t.c - v * t.s
                            guard vb >= box.v.lowerBound - limit - cell, vb <= box.v.upperBound + limit + cell,
                                  hb - top >= box.floor - limit - cell else { continue }
                            for o in offsets {
                                let qv = v + o.dv, qh = h + o.dh
                                let qvb = qv * t.c + qh * t.s, qhb = qh * t.c - qv * t.s
                                guard removed(grids[t.b], x: x + o.dx, y: centreY + qvb, z: qhb - top),
                                      inside(qv, qh, face: angles[a]), inside(v + o.dv / 2, h + o.dh / 2, face: angles[a]),
                                      let (lo, hi) = pair(a, Vec2(x, y), t.b, Vec2(x + o.dx, centreY + qvb)) else { continue }
                                if o.d < thinnest[lo]?[hi] ?? .infinity { thinnest[lo, default: [:]][hi] = o.d }
                                break
                            }
                        }
                    }
                }
            }
        }
        return thinnest
    }
}
