import Foundation

/// A cut on the line that follows a 3D model's surface (#170): engraving lettering or a border onto a domed or relief
/// sign after its 3D finish, or a name onto a turned piece on a wrapped rotary job.
///
/// Each pass's depth d is measured down from where the toolpath's own bit touches the model (`ModelSurface`, the exact
/// drop-cutter), so no point of the bit goes more than d below the model, measured straight down (on a wrapped job,
/// towards the axis), whatever the slope. The vector is dropped at stations every 0.2 mm and at its corners, each move
/// split until it dips no more than 0.0001 mm below its pass's depth and merged only one-sidedly
/// (`ModelSurface.follow`), and it's never fitted with arcs (`OperationKind.fitsArcs`).
///
/// Where the model rises above the material top, depth counts from the material top (there's no wood above it); the
/// tip never goes below the material's bottom. Where a vector runs off the model, it's cut only where the bit's centre
/// is over the model's footprint and the bit reaches it, as flutes are (#138): past the edge, the bit would slide down
/// the model's end wall and notch the stock beyond.
///
/// Passes come from the depth settings, measured below the surface (the start depth isn't used). Each piece is entered
/// by plunging at the plunge feed. A closed vector is cut round from its start, climbing clockwise as an 'On' profile
/// is; an open one back and forth.
enum ProjectedEngraving {
    /// Slopes steeper than this under a cut on the line get a warning, degrees: the groove widens uphill and its depth
    /// square to the surface falls (to 87% at 30°).
    static let steepSlope = 30.0

