import Foundation

/// Settings shared by every generator for one run.
public struct GenerationContext: Sendable {
    public var stock: Stock
    public var machine: MachineProfile
    /// Chord tolerance when flattening design curves, mm.
    public var flattenTolerance: Double
    /// Arc tolerance for Clipper's round joins, mm.
    public var arcTolerance: Double
    /// Highest remaining material within a radius of a point (design Z), from the operations already generated.
    /// Lets generators skip depths earlier toolpaths cleared. nil when no model is available.
    public var materialTop: (@Sendable (Vec2, Double) -> Double)?
    /// Clamp and fixture zones. Leads keep the tool clear of them.
    public var keepOuts: [KeepOut] = []
    /// On a rotary blank: how far from the axis the stock reaches at a station along it (design X), once the roundings
    /// that run before this operation have turned it down. nil = the blank as it is (out to a square bar's corners).
    public var rotaryStockRadius: (@Sendable (Double) -> Double)?
    /// On a rotary blank, once a 3D rotary roughing has run before this operation: the most material it left (mm from
    /// the axis, an upper bound) under a tool pointed at the axis at station x along the blank, the blank turned to
    /// angle θ (radians), reaching r either side of its axis (`RadialGrid.highest`): (x, θ, r). nil = no roughing ran.
    public var rotaryMaterial: (@Sendable (Double, Double, Double) -> Double)?
    /// The parts the job's other toolpaths cut (on this face of an indexed rotary job). Leads and corner reliefs keep
    /// clear of them. nil when none are known (an operation generated on its own).
    public var protectedRegions: ProtectedRegions?
    /// The project's display units, which generators' warnings give lengths and feeds in (like the job's checks).
    public var units: LengthUnit
    /// The whole project, for toolpaths that follow what earlier ones cut (rest machining, `RestMachining`). nil when an
    /// operation is generated on its own: a rest toolpath then has no references.
    public var project: Project?
    /// The lowest design Z a flat 3D roughing or finishing may cut to, to keep its part on the tabs of the cut-out that
    /// holds it (`PartHold`). nil = no limit.
    public var floorHold: Double?
    /// The strips a flat 3D roughing or finishing leaves under the tabs of the cut-out that holds its part
    /// (`HoldingTabs`), in place of a held floor. Empty = none.
    public var holdingStrips: [HoldingTabs.Strip] = []

    public init(stock: Stock, machine: MachineProfile, flattenTolerance: Double = 0.01, arcTolerance: Double = 0.005,
                units: LengthUnit = .mm) {
        self.stock = stock
        self.machine = machine
        self.flattenTolerance = flattenTolerance
        self.arcTolerance = arcTolerance
        self.units = units
    }

    /// A length (mm) for a warning, in the display units: "4.000 mm", "0.1575 in".
    public func length(_ mm: Double) -> String { "\(units.format(mm)) \(units.symbol)" }

    /// A feed (mm/min) for a warning, in the display units: "8,001 mm/min", "315.0 in/min".
    public func feed(_ mmPerMinute: Double) -> String {
        let v = units.fromMM(mmPerMinute)
        return "\(v.formatted(.number.precision(.fractionLength(units == .inch ? 1 : 0)))) \(units.feedSymbol)"
    }
}

public enum Severity: String, Codable, Sendable { case info, warning, error }

public struct JobIssue: Hashable, Sendable, Identifiable {
    public var id: String { "\(severity.rawValue):\(operation ?? ""):\(message)" }
    public var severity: Severity
    public var operation: String?
    public var message: String
    /// A change the app can offer with one click (the human still clicks; nothing applies it for them).
    public var fix: Fix?
    /// Found by the holder and machine collision checks (`CollisionCheck`).
    public var isCollision = false

    public enum Fix: Hashable, Sendable {
        /// Set the stickout of every copy of a bit in the project (`Tool.id`, with its T number) to the shortest that
        /// clears what a collision check found (#169).
        case setStickout(tool: UUID, number: Int, to: Double)
    }

    /// The toolpath (or side) this one relies on being cut before or after it, by name, when the message states such an
    /// order: rest roughing that reaches what an earlier roughing left, a 3D toolpath leaving material for a cut-out's
    /// tabs, a cut-out leaving holes to a drill (#374). Whatever its severity, the setup sheet prints it, so the
    /// operator doesn't skip or reorder the toolpaths it names.
    public var dependsOn: String?
    /// The names of the toolpaths `dependsOn` speaks of, so a file for part of the job (`JobSubset`) can tell whether
    /// they're in it (#383). Without one given, `dependsOn` itself.
    public var reliesOn: [String]

    public init(_ severity: Severity, _ message: String, operation: String? = nil, dependsOn: String? = nil, reliesOn: [String]? = nil) {
        self.severity = severity
        self.message = message
        self.operation = operation
        self.dependsOn = dependsOn
        self.reliesOn = reliesOn ?? dependsOn.map { [$0] } ?? []
    }
}

public struct JobResult: Sendable {
    public var toolpaths: [Toolpath]
    public var issues: [JobIssue]
    /// Acceleration-aware run time (see `CycleTimeEstimator`).
    public var estimate: CycleTimeEstimate?
    /// A run order with fewer tool changes, when one exists (see `OperationScheduler`).
    public var reorder: OperationScheduler.Result?
    /// On a tiled job, each tile's toolpaths; `toolpaths` is then all of them, tile after tile, in job coordinates.
    public var tiling: TiledJob?
    /// On a job nested onto several sheets, each sheet's own job; `toolpaths` is then all of them, sheet after sheet,
    /// each in its sheet's coordinates (`Toolpath.sheet`).
    public var sheets: [SheetJob]?
    /// Each bit's stickout and the shortest the collision checks found clears (`CollisionCheck`), for the setup sheet.
    public var stickouts: [ToolStickout] = []
    /// On a two-sided job (`Project.flip`), each side's own job, side A first; `toolpaths` is then side A's, then side
    /// B's, each in its side's own frame.
    public var sides: [SideJob]?
    /// On a two-sided job: the four registration holes, in side A's coordinates, each pair's two holes together. They're
    /// the same four points in side B's (each pair is its own mirror image). Empty when they couldn't be placed.
    public var registrationHoles: [Vec2] = []

    public var hasErrors: Bool { issues.contains { $0.severity == .error } }

    /// Best available run-time estimate in seconds.
    public var estimatedSeconds: Double {
        estimate?.total ?? toolpaths.reduce(0) { $0 + $1.estimatedSeconds(rapidRate: 800.inch) }
    }

    /// Estimated seconds for one toolpath's own motions.
    public func estimatedSeconds(toolpath id: UUID) -> Double? {
        guard let e = estimate, let i = toolpaths.firstIndex(where: { $0.id == id }), i < e.toolpathSeconds.count else { return nil }
        return e.toolpathSeconds[i]
    }
}

/// One sheet of a job nested onto several: the sheet as a job of its own (`Project.sheetProject`) and what it cuts.
public struct SheetJob: Sendable {
    /// From 0, in the order they're cut.
    public var index: Int
    public var project: Project
    public var job: JobResult

    /// Whether any toolpath cuts on this sheet: one with nothing to cut gets no file.
    public var cutsAnything: Bool { job.toolpaths.contains { !$0.isEmpty } }
}

/// One side of a two-sided job: the side as a job of its own (`Project.sideProject`) and what it cuts.
public struct SideJob: Sendable {
    public var side: FlipSide
    public var project: Project
    public var job: JobResult

    /// Whether any toolpath cuts on this side: one with nothing to cut gets no file.
    public var cutsAnything: Bool { job.toolpaths.contains { !$0.isEmpty } }
}

/// Turns a project into ordered toolpaths and checks them against the material and machine.
public enum CAMEngine {
    public static func generate(_ project: Project, operationIDs: Set<UUID>? = nil) -> JobResult {
        // Shapes derived from a 3D model are cut where the model is now, whatever loops they hold (#180); a depth that follows
        // the model is the model's, whatever it was set to.
        let edited = project
        let project = project.refreshingDerived()
        let depthsPutBack = edited.depthsPutBack + DepthPutBack.changes(from: edited, to: project)
        var job: JobResult
        // Two sides combined with what they can't be (#175): refused, and the job generated as it would be without them.
        let refused = FlipChecks.refusals(project)
        if project.flip != nil && refused.isEmpty {
            job = generateSides(project, operationIDs: operationIDs)
        } else if project.sheetCount > 1 {
            job = generateSheets(project, operationIDs: operationIDs)
        } else {
            job = generateSheet(project, operationIDs: operationIDs)
            if operationIDs == nil {
                let (issues, reorder) = schedulingIssues(project)
                job.issues += issues
                job.reorder = reorder
            }
        }
        job.issues += refused
        if operationIDs == nil, let note = offMaterialNote(project) { job.issues.append(note) }
        if operationIDs == nil { job.issues += derivedNotes(project, depthsPutBack: depthsPutBack) }
        return job
    }

