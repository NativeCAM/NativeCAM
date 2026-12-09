import Foundation

/// The deviation map's design for wrapped 2.5D toolpaths (#250 PR 2b, #379): profiles, pockets, drilled holes, flutes,
/// chamfers and edge profiles drawn on the unrolled sheet and cut round the blank.
///
/// Round the axis the flat 2.5D design (`design2D`) isn't what a bit cuts: the bit points at the axis, so below the
/// surface its side runs past the drawn line, at the surface it reaches `R·asin(r/R)` round the blank rather than `r`,
/// and a sloped surface (a ball or V flute) comes out deeper than the distance-to-depth rule on the sheet says, by about
/// depth²/R at its top. Laid on the radial grid as it is, the flat design reads all three as gouges on a correct job
/// (#250 PR 2b's measurement: up to full depth beside a pocket's wall on a small blank, and tenths of a millimetre over
/// a whole flute).
///
/// So each toolpath's design is its own bit's envelope round the axis (decision P3): the bit stamped with the
/// simulation's own kernel (`RadialSimulator`) along a tip path worked out from the drawing and the bit, never from the
/// toolpath, and never with the generators' own offset, hole or wrap code, so a bug in a generator isn't in the target
/// too, where it would hide the gouge it causes:
/// - **profile:** the drawn outline offset by the bit's radius to the waste side, and again by the radius plus a positive
///   allowance, and past that by a finishing pass's own allowance (where its roughing runs); a negative allowance is
///   the part cut into, so it's never the design. Or the line itself, cut on the line; open paths along their line. At
///   the cut depth;
/// - **pocket:** the area inset by the bit's radius, round its loops, and the inset area itself at the cut depth;
/// - **drilled hole:** a plunge at its centre, or a hole bored with a helix as a round pocket (`wrappedHoles`). A hole
///   drawn narrower than the bit is the drawn circle itself at the drill's depth, never the bit's (#381): the ring a
///   wider bit cuts past it is a gouge. A hole with no drawn size (a point) has no design, so the toolpath isn't judged;
/// - **flute:** its pieces (`flutePieces`, or `fluteOnModelPieces` following a model), ramps and all.
///
/// Every toolpath is stamped on one grid, in the job's order, starting from what the other designs keep there (a turned
/// profile, a model, a Rounding, or the blank as entered), so where two cross, the second meets the first's cut, as the
/// real cuts do, and a flute grooves a turned surface only within its own envelope, whatever the order of the
/// operations. A cell the bit grown by half a cell (the same profile, its side straight up) reaches deeper than the
/// bit itself is at a wall's edge, where a hair's difference between the toolpath and the drawing flips it from
/// untouched to full depth: not compared, as the flat map's `wallMargin`.
///
/// What's cut is judged for gouges only, like a flat job's 2.5D design (tabs, a positive allowance and scallops leave
/// material by design), except that a flute over a 3D model or a turned profile keeps the cell's two-sided kind: it's an
/// exact sweep, like a flat job's model flute.
///
/// - **chamfer** (#379): `chamferTipPaths`, the bevel's tip paths with the overcut's laps and, with sharp corners, the
///   tip's rise along each valley's bisector; or a form bit's axis;
/// - **edge profile** (#379): `edgeProfileTipPaths`, each pass's axis off the edges it profiles, stamped on the part's
///   side only. On its waste side, where the passes' leads and entries go and other toolpaths may cut deeper, it has no
///   say, as a flat job's edge profile: cells there no other toolpath designs aren't compared (`edgeWaste`, counted),
///   and a neighbouring part there keeps its own design, so the bit cutting into it is a gouge (#398 tryout).
///
/// Measured on #379 before the design was built: on 17 correct chamfer and edge-profile jobs (Ø25 to Ø76 blanks, V and
/// form bits, overcuts, sharp corners on a rectangle, an L-shape and a hexagon, across the seam, a bottom-edge chamfer
/// in a pocket, roundovers in several passes) the envelope matched the simulation to 0.1 mm on every cell, where the flat
/// design laid on the radial grid read false gouges down to 7.3 mm.
///
/// Not designed here, and left to PR 1's mask (the cells the job's own cutter reaches, counted, not compared): V-carves
/// and prisms (decision P4), and any toolpath whose tip path can't be built from its drawing (a pocket or inside
/// profile narrower than its bit). A profile with leads also leaves a band beyond its kerf, where the leads go,
/// uncompared where no other toolpath designs it (`claimedByOthers`).
extension DeviationTarget {
    /// What the wrapped 2.5D design stamped onto the target.
    struct WrappedStamp {
        /// The design's distance from the axis per cell, mm (the start where nothing lowered it).
        var radius: [Double]
        /// Cells lowered by a cut that's judged for gouges only (anything but a flute).
        var cut: [Bool]
        /// Cells lowered by any design.
        var lowered: [Bool]
        /// Cells at a wall's edge: not compared.
        var edge: [Bool]
        /// Cells past a profile's tip path, on the waste side, where its leads may go, that no other design claims: not
        /// compared, counted.
        var leads: [Bool]
        /// Cells on the waste side of an edge profile's edges (`edgeWaste`) that no other design claims: not compared,
        /// counted.
        var waste: [Bool]
        /// The operations designed here.
        var handled: Set<UUID>
        /// Their tools.
        var tools: [Tool]
    }