    static func generate(op: CAMOperation, params: ProfileParams, modelID: UUID, shapes: [DesignShape],
                         context: GenerationContext) -> Toolpath {
        let tool = op.tool
        var warnings: [String] = []
        var notes: [String] = []
        let b0 = ToolpathBuilder(stock: context.stock, tool: tool, startXY: nil)
        func refused(_ why: String) -> Toolpath {
            Toolpath.refused(b0.build(id: op.id, name: op.name, tool: tool, rpm: tool.cutting.spindleRPM, warnings: warnings), why)
        }
        guard params.side == .on else {
            return refused("Only a cut On the line can follow a 3D model. Set Follow to the material top, or cut on the line.")
        }
        if params.depth.followsModel == true {
            return refused("This cut is set both to follow the 3D model's surface and to take its depth from the model's floor. "
                + "Choose one.")
        }
        if tool.hasUndercut {
            return refused("'\(tool.name)' is wider at its tip than above it, so it can't follow a 3D model's surface: it would "
                + "cut into the groove's walls as the surface rises and falls.")
        }
        let surface: ModelSurface
        switch ModelSurface.make(modelID: modelID, tool: tool, project: context.project, stock: context.stock, wording: .engraving) {
        case let .failure(refusal): return refused(refusal.message)
        case let .success(s): surface = s
        }
        if params.leads != nil { warnings.append("Leads need an inside or outside cut; they were skipped.") }
        if params.cornerRelief != nil { warnings.append("Corner reliefs need an inside or outside cut; they were skipped.") }
        if params.finishPass != nil {
            warnings.append("A finishing pass needs an inside or outside cut, with a wall to finish: it was skipped.")
        }
        if params.depth.startDepth > 1e-9 {
            warnings.append("The start depth isn't used when following a 3D model: the depths count down from the model's surface.")
        }
        if params.entry.kind == .ramp {
            notes.append("Each piece is plunged at the plunge feed: ramping in along a 3D model's surface isn't available yet.")
        }

        // The model itself, when it's among the selected shapes, isn't a line to cut.
        let lines = shapes.filter { $0.modelSpec == nil && !$0.isKeepOut }
            .flatMap { $0.polylines(tolerance: context.flattenTolerance) }
            .filter { ($0.isClosed && $0.count >= 3) || (!$0.isClosed && $0.count >= 2) }
            .filter { $0.length > 1e-6 }
            // Climb keeps the groove's material on the tool's right, as an 'On' profile does: clockwise.
            .map { $0.isClosed ? $0.oriented(counterClockwise: params.direction == .conventional) : $0 }
        let depth = params.depth.cutDepth
        guard !lines.isEmpty, depth > 1e-6 else {
            warnings.append(lines.isEmpty ? "There are no vectors to cut along the 3D model." : "Cut depth must be greater than 0.")
            return b0.build(id: op.id, name: op.name, tool: tool, rpm: tool.cutting.spindleRPM, warnings: warnings)
        }
        let below = DepthSettings(startDepth: 0, cutDepth: depth, passDepth: params.depth.passDepth)
        let levels = below.passLevels(toolStepdown: tool.cutting.stepdown, firstPassMinimum: tool.firstPassMinimum).map { -$0 }
        let scales = levels.map { $0 / depth }
        // Below the material's bottom on a flat job; a wrapped job's reach check covers the axis.
        let floor: Double? = context.stock.rotary == nil ? -context.stock.thickness : nil

        let slope = maxSlope(lines, surface: surface)
        let r = grooveHalfWidth(tool, depth: depth, slope: slope)
        if let crowded = ProfileGenerator.closestLines(shapes.filter { $0.modelSpec == nil }, within: 2 * r, context: context) {
            warnings.append("The cuts along “\(crowded.a)” and “\(crowded.b)” are \(context.length(crowded.gap)) apart, closer than "
                + "the groove's \(context.length(2 * r)) width on the model, so the material between them is cut away. If it should "
                + "stay, move them further apart or cut them with a smaller bit.")
        }
        // Another toolpath's part (a pocket, a cut-out, a drawn part, #186, #190, #403) within the groove's reach on the
        // model: refused, as a cut on the line is, with the groove's width on its slopes.
        var errors: [String] = []
        if let parts = context.protectedRegions {
            errors = partErrors(shapes.filter { $0.modelSpec == nil && !$0.isKeepOut }, reach: r, parts: parts, context: context)
        }
        if let slope, slope > steepSlope + 1e-6 {
            warnings.append("The model under this cut slopes up to \(Int(slope.rounded()))°, steeper than \(Int(steepSlope))°: there "
                + "the groove comes out wider on its uphill side and shallower square to the surface.")
        }

        let order = TourOptimizer.order(count: lines.count, from: context.stock.homePosition.xy,
                                        start: { lines[$0].points[0] },
                                        end: { lines[$0].isClosed ? lines[$0].points[0] : lines[$0].points[lines[$0].count - 1] })
        var b = ToolpathBuilder(stock: context.stock, tool: tool, startXY: order.first.map { lines[$0].points[0] })
        var trimmed = 0, missed = 0
        var clampedTop = false, cappedBottom = false
        let tolerance = min(0.01, context.arcTolerance * 2)
        for i in order {
            let followed = surface.follow(lines[i], scales: scales, depth: { _, _ in depth }, extraStations: { _ in [] },
                                          tolerance: tolerance, ceiling: 0, floor: floor)
            if followed.pieces.isEmpty { missed += 1 } else if followed.trimmed { trimmed += 1 }
            clampedTop = clampedTop || followed.clampedTop
            cappedBottom = cappedBottom || followed.cappedBottom
            for piece in followed.pieces {
                for (k, pass) in piece.passes.enumerated() {
                    // An open piece back and forth; a closed loop round from its start each pass.
                    let pts = !piece.closed && k % 2 == 1 ? pass.reversed() : pass
                    b.enter(at: pts[0])
                    b.follow(Array(pts.dropFirst()))
                }
                b.retract()
            }
        }
        if missed > 0 {
            warnings.append("\(missed == 1 ? "A vector isn't" : "\(missed) vectors aren't") over the 3D model '\(surface.name)', so "
                + "\(missed == 1 ? "it isn't" : "they aren't") cut. Move \(missed == 1 ? "it" : "them") onto the model.")
        }
        if trimmed > 0 {
            warnings.append("\(trimmed == 1 ? "A vector runs" : "\(trimmed) vectors run") off the edge of the 3D model "
                + "'\(surface.name)'. \(trimmed == 1 ? "It's" : "They're") cut only where the bit is over the model.")
        }
        if clampedTop {
            notes.append("The 3D model '\(surface.name)' rises above the material top under this cut: there the depth counts from "
                + "the material top.")
        }
        if cappedBottom {
            warnings.append("Under this cut the 3D model comes within \(context.length(depth)) of the material's bottom, so the "
                + "cut stops at the bottom there instead of going its full depth below the model.")
        }
        var tp = b.build(id: op.id, name: op.name, tool: tool, rpm: tool.cutting.spindleRPM, warnings: warnings)
        if !notes.isEmpty { tp.notes = (tp.notes ?? []) + notes }
        if !errors.isEmpty { tp.errors = (tp.errors ?? []) + errors }
        return tp
    }

