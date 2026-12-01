import Foundation

/// The 2.5D design half of the deviation map's target (#172, #256): what a job's profiles, pockets, drilled holes,
/// V-carves and prisms should leave, judged for gouges only.
///
/// Each of those toolpaths says, from its drawn shapes:
/// - **where it cuts and how deep at most**: an outside or inside profile's kerf (from the drawn wall out into the waste
///   two bit radii, plus a positive allowance), an "On" cut's groove, a pocket's area, a drilled hole. Nothing there may
///   go deeper than the cut depth;
/// - **a sloped surface**, for a V-carve (an inlay pocket or plug too) or a prism: the depth at each point follows from
///   its distance to the drawn outline and the V-bit's angle (`vcarveSlope`, `prismSlope`). Nothing may go below it;
/// - **what it leaves at the material top**: inside an outside profile's part, and a band round a hole, a pocket, a
///   groove or a sloped surface (`keepWidth`). Nothing there may be cut at all.
///
/// So a profile cut with a negative allowance shows as a gouge along its part's wall, a pocket or hole cut too deep
/// shows on its floor, and a V-carve cut too deep shows on its walls. Material left standing never counts here: a 2.5D
/// toolpath leaves it by design (tabs, corners the bit can't reach, a positive allowance, the ridges a V-bit leaves on a
/// flat). Where several toolpaths overlap, the deepest cut wins.
///
/// Not judged (their cells aren't compared):
/// - chamfers, flutes and edge profiles;
/// - half a cell each side of every vertical designed wall (`wallMargin`);
/// - a pocket's or profile's relieved corners, and a prism's corners too sharp to mitre;
/// - wherever a 3D toolpath reaches, which the model's own target judges.
extension DeviationTarget {
    /// Width of the material kept along a designed wall beside a pocket, a hole or a groove, mm: the bit's diameter,
    /// and never under 2 mm.
    static func keepWidth(_ tool: Tool) -> Double { max(2, tool.diameter) }

    /// How close to a designed wall a cell isn't judged, mm: half a cell. A cell centre that close can flip either way
    /// on a hair's difference between the job's toolpath and a posted file's (arcs stepped as chords, offsets flattened
    /// to 0.005–0.01 mm), which would read as a full-depth gouge along every wall.
    static func wallMargin(_ cellSize: Double) -> Double { max(0.05, cellSize / 2) }

    /// What the job's 2.5D toolpaths design, in design XY.
    struct Design2D {
        /// Where each toolpath cuts, and the deepest it may go there (mm below the material top).
        var cuts: [(loops: [Polyline], depth: Double)] = []
        /// What's left at the material top along their walls.
        var keep: [Polyline] = []
        /// Where a toolpath cuts with no target the map can judge.
        var unknown: [Polyline] = []
        /// Sloped surfaces: V-carves and prisms, whose depth varies with the distance to their vectors.
        var slopes: [Slope] = []
        /// The steepest sloped surface's vertical error for a hair's horizontal difference between the job's toolpath and a
        /// posted file's (`slopeError`), mm.
        var slopeFloor = 0.0

        var isEmpty: Bool { cuts.isEmpty && keep.isEmpty && slopes.isEmpty }
    }

    /// A sloped design surface: the depth a V-carve or a prism is designed to over its zone, worked out from the drawn
    /// vectors and the bit, never from the generated toolpath.
    struct Slope {
        /// Where it's compared.
        var zone: [Polyline]
        /// The closed shapes it carves (a point's side of them is passed to `depth`).
        var shape: [Polyline]
        /// The design depth below the material top at a point, inside `shape` or not, mm, and the surface's cosine there
        /// (its slope from level); nil where it isn't compared.
        var depth: (Vec2, Bool) -> (depth: Double, cosine: Double)?
    }

    /// The vertical error of a sloped surface whose wall is `tangent` (the V-bit's half angle) for a horizontal
    /// difference of 0.01 mm, the flattening the target and the generators share, mm.
    static func slopeError(_ tangent: Double) -> Double { tangent > 1e-9 ? 0.01 / tangent : 0 }