    /// Whether `op` on a wrapped job is one this design can judge, by its kind (it may still fall back when its tip path
    /// can't be built).
    static func wrappedDesignable(_ op: CAMOperation) -> Bool {
        switch op.kind {
        case .profile, .pocket, .drill, .fluting, .chamfer, .edgeProfile: true
        default: false
        }
    }

    /// The tip paths of `op`'s design on the sheet (each a run of tip positions, Z below the sheet's radius) and the
    /// areas its tip covers at a depth (filled), or nil when they can't be built from the drawing.
    static func wrappedTipPaths(_ op: CAMOperation, project: Project) -> (paths: [[Vec3]], fills: [(loops: [Polyline], depth: Double)])? {
        let flatten = 0.01, arc = 0.005
        let shapes = project.shapes(for: op).filter { !$0.isKeepOut }
        guard !shapes.isEmpty else { return nil }
        let lines = shapes.flatMap { $0.polylines(tolerance: flatten) }
        let area = Region.build(from: lines.filter { $0.isClosed && $0.count >= 3 }, fill: .evenOdd).flatMap(\.loops)
        let open = lines.filter { !$0.isClosed && $0.count >= 2 }
        let tool = op.tool
        func run(_ loop: Polyline, _ depth: Double) -> [Vec3] {
            var pts = loop.points.map { Vec3($0.x, $0.y, -depth) }
            if loop.isClosed, let first = pts.first { pts.append(first) }
            return pts
        }
        func offset(_ loops: [Polyline], _ d: Double) -> [Polyline] {
            abs(d) < 1e-9 ? loops : Clipper.offset(loops, delta: d, arcTolerance: arc)
        }
        // A cut on the line that follows a 3D model is judged as the flute it cuts (#170).
        switch op.kind.judgedAs {
        case let .profile(p):
            let depth = p.depth.cutDepth
            let r = tool.shape.isTapered ? tool.radius(atHeight: depth) : tool.radius
            var paths: [[Vec3]] = []
            if p.side == .on {
                paths += lines.filter { $0.count >= 2 }.map { run($0, depth) }
            } else {
                guard !area.isEmpty || !open.isEmpty else { return nil }
                let sign: Double = p.side == .outside ? 1 : -1
                // The drawn wall, the allowance's offset, and a finishing pass's roughing offset past that.
                let a = max(0, p.allowance), fa = max(0, p.finishPass?.allowance ?? 0)
                for d in Set([r, r + a, r + a + fa]) where !area.isEmpty {
                    let loops = offset(area, sign * d)
                    guard !loops.isEmpty else { return nil }
                    paths += loops.map { run($0, depth) }
                }
                paths += open.map { run($0, depth) }
            }
            return paths.isEmpty ? nil : (paths, [])
        case let .pocket(p):
            let inset = offset(area, -tool.radius)
            guard !inset.isEmpty else { return nil }
            return (inset.map { run($0, p.depth.cutDepth) }, [(inset, p.depth.cutDepth)])
        case let .drill(p):
            var paths: [[Vec3]] = [], fills: [(loops: [Polyline], depth: Double)] = []
            guard let holes = wrappedHoles(shapes, params: p, tool: tool) else { return nil }
            for (c, r) in holes {
                if r < tool.radius - 0.0125 {
                    // Drawn narrower than the bit: the drawn hole, not the bit's (#381).
                    fills.append(([ProtectedRegions.circle(c, radius: r, tolerance: arc).oriented(counterClockwise: true)], p.depth))
                } else if r - tool.radius < 1e-6 {
                    paths.append([Vec3(c.x, c.y, -p.depth)])
                } else {
                    let inset = offset([ProtectedRegions.circle(c, radius: r, tolerance: arc).oriented(counterClockwise: true)], -tool.radius)
                    guard !inset.isEmpty else { return nil }
                    paths += inset.map { run($0, p.depth) }
                    fills.append((inset, p.depth))
                }
            }
            return paths.isEmpty && fills.isEmpty ? nil : (paths, fills)
        case let .fluting(p):
            guard p.depth > 1e-6 else { return nil }
            var pieces: [FluteSweep.Piece] = []
            if let modelID = p.surfaceModelID {
                let vectors = shapes.filter { $0.modelSpec == nil }.flatMap { $0.polylines(tolerance: flatten) }
                guard case let .success(surface) = FlutingGenerator.Surface.make(modelID: modelID, tool: tool, project: project,
                                                                                stock: project.stock) else { return nil }
                let floor = wrappedModelFloor(modelID, project: project)
                pieces = vectors.filter { $0.count >= 2 }.flatMap { fluteOnModelPieces($0, params: p, surface: surface, floor: floor) }
            } else {
                pieces = lines.filter { $0.count >= 2 }.flatMap { flutePieces($0, params: p) }
            }
            guard !pieces.isEmpty else { return nil }
            return (pieces.map { [Vec3($0.a.x, $0.a.y, -$0.za), Vec3($0.b.x, $0.b.y, -$0.zb)] }, [])
        case let .chamfer(p):
            let paths = chamferTipPaths(p, tool: tool, area: area)
            return paths.isEmpty ? nil : (paths, [])
        case let .edgeProfile(p):
            let paths = edgeProfileTipPaths(p, tool: tool, area: area, thickness: project.stock.thickness)
            return paths.isEmpty ? nil : (paths, [])
        default:
            return nil
        }
    }

