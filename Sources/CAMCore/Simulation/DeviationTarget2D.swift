import Foundation

/// The 2.5D design half of the deviation map's target (#172, #256): what a job's profiles, pockets, drilled holes,
/// V-carves, prisms, chamfers and edge profiles should leave, judged for gouges only.
///
/// Each of those toolpaths says, from its drawn shapes:
/// - **where it cuts and how deep at most**: an outside or inside profile's kerf (from the drawn wall out into the waste
///   two bit radii, plus a positive allowance), an "On" cut's groove, a pocket's area, a drilled hole. Nothing there may
///   go deeper than the cut depth;
/// - **a sloped surface**, worked out from the drawn outline and the bit, never from the toolpath: a V-carve's (an inlay
///   pocket or plug too) and a prism's from the distance to the outline and the V-bit's angle (`vcarveSlope`,
///   `prismSlope`); a chamfer's and an edge profile's as their bit's profile swept along the axis the design puts it on
///   (`Sweep`, `chamferSlope`, `edgeProfileSlope`). Nothing may go below it;
/// - **what it leaves at the material top**: inside an outside profile's part, a band round a hole, a pocket or a groove
///   (`keepWidth`), and a narrower one round a sloped surface (`slopeKeepWidth`). Nothing there may be cut at all.
///
/// So a profile cut with a negative allowance shows as a gouge along its part's wall, a pocket or hole cut too deep
/// shows on its floor, and a V-carve, bevel or edge profile cut too deep shows on its slope. Material left standing never
/// counts here: a 2.5D toolpath leaves it by design (tabs, corners the bit can't reach, a positive allowance, the ridges
/// a V-bit leaves on a flat). Where several toolpaths overlap, the deepest cut wins.
///
/// Not judged (their cells aren't compared):
/// - flutes;
/// - half a cell each side of every vertical designed wall (`wallMargin`);
/// - a pocket's or profile's relieved corners, and a prism's or sharp chamfer's corners too sharp to mitre;
/// - the waste beside an edge profile, which its passes' leads and other toolpaths cross;
/// - wherever a 3D toolpath reaches, which the model's own target judges.
extension DeviationTarget {
    /// Width of the material kept along a designed wall beside a pocket, a hole or a groove, mm: the bit's diameter,
    /// and never under 2 mm.
    static func keepWidth(_ tool: Tool) -> Double { max(2, tool.diameter) }

    /// Width of the material kept beside a sloped surface (a V-carve, prism, chamfer or edge profile), mm. Its zone already
    /// runs as far as the bit reaches, so a narrow band past it is enough to catch the bit wandering, and claims no more of
    /// the material round it (a hole's slug, the waste a lead crosses) than it must.
    static let slopeKeepWidth = 2.0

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
        /// Sloped surfaces: V-carves, prisms, chamfers and edge profiles, whose depth varies with the distance to their
        /// vectors.
        var slopes: [Slope] = []
        /// The steepest sloped surface's vertical error for a hair's horizontal difference between the job's toolpath and a
        /// posted file's (`slopeError`), mm.
        var slopeFloor = 0.0