    /// The refusals for lines of `shapes` whose groove, reaching `reach` either side of them on the model, cuts into a
    /// part another toolpath cuts (`ProtectedRegions`), naming both and the gap, as `ProfileGenerator` words them for a
    /// cut on the line.
    static func partErrors(_ shapes: [DesignShape], reach r: Double, parts: ProtectedRegions, context: GenerationContext) -> [String] {
        var paths: [(name: String, path: Polyline)] = []
        for shape in shapes {
            for line in shape.polylines(tolerance: context.flattenTolerance) where line.count >= 2 { paths.append((shape.name, line)) }
        }
        guard !paths.isEmpty else { return [] }
        let own = Set(shapes.map(\.id))
        let area = paths.reduce(Rect2.empty) { $0.union($1.path.bounds) }.insetBy(-(2 * r + 1))
        let zones = parts.zones(toolRadius: r, cut: [], walls: paths.map(\.path), near: area, arcTolerance: context.arcTolerance)
            .filter { $0.shapeIDs.isDisjoint(with: own) }
        var errors: [String] = []
        var reported = Set<String>()
        for zone in zones {
            for (name, path) in paths {
                let box = path.bounds.insetBy(-0.01)
                let near = zone.regions.indices.filter { zone.bounds[$0].intersects(box) }
                guard !near.isEmpty else { continue }
                let hit = ProfileGenerator.samples(path, every: 0.5).contains { q in
                    near.contains { zone.bounds[$0].contains(q) && zone.regions[$0].contains(q) }
                }
                guard hit, reported.insert("\(name)|\(zone.name)").inserted else { continue }
                let grow = max(0, r - ProtectedRegions.tolerance)
                let loops = zone.regions.flatMap(\.loops)
                let toPart = ProfileGenerator.samples(path, every: 1).map { q in
                    let d = loops.map { $0.closestPoint(to: q).distance }.min() ?? .infinity
                    return zone.contains(q) ? max(0, grow - d) : grow + d
                }.min() ?? grow
                errors.append("Refused: the cut along “\(name)” comes within \(context.length(min(r, toPart))) of \(zone.label), "
                    + "closer than its groove's \(context.length(r)) reach either side of the line on the 3D model, so it cuts into "
                    + "that part. Move them further apart, or cut them with a smaller bit.")
            }
        }
        return errors
    }

    /// The steepest slope of the model under `lines`, degrees: sampled about every millimetre along them, across each
    /// line (a quarter of a millimetre either side) and along it. nil on a wrapped job, where it isn't measured.
    static func maxSlope(_ lines: [Polyline], surface: ModelSurface) -> Double? {
        guard surface.flatProbe != nil else { return nil }
        var hint: Int32 = -1
        var steepest = 0.0
        let h = 0.25
        for line in lines {
            var pts = line.points
            if line.isClosed { pts.append(pts[0]) }
            for (a, c) in zip(pts, pts.dropFirst()) {
                let span = a.distance(to: c)
                guard span > 1e-9 else { continue }
                let dir = (c - a) / span
                let n = max(1, Int(span.rounded(.up)))
                for k in 0...n {
                    let p = a.lerp(to: c, Double(k) / Double(n))
                    for d in [dir.perpLeft, dir] {
                        let up = surface.modelZ(at: p + d * h, hint: &hint), down = surface.modelZ(at: p - d * h, hint: &hint)
                        guard up.isFinite, down.isFinite else { continue }
                        steepest = max(steepest, atan(abs(up - down) / (2 * h)) * 180 / .pi)
                    }
                }
            }
        }
        return steepest
    }

    /// How far a cut on the line `depth` below a model sloping up to `slope` degrees can reach from its line at the
    /// surface, mm: a V or engraving bit's groove widens uphill, to tip + d·t / (1 − t·tan θ) for half-angle tangent t,
    /// capped at the bit's cutting radius; any other bit, or a slope that isn't known, its radius.
    static func grooveHalfWidth(_ tool: Tool, depth: Double, slope: Double?) -> Double {
        guard tool.shape.isTapered, let slope else { return tool.radius }
        let t = tool.halfAngleTangent
        let k = 1 - t * tan(min(89.9, max(0, slope)) * .pi / 180)
        guard k > 1e-6 else { return tool.radius }
        return min(tool.radius, tool.tipDiameter / 2 + depth * t / k)
    }

    /// `grooveHalfWidth` for a projected cut on the line in `project` (`CAMOperation.projectsOntoModel`), or nil for any
    /// other toolpath or when the model isn't there to measure. For `ProtectedRegions` and the part checks, which work
    /// before generation.
    static func reach(of op: CAMOperation, shapes: [DesignShape], project: Project, tolerance: Double) -> Double? {
        guard case let .profile(p) = op.kind, p.side == .on, let id = p.surfaceModelID else { return nil }
        // Only the zero-width probe is needed to measure the slope.
        guard project.stock.rotary == nil, let model = SurfaceFollow.model(id, in: project.shapes),
              let probe = TriangleDropCutter(probe: Model3DGenerator.triangles(of: [model])) else { return op.tool.radius }
        let surface = ModelSurface(name: model.name, flat: nil, rotary: nil, flatProbe: probe, rotaryProbe: nil, top: 0, centreY: 0)
        let lines = shapes.filter { $0.modelSpec == nil && !$0.isKeepOut }.flatMap { $0.polylines(tolerance: tolerance) }
        return grooveHalfWidth(op.tool, depth: p.depth.cutDepth, slope: maxSlope(lines, surface: surface))
    }
}
