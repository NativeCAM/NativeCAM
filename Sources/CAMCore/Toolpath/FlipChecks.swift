import Foundation

/// The checks of a two-sided job (#175) that look across the sides or at the registration holes. Each side's own checks
/// run as for any job (`CAMEngine.generateSheet`); these are the ones only two sides have.
enum FlipChecks {
    /// Errors for two sides combined with what they can't be (a rotary blank, tiling, several sheets) and for side B
    /// work in a one-sided job. Empty when there's nothing to refuse.
    /// What two sides can't be combined with in `project`, whether or not two sides are on: a rotary blank, tiling,
    /// several sheets. `flip` refuses with these before turning two sides on (#326), and the job refuses with them after.
    static func conflicts(_ project: Project) -> [String] {
        var out: [String] = []
        if project.stock.rotary != nil {
            out.append("Two sides can't be combined with a rotary blank: the blank turns on the axis rather than "
                + "over onto dowels. Turn two sides off, or use flat stock.")
        }
        if project.tiling?.enabled == true {
            out.append("Two sides can't be combined with tiling yet: the dowels for the turn and the tiles' "
                + "registration would fight. Turn tiling or two sides off.")
        }
        if project.sheetCount > 1 {
            out.append("Two sides can't be combined with a job nested onto several sheets yet. Nest the parts "
                + "onto one sheet, or turn two sides off.")
        }
        return out
    }

    static func refusals(_ project: Project) -> [JobIssue] {
        var out: [JobIssue] = []
        if project.flip != nil {
            out += conflicts(project).map { JobIssue(.error, $0) }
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
        if a.cutsAnything || b.cutsAnything {
            // Both sides simulated on a coarse grid: the checks that look through the board (6, 12).
            let sim = FlipSimulation(flip: flip, stock: project.stock, toolpathsA: a.job.toolpaths, toolpathsB: b.job.toolpaths,
                                     maxCells: checkCells)
            out += throughBoard(project, flip: flip, sim: sim, a: a, b: b)
            out += nothingToSitOn(project, sim: sim, a: a)
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0.id).inserted }
    }

    // MARK: Sides