    /// What a job on shapes derived from a 3D model should say once (#180): derived shapes found moved when the file
    /// was read (put back where the model has them), and a model reaching below the material's bottom, which would make
    /// the part thinner than the model.
    static func derivedNotes(_ project: Project, depthsPutBack: [DepthPutBack] = []) -> [JobIssue] {
        var out: [JobIssue] = []
        for name in project.derivedPutBack {
            out.append(JobIssue(.info, "“\(name)” follows its 3D model and was put back where the model has it: a shape made from a"
                                + " model can't be moved on its own. Move the model instead."))
        }
        let u = project.displayUnits
        func len(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
        for d in depthsPutBack {
            let what = d.holes ? "The bottom of the 3D model's holes" : "The 3D model's floor"
            let message = !d.modelMoved
                ? "Its depth follows the 3D model's, so it was put back from \(len(d.was)) to \(len(d.now)): turn off following the model"
                    + " to set another depth."
                : d.handSet
                ? "\(what) moved to \(len(d.now)), so its depth follows it there, replacing the \(len(d.was)) set by hand: turn off"
                    + " following the model to set another depth."
                : "\(what) moved, so its depth follows it from \(len(d.was)) to \(len(d.now))."
            out.append(JobIssue(.info, message, operation: d.name))
        }
        var seen = Set<UUID>()
        for op in project.operations {
            for s in project.shapes(for: op) {
                guard let model = project.sourceModel(of: s), seen.insert(model.id).inserted, let spec = model.modelSpec else { continue }
                let bottom = spec.topOffset + spec.depth, t = project.stock.thickness
                guard bottom > t + 0.001 else { continue }
                out.append(JobIssue(.warning, "The 3D model “\(model.name)” goes \(len(bottom)) down, below the material's \(len(t)):"
                                    + " the part made from it comes out only \(len(max(0, t - spec.topOffset))) thick, not \(len(spec.depth))."
                                    + " Use thicker material, or check the model's size."))
            }
        }
        return out
    }

    /// The clamps and keep-out areas of `project`, as the links and checks see them.
    static func keepOuts(_ project: Project) -> [KeepOut] {
        project.shapes.compactMap { s -> [KeepOut]? in
            guard let h = s.keepOutHeight else { return nil }
            return s.polylines(tolerance: 0.1).filter(\.isClosed).map { KeepOut(outline: $0, height: h) }
        }.flatMap { $0 }
    }

    /// A two-sided job (#175): side A generated as a job of its own with the registration holes bored first, then side B
    /// against fresh stock (side A's floors are underneath it now), with a keep-out over each dowel and a stop before its
    /// first tool change to turn the board over. Checks both sides have are listed once; the others say which side. Then
    /// the checks that look across the sides (`FlipChecks`).
    static func generateSides(_ project: Project, operationIDs: Set<UUID>?) -> JobResult {
        guard let flip = project.flip else { return generateSheet(project, operationIDs: operationIDs) }
        let stock = project.stock
        let pA = project.sideProject(.a)
        var jobA = generateSheet(pA, operationIDs: operationIDs)
        var issues: [JobIssue] = []
        var holes: [Vec2] = []
        var bore: Toolpath?
        if flip.dowels.enabled {
            let placement = FlipRegistration.place(project, sideA: pA, sideB: project.sideProject(.b), toolpathsA: jobA.toolpaths)
            issues += placement.issues
            holes = placement.holes
            if operationIDs == nil || operationIDs?.contains(FlipRegistration.operation) == true {
                bore = FlipRegistration.bore(holes, flip: flip, project: pA, job: project, issues: &issues)
            }
        }
        if let bore {
            jobA.toolpaths.insert(bore, at: 0)
            jobA.estimate = CycleTimeEstimator.estimate(jobA.toolpaths, project: pA)
        }
        let pB = project.sideProject(.b, dowels: holes, dowelRadius: flip.dowels.radius)
        var jobB = generateSheet(pB, operationIDs: operationIDs)
        if let i = jobB.toolpaths.firstIndex(where: { !$0.isEmpty }) {
            jobB.toolpaths[i].spindleOffStop = FlipRegistration.turnMessage(flip, stock: stock)
            jobB.toolpaths[i].stopBeforeToolChange = true
        }
        if operationIDs == nil {
            // The run order is checked side by side: each side's toolpaths run in their own file.
            jobA.issues += schedulingIssues(pA).issues
            jobB.issues += schedulingIssues(pB).issues
        }
        let sides = [SideJob(side: .a, project: pA, job: jobA), SideJob(side: .b, project: pB, job: jobB)]
        var both: [String: Int] = [:]
        for s in sides { for id in Set(s.job.issues.map(\.id)) { both[id, default: 0] += 1 } }
        var listed = Set<String>()
        var combined: [JobIssue] = []
        for s in sides {
            for issue in s.job.issues {
                if both[issue.id] == 2 {
                    if listed.insert(issue.id).inserted { combined.append(issue) }
                } else {
                    var i = issue
                    i.message = "Side \(s.side.label): " + issue.message
                    combined.append(i)
                }
            }
        }
        combined += issues
        combined += FlipChecks.issues(project, sides: sides, holes: holes, bore: bore)
        if !jobA.toolpaths.contains(where: { !$0.isEmpty && $0.sourceOperationID != FlipRegistration.operation }) && operationIDs == nil {
            combined.append(JobIssue(.warning, "Side A has nothing to cut but the registration holes. Put side A's toolpaths on side A."))
        }
        if !sides[1].cutsAnything && operationIDs == nil {
            combined.append(JobIssue(.warning, "Side B has nothing to cut, so Export skips it. Put toolpaths on side B, or turn two sides off."))
        }
        let cutting = sides.filter(\.cutsAnything)
        let files = cutting.reduce(0) { $0 + (JobExport.files($1.project, job: $1.job)?.files.count ?? 1) }
        if cutting.isEmpty {
            // #305: say so, rather than "Export saves 0 files".
            combined.append(JobIssue(.info, "Two sides, but neither has anything to cut, so Export saves no G-code."))
        } else {
        combined.append(JobIssue(.info, "Two sides: side A, then the board turned over \(flip.axis.turn), then side B. Export saves "
            + "\(files) file\(files == 1 ? "" : "s")\(files > cutting.count ? ", one per tool on each side," : cutting.count > 1 ? ", one per side," : "") "
            + "and a setup sheet with a cover page and a page for each side."))
        }
        var job = JobResult(toolpaths: jobA.toolpaths + jobB.toolpaths, issues: combined, estimate: combinedEstimate(sides.map(\.job)))
        job.sides = sides
        job.registrationHoles = holes
        for s in sides {
            for t in s.job.stickouts {
                if let i = job.stickouts.firstIndex(where: { $0.toolID == t.toolID && $0.number == t.number }) {
                    job.stickouts[i].needed = max(job.stickouts[i].needed, t.needed)
                } else {
                    job.stickouts.append(t)
                }
            }
        }
        return job
    }

    /// The jobs' estimates added together, one after another; nil unless every job has one.
    static func combinedEstimate(_ jobs: [JobResult]) -> CycleTimeEstimate? {
        let estimates = jobs.compactMap(\.estimate)
        guard estimates.count == jobs.count, !estimates.isEmpty else { return nil }
        return CycleTimeEstimate(total: estimates.reduce(0) { $0 + $1.total },
                                 feedSeconds: estimates.reduce(0) { $0 + $1.feedSeconds },
                                 rapidSeconds: estimates.reduce(0) { $0 + $1.rapidSeconds },
                                 overheadSeconds: estimates.reduce(0) { $0 + $1.overheadSeconds },
                                 toolpathSeconds: estimates.flatMap(\.toolpathSeconds),
                                 motionSeconds: estimates.flatMap(\.motionSeconds),
                                 constantVelocity: estimates.reduce(0) { $0 + $1.constantVelocity },
                                 leadInSeconds: estimates.flatMap(\.leadInSeconds),
                                 endSeconds: estimates.reduce(0) { $0 + $1.endSeconds })
    }

    /// On a flat job, a note when shapes a toolpath cuts lie wholly off the material (or off their sheet): their
    /// toolpaths run past its edges, which is what a design laid out loosely for nesting (the frames and coasters demo)
    /// opens with, so it points to Nest Parts. nil when there are none.
    static func offMaterialNote(_ project: Project) -> JobIssue? {
        guard project.stock.rotary == nil else { return nil }
        let cut = Set(project.operations.filter { $0.enabled && $0.kind.needsShapes }.flatMap(\.shapeIDs))
        let off = project.shapes.filter { shape in
            guard cut.contains(shape.id), !shape.isKeepOut else { return false }
            let size = project.sheetSize(project.sheetIndex(of: shape))
            let bounds = shape.polylines(tolerance: 0.1).bounds
            return !bounds.isEmpty && !bounds.intersects(Rect2(x: 0, y: 0, width: size.x, height: size.y))
        }
        guard let first = off.first else { return nil }
        let which = off.count == 1 ? "“\(first.name)” lies" : "“\(first.name)” and \(off.count - 1) other shape\(off.count == 2 ? "" : "s") lie"
        return JobIssue(.info, "\(which) off the material, so the toolpaths cutting \(off.count == 1 ? "it" : "them") run past its edges: "
            + "that's what the warnings about the material's edges and the work area are about. Toolpaths ▸ Nest Parts… lays the "
            + "parts out on the material, and on more sheets if they don't all fit.")
    }

    /// A job nested onto several sheets: each sheet generated as a job of its own. Checks that every sheet has are
    /// listed once; the others say which sheet. The run order is checked once, for the whole job.
    static func generateSheets(_ project: Project, operationIDs: Set<UUID>?) -> JobResult {
        let n = project.sheetCount
        var sheets: [SheetJob] = []
        var toolpaths: [Toolpath] = []
        for k in 0..<n {
            let p = project.sheetProject(k)
            let job = generateSheet(p, operationIDs: operationIDs)
            sheets.append(SheetJob(index: k, project: p, job: job))
            for tp in job.toolpaths { toolpaths.append(sheetToolpath(tp, sheet: k)) }
        }
        var onSheets: [String: Int] = [:]
        for s in sheets { for id in Set(s.job.issues.map(\.id)) { onSheets[id, default: 0] += 1 } }
        var issues: [JobIssue] = []
        var listed = Set<String>()
        for s in sheets {
            for issue in s.job.issues {
                if onSheets[issue.id] == n {
                    if listed.insert(issue.id).inserted { issues.append(issue) }
                } else {
                    var i = issue
                    i.message = "Sheet \(s.index + 1): " + issue.message
                    issues.append(i)
                }
            }
        }
        // A sheet with nothing to cut (its parts nested elsewhere, or taken off it) gets no file.
        for s in sheets where !s.cutsAnything {
            issues.append(JobIssue(.warning, "Sheet \(s.index + 1) has nothing to cut, so Export skips it. Nest the parts again to "
                + "close the gap, or put parts on it."))
        }
        let cutting = sheets.filter(\.cutsAnything)
        let files = cutting.reduce(0) { $0 + (JobExport.files($1.project, job: $1.job)?.files.count ?? 1) }
        let perTool = files > cutting.count ? ", one per tool on each sheet," : ", one per sheet,"
        if cutting.isEmpty {
            issues.append(JobIssue(.info, "Nested onto \(n) sheets, but none has anything to cut, so Export saves no G-code."))
        } else {
            issues.append(JobIssue(.info, "Nested onto \(n) sheets, cut one after another. Export saves \(files) "
                + "file\(files == 1 ? "" : "s")\(files > 1 ? perTool : "") and a setup sheet with a page for each sheet."))
        }
        var estimate: CycleTimeEstimate?
        let estimates = sheets.compactMap(\.job.estimate)
        if estimates.count == n {
            estimate = CycleTimeEstimate(total: estimates.reduce(0) { $0 + $1.total },
                                         feedSeconds: estimates.reduce(0) { $0 + $1.feedSeconds },
                                         rapidSeconds: estimates.reduce(0) { $0 + $1.rapidSeconds },
                                         overheadSeconds: estimates.reduce(0) { $0 + $1.overheadSeconds },
                                         toolpathSeconds: estimates.flatMap(\.toolpathSeconds),
                                         motionSeconds: estimates.flatMap(\.motionSeconds),
                                         constantVelocity: estimates.reduce(0) { $0 + $1.constantVelocity },
                                         leadInSeconds: estimates.flatMap(\.leadInSeconds),
                                         endSeconds: estimates.reduce(0) { $0 + $1.endSeconds })
        }
        var job = JobResult(toolpaths: toolpaths, issues: issues, estimate: estimate, sheets: sheets)
        for s in sheets {
            for t in s.job.stickouts {
                if let i = job.stickouts.firstIndex(where: { $0.toolID == t.toolID && $0.number == t.number }) {
                    job.stickouts[i].needed = max(job.stickouts[i].needed, t.needed)
                } else {
                    job.stickouts.append(t)
                }
            }
        }
        if operationIDs == nil {
            let (more, reorder) = schedulingIssues(project)
            job.issues += more
            job.reorder = reorder
        }
        return job
    }

    /// A sheet's toolpath as the whole job lists it: marked with its sheet, and on every sheet after the first with an
    /// ID of its own (made from its ID and the sheet), so the job's toolpaths are all different.
    public static func sheetToolpath(_ tp: Toolpath, sheet k: Int) -> Toolpath {
        var t = tp
        t.sheet = k
        guard k > 0 else { return t }
        t.operationID = tp.sourceOperationID
        t.id = RotaryIndex.toolpathID(operation: tp.id, role: 1000, position: k)
        return t
    }

    /// One sheet's toolpaths and checks (the whole job, on a job of one sheet), without the run-order check.
    static func generateSheet(_ project: Project, operationIDs: Set<UUID>?) -> JobResult {
        var ctx = GenerationContext(stock: project.stock, machine: project.machine,
                                    flattenTolerance: 0.01,
                                    arcTolerance: min(0.005, project.machine.arcFitTolerance / 2),
                                    units: project.displayUnits)
        ctx.project = project
        var toolpaths: [Toolpath] = []
        var issues: [JobIssue] = []
        // 3D roughings' dropped spots not yet reached by a later toolpath, by face: index in `toolpaths` and the check
        // (#371).
        var openDropped: [(face: Double, index: Int, check: DroppedCheck)] = []
        // Which flat 3D toolpaths leave strips under a cut-out's tabs, and which hold their whole floor (#155, #173).
        let holding = HoldingTabs.Job(project)
        // Coarse model of the material as each toolpath removes it (drives links and rest-aware depths). A rotary job
        // keeps one per face: each starts as the full block above the axis and other faces only ever remove material,
        // so a face's model never shows less than is really there, and links never stay down through uncut wood.
        let stock = project.stock
        var models: [Double: MaterialSimulator] = [:]
        func newModel() -> MaterialSimulator {
            MaterialSimulator(stock: stock, cellSize: ModelRaster.cellSize(
                for: stock.bounds, preferred: max(0.5, min(1.0, max(stock.width, stock.height) / 600)), maxCells: 1_000_000))
        }
        let keepOuts = project.shapes.compactMap { s -> [KeepOut]? in
            guard let h = s.keepOutHeight else { return nil }
            return s.polylines(tolerance: 0.1).filter(\.isClosed).map { KeepOut(outline: $0, height: h) }
        }.flatMap { $0 }
        let clearanceZ = max(stock.clearanceHeight, stock.plungeHeight)
        // A tiled job: generated as one, then split into tiles (see `TileSplitter`). Near the tile lines its tiles cut in
        // a different order from the job as a whole, so generators are told the material there is still uncut.
        let layout = TileLayout(project)
        var sources: [TileSplitter.Source] = []
        // Profiles with leads: how each comes back onto its wall where a tile line breaks it.
        var breakLeads: [UUID: BreakLeads] = [:]
        let seamReach = layout.map { $0.overlap + 2 * TileLayout.largestToolRadius(project) + 1 }
        // Every toolpath's parts, built once for the whole pass (from all of them, so the order doesn't matter), when
        // any toolpath has leads or corner reliefs to keep clear of them.
        let parts = ProtectedRegions.needed(project)
            ? ProtectedRegions(project, flattenTolerance: ctx.flattenTolerance, arcTolerance: ctx.arcTolerance) : nil
        // The 3D models each toolpath's derived shapes follow.
        let derivedModels: [UUID: Set<UUID>] = Dictionary(project.operations.map { op in
            (op.id, Set(project.shapes(for: op).compactMap { project.sourceModel(of: $0)?.id }))
        }, uniquingKeysWith: { $0.union($1) })
        // Wrapped rotary jobs cut each operation once on the unrolled sheet; the posts wrap it around the blank.
        let wrap = stock.rotary.flatMap { $0.isWrapped ? $0.wrapDiameterOrBlank : nil }
        func faceKey(_ angle: Double?) -> Double { angle.map(RotaryIndex.normalized) ?? 0 }
        /// One operation's toolpaths at each of its angles, each with the phase it's cut in: clearing before the
        /// operation's own tool, a V-carve's detail V-bit after it.
        struct Generated {
            var op: CAMOperation
            var wrap: Double?
            var angles: [Double?]
            var perAngle: [[(tp: Toolpath, phase: CutPhase)]]
            /// A toolpath cut one way: the same cut both ways, as it has always been, to time it against
            /// (`Toolpath.directionTime`), by angle and index as `perAngle`.
            var bothWays: [[Toolpath?]] = []
        }
        // The stock as the last 3D rotary roughing left it, for the toolpaths after it (see `GenerationContext.rotaryMaterial`).
        var roughed: RadialGrid?
        // A wrapped job with flutes that follow a model: the blank as the wrapped toolpaths before them leave it, 3D rotary
        // roughing, finishing and rounding included, for how far the flutes reach down through it (`FluteReach`, #203).
        // Coarse (`FluteReach.radialCell`): a 3D rotary finish carved on the simulation's fine grid takes longer than
        // generating it.
        var radial = wrap != nil && project.operations.contains { $0.enabled && FluteReach.follows($0) }
            ? RadialSimulator(stock: stock, cellSize: FluteReach.radialCell, maxCells: FluteReach.radialCells) : nil
        func generateAll(_ given: CAMOperation, stockRadius: (@Sendable (Double) -> Double)?) -> Generated? {
            // A cut-out with strips under its evenly spaced tabs is cut with them at their fixed places.
            let op = holding.anchoring(given)
            // A model's cut-out leaves out the through holes a drill already cuts (#346).
            let leftOut = project.drilledHolesLeftOut(project.shapes(for: op).filter { !$0.isKeepOut }, for: op)
            let shapes = leftOut.shapes
            if shapes.isEmpty && op.kind.needsShapes {
                issues.append(JobIssue(.warning, op.vectorSelection?.emptyMessage(project.displayUnits) ?? "No shapes selected.", operation: op.name))
                return nil
            }
            // Rounding and 3D rotary finishing work all the way round the blank, wrapped round it at the sheet's radius,
            // whatever the layout.
            let wrap = op.kind.turnsWholeBlank ? stock.rotary.map { 2 * $0.topRadius } : wrap
            // Flat jobs cut once; rotary jobs once per index angle, each on its own face model (wrapped jobs once, on the
            // unrolled sheet). Every angle is generated first, then cut toolpath by toolpath: a V-carve's flat clearing
            // at every angle, then its V-bit at every angle, so the job changes tools once rather than at every face.
            let angles: [Double?] = stock.rotary == nil || wrap != nil ? [nil] : op.rotaryAngles
            let ownOutline = parts == nil ? [] : ProtectedRegions.ownPart(op, project: project, shapes: shapes,
                                                                                             flattenTolerance: ctx.flattenTolerance)
            var perAngle: [[(tp: Toolpath, phase: CutPhase)]] = []
            var bothWays: [[Toolpath?]] = []
            for (position, angle) in angles.enumerated() {
                let face = faceKey(angle)
                if models[face] == nil { models[face] = newModel() }
                var opContext = ctx
                let snapshot = models[face]!.grid
                if let layout, let reach = seamReach {
                    opContext.materialTop = { p, r in
                        layout.distanceToSeam(p) <= reach + r ? 0 : Double(LinkOptimizer.maxHeight(snapshot, around: p, radius: r))
                    }
                } else {
                    opContext.materialTop = { p, r in Double(LinkOptimizer.maxHeight(snapshot, around: p, radius: r)) }
                }
                opContext.keepOuts = keepOuts
                opContext.rotaryStockRadius = stockRadius
                if let grid = roughed {
                    // A surface per ray: allow for what can stand between rays (a square bar's corner).
                    let between = grid.angleStep * Double(grid.initial.max() ?? 0) + 0.01
                    opContext.rotaryMaterial = { x, a, r in grid.highest(x: x, angle: a, reach: r) + between }
                }
                // The parts along shapes derived from the same 3D model aren't other parts: toolpaths on them all keep clear of
                // that model, and each is checked against it (#180). Parts along ordinary shapes stay, even in the same toolpath.
                // A drawn part on the face of the part an edge profile, chamfer or outside profile shapes is a line drawn
                // on that part (#411), not another part.
                opContext.protectedRegions = parts?.excluding(op.id, angle: angle, shapes: Set(project.shapes(for: op).map(\.id)),
                                                              outline: ownOutline)
                    .excluding(models: derivedModels[op.id] ?? [])
                // A 3D toolpath that would cut a part free before the tabs of its cut-out hold it leaves strips under
                // them (#173), or where it can't, stops above them (#155).
                let decision = holding.decisions[op.id] ?? .none
                var hold: (hold: PartHold.Hold, why: String?)?
                switch decision {
                case let .strips(s): opContext.holdingStrips = s.strips
                case let .hold(h, why):
                    hold = (h, why)
                    if h.possible { opContext.floorHold = h.z }
                case .none, .belowFloor: break
                }
                if layout != nil, case let .profile(p) = op.kind {
                    breakLeads[op.id] = ProfileGenerator.breakLeads(op: op, params: p, shapes: shapes, context: opContext)
                }
                var generated: [Toolpath]
                var twins: [Toolpath?] = []
                if let refused = refusal(op, context: opContext) {
                    generated = [refused]
                } else if case let .rotaryRough(p) = op.kind {
                    let result = Rotary3DRoughing.generate(op: op, params: p, shapes: shapes, context: opContext)
                    generated = [result.toolpath]
                    if case let .rotaryRough(q)? = op.kind.cutBothWays {
                        twins = [Rotary3DRoughing.generate(op: op, params: q, shapes: shapes, context: opContext).toolpath]
                    }
                    if let left = result.left { roughed = left }
                } else if case let .turning(p) = op.kind {
                    // A turning's roughing hands its stock to its finish itself, and on to the toolpaths after it.
                    let result = TurningGenerator.generate(op: op, params: p, shapes: shapes, context: opContext)
                    generated = result.toolpaths
                    if let left = result.left { roughed = left }
                } else {
                    generated = generate(op, shapes: shapes, context: opContext)
                    if let kind = op.kind.cutBothWays {
                        var twin = op
                        twin.kind = kind
                        let made = generate(twin, shapes: shapes, context: opContext)
                        twins = generated.map { tp in made.first { $0.id == tp.id } }
                    }
                }
                generated = generated.map { withDirectionNote($0, operation: op) }
                // Rest machining (a rest pocket, 3D rest finishing) cuts only what the toolpaths it rests on left (#374).
                let restsOn = RestMachining.dependencies(of: op, in: project).compactMap { id in
                    project.operations.first { $0.id == id && $0.enabled }?.name
                }
                if !restsOn.isEmpty {
                    let names = restsOn.map { "“\($0)”" }.joined(separator: " and ")
                    let note = "Cuts only what \(names) left, so \(names) \(restsOn.count == 1 ? "has" : "have") to run first."
                    generated = generated.map { tp in
                        guard tp.id == op.id else { return tp }
                        var t = tp
                        t.addNote(note, dependsOn: restsOn)
                        return t
                    }
                }
                // The holes a drill cuts through are left out of the cut-out round a model's outline (#346): it relies on
                // that drill (#374).
                if leftOut.count > 0, !leftOut.drills.isEmpty {
                    let names = leftOut.drills.map { "“\($0)”" }.joined(separator: " and ")
                    // "Drill" toolpaths drill, peck or bore (#383): the note names the toolpath, not the method.
                    let note = "Leaves out the \(leftOut.count == 1 ? "through hole" : "\(leftOut.count) through holes") "
                        + "\(names) \(leftOut.drills.count == 1 ? "cuts" : "cut"), so \(leftOut.drills.count == 1 ? "that toolpath" : "those toolpaths") "
                        + "must run too."
                    generated = generated.map { tp in
                        guard tp.id == op.id else { return tp }
                        var t = tp
                        t.addNote(note, dependsOn: leftOut.drills)
                        return t
                    }
                }
                if let hold { generated = generated.map { withHoldCheck($0, hold: hold.hold, why: hold.why, project: project) } }
                switch decision {
                case let .strips(s):
                    generated = generated.map { tp in
                        var t = tp
                        t.addNote(HoldingTabs.stripsNote(s, units: project.displayUnits, thickness: stock.thickness), dependsOn: s.cutOut)
                        t.warnings += s.warnings
                        return t
                    }
                case let .belowFloor(name): generated = generated.map { tp in var t = tp; t.notes = (t.notes ?? []) + [HoldingTabs.belowNote(name)]; return t }
                default: break
                }
                // A cut-out with strips under its tabs: cut with them at fixed places, which aren't placed by hand, and
                // checked against the strips.
                if let strips = holding.stripsByCutOut[op.id] {
                    generated = generated.map { tp in
                        var t = tp
                        if given.kind != op.kind {
                            t.tabMarks = t.tabMarks?.map { var m = $0; m.placed = false; return m }
                            t.warnings = t.warnings.map { $0.replacingOccurrences(of: "tabs placed by hand are", with: "tabs are")
                                .replacingOccurrences(of: "tab placed by hand is", with: "tab is") }
                        }
                        return tp.id == op.id ? withStripCheck(t, strips: strips, tool: op.tool) : t
                    }
                }
                // Spindle ▸ Automatic: one speed per toolpath, set before anything reads it (feeds that follow the
                // load hold their chip floor at it; tiles and sheets copy it).
                if op.usesAutomaticSpindle {
                    generated = generated.map { applyAutomaticSpindle($0, operation: op, project: project) }
                    twins = twins.map { $0.map { applyAutomaticSpindle($0, operation: op, project: project) } }
                }
                // Only a toolpath the direction changed is timed against its twin.
                twins = generated.indices.map { i in
                    i < twins.count && twins[i].map { $0.motions != generated[i].motions } == true ? twins[i] : nil
                }
                let phases = generated.map { CutPhase.of($0, operation: op.id) }
                if let angle {
                    // v1 refuses a detail V-bit on rotary stock (#281), so it has no role here.
                    precondition(!phases.contains(.detail), "A detail V-bit's toolpath on rotary stock")
                    for (index, tp) in generated.enumerated() {
                        // Role 0 is the toolpath that carries the operation's own ID; the others (a V-carve's flat
                        // clearing) count from 1, so a toolpath keeps its IDs whether or not the others exist.
                        let role = tp.id == op.id ? 0 : max(1, index)
                        generated[index].indexAngle = angle
                        generated[index].operationID = op.id
                        generated[index].name += " @ \(RotaryIndex.label(angle))"
                        if position > 0 { generated[index].id = RotaryIndex.toolpathID(operation: op.id, role: role, position: position) }
                    }
                }
                perAngle.append(Array(zip(generated, phases)).map { (tp: $0.0, phase: $0.1) })
                bothWays.append(twins)
            }
            return Generated(op: op, wrap: wrap, angles: angles, perAngle: perAngle, bothWays: bothWays)
        }
        func emit(_ g: Generated, phase: CutPhase) {
            let op = g.op, wrap = g.wrap
            for index in 0..<(g.perAngle.map(\.count).max() ?? 0) {
                for (position, angle) in g.angles.enumerated() where index < g.perAngle[position].count {
                    guard g.perAngle[position][index].phase == phase else { continue }
                    var tp = g.perAngle[position][index].tp
                    let dropped = tp.droppedCheck
                    tp.droppedCheck = nil
                    var twin = position < g.bothWays.count && index < g.bothWays[position].count ? g.bothWays[position][index] : nil
                    if layout != nil {
                        sources.append(TileSplitter.Source(toolpath: tp, operation: op, leads: tp.id == op.id ? breakLeads[op.id] : nil))
                    }
                    let face = faceKey(angle)
                    var model = models.removeValue(forKey: face) ?? newModel()
                    defer { models[face] = model }
                    // Flutes that follow a model on a flat job: the material over it before they cut (#203).
                    let uncutForReach = wrap == nil && FluteReach.follows(op) ? model.grid : nil
                    // A 3D finish: the material before it cuts, to see what it really meets (#365).
                    let finishExpected = wrap == nil ? FinishStock.expected(before: op, in: project) : nil
                    let uncutForFinish = finishExpected != nil ? model.grid : nil
                    // Feeds that follow the load measure the material as it is before this toolpath cuts.
                    let uncut = layout == nil && wrap == nil && op.adjustsFeedsForLoad && FeedScheduler.suits(tp.tool) ? model.grid : nil
                    // Wrapped toolpaths link through safe Z: the blank turns as the tool moves across the sheet, and
                    // only safe Z is sure to clear it (and a square bar's corners) all the way round.
                    if op.kind.is3D && op.kind.turnsWholeBlank {
                        // All the way round the blank, nowhere near a face's model: it would only cost time.
                    } else if stock.retract == .minimum && wrap == nil {
                        let settings = LinkOptimizer.Settings(safeDistance: stock.safeDistance, clearanceZ: clearanceZ,
                                                              stayDownLimit: max(3 * tp.tool.diameter, 10), floorZ: -stock.thickness,
                                                              keepOuts: keepOuts)
                        if let t = twin {
                            // Linked over the same material, which the twin doesn't cut into the job's model.
                            var scratch = model
                            twin = LinkOptimizer.optimize(t, model: &scratch, settings: settings)
                        }
                        tp = LinkOptimizer.optimize(tp, model: &model, settings: settings)
                    } else {
                        tp.forEachMotion { s, m in model.apply(m, from: s, tool: tp.tool) }
                    }
                    // No motion of a 3D toolpath, its links included, may cut into the strips it leaves under a cut-out's
                    // tabs (#173).
                    if case let .strips(s)? = holding.decisions[op.id], HoldingTabs.intrusions(tp, strips: s.strips) > 0 {
                        tp.errors = (tp.errors ?? []) + [HoldingTabs.intrusionError(s)]
                    }
                    // A toolpath on vectors derived from a 3D model never cuts into the model (#180).
                    func checkAgainstModel(_ tp: inout Toolpath) {
                        guard project.shapes(for: op).contains(where: { $0.derived != nil }) else { return }
                        let found = DerivedModelCheck.issues(tp, operation: op, project: project, wrapped: wrap != nil)
                        if !found.errors.isEmpty { tp.errors = (tp.errors ?? []) + found.errors }
                        tp.warnings += found.warnings
                        if !found.notes.isEmpty { tp.notes = (tp.notes ?? []) + found.notes }
                    }
                    if layout != nil {
                        checkAgainstModel(&tp)
                        // Checked and kept tile by tile instead.
                        issues.append(contentsOf: (tp.errors ?? []).map { JobIssue(.error, $0, operation: tp.name) })
                        issues.append(contentsOf: tp.warnings.map { JobIssue(.warning, $0, operation: tp.name) })
                        issues.append(contentsOf: (tp.notes ?? []).map { JobIssue(.info, $0, operation: tp.name, dependsOn: tp.dependencies?[$0]?.joined(separator: ", "), reliesOn: tp.dependencies?[$0]) })
                        if tp.cuttingExtents == nil, !tp.motions.isEmpty || tp.warnings.isEmpty {
                            issues.append(JobIssue(.warning, "Toolpath is empty.", operation: tp.name))
                        }
                        continue
                    }
                    issues.append(contentsOf: keepOutIssues(tp, keepOuts: keepOuts, clearanceZ: clearanceZ))
                    if let wrap {
                        // 3D rotary roughing and finishing have already lowered their feeds for the rotary axis, and said so.
                        let own = op.kind.is3D && op.kind.turnsWholeBlank
                        // Flutes that follow a model are joined only where they stay on or above their depth below it.
                        var followsModel = false
                        if op.surfaceModel != nil { followsModel = true }
                        tp = RotaryWrap.prepare(tp, diameter: wrap, clearanceZ: clearanceZ, context: ctx, warns: !own,
                                                mergeTolerance: followsModel ? 1e-6 : nil)
                        twin = twin.map { RotaryWrap.prepare($0, diameter: wrap, clearanceZ: clearanceZ, context: ctx, warns: false,
                                                             mergeTolerance: followsModel ? 1e-6 : nil) }
                    } else if project.machine.outputArcs, op.kind.fitsArcs {
                        // 3D finishing keeps only the arcs that stay on its drop-cutter surface.
                        tp = ArcFitter.fit(tp, for: op, project: project)
                    }
                    // After arc fitting: the arcs are what's posted.
                    checkAgainstModel(&tp)
                    if let e = finishExpected, let grid = uncutForFinish, let found = FinishStock.excess(before: grid, after: model.grid, expected: e) {
                        tp.warnings.append(FinishStock.warning(found, expected: e, project: project))
                    }
                    if let twin {
                        // The planner's times, as the links will be, before arc fitting (which the twin doesn't get).
                        let mine = CycleTimeEstimator.estimate([tp], project: project).toolpathSeconds.first ?? 0
                        let both = CycleTimeEstimator.estimate([twin], project: project).toolpathSeconds.first ?? 0
                        tp.directionTime = DirectionTime(seconds: mine, bothWaysSeconds: both)
                    }
                    // After arc fitting, so an arc keeps one feed.
                    let (scheduled, notes) = FeedScheduler.apply(tp, operation: op, uncut: uncut, wrapped: wrap != nil, project: project)
                    tp = scheduled
                    issues.append(contentsOf: notes)
                    issues.append(contentsOf: (tp.errors ?? []).map { JobIssue(.error, $0, operation: tp.name) })
                    issues.append(contentsOf: tp.warnings.map { JobIssue(.warning, $0, operation: tp.name) })
                    issues.append(contentsOf: (tp.notes ?? []).map { JobIssue(.info, $0, operation: tp.name, dependsOn: tp.dependencies?[$0]?.joined(separator: ", "), reliesOn: tp.dependencies?[$0]) })
                    var stockOverModel: Double?
                    if let surface = FluteReach.surface(op, project: project) {
                        stockOverModel = uncutForReach.flatMap { FluteReach.stockOver(tp, surface: surface, grid: $0) }
                            ?? radial.flatMap { FluteReach.stockOver(tp, surface: surface, radial: $0.grid) }
                    }
                    issues.append(contentsOf: validate(tp, operation: op, project: project, stockOverModel: stockOverModel))
                    if wrap != nil, radial != nil { tp.forEachMotion { s, m in radial!.apply(m, from: s, tool: tp.tool) } }
                    // A 3D roughing's dropped spots that a later 3D roughing clears before any other 3D toolpath meets
                    // them (a smaller rest roughing) are a note naming it, not a warning (#371). A finish meets the rest
                    // as they are, so they stay warnings; its own stock check still applies.
                    if case .rough3D = op.kind {
                        for k in openDropped.indices.reversed() where openDropped[k].face == face && openDropped[k].check.reached(model.grid) {
                            let o = openDropped.remove(at: k)
                            let name = toolpaths[o.index].name, note = o.check.note(reachedBy: tp.name)
                            toolpaths[o.index].warnings.removeAll { $0 == o.check.warning }
                            toolpaths[o.index].addNote(note, dependsOn: tp.name)
                            if let j = issues.firstIndex(where: { $0.severity == .warning && $0.operation == name && $0.message == o.check.warning }) {
                                issues[j] = JobIssue(.info, note, operation: name, dependsOn: tp.name)
                            }
                        }
                    } else if op.kind.is3D {
                        // A 3D finish (a moulding's included) meets them as they are.
                        openDropped.removeAll { $0.face == face }
                    }
                    if let dropped, wrap == nil, stock.rotary == nil { openDropped.append((face, toolpaths.count, dropped)) }
                    toolpaths.append(tp)
                }
            }
        }
        // Operations next to each other that share a clearance tool and a detail V-bit cut all their clearing, then each
        // its own tool, then all their detail passes (see `OperationScheduler.blocks`); every other operation cuts on its
        // own, clearing first and detail last. A detail pass is never cut before its main bit's.
        let ops = project.operations.filter { $0.enabled && (operationIDs?.contains($0.id) ?? true) }
        let stockRadii = rotaryStockRadii(project)
        for block in OperationScheduler.blocks(ops.map { OperationScheduler.BlockKey($0) }) {
            var generated: [Generated] = []
            for k in block {
                guard let g = generateAll(ops[k], stockRadius: stockRadii[ops[k].id] ?? nil) else { continue }
                emit(g, phase: .clearing)
                generated.append(g)
            }
            for g in generated { emit(g, phase: .own) }
            for g in generated { emit(g, phase: .detail) }
        }
        issues.append(contentsOf: tilingIssues(project, layout: layout))
        var tiled: TiledJob?
        if let layout {
            let result = TileSplitter.run(sources, project: project, layout: layout, keepOuts: keepOuts, clearanceZ: clearanceZ,
                                          newModel: newModel)
            toolpaths = result.toolpaths
            issues.append(contentsOf: result.issues)
            tiled = result.job
        }
        issues.append(contentsOf: checkModelBoundaries(project))
        issues.append(contentsOf: inlayIssues(project, toolpaths: toolpaths))
        issues.append(contentsOf: chamferIssues(project))
        issues.append(contentsOf: edgeProfileIssues(project))
        issues.append(contentsOf: sharedToolNumberIssues(toolpaths, machine: project.machine))
        issues.append(contentsOf: detailOrderIssues(toolpaths, project: project))
        if let reason = PostProcessors.unavailableReason(for: project.machine) { issues.append(JobIssue(.error, reason)) }
        issues.append(contentsOf: RotaryIndex.issues(project, toolpaths: toolpaths))
        if let tiled {
            issues.append(contentsOf: tiledFileIssues(project, tiled: tiled))
        } else if let post = PostProcessors.post(for: project), !(post is AvidMach4Post) {
            let files = post.files(toolpaths).count
            if files > 1 {
                let hint = post is GenericGCodePost
                    ? " (If the program that sends your files pauses on M6, name it under Machine ▸ Sends files with.)" : ""
                issues.append(JobIssue(.info, "\(post.name) can't stop for a tool change here, so this job is saved as "
                    + "\(files) files, one per tool. Change the bit and re-zero Z\(stock.rotary == nil ? "" : " on the rotation axis") "
                    + "before running each.\(hint)"))
            }
        }
        // The bit's shank, the collet nut, the spindle and the rotary's parts against the model, the stock, clamps and the
        // gantry (#169). They only read the toolpaths.
        let collisions = CollisionCheck.run(project, toolpaths: toolpaths, tiled: tiled != nil)
        issues.append(contentsOf: collisions.issues)
        let estimate = CycleTimeEstimator.estimate(toolpaths, project: project)
        var job = JobResult(toolpaths: toolpaths, issues: issues, estimate: estimate, tiling: tiled)
        job.stickouts = collisions.stickouts
        return job
    }

    /// Points out (never applies) a run order that fixes dependencies or needs fewer tool changes.
    static func schedulingIssues(_ project: Project) -> (issues: [JobIssue], reorder: OperationScheduler.Result?) {
        var issues: [JobIssue] = []
        var reorder: OperationScheduler.Result?
        do {
            let r = OperationScheduler.optimize(project)
            let byID = Dictionary(project.operations.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for late in r.outOfOrder {
                guard let early = byID[late.operation], let later = byID[late.mustPrecede] else { continue }
                // A rest toolpath before what it rests on says so itself (`RestMachining.references`).
                if RestMachining.dependencies(of: later, in: project).contains(early.id) { continue }
                if early.kind.is3D && later.kind.is3D {
                    issues.append(JobIssue(.warning, "Runs before its roughing (“\(early.name)”). "
                        + "Use Toolpaths ▸ Optimize Run Order to fix the order.", operation: later.name))
                } else if case let .edgeProfile(ep) = early.kind, case let .profile(pp) = later.kind, PartHold.holdsPart(later, in: project) || (pp.tabs.enabled && pp.tabs.placed == nil) {
                    // Left on tabs it reaches down to: it would cut into them.
                    let u = project.displayUnits
                    func fmt(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
                    let top = OperationScheduler.tabTop(pp)
                    issues.append(JobIssue(.warning, "Runs after “\(later.name)” cuts its part out, and at \(fmt(ep.depth(for: early.tool))) "
                        + "deep its profile reaches the tabs holding the part (their tops are \(fmt(max(0, top))) below the material "
                        + "top), so it cuts into them and can free the part. Use Toolpaths ▸ Optimize Run Order to run it first, or "
                        + "make the profile shallower than the tabs' tops.", operation: early.name))
                } else if !early.kind.needsShapes {
                    issues.append(JobIssue(.warning, "Runs before the blank is rounded (“\(early.name)”), so it cuts the blank "
                        + "before it's round. Use Toolpaths ▸ Optimize Run Order to fix the order.", operation: later.name))
                } else {
                    issues.append(JobIssue(.warning, "Runs after “\(later.name)” has cut its part free, so the part can shift. "
                        + "Use Toolpaths ▸ Optimize Run Order to fix the order.", operation: early.name))
                }
            }
            issues += crossGroupIssues(r.crossGroup, project: project)
            if r.changed { reorder = r }
            if r.toolChangesAfter < r.toolChangesBefore {
                let saved = r.toolChangesBefore - r.toolChangesAfter
                let seconds = Double(saved) * project.machine.toolChangeTime
                let time = seconds < 60 ? "\(Int(seconds.rounded())) s" : "\(Int((seconds / 60).rounded())) min"
                let what = project.machine.toolChange == .atc ? "tool changes" : "collet swaps and touch-offs"
                issues.append(JobIssue(.info, "A different run order saves \(saved) tool change\(saved == 1 ? "" : "s") "
                    + "(about \(time) of \(what)). Use Toolpaths ▸ Optimize Run Order."))
            }
        }
        return (issues, reorder)
    }

    /// A dependency that runs the wrong way across toolpath groups: Optimize Run Order keeps groups in the user's order,
    /// so it's for the user to move the group.
    static func crossGroupIssues(_ crossGroup: [OperationScheduler.Result.Late], project: Project) -> [JobIssue] {
        let byID = Dictionary(project.operations.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func run(_ op: CAMOperation) -> String {
            op.groupID.flatMap { project.toolpathGroup(id: $0) }.map { "group “\($0.name)”" } ?? "the ungrouped toolpaths"
        }
        var seen = Set<String>()
        var out: [JobIssue] = []
        for late in crossGroup {
            guard let early = byID[late.operation], let later = byID[late.mustPrecede] else { continue }
            let why: String
            if RestMachining.dependencies(of: later, in: project).contains(early.id) {
                why = "“\(later.name)” rests on it, so it has to cut first"
            } else if early.kind.is3D && later.kind.is3D {
                why = "it's the roughing “\(later.name)” finishes"
            } else if !early.kind.needsShapes {
                why = "it rounds the blank “\(later.name)” cuts"
            } else {
                why = "it's inside the part “\(later.name)” cuts free"
            }
            let message = "Has to run before “\(later.name)” (\(why)), but \(run(early)) runs after \(run(later)). Optimize Run Order "
                + "keeps groups in your order: move \(run(early)) before \(run(later))."
            if seen.insert(early.id.uuidString + message).inserted { out.append(JobIssue(.warning, message, operation: early.name)) }
        }
        return out
    }

    /// Tiling that's on but can't apply: a rotary job, or material that fits in one tile.
    static func tilingIssues(_ project: Project, layout: TileLayout?) -> [JobIssue] {
        guard let t = project.tiling, t.enabled, layout == nil else { return [] }
        if project.stock.rotary != nil {
            return [JobIssue(.error, "Rotary jobs can't be tiled: the blank turns between the chuck and tailstock and can't move "
                + "through the machine. Turn off tiling in Job Setup.")]
        }
        return [JobIssue(.info, "The material fits in one tile, so tiling makes no difference: the job is saved as one file.")]
    }

    /// What a tiled export saves: a file per tile (and per tool where the controller can't stop for a change).
    static func tiledFileIssues(_ project: Project, tiled: TiledJob) -> [JobIssue] {
        let layout = tiled.layout, u = project.displayUnits
        func len(_ mm: Double) -> String { u.format(mm, decimals: u == .inch ? 3 : 1) }
        let pitch = layout.mode == .feedThroughX ? layout.pitch.x : layout.pitch.y
        let how: String
        switch layout.mode {
        case .feedThroughY: how = "moving the material \(len(pitch)) \(u.symbol) along Y between them"
        case .feedThroughX: how = "moving the material \(len(pitch)) \(u.symbol) along X between them"
        case .grid: how = "\(layout.columns) across and \(layout.rows) up, \(len(layout.pitch.x)) × \(len(layout.pitch.y)) \(u.symbol) each"
        }
        let empty = JobExport.emptyTiles(tiled)
        let cutting = layout.count - empty.count
        let files = JobExport.files(project, job: JobResult(toolpaths: [], issues: [], tiling: tiled))?.files.count ?? cutting
        guard cutting > 0 else {
            return [JobIssue(.info, "Cut in \(layout.count) tiles, \(how), but none has anything to cut, so Export saves no G-code.")]
        }
        let perTool = files > cutting ? ", one per tool in each tile," : ""
        // #335: a tile with nothing to cut gets no file; say which, in the same line.
        let skipped = empty.isEmpty ? ""
            : " (" + (empty.count == 1 ? "tile \(empty[0] + 1) has" : "tiles " + CollisionCheck.list(empty.map { "\($0 + 1)" }) + " have")
            + " nothing to cut, so no file)"
        return [JobIssue(.info, "Cut in \(layout.count) tiles, \(how). Export saves \(files) file\(files == 1 ? "" : "s")\(perTool)\(skipped) "
            + "and a setup sheet with a page for each tile.")]
    }

    /// For each operation on a rotary blank, how far the stock reaches from the axis along the blank once the enabled
    /// roundings before it in the run order have turned it down (nil before the first rounding). A rounding counts
    /// between its start and end stations only, so elsewhere the stock is taken to be the blank as it was.
    static func rotaryStockRadii(_ project: Project) -> [UUID: (@Sendable (Double) -> Double)?] {
        guard let blank = project.stock.rotary else { return [:] }
        var out: [UUID: (@Sendable (Double) -> Double)?] = [:]
        var rounded: [(from: Double, to: Double, radius: Double)] = []
        for op in project.operations where op.enabled {
            if rounded.isEmpty {
                out[op.id] = .some(nil)
            } else {
                let spans = rounded, outer = blank.outerRadius
                out[op.id] = { x in spans.reduce(outer) { x >= $1.from - 1e-9 && x <= $1.to + 1e-9 ? min($0, $1.radius) : $0 } }
            }
            if case let .rounding(p) = op.kind {
                rounded.append((p.startX ?? blank.firstCutterCentre(toolRadius: op.tool.radius), p.endX ?? blank.lastCutterCentre(toolRadius: op.tool.radius),
                                RoundingGenerator.finishedRadius(p, blank: blank)))
            }
        }
        return out
    }

    /// With "Selected vectors" boundaries, a 3D finish assumes the band its tool can touch was cleared by a 3D rough
    /// of the same model. Warn when the rough's margin is too small for that (the finish would cut uncut scrap).
    static func checkModelBoundaries(_ project: Project) -> [JobIssue] {
        var issues: [JobIssue] = []
        let ops = project.operations.filter(\.enabled)
        for finish in ops {
            guard case let .finish3D(fp) = finish.kind, fp.boundary == .vectors else { continue }
            let reach = (fp.boundaryMargin ?? Finish3DParams.autoMargin(tool: finish.tool)) + finish.tool.radius
            let models = Set(project.shapes(for: finish).filter { $0.modelSpec != nil }.map(\.id))
            for rough in ops {
                guard case let .rough3D(rp) = rough.kind, rp.boundary == .vectors,
                      !models.isDisjoint(with: rough.shapeIDs) else { continue }
                let cleared = rp.boundaryMargin ?? Rough3DParams.autoMargin(tool: rough.tool)
                if cleared + 1e-6 < reach {
                    let u = project.displayUnits
                    issues.append(JobIssue(.warning, "Finishing reaches \(u.format(reach)) \(u.symbol) past the boundary but '\(rough.name)' only clears \(u.format(cleared)) \(u.symbol); the ball will cut uncut material there. Increase the roughing margin.", operation: finish.name))
                }
            }
        }
        return issues
    }

    /// V-carve inlays: whether each plug will seat in its pocket with the glue gap it asks for (see `VCarveInlay`).
    /// A plug's pocket is the inlay pocket that shares one of its shapes, or the only one in the project. Toolpaths
    /// turned off are checked too: the two sides are usually exported one at a time.
    static func inlayIssues(_ project: Project, toolpaths: [Toolpath]) -> [JobIssue] {
        let u = project.displayUnits
        func fmt(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
        func bit(_ t: Tool) -> String {
            let name = t.name.isEmpty ? "T\(t.number)" : t.name
            guard t.shape.isTapered else { return "\(name) (\(t.shape.withArticle))" }
            return "\(name) (\(Int(t.includedAngle.rounded()))°\(t.tipDiameter > 1e-6 ? ", \(fmt(t.tipDiameter)) tip" : ""))"
        }
        var issues: [JobIssue] = []
        for plug in project.operations {
            guard case let .vcarve(params) = plug.kind, let inlay = params.inlay, inlay.role == .plug else { continue }
            func warn(_ message: String) { issues.append(JobIssue(.warning, message, operation: plug.name)) }
            let tool = plug.tool
            if inlay.glueGap <= 1e-9 {
                warn("No glue gap: the plug's face reaches the pocket's floor just as the walls meet, leaving no room for glue. "
                    + "About \(fmt(VCarveInlay.defaultGlueGap)) is typical.")
            } else if inlay.glueGap >= inlay.pocketDepth - 1e-9 {
                warn("The glue gap (\(fmt(inlay.glueGap))) isn't less than the pocket depth (\(fmt(inlay.pocketDepth))), so the plug "
                    + "has no walls to fit by.")
            } else if inlay.glueGap < 2 * VCarveGenerator.inlayPocketRidge - 1e-9 {
                warn("The glue gap (\(fmt(inlay.glueGap))) is smaller than the ridges a V-bit can leave where it clears the pocket's "
                    + "floor (up to \(fmt(2 * VCarveGenerator.inlayPocketRidge))), so the plug may bottom out on them.")
            }
            if inlay.surfaceClearance <= 1e-9 {
                warn("No surface clearance: the plug board's carved floor meets the pocket board's surface just as the walls meet, "
                    + "so there's nothing left to press in or plane off.")
            }
            if tool.shape.isTapered {
                let reach = min(tool.taperHeight, tool.fluteLength)
                if inlay.plugCutDepth > reach + 1e-6 {
                    warn("The plug is cut \(fmt(inlay.plugCutDepth)) deep (start depth plus surface clearance), but \(bit(tool))'s V is "
                        + "only \(fmt(reach)) tall. Use a smaller pocket depth or a taller V-bit.")
                }
                if tool.tipDiameter > 1e-6 {
                    let proud = tool.tipDiameter / 2 / tool.halfAngleTangent
                    warn("\(bit(tool)) has a flat tip, so narrow parts of the plug come out up to \(fmt(proud)) taller than the "
                        + "pocket's grooves there and can stop it seating. A pointed V-bit fits best.")
                }
            }
            guard let pocket = project.inlayPocket(for: plug), case let .vcarve(pocketParams) = pocket.kind else { continue }
            let a = pocket.tool
            if a.shape.isTapered != tool.shape.isTapered || abs(a.includedAngle - tool.includedAngle) > 0.01
                || abs(a.tipDiameter - tool.tipDiameter) > 0.005 {
                warn("Uses \(bit(tool)), but its pocket “\(pocket.name)” uses \(bit(a)). Cut both with the same V-bit, or their "
                    + "walls won't meet.")
            }
            guard let flat = pocketParams.flatDepth else {
                warn("Its pocket “\(pocket.name)” has no flat depth, so the plug's depths can't be matched to it. Give the pocket a "
                    + "flat depth of \(fmt(inlay.pocketDepth)) (the plug's pocket depth).")
                continue
            }
            // A raster stepover the user widened leaves taller ridges on the pocket's floor than the rings would.
            if pocketParams.vBitClearsFlats, pocketParams.flatRaster != nil, a.shape.isTapered, inlay.glueGap > 1e-9 {
                let stepover = pocketParams.vBitRasterStepover(a)
                let ridge = VCarveParams.vBitRidge(a, spacing: stepover)
                if ridge > pocketParams.vBitRasterRidge + 1e-9, 2 * ridge > inlay.glueGap - 1e-9 {
                    warn("“\(pocket.name)” clears its floor in raster lines \(fmt(stepover)) apart, which leave ridges up to "
                        + "\(fmt(ridge)) tall: too close to the \(fmt(inlay.glueGap)) glue gap, so the plug may bottom out on them. "
                        + "Use the pocket's automatic stepover.")
                }
            }
            if abs(flat - inlay.pocketDepth) > 0.005 {
                let gap = flat - inlay.plugStartDepth
                if gap <= 1e-6 {
                    warn("Pocket depth is \(fmt(inlay.pocketDepth)), but “\(pocket.name)” is only \(fmt(flat)) deep (its flat depth), "
                        + "so the plug bottoms out before its walls meet. Set Pocket depth to \(fmt(flat)).")
                } else {
                    warn("Pocket depth is \(fmt(inlay.pocketDepth)), but “\(pocket.name)” is \(fmt(flat)) deep (its flat depth), so "
                        + "the plug would sit \(fmt(gap)) off the pocket's floor instead of the \(fmt(inlay.glueGap)) glue gap. Set "
                        + "Pocket depth to \(fmt(flat)).")
                }
            }
            // Both sides in one file, on top of each other: the plug would cut away the pocket.
            if pocket.enabled && plug.enabled {
                func extents(_ op: CAMOperation) -> Rect2 {
                    // The V-carve's own toolpath and its flat clearing (which carries its ID, #311).
                    return toolpaths.filter { $0.sourceOperationID == op.id }.compactMap(\.cuttingExtents)
                        .reduce(Rect2.empty) { $0.union(Rect2(x: $1.min.x, y: $1.min.y, width: $1.max.x - $1.min.x, height: $1.max.y - $1.min.y)) }
                }
                let p = extents(pocket), q = extents(plug)
                if !p.isEmpty, !q.isEmpty, p.min.x < q.max.x, q.min.x < p.max.x, p.min.y < q.max.y, q.min.y < p.max.y {
                    warn("Overlaps its pocket “\(pocket.name)”, and both are included in the output. Cut the plug from a separate "
                        + "board: turn off Include in output for one side before exporting the other.")
                }
            }
        }
        return issues
    }

    /// Chamfers that don't fit the profile cutting the same shapes from the same vector. A bevel on the profile's waste
    /// side is cut away with the waste; a top-edge bevel on the part's side slopes down into the part from the top of
    /// its wall, leaving a sharp lip. A bottom-edge bevel on the part's side is what bevels a part's (or a hole's) top
    /// edge before it's cut out.
    static func chamferIssues(_ project: Project) -> [JobIssue] {
        var issues: [JobIssue] = []
        let ops = project.operations.filter(\.enabled)
        for chamfer in ops {
            guard case let .chamfer(c) = chamfer.kind else { continue }
            let depth = c.startDepth + c.depth(with: chamfer.tool)
            for profile in ops {
                guard case let .profile(p) = profile.kind, p.side != .on, p.depth.cutDepth > depth - 1e-6,
                      !Set(profile.shapeIDs).isDisjoint(with: chamfer.shapeIDs) else { continue }
                let outsideCut = p.side == .outside
                let partSide: ChamferParams.Side = outsideCut ? .inside : .outside
                let what = outsideCut ? "the part it cuts out" : "the rim of the hole it cuts"
                let fix = "To bevel \(what), set Side to \(partSide.label) and Vector to Bottom edge."
                if c.side != partSide {
                    let half = c.side == .both ? "half of " : ""
                    issues.append(JobIssue(.warning, "“\(profile.name)” cuts \(p.side.rawValue) the same shapes, where \(half)this "
                        + "bevel lies, so it cuts the bevel away. \(fix)", operation: chamfer.name))
                } else if c.edge == .top {
                    issues.append(JobIssue(.warning, "“\(profile.name)” cuts these shapes on the same vector as this bevel's top edge, "
                        + "so the bevel slopes down from the top of the wall and leaves a sharp lip along it. \(fix)", operation: chamfer.name))
                }
            }
        }
        return issues
    }

    /// Edge profiles that reach the tabs of a cut-out that runs after them, on the same shapes: before the part is cut
    /// out they take the top off the tabs along the edge, leaving them thinner than set (or cutting through them). Run
    /// after the cut-out, the run-order check says so instead (`schedulingIssues`).
    static func edgeProfileIssues(_ project: Project) -> [JobIssue] {
        let u = project.displayUnits
        func fmt(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
        var issues: [JobIssue] = []
        let ops = project.operations.filter(\.enabled)
        for (i, edge) in ops.enumerated() {
            guard case let .edgeProfile(e) = edge.kind else { continue }
            let depth = e.depth(for: edge.tool)
            for cutOut in ops[(i + 1)...] {
                guard case let .profile(p) = cutOut.kind, PartHold.holdsPart(cutOut, in: project),
                      project.stock.rotary == nil, p.depth.cutDepth >= project.stock.thickness - 0.01,
                      !Set(cutOut.shapeIDs).isDisjoint(with: edge.shapeIDs), !OperationScheduler.clearsTabs(depth, of: cutOut, in: project) else { continue }
                let top = max(0, OperationScheduler.tabTop(p))
                let left = p.depth.cutDepth - depth
                let what = left > 1e-6 ? "takes the top off them along the edge, leaving them \(fmt(left)) thick there instead of "
                    + "\(fmt(p.tabs.thickness))" : "cuts through them along the edge, so they won't hold the part"
                issues.append(JobIssue(.warning, "At \(fmt(depth)) deep, its profile reaches below the tops of the tabs “\(cutOut.name)” "
                    + "leaves (\(fmt(top)) below the material top), so it \(what). Make the profile shallower than the tabs' tops, "
                    + "or the tabs thinner.", operation: edge.name))
            }
        }
        return issues
    }

    /// A 3D toolpath held off the material's bottom for a cut-out's tabs (`PartHold`), with the note saying so, or the
    /// error when the floor couldn't be held or the toolpath still cuts below it.
    static func withHoldCheck(_ tp: Toolpath, hold: PartHold.Hold, why: String? = nil, project: Project) -> Toolpath {
        guard let ext = tp.cuttingExtents else { return tp }
        var t = tp
        let units = project.displayUnits
        if !hold.possible {
            t.errors = (t.errors ?? []) + [PartHold.impossible(hold, stock: project.stock, units: units)]
        } else if ext.min.z < hold.z - 0.01 {
            t.errors = (t.errors ?? []) + [PartHold.stillCutsThrough(hold, deepest: -ext.min.z, units: units)]
        } else {
            t.addNote(PartHold.note(hold, stock: project.stock, units: units, why: why), dependsOn: hold.cutOut)
        }
        return t
    }

    /// A cut-out with strips under its tabs (`HoldingTabs`), with the error when its tabs don't line up with them.
    static func withStripCheck(_ tp: Toolpath, strips: HoldingTabs.Strips, tool: Tool) -> Toolpath {
        let n = HoldingTabs.mismatches(tp, strips: strips, tool: tool)
        guard n > 0 else { return tp }
        var t = tp
        t.errors = (t.errors ?? []) + [HoldingTabs.mismatchError(n, strips: strips)]
        return t
    }

    /// An empty toolpath saying why, when the operation's bit is one its kind of toolpath can't cut with
    /// (`CAMOperation.toolRefusal`).
    static func refusal(_ op: CAMOperation, context: GenerationContext) -> Toolpath? {
        guard let why = op.toolRefusal else { return nil }
        // An error, so `post` refuses rather than leaving the toolpath out of the file (#401).
        return Toolpath.refused(ToolpathBuilder(stock: context.stock, tool: op.tool, startXY: nil)
            .build(id: op.id, name: op.name, tool: op.tool, rpm: op.tool.cutting.spindleRPM, warnings: []), why)
    }

    /// The operation's own toolpath (the last, after any clearing) with the warning, for Checks, that its passes can't
    /// all hold the cut direction chosen (`OperationKind.passDirectionNote`).
    static func withDirectionNote(_ tp: Toolpath, operation op: CAMOperation) -> Toolpath {
        guard tp.id == op.id, let note = op.kind.passDirectionNote, tp.cuttingExtents != nil else { return tp }
        var t = tp
        t.warnings.append(note)
        return t
    }

    public static func generate(_ op: CAMOperation, shapes: [DesignShape], context: GenerationContext) -> [Toolpath] {
        if let refused = refusal(op, context: context) { return [refused] }
        switch op.kind {
        case let .profile(p):
            // A cut on the line that follows a 3D model's surface (#170).
            if let model = p.surfaceModelID {
                return [ProjectedEngraving.generate(op: op, params: p, modelID: model, shapes: shapes, context: context)]
            }
            return [ProfileGenerator.generate(op: op, params: p, shapes: shapes, context: context)]
        case let .pocket(p):
            return PocketGenerator.generate(op: op, params: p, shapes: shapes, context: context)
        case let .drill(p):
            return [DrillGenerator.generate(op: op, params: p, shapes: shapes, context: context)]
        case let .vcarve(p):
            // V-carving onto a 3D model (#170) comes in a later version: refused, so it's never carved from the material top.
            if p.surfaceModelID != nil {
                return [Toolpath.refused(ToolpathBuilder(stock: context.stock, tool: op.tool, startXY: nil)
                    .build(id: op.id, name: op.name, tool: op.tool, rpm: op.tool.cutting.spindleRPM, warnings: []),
                    "V-carving onto a 3D model isn't available in this version yet. Set Follow to the material top, or engrave the "
                    + "lettering with a cut on the line that follows the model.")]
            }
            return VCarveGenerator.generate(op: op, params: p, clearanceTool: p.clearanceTool, shapes: shapes, context: context)
        case let .rough3D(p):
            return [Model3DGenerator.rough(op: op, params: p, shapes: shapes, context: context)]
        case let .finish3D(p):
            return [Model3DGenerator.finish(op: op, params: p, shapes: shapes, context: context)]
        case let .rounding(p):
            return [RoundingGenerator.generate(op: op, params: p, context: context)]
        case let .rotaryFinish(p):
            return [Rotary3DGenerator.generate(op: op, params: p, shapes: shapes, context: context)]
        case let .rotaryRough(p):
            return [Rotary3DRoughing.generate(op: op, params: p, shapes: shapes, context: context).toolpath]
        case let .chamfer(p):
            return [ChamferGenerator.generate(op: op, params: p, shapes: shapes, context: context)]
        case let .fluting(p):
            return [FlutingGenerator.generate(op: op, params: p, shapes: shapes, context: context)]
        case let .prism(p):
            return [PrismGenerator.generate(op: op, params: p, shapes: shapes, context: context)]
        case let .edgeProfile(p):
            return [EdgeProfileGenerator.generate(op: op, params: p, shapes: shapes, context: context)]
        case let .moulding(p):
            return MouldingGenerator.generate(op: op, params: p, shapes: shapes, context: context)
        case let .turning(p):
            return TurningGenerator.generate(op: op, params: p, shapes: shapes, context: context).toolpaths
        }
    }

    /// A V-carve's detail V-bit (#177) cut before its main bit in the same file (side, tile or sheet) would bury its fine
    /// tip in solid wood: an error. The engine's run order never does it; this is a guard behind it.
    static func detailOrderIssues(_ toolpaths: [Toolpath], project: Project) -> [JobIssue] {
        let ops = Dictionary(project.operations.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var issues: [JobIssue] = []
        for (k, tp) in toolpaths.enumerated() where tp.toolChangeNote == VCarveGenerator.detailToolChangeNote && !tp.isEmpty {
            guard let op = ops[tp.sourceOperationID] else { continue }
            let before = toolpaths[..<k].contains { m in
                m.sourceOperationID == op.id && m.tool.number == op.tool.number && m.tool.isSameBit(as: op.tool)
                    && m.tile == tp.tile && m.sheet == tp.sheet
            }
            if !before {
                issues.append(JobIssue(.error, "The detail V-bit's pass comes before the main V-bit's in the run order, so its fine tip "
                    + "would cut into solid wood. This is a NativeCAM bug: please report it with the project.", operation: tp.name))
            }
        }
        return issues
    }

    /// Different bits under one T number. The post writes a tool change only when the number changes (and Mach4's
    /// M6 macro only stops when it differs from the loaded tool), so a toolpath that follows another with the same
    /// number but a different bit cuts with the wrong bit. Elsewhere in the run it's still wrong on a tool changer
    /// (one bit per pocket and length offset) and a trap with manual changes: Optimize Run Order treats one number
    /// as one bit, so it may put the two back to back.
    static func sharedToolNumberIssues(_ toolpaths: [Toolpath], machine: MachineProfile) -> [JobIssue] {
        var issues: [JobIssue] = []
        func label(_ t: Tool) -> String { t.name.isEmpty ? "T\(t.number)" : t.name }
        // The toolpath whose bit was loaded at the last tool change the G-code writes.
        var loaded: Toolpath?
        // The first toolpath for each distinct bit, per number, and the bits already reported.
        var bits: [Int: [Toolpath]] = [:]
        var reported: [Int: [Tool]] = [:]
        for tp in toolpaths {
            let n = tp.tool.number
            if let l = loaded, l.tool.number == n {
                if !l.tool.isSameBit(as: tp.tool) {
                    issues.append(JobIssue(.error, "Uses T\(n) for \(label(tp.tool)), but “\(l.name)” just before it uses T\(n) "
                        + "for \(label(l.tool)). No tool change is written between them, so this would cut with the "
                        + "\(label(l.tool)). Give each bit its own tool number.", operation: tp.name))
                    reported[n, default: []].append(tp.tool)
                }
            } else {
                loaded = tp
            }
            let known = bits[n, default: []]
            guard !known.contains(where: { $0.tool.isSameBit(as: tp.tool) }) else { continue }
            bits[n, default: []].append(tp)
            guard let other = known.first, !reported[n, default: []].contains(where: { $0.isSameBit(as: tp.tool) }) else { continue }
            reported[n, default: []].append(tp.tool)
            if machine.toolChange == .atc {
                issues.append(JobIssue(.error, "Uses T\(n) for \(label(tp.tool)), but “\(other.name)” uses T\(n) for "
                    + "\(label(other.tool)). The tool changer holds one bit per number, so one of them would cut with the "
                    + "wrong bit. Give each bit its own tool number.", operation: tp.name))
            } else {
                issues.append(JobIssue(.warning, "Uses T\(n) for \(label(tp.tool)), but “\(other.name)” uses T\(n) for "
                    + "\(label(other.tool)). Give each bit its own tool number: the machine and Optimize Run Order treat "
                    + "one number as one bit, so a different run order could skip this tool change.", operation: tp.name))
            }
        }
        return issues
    }

    /// Cutting inside a clamp zone is an error; clamps taller than the safe Z make the post's moves between
    /// toolpaths unsafe.
    static func keepOutIssues(_ tp: Toolpath, keepOuts: [KeepOut], clearanceZ: Double) -> [JobIssue] {
        guard !keepOuts.isEmpty else { return [] }
        var issues: [JobIssue] = []
        var hit = false
        tp.forEachMotion { s, m in
            guard !hit, m.kind != .rapid, m.kind != .dwell else { return }
            if keepOuts.contains(where: { LinkOptimizer.crosses($0, from: s.xy, to: m.end.xy, radius: tp.tool.radius) }) { hit = true }
        }
        if hit { issues.append(JobIssue(.error, "Cuts into a clamp / keep-out zone.", operation: tp.name)) }
        if let tall = keepOuts.map(\.height).max(), tall >= clearanceZ {
            issues.append(JobIssue(.warning, "A clamp is as tall as the safe Z; raise Safe Z above the clamps.", operation: tp.name))
        }
        return issues
    }

    /// Safety and sanity checks: material thickness, tool reach, machine travel, spindle range, rapids into stock.
    /// `stockOverModel`: for flutes that follow a 3D model, the thickest stock still over the model under them before they
    /// cut (`FluteReach`); nil when it isn't known, and the flute depth alone is taken as the reach.
    public static func validate(_ tp: Toolpath, operation op: CAMOperation, project: Project, checkTravel: Bool = true,
                                stockOverModel: Double? = nil) -> [JobIssue] {
        var issues: [JobIssue] = []
        let stock = project.stock
        let machine = project.machine
        let units = project.displayUnits
        func fmt(_ mm: Double) -> String { "\(units.format(mm)) \(units.symbol)" }

        guard let ext = tp.cuttingExtents else {
            if !tp.motions.isEmpty || tp.warnings.isEmpty {
                issues.append(JobIssue(.warning, "Toolpath is empty.", operation: tp.name))
            }
            return issues
        }
        let deepest = -ext.min.z
        if let blank = stock.rotary {
            // Cutting past the axis is fine (a hole through a dowel); past the far side the tool is in the air.
            let past = deepest - (blank.topRadius + blank.radius)
            if past > 1 {
                issues.append(JobIssue(.warning, "Cuts \(fmt(past)) past the far side of the blank.", operation: tp.name))
            } else if past > 1e-6 {
                issues.append(JobIssue(.info, "Cuts through the blank.", operation: tp.name))
            }
        }
        // Material thickness: through-cuts are fine, but flag anything that digs well into the spoilboard.
        // Reaching the bottom face is cutting through it, within the tolerance a depth fitted to the material has (#155).
        let breakthrough = stock.rotary == nil ? deepest - stock.thickness : -.infinity
        if breakthrough > 0.04.inch {
            issues.append(JobIssue(.warning, "Cuts \(fmt(breakthrough)) into the spoilboard (material is \(fmt(stock.thickness)) thick).",
                                   operation: tp.name))
        } else if breakthrough > 0.005 {
            issues.append(JobIssue(.info, "Cuts through the material (\(fmt(breakthrough)) into the spoilboard).", operation: tp.name))
        } else if breakthrough > -0.01 {
            // Ending at the bottom face itself (within a depth fitted to the material's tolerance): no spoilboard figure
            // to give (#168).
            issues.append(JobIssue(.info, "Cuts through to the bottom of the material.", operation: tp.name))
        }
        // A 3D toolpath leaves no tabs: whatever it cuts round down to the bottom comes loose while it's still cutting.
        // With a tabbed cut-out holding its floor (`PartHold`), the hold's own note or error says what's wrong instead:
        // this advice to add that cut-out would contradict it (#168).
        if breakthrough > -0.01, op.kind.is3D, !op.kind.turnsWholeBlank, PartHold.hold(for: op, in: project) == nil {
            issues.append(JobIssue(.warning, "Cuts down to the material's bottom, and 3D toolpaths leave no tabs, so whatever it cuts "
                + "round comes loose while it's still cutting. Lift the model, set Boundary to Model outline, or cut the part out "
                + "afterwards with a tabbed profile, which holds this toolpath's floor above its tabs.", operation: tp.name))
        }
        // Tool reach. 3D rotary roughing and finishing measure their own, from the stock they cut rather than the sheet's top.
        // Flutes that follow a model go their depth below its surface, not below the sheet's top or the blank's surface
        // (#139), so once a 3D finish has cleared the wood over the model that's what the bit has to reach. Where stock is
        // still over the model (the flutes cut first, or the model sunk below the top), the bit goes down through it as
        // well: the reach is measured from the material left above the flutes before they cut (`FluteReach`, #203).
        // A cut on the line that follows a model (#170) is measured the same way, with a tighter slack: stock left over the
        // model puts the groove that much deeper into the wood, a warning of its own.
        var reach = deepest
        var throughStock: Double?
        let projected = op.projectsOntoModel
        let cutNoun = projected ? "the cut is" : "the flutes are"
        let cutThis = projected ? "this cut" : "these flutes"
        if let below = FluteReach.depthBelowSurface(op) {
            reach = below
            if let over = stockOverModel, over > FluteReach.slack(for: op) {
                reach = below + over
                throughStock = below
                if projected {
                    issues.append(JobIssue(.warning, "Up to \(fmt(over)) of uncut stock is still over the 3D model under this cut, so "
                        + "the groove goes that much deeper into the wood than set, and comes out wider. Cut the model's 3D finish "
                        + "before this toolpath, leaving little or no allowance.", operation: tp.name))
                }
            }
        }
        // Past the flutes the shank rubs, which is worth a clear warning; past the stickout a 2.5D cut drives the collet
        // nut into the stock, which is an error (#151). A 3D surface can fall away from the collet, so there it stays the
        // warning.
        if op.kind.is3D && op.kind.turnsWholeBlank {
        } else if !op.kind.is3D, reach > tp.tool.stickout + 1e-6 {
            if let depth = throughStock {
                issues.append(JobIssue(.error, "Goes \(fmt(reach)) down through the stock over the 3D model it follows (\(cutNoun) "
                    + "\(fmt(depth)) below the model's surface, but the wood above it isn't cut away first), more than "
                    + "\(tp.tool.name) sticks out of the collet (\(fmt(tp.tool.stickout))), so the collet nut would hit the stock. "
                    + "Cut the model's 3D finish or roughing before \(cutThis), or let the bit out further and set its stickout.",
                    operation: tp.name))
            } else {
                issues.append(JobIssue(.error, "Depth \(fmt(reach)) is more than \(tp.tool.name) sticks out of the collet "
                    + "(\(fmt(tp.tool.stickout))), so the collet nut would hit the stock. Cut shallower, or let the bit out "
                    + "further and set its stickout.", operation: tp.name))
            }
        } else if reach > tp.tool.fluteLength + 1e-6 {
            if let depth = throughStock {
                issues.append(JobIssue(.warning, "Goes \(fmt(reach)) down through the stock over the 3D model it follows (\(cutNoun) "
                    + "\(fmt(depth)) below the model's surface, but the wood above it isn't all cut away first): that "
                    + "exceeds the cutting length of \(tp.tool.name) (\(fmt(tp.tool.fluteLength))), so the shank rubs below the "
                    + "flutes. Clear the stock over the model before \(cutThis).", operation: tp.name))
            } else {
                issues.append(JobIssue(.warning, "Depth \(fmt(reach)) exceeds the cutting length of \(tp.tool.name) (\(fmt(tp.tool.fluteLength))), "
                    + "so the shank rubs below the flutes.", operation: tp.name))
            }
        }
        // On rotary stock the chuck's jaws hold the blank up to the jaw face (`RotaryStock.chuckGrip` along it) and the
        // tailstock is past its far end: the whole cutter stays between them (#284).
        if let blank = stock.rotary {
            let face = blank.jawFace, r = tp.tool.radius
            if face > 0, ext.min.x < face + r - 1e-6 {
                issues.append(JobIssue(.error, "Cuts inside the chuck: the blank's first \(fmt(face)) is held in the jaws, and the "
                    + "cutter reaches \(fmt(face + r - ext.min.x)) past the jaw face. Keep the cutter between the jaw face (X zero "
                    + "at the chuck end) and the tailstock end.", operation: tp.name))
            }
            if (face == 0 && ext.min.x < r - 1e-6) || ext.max.x > stock.width - r + 1e-6 {
                issues.append(JobIssue(.error, "Cuts past an end of the blank, where the chuck or tailstock is. Keep the cutter "
                    + "inside the blank's length, clear of the chuck jaws.", operation: tp.name))
            }
        }
        // Outside the stock in XY (allow the tool radius for outside profiles). A wrapped sheet's Y goes round the
        // blank, so past its top or bottom edge a cut just carries on round.
        let wrapped = tp.wrapDiameter != nil
        let margin = tp.tool.radius + 0.01
        let sb = stock.bounds.insetBy(-margin)
        if ext.min.x < sb.min.x || ext.max.x > sb.max.x || (!wrapped && (ext.min.y < sb.min.y || ext.max.y > sb.max.y)) {
            issues.append(JobIssue(.warning, "Toolpath extends beyond the material edges.", operation: tp.name))
        }
        // Machine travel (relative to the work origin, assuming the material sits inside the work area), in the blank's
        // frame: on a rotary axis along Y, the blank's length takes Y travel and its width X. A wrapped toolpath doesn't
        // move across the blank.
        let lo = stock.toWork(Vec3(ext.min.x, ext.min.y, ext.min.z))
        let hi = stock.toWork(Vec3(ext.max.x, ext.max.y, ext.max.z))
        let travel = RotaryFrame(stock: stock, machine: machine).blankTravel(machine.travel)
        if checkTravel, hi.x - lo.x > travel.x || (!wrapped && hi.y - lo.y > travel.y) {
            issues.append(JobIssue(.error, "Toolpath is larger than \(machine.workAreaName).", operation: tp.name))
        }
        if let blank = stock.rotary {
            // Safe Z above the spoilboard: the axis height, the blank's radius and the clearance.
            if let center = machine.rotary?.centerHeight, center + blank.radius + stock.clearanceHeight + tp.tool.stickout > machine.travel.z {
                issues.append(JobIssue(.warning, "Rotary centre height + blank radius + clearance + tool stickout may exceed the "
                    + "Z travel (\(fmt(machine.travel.z))).", operation: tp.name))
            }
        } else if stock.thickness + stock.clearanceHeight + tp.tool.stickout > machine.travel.z {
            issues.append(JobIssue(.warning, "Material + clearance + tool stickout may exceed the Z travel (\(fmt(machine.travel.z))).",
                                   operation: tp.name))
        }
        // Spindle speed.
        if machine.spindle == .vfdSpindle && (tp.spindleRPM < machine.minRPM || tp.spindleRPM > machine.maxRPM) {
            issues.append(JobIssue(.warning, "Spindle speed \(Int(tp.spindleRPM)) RPM is outside the spindle's \(Int(machine.minRPM))–\(Int(machine.maxRPM)) RPM range.",
                                   operation: tp.name))
        }
        // Chip load against the chart for this material (thin chips rub and burn; very thick ones tear).
        issues.append(contentsOf: chipLoadIssues(tp, project: project, operation: op))
        // Feeds.
        let maxFeed = tp.motions.filter { $0.kind != .rapid && $0.kind != .dwell }.map(\.feed).max() ?? 0
        if maxFeed > machine.maxFeedRate + 1e-6 {
            issues.append(JobIssue(.warning, "Feed \(fmt(maxFeed))/min exceeds the machine's configured maximum.", operation: tp.name))
        }
        // Rapids that move sideways below the material top would crash into stock.
        var crash = false
        tp.forEachMotion { s, m in
            if m.kind == .rapid, s.xy.distance(to: m.end.xy) > 1e-6, min(s.z, m.end.z) < -1e-6 { crash = true }
        }
        if crash {
            issues.append(JobIssue(.error, "A rapid move travels sideways below the material surface.", operation: tp.name))
        }
        return issues
    }
}
