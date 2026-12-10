import Foundation

/// The finished material every toolpath in a job leaves, so one toolpath's leads and corner reliefs keep clear of the
/// parts the others cut, whatever their order in the sidebar.
///
/// Each toolpath's part is held as a thin band of the material it leaves along its finished walls, on the part side:
/// inside an outside profile's shapes (plus allowance), round an inside profile's holes, both sides of an "On" cut,
/// round a pocket (and inside its islands), round a V-carve's carved area, round each drilled hole, along a chamfer's
/// foot (on its vector for a bottom-edge bevel, as the profile cutting that vector has it), inside a prism's outline
/// and along both walls of a flute. A tool coming
/// from the waste cuts into the part exactly when it touches the band, so a band a fraction of a millimetre wide is
/// enough, and it never reaches material near a wall that is really scrap (beside a part, or in a hole). Bands are
/// clipped to the material: a pocket's edge on the material's edge isn't a wall.
///
/// Built once per generation pass, from every toolpath in the project, turned on or not (one that's turned off is
/// usually cut in another run). 3D toolpaths, roundings and 3D rotary finishes leave no band; an edge profile leaves the
/// band inside its part, as a prism does.
public struct ProtectedRegions: Sendable {
    /// Width of each band, mm.
    static let bandWidth = 0.1
    /// How far a tool may reach into a band: offsets of one curve made different ways disagree by their arc
    /// tolerance, mm.
    static let tolerance = 0.02
    /// Another toolpath's band this close to a toolpath's own drawn walls is on those same walls (a rough and its
    /// finish, a pocket and a profile of one recess), so it's that toolpath's own corner to relieve, mm.
    static let sameWall = bandWidth + 0.05

    struct Part: Sendable {
        var operation: UUID
        var name: String
        /// The shapes it cuts.
        var shapeIDs: Set<UUID> = []
        /// The 3D model whose derived shapes this part of the toolpath's band runs along (#180), nil for ordinary shapes.
        var model: UUID? = nil
        /// The faces of an indexed rotary job it's cut on (normalized angles); nil on a flat sheet or a wrapped blank.
        var faces: Set<Double>?
        var band: [Polyline]
        var bounds: Rect2
        /// For a drawn part (#403, `drawnParts`): the drawn shape's name, and every shape inside it. A toolpath on any of
        /// those cuts inside the part by design, so the part isn't another toolpath's to it.
        var drawn: String? = nil
        var encloses: Set<UUID> = []
        /// A drawn part's outline, as drawn (#411): one lying inside the outline a toolpath shapes is a line drawn on that
        /// toolpath's own part (a border, a label), not another part.
        var outline: [Polyline] = []
    }

    /// Where a tool's centre would cut into another toolpath's part.
    public struct Zone: Sendable {
        /// The toolpath that cuts the part.
        public var name: String
        var regions: [Region]
        var bounds: [Rect2]
        /// The shapes that toolpath cuts.
        var shapeIDs: Set<UUID> = []
        /// A drawn part's shape name (#403): no toolpath cuts it, `name` cuts inside it.
        var drawn: String? = nil

        /// How messages name the part: "the part “Recess” cuts", or for a drawn part "the part “Part B” drawn round what
        /// “Recess” cuts".
        public var label: String {
            drawn.map { "the part “\($0)” drawn round what “\(name)” cuts" } ?? "the part “\(name)” cuts"
        }

        func contains(_ p: Vec2) -> Bool {
            for (i, region) in regions.enumerated() where bounds[i].contains(p) && region.contains(p) { return true }
            return false
        }

        /// Distance from a point outside the zone to its edge, if that's within `limit` (otherwise infinity).
        func distance(_ p: Vec2, within limit: Double) -> Double {
            var nearest = Double.infinity
            for (i, region) in regions.enumerated() where bounds[i].contains(p, tolerance: limit) {
                for loop in region.loops { nearest = min(nearest, loop.closestPoint(to: p).distance) }
            }
            return nearest
        }