    /// A chamfer's tip paths on the sheet (#379), from its settings and the drawing alone, as `chamferSlope` reads them
    /// on a flat job. With a V-bit: the drawn loops offset by the tip's radius plus the width on a top-edge bevel (and
    /// each overcut lap past that), or by the tip's radius across on a bottom-edge one, to each chosen side, at the
    /// bevel's depth (start + width / tan of the half angle); with sharp corners the offsets are mitred, and in each
    /// corner the offset turns into (a valley) the tip rises along the bisector to where the bit meets both edges at the
    /// start depth, as the generator cuts it. With a form bit: its axis the width plus its pilot out on a top edge, or
    /// the pilot across on a bottom edge, its tip as deep as the profile needs to reach the width. Empty for any other
    /// bit, and for a form bit on both sides of a bottom edge, which the generator refuses (it cuts nothing).
    static func chamferTipPaths(_ p: ChamferParams, tool: Tool, area: [Polyline]) -> [[Vec3]] {
        let arc = 0.005
        guard !area.isEmpty, p.width > 1e-6 else { return [] }
        let top = p.edge == .top, s = p.startDepth, w = p.width
        func run(_ l: Polyline, _ depth: Double) -> [Vec3] {
            var pts = l.points.map { Vec3($0.x, $0.y, -depth) }
            if let f = pts.first { pts.append(f) }
            return pts
        }
        if tool.shape == .form {
            guard top || p.side != .both, let d = EdgeProfileParams.formDepth(reaching: w, tool: tool),
                  let c = bitRadius(tool)?(0) else { return [] }
            let sides: [Double] = p.side == .outside ? [1] : p.side == .inside ? [-1] : [1, -1]
            return sides.flatMap { Clipper.offset(area, delta: $0 * (top ? w + c : -c), join: .round, arcTolerance: arc) }
                .map { run($0, s + d) }
        }
        guard tool.shape.isTapered else { return [] }
        let t = tool.halfAngleTangent
        guard t > 1e-9 else { return [] }
        let rt = tool.tipDiameter / 2, d = w / t
        let bevel = ChamferGenerator.Bevel(regions: Region.nest(area), side: p.side, edge: p.edge, width: w, startDepth: s,
                                           passDepth: nil, sharpCorners: p.sharpCorners, direction: p.direction,
                                           overcut: p.overcut(with: tool))
        let laps = ChamferGenerator.lapSpacing(bevel, tool: tool).map { l in (1...l.count).map { Double($0) * l.spacing } } ?? []
        let sides: [Double] = p.side == .outside ? [1] : p.side == .inside ? [-1] : top ? [1, -1] : [0]
        var paths: [[Vec3]] = []
        for sigma in sides {
            for o in [0] + laps {
                let off = sigma * (top ? rt + w + o : -(rt + o))
                let loops = abs(off) < 1e-9 ? area
                    : Clipper.offset(area, delta: off, join: p.sharpCorners ? .miter : .round, miterLimit: ChamferGenerator.miterLimit,
                                     arcTolerance: arc)
                paths += loops.map { run($0, s + d) }
                guard p.sharpCorners, o == 0, abs(off) > 1e-9 else { continue }
                // The valleys: corners the offset turns into.
                let outward = off > 0
                for l in area where l.count >= 3 {
                    let n = l.count, ccw = l.signedArea > 0
                    for k in 0..<n {
                        let a = l.points[(k + n - 1) % n], b = l.points[k], c = l.points[(k + 1) % n]
                        let u = (b - a).normalized, v = (c - b).normalized
                        let convex = ((u.x * v.y - u.y * v.x) > 0) == ccw
                        guard outward != convex else { continue }
                        let half = acos(max(-1, min(1, -(u.x * v.x + u.y * v.y)))) / 2
                        guard half > 1e-3 else { continue }
                        let bisector = (v - u).normalized * (convex ? -1 : 1) * (outward ? 1 : -1)
                        let far = b + bisector * (abs(off) / sin(half)), near = b + bisector * (rt / sin(half))
                        paths.append([Vec3(far.x, far.y, -(s + d)), Vec3(near.x, near.y, -s)])
                    }
                }
            }
        }
        return paths
    }

