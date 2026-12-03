import Foundation

/// The deviation map's design for wrapped 2.5D toolpaths (#250 PR 2b): profiles, pockets, drilled holes and flutes drawn
/// on the unrolled sheet and cut round the blank.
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
/// Not designed here, and left to PR 1's mask (the cells the job's own cutter reaches, counted, not compared): V-carves
/// and prisms (decision P4), chamfers and edge profiles, and any toolpath whose tip path can't be built from its
/// drawing (a pocket or inside profile narrower than its bit). A profile with leads also leaves a band beyond its kerf,
/// where the leads go, uncompared.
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
        /// Cells past a profile's tip path, on the waste side, where its leads may go: not compared, counted.
        var leads: [Bool]
        /// The operations designed here.
        var handled: Set<UUID>
        /// Their tools.
        var tools: [Tool]
    }

    /// Whether `op` on a wrapped job is one this design can judge, by its kind (it may still fall back when its tip path
    /// can't be built).
    static func wrappedDesignable(_ op: CAMOperation) -> Bool {
        switch op.kind {
        case .profile, .pocket, .drill, .fluting: true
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
        switch op.kind {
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
        default:
            return nil
        }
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
    /// designs keep, mm from the axis). Operations whose tip paths can't be built are left out of `handled`.
    static func stampWrapped(project: Project, ops: [CAMOperation], grid: RadialGrid, start: [Double]) -> WrappedStamp {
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
                                 edge: [Bool](repeating: false, count: n), leads: [Bool](repeating: false, count: n), handled: [],
                                 tools: [])
        var leadBands: [Polyline] = []
        let designed = ops.filter(wrappedDesignable).compactMap { op in wrappedTipPaths(op, project: project).map { (op, $0) } }
        var fills: [[(cells: [Bool], radius: Double)]] = []
        for (op, tips) in designed {
            stamp.handled.insert(op.id)
            stamp.tools.append(op.tool)
            leadBands += leadBand(op, project: project, paths: tips.paths)
            fills.append(tips.fills.map { (mask($0.loops), grid.radius - $0.depth) })
        }
        // Twice over: the simulation only lowers a ray whose surface is already within the bit's reach sideways, so what
        // a stamp reaches depends on what was cut before it. The second pass meets every ray as low as the first left it,
        // so the design is never above what the same cuts reach in any order.
        for (k, (op, tips)) in (designed + designed).enumerated() {
            let before = design.grid.radii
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
            if case .fluting = op.kind { continue }
            for i in 0..<n where design.grid.radii[i] < before[i] { stamp.cut[i] = true }
        }
        let bands = leadBands.isEmpty ? [Bool](repeating: false, count: n) : mask(leadBands)
        for i in 0..<n {
            let r = Double(design.grid.radii[i])
            stamp.radius[i] = r
            stamp.lowered[i] = r < start[i] - 1e-6
            // A deeper cut within half a cell: a wall's edge.
            if Double(near.grid.radii[i]) < r - 1e-3 { stamp.edge[i] = true }
            if bands[i] { stamp.leads[i] = true }
        }
        return stamp
    }
}