        /// Whether the straight move a→b by the tool centre enters the zone (sampled at `spacing`).
        func crosses(from a: Vec2, to b: Vec2, spacing: Double) -> Bool {
            let n = max(1, Int((a.distance(to: b) / spacing).rounded(.up)))
            for k in 0...n where contains(a.lerp(to: b, Double(k) / Double(n))) { return true }
            return false
        }
    }

    var parts: [Part]

    /// Whether any operation in the project has leads or corner reliefs, which are what keep clear of other parts, or is
    /// a profile, which is checked against them. Only with another toolpath to keep clear of.
    static func needed(_ project: Project) -> Bool {
        project.operations.count > 1 && project.operations.contains { op in
            switch op.kind {
            // A profile is checked against the other toolpaths' parts too, for a bit that reaches into one.
            case .profile: true
            case let .pocket(p): p.cornerRelief != nil
            // So is an edge profile's bit (#399), and its leads keep clear of them, and a chamfer's bit (#405).
            case .edgeProfile, .chamfer: true
            default: false
            }
        }
    }

    init(parts: [Part]) { self.parts = parts }

    init(_ project: Project, flattenTolerance: Double, arcTolerance: Double) {
        let stock = project.stock
        // A wrapped sheet's Y goes round the blank, so only its ends along X bound the material.
        let clip = stock.rotary?.isWrapped == true
            ? Rect2(x: 0, y: -100_000, width: stock.width, height: 200_000) : stock.bounds
        let clipLoop = Polyline([clip.min, Vec2(clip.max.x, clip.min.y), clip.max, Vec2(clip.min.x, clip.max.y)], closed: true)
        let indexed = stock.rotary.map { !$0.isWrapped } ?? false
        // Shapes more than one toolpath cuts: a profile skips the parts of another toolpath on the same shape (a rough and
        // its finish, a chamfer on a cut-out), so the band along each of them is a part of its own (#310). The band along
        // the other toolpath's other shapes stays a part the profile is checked against.
        var cutBy: [UUID: Int] = [:]
        for op in project.operations {
            for id in Set(project.shapes(for: op).filter { !$0.isKeepOut }.map(\.id)) { cutBy[id, default: 0] += 1 }
        }
        parts = project.operations.map { op -> [Part] in
            let shapes = project.shapes(for: op).filter { !$0.isKeepOut }
            guard !shapes.isEmpty else { return [] }
            // A cut on the line that follows a 3D model (#170): its groove reaches further uphill on a slope.
            let onReach = ProjectedEngraving.reach(of: op, shapes: shapes, project: project, tolerance: flattenTolerance)
            let raw = Self.band(op, shapes: shapes, stock: stock, flattenTolerance: flattenTolerance, arcTolerance: arcTolerance,
                                onReach: onReach)
            guard !raw.isEmpty else { return [] }
            let band = Clipper.intersection(raw, [clipLoop])
            guard !band.isEmpty else { return [] }
            let faces = indexed && !op.kind.turnsWholeBlank ? Set(op.rotaryAngles.map(RotaryIndex.normalized)) : nil
            let shared = shapes.filter { (cutBy[$0.id] ?? 0) > 1 }
            let derived = shapes.filter { project.sourceModel(of: $0) != nil }
            guard !derived.isEmpty || (!shared.isEmpty && shapes.count > 1) else {
                return [Part(operation: op.id, name: op.name, shapeIDs: Set(shapes.map(\.id)), faces: faces, band: band, bounds: band.bounds)]
            }
            // The band is made from all the shapes together (a hole drawn as a shape of its own is still a hole), then split:
            // - along each shared shape's walls, a part of its own, so a profile on that shape skips just it (#310);
            // - along each 3D model's other derived shapes, a part tagged with the model, so toolpaths on the same model's
            //   derived shapes skip just it (#180), a shared derived shape's part carrying its model too;
            // - the rest, along the toolpath's other shapes, stays a part everything is checked against.
            var made: [Part] = []
            var rest = band
            let reach = Self.bandWidth + Self.wallReach(op, onReach: onReach) + 0.05
            func split(_ own: [DesignShape], model: UUID?) {
                let walls = own.flatMap { $0.polylines(tolerance: flattenTolerance) }
                let strip = Clipper.offset(walls, delta: reach, end: .joined, arcTolerance: arcTolerance)
                let along = Clipper.intersection(rest, strip)
                rest = Clipper.difference(rest, minus: strip)
                if !along.isEmpty {
                    made.append(Part(operation: op.id, name: op.name, shapeIDs: Set(own.map(\.id)), model: model, faces: faces, band: along,
                                     bounds: along.bounds))
                }
            }
            for shape in shared.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
                split([shape], model: project.sourceModel(of: shape)?.id)
            }
            let sharedIDs = Set(shared.map(\.id))
            let byModel = Dictionary(grouping: derived.filter { !sharedIDs.contains($0.id) }) { project.sourceModel(of: $0)!.id }
            for (model, own) in byModel.sorted(by: { $0.key.uuidString < $1.key.uuidString }) { split(own, model: model) }
            if !rest.isEmpty {
                // What's left runs along the shapes no other toolpath cuts and that aren't derived. If there are none, it
                // lies just past the strips along the others: it keeps their shapes, and their model when they share one.
                let plain = shapes.filter { (cutBy[$0.id] ?? 0) <= 1 && project.sourceModel(of: $0) == nil }
                let models = Set(derived.compactMap { project.sourceModel(of: $0)?.id })
                made.append(Part(operation: op.id, name: op.name, shapeIDs: Set((plain.isEmpty ? shapes : plain).map(\.id)),
                                 model: plain.isEmpty && models.count == 1 && derived.count == shapes.count ? models.first : nil,
                                 faces: faces, band: rest, bounds: rest.bounds))
            }
            return made
        }.flatMap { $0 }
        // Drawn parts (#403): a closed shape no toolpath cuts, round a pocket or a V-carve, is the part they're cut in.
        for drawn in Self.drawnParts(project, operations: project.operations, flattenTolerance: flattenTolerance) {
            let raw = Clipper.difference(drawn.loops, minus: Clipper.offset(drawn.loops, delta: -Self.bandWidth, arcTolerance: arcTolerance))
            let band = Clipper.intersection(raw, [clipLoop])
            guard !band.isEmpty, let first = drawn.carvers.first else { continue }
            let faces: Set<Double>? = indexed
                ? Set(drawn.carvers.flatMap { $0.rotaryAngles.map(RotaryIndex.normalized) }) : nil
            parts.append(Part(operation: first.id, name: first.name, shapeIDs: drawn.encloses, faces: faces, band: band,
                              bounds: band.bounds, drawn: drawn.shape.name, encloses: drawn.encloses, outline: drawn.loops))
        }
    }

    /// A drawn part (#403): a closed shape that no toolpath in `operations` cuts, with a pocket or V-carve (`carvers`) cut
    /// inside it. The material it outlines must stay, outside what those cut, as a cut-out part's must: the shape is what
    /// the user drew as the part, though nothing cuts it out (yet). Each pocket's or V-carve's shapes count for the
    /// innermost such shape only. Not one round shapes that another toolpath cuts as a part (an outside profile, an edge
    /// profile or a prism), which outlines a sheet or a border, not a part.
    struct DrawnPart {
        var shape: DesignShape
        var loops: [Polyline]
        var carvers: [CAMOperation]
        /// Every shape inside it, its own included.
        var encloses: Set<UUID>
    }

    static func drawnParts(_ project: Project, operations: [CAMOperation], flattenTolerance: Double) -> [DrawnPart] {
        let cut = Set(operations.flatMap { op in project.shapes(for: op).map(\.id) })
        // The candidates: closed, drawn, uncut, not a keep-out.
        var candidates: [(shape: DesignShape, regions: [Region], loops: [Polyline], bounds: Rect2, area: Double)] = []
        for shape in project.shapes where !shape.isKeepOut && !cut.contains(shape.id) {
            let lines = shape.polylines(tolerance: flattenTolerance)
            guard !lines.isEmpty, lines.allSatisfy({ $0.isClosed && $0.count >= 3 }) else { continue }
            let regions = Region.build(from: lines, fill: .evenOdd)
            guard !regions.isEmpty else { continue }
            let loops = regions.flatMap(\.loops)
            let area = regions.reduce(0) { $0 + abs($1.outer.area) }
            candidates.append((shape, regions, loops, loops.bounds, area))
        }
        guard !candidates.isEmpty else { return [] }
        func points(_ shape: DesignShape) -> [Vec2] { shape.polylines(tolerance: flattenTolerance).flatMap(\.points) }
        func inside(_ pts: [Vec2], _ k: Int) -> Bool {
            let c = candidates[k]
            return !pts.isEmpty && pts.allSatisfy { p in c.bounds.contains(p) && c.regions.contains { $0.contains(p) } }
        }
        func innermost(_ shape: DesignShape) -> Int? {
            let pts = points(shape)
            return candidates.indices.filter { candidates[$0].shape.id != shape.id && inside(pts, $0) }
                .min { candidates[$0].area < candidates[$1].area }
        }
        var carvers: [Int: [CAMOperation]] = [:]
        for op in operations {
            switch op.kind {
            case .pocket: break
            case let .vcarve(p) where p.inlay?.role != .plug: break
            default: continue
            }
            for shape in project.shapes(for: op) where !shape.isKeepOut {
                if let k = innermost(shape), !(carvers[k] ?? []).contains(where: { $0.id == op.id }) { carvers[k, default: []].append(op) }
            }
        }
        // Shapes cut as parts: their outline is a sheet's or a border's, not a part's.
        let partShapes: [DesignShape] = operations.flatMap { op -> [DesignShape] in
            switch op.kind {
            case let .profile(p) where p.side == .outside: project.shapes(for: op)
            case .edgeProfile, .prism: project.shapes(for: op)
            default: []
            }
        }.filter { !$0.isKeepOut }
        var out: [DrawnPart] = []
        for (k, ops) in carvers.sorted(by: { $0.key < $1.key }) {
            guard !partShapes.contains(where: { inside(points($0), k) }) else { continue }
            var encloses: Set<UUID> = [candidates[k].shape.id]
            for shape in project.shapes where !shape.isKeepOut && shape.id != candidates[k].shape.id && inside(points(shape), k) {
                encloses.insert(shape.id)
            }
            out.append(DrawnPart(shape: candidates[k].shape, loops: candidates[k].loops, carvers: ops, encloses: encloses))
        }
        return out
    }

    /// How far a toolpath's band can lie from its drawn walls, apart from the band's own width: its allowance, and for a
    /// cut along the line, the bit's radius, mm. `onReach`: a cut on the line that follows a 3D model's surface, how far
    /// its groove reaches from the line on the model (`ProjectedEngraving.reach`).
    static func wallReach(_ op: CAMOperation, onReach: Double? = nil) -> Double {
        switch op.kind {
        case let .profile(p):
            abs(p.allowance) + (p.side == .on
                ? onReach ?? (op.tool.shape.isTapered ? op.tool.radius(atHeight: p.depth.cutDepth) : op.tool.radius) : 0)
        case let .pocket(p): abs(p.allowance)
        default: 0
        }
    }

    /// The parts of every toolpath but `operation`, on the face at `angle` of an indexed rotary job (nil: one sheet).
    /// Without the parts that run along shapes derived from `models` (#180): toolpaths on one model's derived shapes all
    /// keep clear of that model and are checked against it, so they aren't each other's parts. Parts along ordinary
    /// shapes, in the same toolpaths or not, stay.
    func excluding(models: Set<UUID>) -> ProtectedRegions {
        models.isEmpty ? self : ProtectedRegions(parts: parts.filter { $0.model.map { !models.contains($0) } ?? true })
    }

    /// `shapes`: the asking toolpath's; a drawn part round any of them is the one it cuts in (#403), not another's.
    /// `outline`: the part the asking toolpath shapes (`ownPart`); a drawn part inside it is a line drawn on that part, a
    /// border or a label (#411), not another part. What a pocket or V-carve cuts inside it is still held by its own band.
    func excluding(_ operation: UUID, angle: Double?, shapes: Set<UUID> = [], outline: [Region] = []) -> ProtectedRegions {
        let face = angle.map(RotaryIndex.normalized)
        let outlineBounds = outline.map(\.bounds)
        func onOwnPart(_ part: Part) -> Bool {
            guard !outline.isEmpty, !part.outline.isEmpty else { return false }
            return part.outline.allSatisfy { loop in
                loop.points.allSatisfy { p in outline.indices.contains { outlineBounds[$0].contains(p) && outline[$0].contains(p) } }
            }
        }
        return ProtectedRegions(parts: parts.filter { part in
            part.operation != operation && (face == nil || part.faces.map { $0.contains(face!) } ?? true)
                && (part.drawn == nil || (part.encloses.isDisjoint(with: shapes) && !onOwnPart(part)))
        })
    }

    /// The part a toolpath shapes the edge of, whose outline it follows (#411): an outside profile's, an edge profile's and
    /// a chamfer's closed shapes, less every closed shape another toolpath cuts into from the top (an inside profile's
    /// hole, a pocket, a V-carve). A drawn part in a hole of the part, or inside a recess, isn't on the part's face, so
    /// it stays a part of its own. Empty for any other toolpath, and for open shapes.
    static func ownPart(_ op: CAMOperation, project: Project, shapes: [DesignShape], flattenTolerance: Double) -> [Region] {
        switch op.kind {
        case let .profile(p) where p.side == .outside: break
        case .edgeProfile, .chamfer: break
        default: return []
        }
        func closed(_ shapes: [DesignShape]) -> [Polyline] {
            shapes.filter { !$0.isKeepOut }.flatMap { $0.polylines(tolerance: flattenTolerance) }.filter { $0.isClosed && $0.count >= 3 }
        }
        let own = Region.build(from: closed(shapes), fill: .evenOdd)
        guard !own.isEmpty else { return [] }
        let into = project.operations.filter { other in
            guard other.id != op.id else { return false }
            switch other.kind {
            case let .profile(p): return p.side == .inside
            case .pocket, .vcarve: return true
            default: return false
            }
        }.flatMap { closed(project.shapes(for: $0)) }
        guard !into.isEmpty else { return own }
        let holes = Region.build(from: into, fill: .nonZero).flatMap(\.loops)
        return Region.nest(Clipper.difference(own.flatMap(\.loops), minus: holes, fill: .evenOdd))
    }

    /// The zones a tool of radius `r` keeps its centre out of: each part near `reach` grown by the radius, less what
    /// the toolpath asking cuts away itself (`cut`, closed loops: a finish cuts its rough's allowance) and less what
    /// lies on its own drawn `walls` (a rough's dogbone cuts past the same walls as its finish's).
    func zones(toolRadius r: Double, cut: [Polyline], walls: [Polyline], near reach: Rect2, arcTolerance: Double) -> [Zone] {
        let near = parts.filter { $0.bounds.intersects(reach.insetBy(-r)) }
        guard !near.isEmpty else { return [] }
        let own = walls.isEmpty ? cut
            : Clipper.union(cut + Clipper.offset(walls, delta: Self.sameWall, end: .joined, arcTolerance: arcTolerance))
        let cutBounds = own.bounds
        var out: [Zone] = []
        for part in near {
            var band = part.band
            if !own.isEmpty, cutBounds.intersects(part.bounds) {
                // Slivers left where the two were offset from the same curve aren't material.
                band = Clipper.difference(band, minus: own).filter { $0.area > 1e-4 }
            }
            guard !band.isEmpty else { continue }
            let regions = Region.nest(Clipper.offset(band, delta: max(0.01, r - Self.tolerance), arcTolerance: arcTolerance))
            guard !regions.isEmpty else { continue }
            out.append(Zone(name: part.name, regions: regions, bounds: regions.map { $0.bounds.insetBy(-0.01) }, shapeIDs: part.shapeIDs,
                            drawn: part.drawn))
        }
        return out
    }

    // MARK: Bands

    /// The band of finished material along an operation's walls, before clipping to the material.
    /// `onReach`: a cut on the line that follows a 3D model, how far its groove reaches from the line on the model.
    static func band(_ op: CAMOperation, shapes: [DesignShape], stock: Stock, flattenTolerance: Double, arcTolerance tol: Double,
                     onReach: Double? = nil) -> [Polyline] {
        let w = bandWidth
        func closedRegions() -> [Region] {
            Region.build(from: shapes.flatMap { $0.polylines(tolerance: flattenTolerance) }.filter { $0.isClosed && $0.count >= 3 },
                         fill: .evenOdd)
        }
        func offset(_ regions: [Region], _ d: Double) -> [Region] {
            abs(d) < 1e-9 ? regions : regions.flatMap { $0.offset(by: d, arcTolerance: tol) }
        }
        /// The band outside `area` (round a hole or a pocket, and inside its islands).
        func outside(_ area: [Polyline]) -> [Polyline] {
            area.isEmpty ? [] : Clipper.difference(Clipper.offset(area, delta: w, arcTolerance: tol), minus: area)
        }
        /// The band just inside `area` (along a part's edges, and round its holes).
        func inside(_ area: [Polyline]) -> [Polyline] {
            area.isEmpty ? [] : Clipper.difference(area, minus: Clipper.offset(area, delta: -w, arcTolerance: tol))
        }
        switch op.kind {
        case let .profile(p):
            let tool = op.tool
            let r = tool.shape.isTapered ? tool.radius(atHeight: p.depth.cutDepth) : tool.radius
            switch p.side {
            case .outside: return inside(offset(closedRegions(), p.allowance).flatMap(\.loops))
            case .inside: return outside(offset(closedRegions(), -p.allowance).flatMap(\.loops))
            case .on:
                // Both walls of the groove the bit cuts along the line. Following a 3D model, the model isn't a line, and the
                // groove reaches `onReach` on its slopes.
                let r = onReach ?? r
                let polys = shapes.filter { p.surfaceModelID == nil || $0.modelSpec == nil }.flatMap { $0.polylines(tolerance: flattenTolerance) }
                let closed = polys.filter { $0.isClosed && $0.count >= 3 }, open = polys.filter { !$0.isClosed && $0.count >= 2 }
                guard r > 1e-6 else { return [] }
                let kerf = Clipper.union(Clipper.offset(closed, delta: r, end: .joined, arcTolerance: tol)
                    + Clipper.offset(open, delta: r, end: .round, arcTolerance: tol))
                return outside(kerf)
            }
        case let .pocket(p):
            return outside(offset(closedRegions(), -p.allowance).flatMap(\.loops))
        case let .vcarve(p):
            let regions: [Region]
            if let inlay = p.inlay, inlay.role == .plug {
                // A whole board's edge is the material's: the band past it is clipped away.
                regions = VCarveGenerator.plugRegions(inlay, shapes: shapes, stock: stock, edge: 0, tolerance: flattenTolerance,
                                                      arcTolerance: tol).regions
            } else {
                regions = closedRegions()
            }
            return outside(regions.flatMap(\.loops))
        case .drill:
            // The band is round the hole as drawn, whatever the bit (#381): a bit wider than the hole cuts into it, which
            // the drill's own warning reports. A hole with no drawn size (a point) is held round the bit.
            guard op.tool.radius > 1e-6 else { return [] }
            return Self.drawnHoles(shapes, tolerance: flattenTolerance).flatMap { h -> [Polyline] in
                let c = h.center, r = h.diameter.map { $0 / 2 } ?? op.tool.radius
                let outer = circle(c, radius: r + w, tolerance: tol), hole = circle(c, radius: r, tolerance: tol)
                return [outer.oriented(counterClockwise: true), hole.oriented(counterClockwise: false)]
            }
        case let .chamfer(p):
            // Where the bevel meets the material below it: a bottom-edge bevel on the vector (the wall a profile on the
            // same vector leaves, so that profile counts it as its own), a top-edge one the bevel's width away.
            let regions = closedRegions()
            guard !regions.isEmpty else { return [] }
            switch (p.edge, p.side) {
            case (.bottom, .inside): return inside(regions.flatMap(\.loops))
            case (.bottom, .outside): return outside(regions.flatMap(\.loops))
            case (.bottom, .both):
                return outside(Clipper.offset(regions.flatMap(\.loops), delta: 0.01, end: .joined, arcTolerance: tol))
            case (.top, .outside): return inside(offset(regions, p.width).flatMap(\.loops))
            case (.top, .inside): return outside(offset(regions, -p.width).flatMap(\.loops))
            case (.top, .both):
                let grown = offset(regions, p.width).flatMap(\.loops), shrunk = offset(regions, -p.width).flatMap(\.loops)
                return inside(Clipper.difference(grown, minus: shrunk))
            }
        case .prism, .edgeProfile:
            // The prism's base is the drawn shape, as an outside profile's part is; an edge profile shapes the part's
            // own edge, the drawn shape too.
            return inside(closedRegions().flatMap(\.loops))
        case let .fluting(p):
            // Both walls of the groove, at their widest.
            let r = op.tool.radius(atHeight: p.depth)
            let polys = shapes.flatMap { $0.polylines(tolerance: flattenTolerance) }
            let closed = polys.filter { $0.isClosed && $0.count >= 3 }, open = polys.filter { !$0.isClosed && $0.count >= 2 }
            guard r > 1e-6 else { return [] }
            return outside(Clipper.union(Clipper.offset(closed, delta: r, end: .joined, arcTolerance: tol)
                + Clipper.offset(open, delta: r, end: .round, arcTolerance: tol)))
        case .rough3D, .finish3D, .rounding, .rotaryFinish, .rotaryRough, .moulding, .turning:
            return []
        }
    }

    /// The holes a Drill toolpath's shapes draw, read from the drawing alone (never from its bit, #381): a circle's centre
    /// and diameter, each closed loop of imported paths at its centre, with its diameter when it's round, and any other
    /// shape's placement point, with no size. A hole with no size has no design to judge.
    static func drawnHoles(_ shapes: [DesignShape], tolerance: Double) -> [(center: Vec2, diameter: Double?)] {
        var out: [(center: Vec2, diameter: Double?)] = []
        for shape in shapes {
            switch shape.kind {
            case let .circle(radius):
                out.append((shape.position, 2 * radius * shape.scale))
            case let .paths(paths) where paths.allSatisfy({ $0.isClosed }):
                for loop in shape.polylines(tolerance: tolerance) {
                    out.append((loop.bounds.center, SizeFilter.circleDiameter(loop)))
                }
            default:
                out.append((shape.position, nil))
            }
        }
        return out
    }

    static func circle(_ c: Vec2, radius r: Double, tolerance: Double) -> Polyline {
        let step = 2 * acos(max(-1, min(1, 1 - tolerance / max(r, tolerance))))
        let n = max(12, Int((2 * .pi / max(step, 1e-3)).rounded(.up)))
        return Polyline((0..<n).map { c + Vec2.fromAngle(2 * .pi * Double($0) / Double(n), length: r) }, closed: true)
    }

    /// What a profile cuts away itself: from its finished walls (the drawn shapes plus `allowance`) a tool diameter
    /// into the waste, with the corners the bit can't reach, so other toolpaths' bands there (a rough's allowance) don't
    /// count.
    static func profileCut(_ regions: [Region], side: CutSide, allowance: Double, toolRadius r: Double, arcTolerance tol: Double) -> [Polyline] {
        guard side != .on, !regions.isEmpty else { return [] }
        let walls = (abs(allowance) < 1e-9 ? regions : regions.flatMap { $0.offset(by: side == .outside ? allowance : -allowance, arcTolerance: tol) })
            .flatMap(\.loops)
        guard !walls.isEmpty else { return [] }
        return side == .outside
            ? Clipper.difference(Clipper.offset(walls, delta: 2 * r, arcTolerance: tol), minus: walls)
            : Clipper.difference(walls, minus: Clipper.offset(walls, delta: -2 * r, arcTolerance: tol))
    }
}