    /// An edge profile's tip paths on the sheet (#379), from its settings and the drawing alone, as `edgeProfileSlope`
    /// reads them: each pass's axis, the drawn edges offset by the plan's centre offset plus the pass's standoff, on the
    /// edges it profiles (the outside, the holes or both), at the plan's depth. Empty when the bit doesn't reach the edge.
    static func edgeProfileTipPaths(_ p: EdgeProfileParams, tool: Tool, area: [Polyline], thickness: Double) -> [[Vec3]] {
        guard !area.isEmpty, tool.shape == .form || bitRadius(tool) != nil else { return [] }
        let plan = p.plan(tool: tool, thickness: thickness)
        guard !plan.passes.isEmpty else { return [] }
        var paths: [[Vec3]] = []
        for r in Region.nest(area) {
            // Each edge alone, as a solid, so its passes stand off it to its own waste side: out of the part round the
            // outside, into the hole round a hole.
            var edges: [(loop: Polyline, sign: Double)] = []
            if p.edges.includesOutside { edges.append((r.outer.oriented(counterClockwise: true), 1)) }
            if p.edges.includesHoles { edges += r.holes.map { ($0.oriented(counterClockwise: true), -1) } }
            for (loop, sign) in edges {
                for pass in plan.passes {
                    let delta = sign * (plan.centreOffset + pass.standoff)
                    for l in Clipper.offset([loop], delta: delta, arcTolerance: 0.005) where l.count >= 3 {
                        var pts = l.points.map { Vec3($0.x, $0.y, -plan.depth) }
                        if let f = pts.first { pts.append(f) }
                        paths.append(pts)
                    }
                }
            }
        }
        return paths
    }