    /// Distances from points to closed loops, through a bucket grid of their segments.
    ///
    /// With `mitre`, a corner the generator keeps sharp (a prism's, as a chamfer with sharp corners mitres or rises along
    /// its bisector) is measured as the mitred offset's level sets are: on the corner's outer side, the larger of the
    /// perpendicular distances to its two edges' lines, not the distance to the corner point. That's what a mitred hip
    /// and a valley rising along the bisector cut. Corners turning less than `VCarveGenerator.minimumCornerTurn` are points
    /// on a curve, measured plainly. Corners sharper than the mitre limit (`ChamferGenerator.miterLimit`) aren't mitred by
    /// Clipper; they're listed in `unmitred` so they can be left out.
    struct LoopDistance {
        let segments: [(Vec2, Vec2)]
        /// Per segment, the one before and after it in its loop.
        let prev: [Int], next: [Int]
        /// Per segment, whether its start is a sharp, mitred corner.
        let sharp: [Bool]
        let grid: VCarveGenerator.SegmentGrid
        /// Farthest a query looks, mm.
        let reach: Double
        /// Corners too sharp to mitre.
        private(set) var unmitred: [Vec2] = []
        var scratch: VCarveGenerator.SegmentGrid.Scratch

        init(loops: [Polyline], reach: Double, mitre: Bool) {
            var segs: [(Vec2, Vec2)] = [], prev: [Int] = [], next: [Int] = [], sharp: [Bool] = []
            var unmitred: [Vec2] = []
            for loop in loops where loop.count >= 3 {
                let n = loop.segmentCount, base = segs.count
                for k in 0..<n {
                    segs.append(loop.segment(k))
                    prev.append(base + (k + n - 1) % n)
                    next.append(base + (k + 1) % n)
                }
                for k in 0..<n {
                    let (a, b) = segs[prev[base + k]], (c, d) = segs[base + k]
                    let u = (b - a).normalized, v = (d - c).normalized
                    let turn = acos(max(-1, min(1, u.x * v.x + u.y * v.y)))
                    var s = false
                    if mitre && turn > VCarveGenerator.minimumCornerTurn {
                        if 1 / max(1e-9, cos(turn / 2)) > ChamferGenerator.miterLimit { unmitred.append(c) } else { s = true }
                    }
                    sharp.append(s)
                }
            }
            segments = segs
            self.prev = prev
            self.next = next
            self.sharp = sharp
            self.unmitred = unmitred
            self.reach = reach
            grid = VCarveGenerator.SegmentGrid(segments: segs, cell: max(reach / 2, 0.5))
            scratch = .init(count: segs.count)
        }

