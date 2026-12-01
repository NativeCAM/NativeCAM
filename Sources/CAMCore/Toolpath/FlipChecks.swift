import Foundation

/// The checks of a two-sided job (#175) that look across the sides or at the registration holes. Each side's own checks
/// run as for any job (`CAMEngine.generateSheet`); these are the ones only two sides have.
enum FlipChecks {
    /// Errors for two sides combined with what they can't be (a rotary blank, tiling, several sheets) and for side B
    /// work in a one-sided job. Empty when there's nothing to refuse.
    static func refusals(_ project: Project) -> [JobIssue] {
        var out: [JobIssue] = []
        if project.flip != nil {
            if project.stock.rotary != nil {
                out.append(JobIssue(.error, "Two sides can't be combined with a rotary blank: the blank turns on the axis rather than "
                    + "over onto dowels. Turn two sides off, or use flat stock."))
            }
            if project.tiling?.enabled == true {
                out.append(JobIssue(.error, "Two sides can't be combined with tiling yet: the dowels for the turn and the tiles' "
                    + "registration would fight. Turn tiling or two sides off."))
            }
            if project.sheetCount > 1 {
                out.append(JobIssue(.error, "Two sides can't be combined with a job nested onto several sheets yet. Nest the parts "
                    + "onto one sheet, or turn two sides off."))
            }
        } else if project.usesSideB {
            let shapes = project.shapes.filter { $0.side == .b }.count, ops = project.operations.filter { $0.side == .b }.count
            var what: [String] = []
            if shapes > 0 { what.append("\(shapes) shape\(shapes == 1 ? "" : "s")") }
            if ops > 0 { what.append("\(ops) toolpath\(ops == 1 ? "" : "s")") }
            out.append(JobIssue(.error, "Side B shapes or toolpaths (\(what.joined(separator: " and "))) but the job is one-sided: they'd "
                + "be cut on side A's face. Turn two sides on (nativecam-cli flip), or move them to side A."))
        }
        return out
    }

    /// The checks across a two-sided job's sides, once both are generated. `holes` are the registration holes (the same
    /// four points in both sides' coordinates), `bore` side A's toolpath that bores them.
    static func issues(_ project: Project, sides: [SideJob], holes: [Vec2], bore: Toolpath?) -> [JobIssue] {
        guard let flip = project.flip, sides.count == 2 else { return [] }
        let a = sides[0], b = sides[1]
        var out: [JobIssue] = []
        out += sideMismatch(project)
        out += registrationIssues(project, flip: flip, a: a, b: b, holes: holes, bore: bore)
        out += partFreed(project, flip: flip, a: a.project, b: b.project)
        out += edgeUnderDowels(b.project)
        var seen = Set<String>()
        return out.filter { seen.insert($0.id).inserted }
    }

    // MARK: Sides

    /// A toolpath cutting a shape on the other side (#10): an error, as it would cut it in the wrong frame.
    static func sideMismatch(_ project: Project) -> [JobIssue] {
        var out: [JobIssue] = []
        for op in project.operations {
            for s in op.shapeIDs.compactMap({ project.shape(id: $0) }) where !s.isKeepOut && s.flipSide != op.flipSide {
                out.append(JobIssue(.error, "Is on side \(op.flipSide.label) but cuts “\(s.name)”, a shape on side \(s.flipSide.label). "
                    + "A toolpath only cuts shapes on its own side: copy the shape to side \(op.flipSide.label) (nativecam-cli flip "
                    + "--copy-to-other-side), or put the toolpath on side \(s.flipSide.label).", operation: op.name))
            }
        }
        return out
    }

    // MARK: Registration holes