    /// The waste beside an edge profile's edges (#379), where its passes' leads and entries go and other toolpaths may
    /// cut deeper: as far as its bit and leads reach past the drawn edge, on the waste side (out of the part, into a
    /// hole). Not compared, and counted, as a flat job's edge profile judges only the part's side.
    static func edgeWaste(_ op: CAMOperation, project: Project) -> [Polyline] {
        guard case let .edgeProfile(p) = op.kind else { return [] }
        let area = project.shapes(for: op).filter { !$0.isKeepOut }.flatMap { $0.polylines(tolerance: 0.01) }
            .filter { $0.isClosed && $0.count >= 3 }
        guard !area.isEmpty else { return [] }
        let plan = p.plan(tool: op.tool, thickness: project.stock.thickness)
        let standoff = plan.passes.map(\.standoff).max() ?? 0
        let lead = p.leads.map { max($0.radius * 2, $0.length) } ?? 0
        let reach = plan.centreOffset + standoff + op.tool.radius + lead + 1
        var waste: [Polyline] = []
        for r in Region.nest(area) {
            let outer = r.outer.oriented(counterClockwise: true)
            if p.edges.includesOutside {
                waste += Clipper.difference(Clipper.offset([outer], delta: reach, arcTolerance: 0.005), minus: [outer])
            }
            // A hole is all waste.
            if p.edges.includesHoles { waste += r.holes.map { $0.oriented(counterClockwise: true) } }
        }
        return waste
    }

    /// Where the 2.5D designs of every toolpath but `op` have a say on the unrolled sheet, as the flat map reads them
    /// (`design2D`): their cuts, the material they keep along their walls, their sloped surfaces' zones, and each other
    /// edge profile's part (whose waste side, like `op`'s, has no say). An edge profile's waste or a profile's lead band is
    /// left uncompared only outside these (#398 tryout): a neighbouring part there stays judged.
    static func claimedByOthers(_ op: CAMOperation, project: Project) -> [Polyline] {
        var q = project
        let others = project.operations.filter { $0.id != op.id && $0.enabled }
        func isEdge(_ o: CAMOperation) -> Bool { if case .edgeProfile = o.kind { true } else { false } }
        q.operations = others.filter { !isEdge($0) }
        let d = design2D(q)
        var loops = d.cuts.flatMap(\.loops) + d.keep + d.slopes.flatMap(\.zone)
        for o in others where isEdge(o) {
            let lines = project.shapes(for: o).filter { !$0.isKeepOut }.flatMap { $0.polylines(tolerance: 0.01) }
            loops += Region.build(from: lines.filter { $0.isClosed && $0.count >= 3 }, fill: .evenOdd).flatMap(\.loops)
        }
        return loops
    }

    /// The map's own reading of a wrapped model's surface, for a flute that follows it (#377): how far the model's outside
    /// is from the axis along the ray through a point on the sheet, less the sheet's radius (the flute surface's Z), from a
    /// ray cast of the model's triangles as the map's own model target reads them (`RotaryDropCutter`'s probe and its
    /// `crossings`), never the generator's drop-cutter. -infinity where the ray misses the model.
    static func wrappedModelFloor(_ modelID: UUID, project: Project) -> ((Vec2) -> Double)? {
        guard let blank = project.stock.rotary, blank.isWrapped,
              let model = project.shapes.first(where: { $0.id == modelID && $0.modelSpec != nil && !$0.isKeepOut }) else { return nil }
        var tri: [Double] = []
        model.forEachBlankTriangle { a, b, c in tri.append(contentsOf: [a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z]) }
        guard let probe = RotaryDropCutter(probe: tri, angleBins: 360) else { return nil }
        let top = blank.topRadius, centreY = project.stock.originPoint.y
        return { q in
            guard let outer = probe.crossings(x: q.x, angle: (q.y - centreY) / top).outer else { return -.infinity }
            return outer - top
        }
    }