    /// A toolpath cutting a shape on the other side (#10): an error, as it would cut it in the wrong frame.
    static func sideMismatch(_ project: Project) -> [JobIssue] {
        var out: [JobIssue] = []
        for op in project.operations {
            for s in op.shapeIDs.compactMap({ project.shape(id: $0) }) where !s.isKeepOut && s.flipSide != op.flipSide {
                if let model = project.sourceModel(of: s) {
                    // A derived shape can't be copied (it follows its model): the model has to be on that side.
                    out.append(JobIssue(.error, "Is on side \(op.flipSide.label) but cuts “\(s.name)”, made from the 3D model “\(model.name)” "
                        + "on side \(s.flipSide.label). Put the toolpath on side \(s.flipSide.label), or place a copy of the model on side "
                        + "\(op.flipSide.label) and run nativecam-cli from-model on it.", operation: op.name))
                    continue
                }
                out.append(JobIssue(.error, "Is on side \(op.flipSide.label) but cuts “\(s.name)”, a shape on side \(s.flipSide.label). "
                    + "A toolpath only cuts shapes on its own side: copy the shape to side \(op.flipSide.label) (nativecam-cli flip "
                    + "--copy-to-other-side), or put the toolpath on side \(s.flipSide.label).", operation: op.name))
            }
            // A toolpath whose depth follows a 3D model (flutes, a cut on the line, #170) on the other side would measure its
            // depths from a surface that isn't there in this side's frame.
            if let id = op.surfaceModel, let model = project.shape(id: id), model.modelSpec != nil, model.flipSide != op.flipSide {
                out.append(JobIssue(.error, "Is on side \(op.flipSide.label) but follows the 3D model “\(model.name)” on side "
                    + "\(model.flipSide.label). Put the toolpath on side \(model.flipSide.label), or follow a model placed on side "
                    + "\(op.flipSide.label).", operation: op.name))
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

    // MARK: Through the board (6)

    /// The cells the checks that look through the board simulate each side on: coarser than the simulation's, as they run
    /// with every generation.
    static let checkCells = 250_000

    /// Side B's cuts meeting side A's through the board (#6). Per cell of side A's frame, what side A removes from the top
    /// and side B (by itself, mapped) from the bottom: together the whole thickness or more where neither goes through
    /// on its own is a hole nobody drew (a warning), and an error where it's at a through-cut's tabs, since the tabs are
    /// cut and the part comes free mid-cut (#272); within the meeting tolerance of it is one if the board is thinner
    /// (a warning); a side B through-cut on a side A through-cut is a hole cut from both sides (info).
    static func throughBoard(_ project: Project, flip: FlipSetup, sim: FlipSimulation, a: SideJob, b: SideJob) -> [JobIssue] {
        let u = project.displayUnits, stock = project.stock
        let grid = sim.a
        guard let alone = sim.bAlone else { return [] }
        let t = Float(stock.thickness)
        let tol = Float(flip.meetingTolerance(units: u))
        enum Kind: Int { case meets, near, holes }
        var kind = [Int8](repeating: -1, count: grid.heights.count)
        var left = [Float](repeating: t, count: grid.heights.count)
        for r in 0..<grid.rows {
            for c in 0..<grid.columns {
                let i = grid.index(c, r)
                let hA = grid.heights[i]
                let hB = alone.heights[FlipSimulation.cell(alone, at: flip.map(FlipSimulation.centre(grid, c, r), stock: stock))]
                let throughA = FlipSimulation.isThrough(hA, floorZ: grid.floorZ)
                let throughB = FlipSimulation.isThrough(hB, floorZ: alone.floorZ)
                if throughA && throughB {
                    kind[i] = Int8(Kind.holes.rawValue)
                    continue
                }
                guard !throughA && !throughB, hA < 0, hB < 0 else { continue }
                let remain = t + hA + hB
                left[i] = max(0, remain)
                if remain <= FlipSimulation.throughSlack {
                    kind[i] = Int8(Kind.meets.rawValue)
                } else if remain < tol - 1e-4 {
                    kind[i] = Int8(Kind.near.rawValue)
                }
            }
        }
        guard kind.contains(where: { $0 >= 0 }) else { return [] }
        let attributeA = CutAttribution(toolpaths: a.job.toolpaths), attributeB = CutAttribution(toolpaths: b.job.toolpaths)
        func at(_ p: Vec2) -> String { "X \(u.format(p.x)), Y \(u.format(p.y))" }
        func fmt(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
        let cellArea = grid.cellSize * grid.cellSize
        struct Spot { var a: Vec2; var b: Vec2; var area: Double; var left: Float; var opA: String?; var opB: String?; var tabbed: Bool }
        var spots: [Kind: [Spot]] = [:]
        for k in [Kind.meets, .near, .holes] {
            for cluster in clusters(kind, value: Int8(k.rawValue), columns: grid.columns, rows: grid.rows) {
                // The cell of the cluster nearest its middle: a ring's middle can lie outside it.
                let cells = cluster.map { (c: $0 % grid.columns, r: $0 / grid.columns) }
                let mid = cells.reduce(Vec2(0, 0)) { $0 + FlipSimulation.centre(grid, $1.c, $1.r) } * (1 / Double(cells.count))
                let best = cells.min { FlipSimulation.centre(grid, $0.c, $0.r).distance(to: mid) < FlipSimulation.centre(grid, $1.c, $1.r).distance(to: mid) }!
                let pA = FlipSimulation.centre(grid, best.c, best.r), pB = flip.map(pA, stock: stock)
                let nameA = attributeA.deepest(at: pA).map { a.job.toolpaths[$0.toolpath].name }
                let hitB = attributeB.deepest(at: pB).map { b.job.toolpaths[$0.toolpath] }
                let nameB = hitB?.name
                // A through-cut that stops short only for its tabs: meeting there cuts the tabs.
                let tabbed = [hitB, attributeA.deepest(at: pA).map { a.job.toolpaths[$0.toolpath] }].contains { tp in
                    guard let tp else { return false }
                    let side = tp.id == hitB?.id ? b.project : a.project
                    return side.operations.first { $0.id == tp.sourceOperationID }.map { PartHold.holdsPart($0, in: side) } ?? false
                }
                spots[k, default: []].append(Spot(a: pA, b: pB, area: Double(cells.count) * cellArea,
                                                  left: cluster.map { left[$0] }.min() ?? t, opA: nameA, opB: nameB, tabbed: tabbed))
            }
        }
        func area(_ mm2: Double) -> String {
            u == .inch ? String(format: "%.2f in²", mm2 / (LengthUnit.mmPerInch * LengthUnit.mmPerInch)) : String(format: "%.0f mm²", mm2)
        }
        func places(_ list: [Spot]) -> String {
            let shown = list.prefix(3).map { "\(at($0.b)) (\(at($0.a)) on side A)" }.joined(separator: "; ")
            return shown + (list.count > 3 ? " and \(list.count - 3) more" : "")
        }
        var out: [JobIssue] = []
        for k in [Kind.meets, .near, .holes] {
            guard let list = spots[k] else { continue }
            // One issue per pair of toolpaths, the biggest first.
            var groups: [(key: String, opA: String?, opB: String?, spots: [Spot])] = []
            for s in list.sorted(by: { $0.area > $1.area }) {
                // Spots at tabs apart from the rest: cutting through a tab frees the part, an error.
                let key = "\(s.opA ?? "")|\(s.opB ?? "")|\(s.tabbed)"
                if let g = groups.firstIndex(where: { $0.key == key }) { groups[g].spots.append(s) } else { groups.append((key, s.opA, s.opB, [s])) }
            }
            for g in groups {
                let other = g.opA.map { "side A's “\($0)”" } ?? "side A's cuts"
                let total = area(g.spots.reduce(0) { $0 + $1.area })
                let tabs = g.spots.contains(where: \.tabbed)
                switch k {
                case .meets:
                    out.append(JobIssue(tabs ? .error : .warning, "Side B: meets through the board at \(places(g.spots)), over about \(total): with "
                        + "\(other) from the other face it cuts the whole \(fmt(stock.thickness)), though neither goes through on its "
                        + "own, so there's a hole there"
                        + (tabs ? ": it's where the tabs hold the part, so the tabs are cut through and the part comes free. "
                            + "Make the tabs thicker (more than the board the other side's cut leaves) or that cut shallower, or move the tabs." : ". Make one of them "
                            + "shallower or move it, or cut the hole on purpose as a through-cut."), operation: g.opB))
                case .near:
                    let least = Double(g.spots.map(\.left).min() ?? 0)
                    out.append(JobIssue(.warning, "Side B: comes within \(fmt(least)) of \(other) at \(places(g.spots)), over about "
                        + "\(total): a hole through if the board is that much thinner than \(fmt(stock.thickness)) (the meeting "
                        + "tolerance is \(fmt(Double(tol))))\(tabs ? ", and it's where the tabs hold the part" : ""). Measure the "
                        + "board, or make one of them shallower.", operation: g.opB))
                case .holes:
                    out.append(JobIssue(.info, "Side B: cuts through where \(other) cut through, at \(places(g.spots)), over about "
                        + "\(total): a hole through the board, cut from both faces.", operation: g.opB, dependsOn: other,
                                        reliesOn: g.opA.map { [$0] } ?? []))
                }
            }
        }
        return out
    }

    /// The 4-connected clusters of cells whose `kind` is `value`, each as its cell indices.
    static func clusters(_ kind: [Int8], value: Int8, columns: Int, rows: Int) -> [[Int]] {
        var seen = [Bool](repeating: false, count: kind.count)
        var out: [[Int]] = []
        for start in kind.indices where kind[start] == value && !seen[start] {
            var stack = [start], cluster: [Int] = []
            seen[start] = true
            while let i = stack.popLast() {
                cluster.append(i)
                let c = i % columns, r = i / columns
                for (dc, dr) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let cc = c + dc, rr = r + dr
                    guard cc >= 0, rr >= 0, cc < columns, rr < rows else { continue }
                    let j = rr * columns + cc
                    if kind[j] == value && !seen[j] { seen[j] = true; stack.append(j) }
                }
            }
            out.append(cluster)
        }
        return out
    }

    // MARK: Something to sit on (12)

    /// Side B lies on the face side A cut. A side A 3D toolpath bounded to the whole material leaves nothing of it flat
    /// (a warning each); otherwise side A must leave a frame at least one bit diameter wide at full thickness round the
    /// outline, or the board rocks on the dowels (a warning).
    static func nothingToSitOn(_ project: Project, sim: FlipSimulation, a: SideJob) -> [JobIssue] {
        let u = project.displayUnits
        func fmt(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
        let whole = a.project.operations.filter { $0.enabled && PartHold.boundary(of: $0)?.boundary == .material }
        if !whole.isEmpty {
            return whole.map { op in
                JobIssue(.warning, "Side A: is bounded to the whole material, so side A leaves no flat face for the board to sit on "
                    + "when it's turned over for side B: it would rock on the dowels and side B would cut out of true. Bound it to "
                    + "the model or to selected vectors, leaving a frame at least one bit diameter wide round the outline.",
                    operation: op.name)
            }
        }
        let cutting = a.job.toolpaths.filter { !$0.isEmpty && $0.sourceOperationID != FlipRegistration.operation }
        guard let widest = cutting.map(\.tool.diameter).max() else { return [] }
        let width = max(widest, 3)
        let grid = sim.a
        let cols = grid.columns, rows = grid.rows
        guard cols >= 3, rows >= 3 else { return [] }
        // The distance from each cell to the nearest cell side A cut (or the edge of the board), in cells: a two-pass
        // chamfer distance, close enough to Euclidean for a frame's width.
        let big = Float(cols + rows)
        var dist = [Float](repeating: big, count: cols * rows)
        for i in dist.indices where grid.heights[i] < -0.05 { dist[i] = 0 }
        let d1: Float = 1, d2: Float = 1.4142
        func d(_ c: Int, _ r: Int) -> Float { c < 0 || r < 0 || c >= cols || r >= rows ? 0 : dist[r * cols + c] }
        for r in 0..<rows {
            for c in 0..<cols {
                let i = r * cols + c
                guard dist[i] > 0 else { continue }
                dist[i] = min(dist[i], d(c - 1, r) + d1, d(c, r - 1) + d1, d(c - 1, r - 1) + d2, d(c + 1, r - 1) + d2)
            }
        }
        for r in stride(from: rows - 1, through: 0, by: -1) {
            for c in stride(from: cols - 1, through: 0, by: -1) {
                let i = r * cols + c
                guard dist[i] > 0 else { continue }
                dist[i] = min(dist[i], d(c + 1, r) + d1, d(c, r + 1) + d1, d(c + 1, r + 1) + d2, d(c - 1, r + 1) + d2)
            }
        }
        // A frame `width` wide is a closed ring of cells at least half of it from any cut: the core. Flooding in from the
        // edge through everything else, the middle of the board stays dry only behind such a ring.
        let reach = Float(width / 2 / grid.cellSize) - 0.5
        let core = dist.map { $0 >= reach }
        var wet = [Bool](repeating: false, count: cols * rows)
        var stack: [Int] = []
        for c in 0..<cols { stack += [c, (rows - 1) * cols + c] }
        for r in 0..<rows { stack += [r * cols, r * cols + cols - 1] }
        stack = stack.filter { !core[$0] }
        for i in stack { wet[i] = true }
        while let i = stack.popLast() {
            let c = i % cols, r = i / cols
            for (dc, dr) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let cc = c + dc, rr = r + dr
                guard cc >= 0, rr >= 0, cc < cols, rr < rows else { continue }
                let j = rr * cols + cc
                if !core[j] && !wet[j] { wet[j] = true; stack.append(j) }
            }
        }
        let middle = FlipSimulation.cell(grid, at: Vec2(project.stock.width / 2, project.stock.height / 2))
        guard wet[middle] else { return [] }
        return [JobIssue(.warning, "Side A leaves less than a frame \(fmt(width)) wide (one bit diameter) at full thickness round the "
            + "outline, so the board has nothing flat to sit on when it's turned over for side B: it would rock on the dowels "
            + "and side B would cut out of true. Keep side A's cuts at least \(fmt(width)) in from the edge all round, or cut "
            + "more of them from side B.")]
    }
}

public extension Project {
    /// Why this job can't be cut on two sides (a rotary blank, tiling, several sheets); empty when it can.
    var twoSidesConflicts: [String] { FlipChecks.conflicts(self) }
}