        var isEmpty: Bool { cuts.isEmpty && keep.isEmpty && slopes.isEmpty }
    }

    /// A sloped design surface: the depth a V-carve, prism, chamfer or edge profile is designed to over its zone, worked
    /// out from the drawn vectors and the bit, never from the generated toolpath.
    struct Slope {
        /// Where it's compared.
        var zone: [Polyline]
        /// The closed shapes it carves (a point's side of them is passed to `depth`).
        var shape: [Polyline]
        /// The design depth below the material top at a point, inside `shape` or not, mm, and the surface's cosine there
        /// (its slope from level); nil where it isn't compared, and a negative depth where this surface has no say (other
        /// toolpaths' targets still apply there).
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

    /// The surface a bit leaves when its axis follows `axis` with its tip `tipDepth` below the material top: at a
    /// distance ρ from the axis, the highest material left is at the highest height above the tip where the bit is
    /// narrower than ρ (its profile, a V-bit's cone or a form bit's, from `radius`). That's the bit's own envelope, so it's
    /// exact whatever the profile, an ogee's undercut included: a heightfield only sees the top of what's left, and so does
    /// the simulation. The profile is tabulated every `step`; a height between two samples is taken at the lower one, so
    /// the target is never above the true surface (gouges only).
    struct Sweep {
        static let step = 0.002
        /// How much farther from its axis the bit may reach than designed, mm: the outline's flattening (0.01) and the
        /// generated toolpath's arc fitting (`MachineProfile.arcFitTolerance`, 0.01 by default). Where a profile meets the
        /// surface vertically (a cove's or roundover's top), a thousandth of a millimetre sideways is a fraction of one
        /// straight down, so the reach is taken this much wider.
        let play: Double
        /// The narrowest the bit is at or above each sampled height.
        let narrowest: [Double]
        let radii: [Double]
        let tipDepth: Double
        var dist: LoopDistance

        init(axis: [Polyline], tipDepth: Double, play: Double, radius: (Double) -> Double) {
            self.play = play
            let n = max(1, Int((tipDepth / Self.step).rounded(.up)))
            let r = (0...n).map { radius(min(tipDepth, Double($0) * Self.step)) }
            var low = r
            if n > 0 { for k in stride(from: n - 1, through: 0, by: -1) { low[k] = min(low[k], low[k + 1]) } }
            radii = r
            narrowest = low
            self.tipDepth = tipDepth
            dist = LoopDistance(loops: axis, reach: (r.max() ?? 0) + play + 0.1, mitre: false)
        }

        /// The depth left at `p`, mm below the material top, and the surface's cosine there; nil past the bit's reach.
        mutating func depth(_ p: Vec2) -> (depth: Double, cosine: Double)? {
            guard let far = dist.distance(p) else { return nil }
            let rho = max(0, far - play)
            // The highest sample whose narrowest-above is under ρ: everything above it is cut, it isn't.
            guard narrowest[0] < rho else { return (tipDepth, 1) }
            var lo = 0, hi = narrowest.count - 1
            if narrowest[hi] < rho { return (0, 1) }
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if narrowest[mid] < rho { lo = mid } else { hi = mid }
            }
            let depth = max(0, tipDepth - Double(lo) * Self.step)
            let a = max(0, lo - 1), b = min(radii.count - 1, lo + 1)
            let slope = b > a ? (radii[b] - radii[a]) / (Double(b - a) * Self.step) : 0
            return (depth, max(0, slope) / (1 + slope * slope).squareRoot())
        }
    }

    /// The radius of `tool`'s cutting edge `h` above its tip, mm: a V-bit's cone (a cylinder above it), or a form, tapered
    /// ball or dovetail bit's profile. nil for bits with no profile to sweep.
    static func bitRadius(_ tool: Tool) -> ((Double) -> Double)? {
        if tool.shape.isTapered {
            let t = tool.halfAngleTangent, rt = tool.tipDiameter / 2, r = tool.radius
            return { h in min(r, rt + max(0, h) * t) }
        }
        let edge = tool.cuttingEdge
        guard !edge.isEmpty else { return nil }
        return { h in ToolProfile.radius(edge, atHeight: h) }
    }

    /// A chamfer's surface. With a V-bit: the bit's cone swept round the tip's offsets from the vector (the bevel's tip
    /// path, `rt + width` out on a top-edge bevel and `rt` across on a bottom-edge one, and the overcut's laps past it),
    /// and, with sharp corners, the bevel's faces themselves out to its width (measured with `LoopDistance`'s mitre, so a
    /// hip and a valley rising along its bisector are cut as the generator cuts them). With a form bit (a round-nose
    /// chamfer): its profile swept round the axis `width + pilot` out from the vector on a top-edge chamfer, or the pilot
    /// across it on a bottom-edge one, its tip as deep as the profile needs to meet the surface at the width. Nil for
    /// other bits.
    static func chamferSlope(_ p: ChamferParams, tool: Tool, area: [Polyline], play: Double) -> (slope: Slope, unknown: [Polyline], floor: Double)? {
        guard !area.isEmpty, p.width > 1e-6, let radius = bitRadius(tool) else { return nil }
        let top = p.edge == .top, s = p.startDepth, w = p.width
        let arc = 0.005
        if tool.shape == .form {
            guard let d = EdgeProfileParams.formDepth(reaching: w, tool: tool), top || p.side != .both else { return nil }
            let c = radius(0)
            let sides: [Double] = p.side == .outside ? [1] : p.side == .inside ? [-1] : [1, -1]
            let axis = sides.flatMap { Clipper.offset(area, delta: $0 * (top ? w + c : -c), join: .round, arcTolerance: arc) }
            var sweep = Sweep(axis: axis, tipDepth: s + d, play: play, radius: radius)
            let reach = w + 2 * c + (sweep.radii.max() ?? 0) + 0.5
            let zone = Clipper.difference(Clipper.offset(area, delta: reach, arcTolerance: arc), minus: Clipper.offset(area, delta: -reach, arcTolerance: arc))
            return (Slope(zone: zone, shape: area) { q, _ in sweep.depth(q) ?? (0, 1) }, [], 0.01)
        }
        let t = tool.halfAngleTangent
        guard t > 1e-9 else { return nil }
        let rt = tool.tipDiameter / 2, d = w / t
        let bevel = ChamferGenerator.Bevel(regions: Region.nest(area), side: p.side, edge: p.edge, width: w, startDepth: s,
                                           passDepth: nil, sharpCorners: p.sharpCorners, direction: p.direction,
                                           overcut: p.overcut(with: tool))
        let laps = ChamferGenerator.lapSpacing(bevel, tool: tool).map { l in (1...l.count).map { Double($0) * l.spacing } } ?? []
        let bothBottom = p.side == .both && !top
        let sides: [Double] = p.side == .outside ? [1] : p.side == .inside ? [-1] : top ? [1, -1] : [0]
        var axis: [Polyline] = []
        for sigma in sides {
            for o in [0] + laps {
                let off = sigma * (top ? rt + w + o : -(rt + o))
                axis += abs(off) < 1e-9 ? area
                    : Clipper.offset(area, delta: off, join: p.sharpCorners ? .miter : .round, miterLimit: ChamferGenerator.miterLimit,
                                     arcTolerance: arc)
            }
        }
        var sweep = Sweep(axis: axis, tipDepth: s + d, play: play, radius: radius)
        let overcut = laps.last ?? 0
        let reach = w + overcut + 2 * rt + (s + d) * t + 0.5
        var faces = LoopDistance(loops: area, reach: reach, mitre: true)
        let sharp = p.sharpCorners
        let unknown = sharp ? faces.unmitred.map { ProtectedRegions.circle($0, radius: reach, tolerance: arc) } : []
        let sine = t / (1 + t * t).squareRoot()
        let one = sides.count == 1 ? sides[0] : 0
        // Mitred like the tip's paths, so the zone takes in the flank round a mitred corner.
        let zone = Clipper.difference(
            Clipper.offset(area, delta: reach, join: .miter, miterLimit: ChamferGenerator.miterLimit, arcTolerance: arc),
            minus: Clipper.offset(area, delta: -reach, join: .miter, miterLimit: ChamferGenerator.miterLimit, arcTolerance: arc))
        let slope = Slope(zone: zone, shape: area) { q, inside in
            var best = sweep.depth(q) ?? (0, 1)
            // The bevel's faces, where its corners are kept sharp: the distance from the vector, positive on the bevel's
            // side (either side when it's on both).
            if sharp, let m = faces.distance(q) {
                let side: Double = inside ? -1 : 1
                let signed = one == 0 ? m : m * side * one
                var face: Double?
                if top { if signed <= w { face = s + signed / t } }
                else if bothBottom { face = s + d - max(0, signed - rt) / t }
                else if signed >= 0 { face = s + d - signed / t }
                if let f = face, f > best.depth { best = (min(f, s + d), f < s + d - 1e-9 ? sine : 1) }
            }
            return best
        }
        return (slope, unknown, slopeError(t))
    }

    /// An edge profile's surface: its bit's profile swept round each chosen edge's passes, the final one's axis the
    /// pilot's radius plus the offset off the drawn edge in the waste and the others standing further off
    /// (`EdgeProfileParams.plan`), the tip at the profile's depth. Round
    /// joins, as the generator's: the bit rolls round the outside of a corner, and an inside corner sharper than the axis's
    /// offset gets the bit's own round. Nil when the bit doesn't reach the edge.
    static func edgeProfileSlope(_ p: EdgeProfileParams, tool: Tool, area: [Polyline], thickness: Double, play: Double) -> Slope? {
        guard !area.isEmpty, let radius = bitRadius(tool) else { return nil }
        let plan = p.plan(tool: tool, thickness: thickness)
        guard !plan.passes.isEmpty else { return nil }
        let regions = Region.nest(area)
        var drawn: [(loop: Polyline, isHole: Bool)] = []
        for r in regions {
            drawn.append((r.outer, false))
            for h in r.holes { drawn.append((h, true)) }
        }
        var axis: [Polyline] = []
        // Every pass: the ones before the last stand further off, and cut the waste out there to the same depth.
        let loops = plan.passes.flatMap { Clipper.offset(area, delta: plan.centreOffset + $0.standoff, arcTolerance: 0.005) }
        for loop in loops where loop.count >= 3 {
            // Each loop goes with the drawn edge nearest it, as the generator sorts them.
            let probes = [0, loop.count / 3, 2 * loop.count / 3].map { loop.points[$0] }
            let nearest = drawn.indices.min { a, b in
                probes.reduce(0) { $0 + drawn[a].loop.closestPoint(to: $1).distance }
                    < probes.reduce(0) { $0 + drawn[b].loop.closestPoint(to: $1).distance }
            }
            guard let i = nearest, drawn[i].isHole ? p.edges.includesHoles : p.edges.includesOutside else { continue }
            axis.append(loop)
        }
        guard !axis.isEmpty else { return nil }
        var sweep = Sweep(axis: axis, tipDepth: plan.depth, play: play, radius: radius)
        let reach = (sweep.radii.max() ?? 0) + 0.5
        let zone = Clipper.union(Clipper.offset(axis, delta: reach, end: .joined, arcTolerance: 0.005))
        // Only the part: the waste beside it is the passes' to cross with their leads and entries, and other toolpaths'
        // (a cut-out's kerf and leads) to cut deeper.
        return Slope(zone: zone, shape: area) { q, inside in inside ? sweep.depth(q) ?? (0, 1) : (-1, 1) }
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
        let zone = Clipper.offset(area, delta: flank, join: .miter, miterLimit: ChamferGenerator.miterLimit, arcTolerance: 0.005)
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
        let play = flatten + max(0, project.machine.arcFitTolerance)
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
                    d.keep += outside(slope.zone, slopeKeepWidth)
                    d.slopeFloor = max(d.slopeFloor, slopeError(tool.halfAngleTangent))
                } else {
                    d.unknown += p.isPlug ? [stockLoop] : grow(area, tool.diameter)
                }
                // Open vectors aren't carved; a stray one is left out rather than judged.
                d.unknown += stroke(open, tool.diameter)
            case let .chamfer(p):
                if let (slope, corners, err) = chamferSlope(p, tool: tool, area: area, play: play) {
                    d.slopes.append(slope)
                    d.keep += outside(slope.zone, slopeKeepWidth)
                    d.unknown += corners
                    d.slopeFloor = max(d.slopeFloor, err)
                } else {
                    d.unknown += stroke(lines, tool.diameter + p.width)
                }
                d.unknown += stroke(open, tool.diameter + p.width)
            case let .edgeProfile(p):
                if let slope = edgeProfileSlope(p, tool: tool, area: area, thickness: project.stock.thickness, play: play) {
                    d.slopes.append(slope)
                    // The part's face beyond the profile stays at the top; the waste is the passes' to cross.
                    d.keep += Clipper.intersection(outside(slope.zone, slopeKeepWidth), area)
                    d.slopeFloor = max(d.slopeFloor, 0.01)
                } else {
                    d.unknown += stroke(lines, tool.diameter)
                }
                d.unknown += stroke(open, tool.diameter)
            case .fluting:
                d.unknown += stroke(lines, tool.diameter)
            case let .prism(p):
                if let (slope, corners) = prismSlope(p, tool: tool, area: area) {
                    d.slopes.append(slope)
                    d.keep += outside(slope.zone, slopeKeepWidth)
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
                    if depth < 0 { continue }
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