    /// The holes a Drill toolpath's drawing asks for, read from the drawing itself (not the generator's own reading, so a
    /// bug there isn't in the target too): a circle's centre and radius, and each closed loop of imported paths at its
    /// centre, with its radius when it's round. Plunged, a hole is the bit's, or the drawn circle when that's narrower
    /// (#381); bored with a helix, it's the drawn circle when that's wider than the bit (a hole up to 1.05 × the bit is
    /// plunged, which leaves the bit's). Nil when any hole has no drawn size (a point, or a loop that isn't round): no
    /// design to judge it against.
    static func wrappedHoles(_ shapes: [DesignShape], params: DrillParams, tool: Tool) -> [(center: Vec2, radius: Double)]? {
        var out: [(center: Vec2, radius: Double)] = []
        for shape in shapes {
            var drawn: [(Vec2, Double)] = []
            switch shape.kind {
            case let .circle(radius):
                drawn.append((shape.position, radius * shape.scale))
            case let .paths(paths) where paths.allSatisfy({ $0.isClosed }):
                for loop in shape.polylines(tolerance: 0.01) {
                    guard let d = SizeFilter.circleDiameter(loop) else { return nil }
                    drawn.append((loop.bounds.center, d / 2))
                }
            default:
                return nil
            }
            for (c, r) in drawn where r > 1e-6 {
                let bored = params.helix != nil && 2 * r > tool.diameter * HelixBore.plungeRatio
                out.append((c, bored ? r : min(r, tool.radius)))
            }
        }
        return out
    }

    /// Where a profile's leads may go: a band as far as a lead reaches past its tip path, on the waste side of that path
    /// (outside an outside profile's, inside an inside one's), so the kerf between the path and the part's wall, and the
    /// wall itself, are still judged. Empty without leads.
    static func leadBand(_ op: CAMOperation, project: Project, paths: [[Vec3]]) -> [Polyline] {
        guard case let .profile(p) = op.kind, let leads = p.leads else { return [] }
        let reach = max(leads.radius * 2, leads.length) + op.tool.radius
        let band = Clipper.offset(paths.map { Polyline($0.map(\.xy), closed: false) }, delta: reach, end: .round, arcTolerance: 0.005)
        let tipLoops = paths.filter { $0.count >= 4 && $0.first == $0.last }.map { Polyline(Array($0.map(\.xy).dropLast()), closed: true) }
        guard !tipLoops.isEmpty else { return band }
        let enclosed = Region.build(from: tipLoops, fill: .evenOdd).flatMap(\.loops)
        switch p.side {
        case .outside: return Clipper.difference(band, minus: enclosed)
        case .inside: return Clipper.intersection(band, enclosed)
        case .on: return band
        }
    }

