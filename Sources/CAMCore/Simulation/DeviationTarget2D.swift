import Foundation

/// The 2.5D design half of the deviation map's target (#172): what a job's profiles, pockets and drilled holes should
/// leave, judged for gouges only.
///
/// Each of those toolpaths says, from its drawn shapes:
/// - **where it cuts and how deep at most**: an outside or inside profile's kerf (from the drawn wall out into the waste
///   two bit radii, plus a positive allowance), an "On" cut's groove, a pocket's area, a drilled hole. Nothing there may
///   go deeper than the cut depth;
/// - **what it leaves at the material top**: inside an outside profile's part, and a band round a hole, a pocket or a
///   groove (`keepWidth`). Nothing there may be cut at all.
///
/// So a profile cut with a negative allowance shows as a gouge along its part's wall, and a pocket or hole cut too deep
/// shows on its floor. Material left standing never counts here: a 2.5D toolpath leaves it by design (tabs, corners
/// the bit can't reach, a positive allowance). Where several toolpaths overlap, the deepest cut wins.
///
/// Not judged (their cells aren't compared):
/// - V-carves, chamfers, flutes, prisms and edge profiles, whose cut isn't a flat floor;
/// - half a cell each side of every designed wall (`wallMargin`);
/// - a pocket's or profile's relieved corners;
/// - wherever a 3D toolpath reaches, which the model's own target judges.
extension DeviationTarget {
    /// Width of the material kept along a designed wall beside a pocket, a hole or a groove, mm: the bit's diameter,
    /// and never under 2 mm.
    static func keepWidth(_ tool: Tool) -> Double { max(2, tool.diameter) }

    /// How close to a designed wall a cell isn't judged, mm: half a cell. A cell centre that close can flip either way
    /// on a hair's difference between the job's toolpath and a posted file's (arcs stepped as chords, offsets flattened
    /// to 0.005–0.01 mm), which would read as a full-depth gouge along every wall.
    static func wallMargin(_ cellSize: Double) -> Double { max(0.05, cellSize / 2) }

    /// What the job's 2.5D toolpaths design, as closed loops in design XY.
    struct Design2D {
        /// Where each toolpath cuts, and the deepest it may go there (mm below the material top).
        var cuts: [(loops: [Polyline], depth: Double)] = []
        /// What's left at the material top along their walls.
        var keep: [Polyline] = []
        /// Where a toolpath cuts with no target the map can judge.
        var unknown: [Polyline] = []

        var isEmpty: Bool { cuts.isEmpty && keep.isEmpty }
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
                if p.isPlug { d.unknown.append(stockLoop) } else { d.unknown += grow(area, tool.diameter) + stroke(open, tool.diameter) }
            case let .chamfer(p):
                d.unknown += stroke(lines, tool.diameter + p.width)
            case .fluting, .edgeProfile:
                d.unknown += stroke(lines, tool.diameter)
            case .prism:
                d.unknown += grow(area, tool.diameter) + stroke(open, tool.diameter)
            case .rounding, .rotaryFinish, .rotaryRough, .moulding:
                d.unknown.append(stockLoop)
            case .rough3D, .finish3D:
                continue
            }
        }
        return d
    }

    /// Fills the cells `kind` leaves uncompared, outside `reach` (where the 3D toolpaths cut), with the 2.5D design's
    /// targets. Returns how many cells it filled.
    static func apply(_ design: Design2D, surface: SurfaceGrid, reach: [Bool], stock: Rect2, floor: Float,
                      z: inout [Float], kind: inout [Kind]) -> Int {
        guard !design.isEmpty else { return 0 }
        let n = z.count
        func mask(_ loops: [Polyline]) -> [Bool] {
            loops.isEmpty ? [Bool](repeating: false, count: n)
                : Model3DGenerator.regionMask(Region.nest(Clipper.union(loops)), surface)
        }
        // The deepest designed floor over each cell, and the deepest within a cell's width of it.
        var deepest = [Float](repeating: .infinity, count: n)
        var near = [Float](repeating: .infinity, count: n)
        for cut in design.cuts where !cut.loops.isEmpty {
            let f = Float(-cut.depth)
            let exact = mask(cut.loops)
            let grown = mask(Clipper.offset(Clipper.union(cut.loops), delta: wallMargin(surface.cellSize), arcTolerance: 0.005))
            for i in 0..<n {
                if exact[i] && f < deepest[i] { deepest[i] = f }
                if grown[i] && f < near[i] { near[i] = f }
            }
        }
        let keep = mask(design.keep), unknown = mask(design.unknown)
        var filled = 0
        for r in 0..<surface.rows {
            for c in 0..<surface.columns {
                let i = r * surface.columns + c
                guard kind[i] == .none, !reach[i], !unknown[i] else { continue }
                let t: Float
                if deepest[i].isFinite { t = deepest[i] } else if keep[i] { t = 0 } else { continue }
                // A deeper cut a cell away: its wall's edge isn't this cell's to judge.
                guard near[i] >= t, stock.contains(surface.center(c, r)) else { continue }
                z[i] = max(floor, t)
                kind[i] = .part
                filled += 1
            }
        }
        return filled
    }
}