        private func along(_ i: Int, _ p: Vec2) -> (t: Double, perp: Double) {
            let (a, b) = segments[i]
            let ab = b - a, len2 = ab.x * ab.x + ab.y * ab.y
            guard len2 > 1e-18 else { return (0, p.distance(to: a)) }
            let t = ((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / len2
            return (t, abs(ab.x * (p.y - a.y) - ab.y * (p.x - a.x)) / len2.squareRoot())
        }

        /// The distance from `p` to the loops; nil when it's farther than `reach`.
        mutating func distance(_ p: Vec2) -> Double? {
            var best = Double.infinity
            for i in grid.query(p, radius: reach, scratch: &scratch) {
                let (t, perp) = along(i, p)
                let d: Double
                if t > 0 && t < 1 {
                    d = perp
                } else {
                    // At a corner: the start of this segment (its corner with the one before) or its end.
                    let other = t <= 0 ? prev[i] : next[i]
                    let corner = t <= 0 ? i : next[i]
                    let o = along(other, p)
                    let onCorner = t <= 0 ? o.t >= 1 : o.t <= 0
                    if sharp[corner] && onCorner {
                        d = max(perp, o.perp)
                    } else {
                        d = p.distance(to: t <= 0 ? segments[i].0 : segments[i].1)
                    }
                }
                best = min(best, d)
            }
            return best <= reach ? best : nil
        }
    }

    /// A V-carve's surface (an inlay pocket's, or a plug's round its mirrored design): the depth is the start depth
    /// plus the distance in from the outline over tan(half angle), capped at the flat depth and the V's reach. That's
    /// exact, corners and the ridge along the middle included: the generator carves with the largest circles inscribed
    /// along the outline. Above the start depth the cone cuts start × tan past the outline. Nil without a V-bit.
    static func vcarveSlope(_ params: VCarveParams, tool: Tool, area: [Polyline]) -> Slope? {
        guard tool.shape.isTapered, !area.isEmpty else { return nil }
        let t = tool.halfAngleTangent
        guard t > 1e-9 else { return nil }
        let s = params.carveStartDepth
        let reach = min(tool.taperHeight, tool.fluteLength) - s
        guard reach > 1e-6 else { return nil }
        let cap = min(params.carveFlatDepth ?? .infinity, reach)
        let sine = t / (1 + t * t).squareRoot()
        var dist = LoopDistance(loops: area, reach: (s + cap) * t + 0.1, mitre: false)
        let zone = s > 1e-9 ? Clipper.offset(area, delta: s * t, arcTolerance: 0.005) : area
        return Slope(zone: zone, shape: area) { p, inside in
            guard let d = dist.distance(p) else { return inside ? (s + cap, 1) : (0, 1) }
            let depth = s + (inside ? d : -d) / t
            if depth <= 1e-9 { return (0, 1) }
            if depth >= s + cap { return (s + cap, 1) }
            return (depth, sine)
        }
    }

    /// A prism's surface: from its depth at the outline the shape rises at the bit's half angle to a ridge along its
    /// middle (or a flat top at the start depth), as a bottom-edge chamfer inside it; its inside corners are valleys
    /// rising along their bisectors (`LoopDistance`'s mitre). Outside the outline, the bit's cone: flat under its tip,
    /// which runs round a mitred offset the tip's radius out, then rising at the half angle. Nil without a V-bit.
    static func prismSlope(_ params: PrismParams, tool: Tool, area: [Polyline]) -> (slope: Slope, unknown: [Polyline])? {
        guard tool.shape.isTapered, !area.isEmpty else { return nil }
        let t = tool.halfAngleTangent
        guard t > 1e-9 else { return nil }
        let regions = Region.nest(area)
        let depth = params.depth ?? PrismGenerator.fullDepth(regions, tool: tool)
        guard depth > 1e-6 else { return nil }
        let s = params.startDepth, tip = tool.tipDiameter / 2
        let sine = t / (1 + t * t).squareRoot()
        let flank = 2 * tip + (s + depth) * t
        var inner = LoopDistance(loops: area, reach: depth * t + 0.1, mitre: true)
        let tipLoops = tip > 1e-6
            ? Clipper.offset(area, delta: tip, join: .miter, miterLimit: ChamferGenerator.miterLimit, arcTolerance: 0.005) : area
        var outer = LoopDistance(loops: tipLoops, reach: flank + 0.1, mitre: false)
        let unknown = inner.unmitred.map { ProtectedRegions.circle($0, radius: depth * t + 2 * tip, tolerance: 0.005) }
        let zone = Clipper.offset(area, delta: flank, arcTolerance: 0.005)
        let slope = Slope(zone: zone, shape: area) { p, inside in
            if inside {
                guard let d = inner.distance(p) else { return (s, 1) }
                let rise = depth - d / t
                return rise > 1e-9 ? (s + rise, sine) : (s, 1)
            }
            guard let d = outer.distance(p) else { return (0, 1) }
            let below = s + depth - max(0, d - tip) / t
            if below <= 1e-9 { return (0, 1) }
            return (below, d > tip ? sine : 1)
        }
        return (slope, unknown)
    }

    /// The design of `project`'s enabled 2.5D toolpaths. 3D toolpaths are left to the model's target.
    static func design2D(_ project: Project) -> Design2D {
        let flatten = 0.01, arc = 0.005
        let stockLoop = Polyline([project.stock.bounds.min, Vec2(project.stock.bounds.max.x, project.stock.bounds.min.y),
                                  project.stock.bounds.max, Vec2(project.stock.bounds.min.x, project.stock.bounds.max.y)], closed: true)
        func grow(_ loops: [Polyline], _ d: Double) -> [Polyline] {
            loops.isEmpty || abs(d) < 1e-9 ? loops : Clipper.offset(loops, delta: d, arcTolerance: arc)
        }
        func outside(_ area: [Polyline], _ w: Double) -> [Polyline] {
            area.isEmpty ? [] : Clipper.difference(grow(area, w), minus: area)
        }
        func inside(_ area: [Polyline], _ w: Double) -> [Polyline] {
            area.isEmpty ? [] : Clipper.difference(area, minus: grow(area, -w))
        }
        func stroke(_ lines: [Polyline], _ r: Double) -> [Polyline] {
            guard r > 1e-6 else { return [] }
            let closed = lines.filter { $0.isClosed && $0.count >= 3 }, open = lines.filter { !$0.isClosed && $0.count >= 2 }
            return Clipper.union(Clipper.offset(closed, delta: r, end: .joined, arcTolerance: arc)
                + Clipper.offset(open, delta: r, end: .round, arcTolerance: arc))
        }
        /// Circles round each sharp corner of `loops`, where a dogbone or T-bone cuts past the drawn wall by design.
        func corners(_ loops: [Polyline], radius r: Double) -> [Polyline] {
            var out: [Polyline] = []
            for loop in loops where loop.count >= 3 {
                let pts = loop.points, n = pts.count
                for k in 0..<n {
                    let a = pts[(k + n - 1) % n], b = pts[k], c = pts[(k + 1) % n]
                    let u = Vec2(b.x - a.x, b.y - a.y), v = Vec2(c.x - b.x, c.y - b.y)
                    let lu = (u.x * u.x + u.y * u.y).squareRoot(), lv = (v.x * v.x + v.y * v.y).squareRoot()
                    guard lu > 1e-9, lv > 1e-9 else { continue }
                    let cosTurn = (u.x * v.x + u.y * v.y) / (lu * lv)
                    if cosTurn < cos(20 * Double.pi / 180) { out.append(ProtectedRegions.circle(b, radius: r, tolerance: arc)) }
                }
            }
            return out
        }

        var d = Design2D()
        for op in project.operations where op.enabled {
            let shapes = project.shapes(for: op).filter { !$0.isKeepOut }
            guard !shapes.isEmpty else { continue }
            let lines = shapes.flatMap { $0.polylines(tolerance: flatten) }
            let area = Region.build(from: lines.filter { $0.isClosed && $0.count >= 3 }, fill: .evenOdd).flatMap(\.loops)
            let open = lines.filter { !$0.isClosed && $0.count >= 2 }
            let tool = op.tool
            switch op.kind {
            case let .profile(p):
                let depth = p.depth.cutDepth
                let r = tool.shape.isTapered ? tool.radius(atHeight: depth) : tool.radius
                let reach = max(0, p.allowance) + 2 * r
                switch p.side {
                case .outside:
                    d.cuts.append((outside(area, reach), depth))
                    d.keep += area
                case .inside:
                    d.cuts.append((inside(area, reach), depth))
                    d.keep += outside(area, keepWidth(tool))
                case .on:
                    let kerf = stroke(lines, r)
                    d.cuts.append((kerf, depth))
                    d.keep += outside(kerf, keepWidth(tool))
                }
                if p.side != .on, !open.isEmpty {
                    // An open path is cut along its line whatever the side.
                    let kerf = stroke(open, r)
                    d.cuts.append((kerf, depth))
                    d.keep += outside(kerf, keepWidth(tool))
                }
                if p.cornerRelief != nil { d.unknown += corners(area, radius: 1.5 * tool.diameter) }
            case let .pocket(p):
                d.cuts.append((area, p.depth.cutDepth))
                d.keep += outside(area, keepWidth(tool))
                if p.cornerRelief != nil { d.unknown += corners(area, radius: 1.5 * tool.diameter) }
            case let .drill(p):
                for (c, r) in DrillGenerator.cutHoles(shapes, params: p, tool: tool, tolerance: flatten) {
                    let hole = ProtectedRegions.circle(c, radius: r, tolerance: arc).oriented(counterClockwise: true)
                    d.cuts.append(([hole], p.depth))
                    d.keep += outside([hole], keepWidth(tool))
                }
            case let .vcarve(p):
                var carved = area
                if let inlay = p.inlay, inlay.role == .plug {
                    let t = tool.shape.isTapered ? tool.halfAngleTangent : 1
                    let cap = min(p.carveFlatDepth ?? .infinity, min(tool.taperHeight, tool.fluteLength) - p.carveStartDepth)
                    let edge = tool.tipDiameter / 2 + cap * t
                    carved = VCarveGenerator.plugRegions(inlay, shapes: shapes, stock: project.stock, edge: edge.isFinite ? edge : 0,
                                                         tolerance: flatten, arcTolerance: arc).regions.flatMap(\.loops)
                }
                if let slope = vcarveSlope(p, tool: tool, area: carved) {
                    d.slopes.append(slope)
                    d.keep += outside(slope.zone, keepWidth(tool))
                    d.slopeFloor = max(d.slopeFloor, slopeError(tool.halfAngleTangent))
                } else {
                    d.unknown += p.isPlug ? [stockLoop] : grow(area, tool.diameter)
                }
                // Open vectors aren't carved; a stray one is left out rather than judged.
                d.unknown += stroke(open, tool.diameter)
            case let .chamfer(p):
                d.unknown += stroke(lines, tool.diameter + p.width)
            case .fluting, .edgeProfile:
                d.unknown += stroke(lines, tool.diameter)
            case let .prism(p):
                if let (slope, corners) = prismSlope(p, tool: tool, area: area) {
                    d.slopes.append(slope)
                    d.keep += outside(slope.zone, keepWidth(tool))
                    d.unknown += corners
                    d.slopeFloor = max(d.slopeFloor, slopeError(tool.halfAngleTangent))
                } else {
                    d.unknown += grow(area, tool.diameter)
                }
                d.unknown += stroke(open, tool.diameter)
            case .rounding, .rotaryFinish, .rotaryRough, .moulding:
                d.unknown.append(stockLoop)
            case .rough3D, .finish3D:
                continue
            }
        }
        return d
    }

    /// Fills the cells `kind` leaves uncompared, outside `reach` (where the 3D toolpaths cut), with the 2.5D design's
    /// targets, and their slopes into `cosine`. Returns how many cells it filled.
    static func apply(_ design: Design2D, surface: SurfaceGrid, reach: [Bool], stock: Rect2, floor: Float,
                      z: inout [Float], kind: inout [Kind], cosine: inout [Float]) -> Int {
        guard !design.isEmpty else { return 0 }
        let n = z.count
        func mask(_ loops: [Polyline]) -> [Bool] {
            loops.isEmpty ? [Bool](repeating: false, count: n)
                : Model3DGenerator.regionMask(Region.nest(Clipper.union(loops)), surface)
        }
        // The deepest designed floor over each cell, and the deepest within a cell's width of it.
        var deepest = [Float](repeating: .infinity, count: n)
        var near = [Float](repeating: .infinity, count: n)
        var slope = [Float](repeating: 1, count: n)
        var unknown = mask(design.unknown)
        for cut in design.cuts where !cut.loops.isEmpty {
            let f = Float(-cut.depth)
            let exact = mask(cut.loops)
            let grown = mask(Clipper.offset(Clipper.union(cut.loops), delta: wallMargin(surface.cellSize), arcTolerance: 0.005))
            for i in 0..<n {
                if exact[i] && f < deepest[i] { deepest[i] = f; slope[i] = 1 }
                if grown[i] && f < near[i] { near[i] = f }
            }
        }
        // Sloped surfaces have no wall to stand back from: each counts only at the cell itself.
        for s in design.slopes where !s.zone.isEmpty {
            let zone = mask(s.zone), inside = mask(s.shape)
            for r in 0..<surface.rows {
                for c in 0..<surface.columns {
                    let i = r * surface.columns + c
                    guard zone[i], kind[i] == .none, !reach[i], !unknown[i] else { continue }
                    guard let (depth, cos) = s.depth(surface.center(c, r), inside[i]) else { unknown[i] = true; continue }
                    let f = Float(-depth)
                    if f < deepest[i] { deepest[i] = f; slope[i] = Float(cos) }
                    if f < near[i] { near[i] = f }
                }
            }
        }
        let keep = mask(design.keep)
        var filled = 0
        for r in 0..<surface.rows {
            for c in 0..<surface.columns {
                let i = r * surface.columns + c
                guard kind[i] == .none, !reach[i], !unknown[i] else { continue }
                let t: Float
                if deepest[i].isFinite { t = deepest[i] } else if keep[i] { t = 0; slope[i] = 1 } else { continue }
                // A deeper cut a cell away: its wall's edge isn't this cell's to judge.
                guard near[i] >= t, stock.contains(surface.center(c, r)) else { continue }
                z[i] = max(floor, t)
                kind[i] = .part
                cosine[i] = slope[i]
                filled += 1
            }
        }
        return filled
    }
}