    /// Stamps the wrapped 2.5D design of `ops` (in job order) onto `grid`'s cells, starting from `start` (what the other
    /// designs keep, mm from the axis). Operations whose tip paths can't be built are left out of `handled`. `designed`:
    /// the cells a 3D model or a turned profile designs, which no band of a wrapped toolpath's leaves uncompared.
    ///
    /// An edge profile is stamped on its part's side only: on its waste side it has no say (as a flat job's edge profile),
    /// so a neighbouring part its bit reaches keeps its own design there, and the bit cutting into it is a gouge (#398
    /// tryout). Its waste and a profile's lead band are left uncompared only where no other design has a say
    /// (`claimedByOthers`, `designed`).
    static func stampWrapped(project: Project, ops: [CAMOperation], grid: RadialGrid, start: [Double],
                             designed claimedBefore: [Bool]? = nil) -> WrappedStamp {
        let n = start.count
        var g = grid
        for i in 0..<n { g.radii[i] = Float(start[i]) }
        var design = RadialSimulator(grid: g), near = RadialSimulator(grid: g)
        let margin = wallMargin(grid.cellSize)
        let flat = grid.unrolled
        let surface = SurfaceGrid(origin: flat.origin, cellSize: flat.cellSize, columns: flat.columns, rows: flat.rows)
        let around = Double(grid.rows) * grid.cellSize
        /// Cells inside `loops` on the unrolled sheet, the copies a turn round included (a shape across the seam).
        func mask(_ loops: [Polyline]) -> [Bool] {
            var m = [Bool](repeating: false, count: n)
            for shift in [-around, 0, around] {
                let moved = loops.map { Polyline($0.points.map { Vec2($0.x, $0.y + shift) }, closed: $0.isClosed) }
                let part = Model3DGenerator.regionMask(Region.nest(Clipper.union(moved)), surface)
                for i in 0..<n where part[i] { m[i] = true }
            }
            return m
        }
        var stamp = WrappedStamp(radius: start, cut: [Bool](repeating: false, count: n), lowered: [Bool](repeating: false, count: n),
                                 edge: [Bool](repeating: false, count: n), leads: [Bool](repeating: false, count: n),
                                 waste: [Bool](repeating: false, count: n), handled: [],
                                 tools: [])
        let designed = ops.filter(wrappedDesignable).compactMap { op in wrappedTipPaths(op, project: project).map { (op, $0) } }
        var fills: [[(cells: [Bool], radius: Double)]] = []
        // Per operation, its edge profile's waste side (where its stamp is undone), or nil.
        var ownWaste: [[Bool]?] = []
        for (op, tips) in designed {
            stamp.handled.insert(op.id)
            stamp.tools.append(op.tool)
            fills.append(tips.fills.map { (mask($0.loops), grid.radius - $0.depth) })
            let lead = leadBand(op, project: project, paths: tips.paths), waste = edgeWaste(op, project: project)
            ownWaste.append(waste.isEmpty ? nil : mask(waste))
            guard !lead.isEmpty || !waste.isEmpty else { continue }
            // Left uncompared only where nothing else has a say.
            let claimed = mask(claimedByOthers(op, project: project))
            func free(_ i: Int) -> Bool { !claimed[i] && !(claimedBefore?[i] ?? false) }
            if !lead.isEmpty { let m = mask(lead); for i in 0..<n where m[i] && free(i) { stamp.leads[i] = true } }
            if let m = ownWaste.last ?? nil { for i in 0..<n where m[i] && free(i) { stamp.waste[i] = true } }
        }
        // Twice over: the simulation only lowers a ray whose surface is already within the bit's reach sideways, so what
        // a stamp reaches depends on what was cut before it. The second pass meets every ray as low as the first left it,
        // so the design is never above what the same cuts reach in any order.
        for (k, (op, tips)) in (designed + designed).enumerated() {
            let before = design.grid.radii, nearBefore = near.grid.radii
            for fill in fills[k % designed.count] {
                for i in 0..<n where fill.cells[i] {
                    design.lower(i, to: fill.radius)
                    near.lower(i, to: fill.radius)
                }
            }
            for path in tips.paths {
                guard let first = path.first else { continue }
                for (a, b) in path.count == 1 ? [(first, first)] : Array(zip(path, path.dropFirst())) {
                    design.cutLine(from: a, to: b, tool: op.tool)
                    near.cutLine(from: a, to: b, tool: op.tool, grow: margin)
                }
            }
            if let waste = ownWaste[k % designed.count] {
                for i in 0..<n where waste[i] { design.restore(i, to: before[i]); near.restore(i, to: nearBefore[i]) }
            }
            if case .fluting = op.kind { continue }
            for i in 0..<n where design.grid.radii[i] < before[i] { stamp.cut[i] = true }
        }
        for i in 0..<n {
            let r = Double(design.grid.radii[i])
            stamp.radius[i] = r
            stamp.lowered[i] = r < start[i] - 1e-6
            // A deeper cut within half a cell: a wall's edge.
            if Double(near.grid.radii[i]) < r - 1e-3 { stamp.edge[i] = true }
        }
        return stamp
    }
}