    static func registrationIssues(_ project: Project, flip: FlipSetup, a: SideJob, b: SideJob, holes: [Vec2],
                                   bore: Toolpath?) -> [JobIssue] {
        let u = project.displayUnits, stock = project.stock
        func fmt(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
        func at(_ p: Vec2) -> String { "X \(u.format(p.x)), Y \(u.format(p.y))" }
        let name = Registration.name
        var out: [JobIssue] = []
        guard flip.dowels.enabled else {
            return [JobIssue(.warning, "The registration holes are off: nothing lines side B up with side A, and a board turned the "
                + "wrong way isn't caught. Turn the dowels on.", operation: name)]
        }
        let r = flip.dowels.radius
        let depth = stock.thickness + flip.dowels.spoilboardDepth
        // (1) Too deep into the spoilboard, down toward the table.
        if flip.dowels.spoilboardDepth > flip.holeLimit + 1e-6 {
            out.append(JobIssue(.error, "The registration holes go \(fmt(flip.dowels.spoilboardDepth)) into the spoilboard, past the "
                + "limit of \(fmt(flip.holeLimit)). Make them shallower, or raise the limit (flip.spoilboardLimit) once you know "
                + "the spoilboard is thick enough.", operation: name))
        }
        if let tool = bore?.tool, depth > tool.stickout + 1e-6 {
            out.append(JobIssue(.error, "The registration holes are \(fmt(depth)) deep, more than \(tool.name) sticks out of the "
                + "collet (\(fmt(tool.stickout))), so the collet nut would hit the material. Let the bit out further and set its "
                + "stickout, or make the holes shallower.", operation: name))
        }
        guard !holes.isEmpty else { return out }
        // (7) On a part, the design or a cut, under a clamp, or too near the edge, on either side.
        let fix = "Change the edge offset or place the holes by hand (flip.holes) so they land in waste."
        let cutsA = a.job.toolpaths.filter { $0.sourceOperationID != FlipRegistration.operation }
        let drilled = holes.enumerated().map { i, p in
            Registration.Hole(point: p, place: "Registration hole \(i + 1) at \(at(p))", dowel: "")
        }
        out += Registration.holeIssues(drilled, radius: r, cuts: cutsA, project: a.project, fix: fix)
        // On side B the same points hold the dowels.
        let onB = holes.enumerated().map { i, p in
            Registration.Hole(point: p, place: "Registration hole \(i + 1) at \(at(p))", dowel: " on side B, where a dowel stands in it")
        }
        let bDesign = b.project.shapes.filter { !FlipRegistration.isDowel($0.id) }
        var bWithoutDowels = b.project
        bWithoutDowels.shapes = bDesign
        out += Registration.holeIssues(onB, radius: r, cuts: b.job.toolpaths, project: bWithoutDowels, fix: fix)
        out += Registration.keepOutIssues(holes, radius: r, keepOuts: CAMEngine.keepOuts(a.project), project: project)
        out += Registration.keepOutIssues(holes, radius: r, keepOuts: CAMEngine.keepOuts(bWithoutDowels), project: project)
        // (20) The bit that bores them, and where.
        if let bore {
            let firstCut = cutsA.first { !$0.isEmpty }
            if let first = firstCut, first.tool.number != bore.tool.number {
                out.append(JobIssue(.info, "The registration holes are bored with T\(bore.tool.number) \(bore.tool.name), which isn't "
                    + "side A's first bit (T\(first.tool.number)), so side A starts with an extra tool change for them.", operation: name))
            }
            out.append(JobIssue(.info, "Side A bores 4 holes of \(fmt(2 * r)) first, \(fmt(flip.dowels.spoilboardDepth)) into the "
                + "spoilboard, at " + holes.map(at).joined(separator: "; ") + ". After side A, turn the board over "
                + "\(flip.axis.turn) and fit dowels through them into the spoilboard for side B; a board turned the wrong way "
                + "won't go onto them. The dowels' length isn't known, so side B's links cross them at safe Z. The spoilboard "
                + "holes stay for later jobs.", operation: name))
        }
        return out
    }

    // MARK: Part freed (5)

    /// A side A cut through the board that closes round side B work: side B would machine a loose part (an error), or one
    /// held only by its tabs (a warning).
    static func partFreed(_ project: Project, flip: FlipSetup, a: Project, b: Project) -> [JobIssue] {
        let stock = project.stock
        let t = stock.thickness
        // Side B's work, seen from side A.
        let usedB = Set(b.operations.filter(\.enabled).flatMap(\.shapeIDs))
        let work = b.shapes.filter { usedB.contains($0.id) && !$0.isKeepOut }.map { s in
            (name: s.name, points: s.polylines(tolerance: 0.5).flatMap(\.points).map { flip.map($0, stock: stock) })
        }
        guard !work.isEmpty else { return [] }
        var out: [JobIssue] = []
        for op in a.operations where op.enabled {
            let loops: [Polyline]
            let tabbed: Bool
            switch op.kind {
            case let .profile(p) where p.depth.cutDepth >= t - 0.01:
                loops = a.shapes(for: op).filter { !$0.isKeepOut }.flatMap { $0.polylines(tolerance: 0.1) }
                tabbed = PartHold.holdsPart(op, in: a)
            default:
                guard op.kind.is3D, PartHold.reachesBottom(op, in: a), PartHold.hold(for: op, in: a) == nil else { continue }
                loops = a.shapes(for: op).filter { $0.modelSpec != nil }.flatMap { $0.polylines(tolerance: 0.1) }
                tabbed = false
            }
            let closed = loops.filter { $0.isClosed && $0.count >= 3 }
            let inside = work.filter { w in closed.contains { loop in w.points.contains { loop.contains($0) } } }
            guard let first = inside.first else { continue }
            let names = inside.count == 1 ? "“\(first.name)”" : "“\(first.name)” and \(inside.count - 1) more"
            if tabbed {
                out.append(JobIssue(.warning, "Side A: cuts its part out on tabs, so side B machines \(names) with the part held only by "
                    + "its tabs. Side B is cut with the part on its tabs.", operation: op.name))
            } else {
                out.append(JobIssue(.error, "Side A: cuts its part free, but side B still machines \(names) inside it, so the part "
                    + "would be loose when side B cuts it. Move this cut-out to side B, or give it tabs.", operation: op.name))
            }
        }
        return out
    }

    // MARK: Edges (13)

    /// Side B lines up on the dowels, not on the board's edges: an edge profile or chamfer cut at the board's edge on side
    /// B lands off it by half the board's size error.
    static func edgeUnderDowels(_ b: Project) -> [JobIssue] {
        let stock = b.stock
        var out: [JobIssue] = []
        for op in b.operations where op.enabled {
            switch op.kind {
            case .edgeProfile, .chamfer: break
            default: continue
            }
            let reach = op.tool.diameter + 1
            let near = b.shapes(for: op).filter { !$0.isKeepOut }.contains { s in
                let r = s.bounds
                return !r.isEmpty && (r.min.x < reach || r.min.y < reach || r.max.x > stock.width - reach || r.max.y > stock.height - reach)
            }
            if near {
                out.append(JobIssue(.warning, "Side B: cuts at the board's edge. Side B lines up on the dowels, not the board's edges, so "
                    + "when the board isn't exactly its nominal size the edge here is off by half the difference. Cut edge "
                    + "features on side A, or measure the board.", operation: op.name))
            }
        }
        return out
    }
}
