import Foundation

/// Registration holes, wherever a job drills them: the dowel holes tiling bores at each tile line, and the ones a
/// two-sided job (#175) bores before it's turned over. What may bore them, what they may not go on, and the checks on
/// where they went. The caller says where the holes are and which cuts to look at; the messages name the fix in its
/// own words.
enum Registration {
    /// The toolpath name the holes' issues are filed under.
    static let name = "Registration holes"

    /// The bit that bores `settings`' holes `depth` deep, or nil with an error when none can. `setup` is where the user
    /// chooses the bit ("Job Setup ▸ Tiling").
    static func tool(_ settings: RegistrationHoles, depth: Double, project: Project, setup: String,
                     issues: inout [JobIssue]) -> Tool? {
        let u = project.displayUnits
        func fmt(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
        guard let tool = settings.resolvedTool(in: project) else {
            issues.append(JobIssue(.error, "No bit in the job fits a \(fmt(settings.diameter)) registration hole. Choose the bit that "
                + "drills them in \(setup).", operation: name))
            return nil
        }
        guard RegistrationHoles.canDrill(tool) else {
            issues.append(JobIssue(.error, "\(tool.name) is tapered and can't bore a straight registration hole. Choose an end "
                + "mill or drill.", operation: name))
            return nil
        }
        guard tool.diameter <= settings.diameter + 0.01 else {
            issues.append(JobIssue(.error, "\(tool.name) (\(fmt(tool.diameter))) is wider than the \(fmt(settings.diameter)) "
                + "registration holes.", operation: name))
            return nil
        }
        if depth > tool.fluteLength + 1e-6 {
            issues.append(JobIssue(.warning, "The holes are \(fmt(depth)) deep (through the material and "
                + "\(fmt(settings.spoilboardDepth)) into the spoilboard), more than \(tool.name)'s cutting length "
                + "(\(fmt(tool.fluteLength))).", operation: name))
        }
        return tool
    }

    /// What a hole of `radius` may not touch in the design: the outlines the job's toolpaths cut, and the parts they
    /// leave.
    struct Obstacles {
        var outlines: [(name: String, loops: [Polyline], bounds: Rect2)]
        var zones: [ProtectedRegions.Zone]

        init(_ project: Project, radius r: Double) {
            let stock = project.stock
            let used = Set(project.operations.filter(\.enabled).flatMap(\.shapeIDs))
            outlines = project.shapes.filter { used.contains($0.id) && !$0.isKeepOut }
                .map { s in (name: s.name, loops: s.polylines(tolerance: 0.1)) }
                .map { s in (name: s.name, loops: s.loops, bounds: s.loops.reduce(Rect2.empty) { $0.union($1.bounds) }.insetBy(-r - 1)) }
            let parts = ProtectedRegions(project, flattenTolerance: 0.05, arcTolerance: 0.02)
            let reach = Rect2(min: Vec2(-r, -r), max: Vec2(stock.width + r, stock.height + r))
            zones = parts.zones(toolRadius: r, cut: [], walls: [], near: reach, arcTolerance: 0.02)
        }

        /// Whether a hole of `radius` at `p` is inside or touching `loops`.
        static func touches(_ loops: [Polyline], _ p: Vec2, radius r: Double) -> Bool {
            loops.contains { $0.isClosed && $0.count >= 3 && $0.contains(p) }
                || loops.contains { $0.count >= 2 && $0.closestPoint(to: p).distance < r + 0.5 }
        }
    }

    /// Whether a hole of `radius` at `p` is under (or too near) a clamp or keep-out area.
    static func underKeepOut(_ p: Vec2, radius r: Double, _ keepOuts: [KeepOut]) -> Bool {
        keepOuts.contains { $0.outline.contains(p) || $0.outline.closestPoint(to: p).distance < r + 0.5 }
    }

    /// Whether `tp` cuts below the material top within reach of a hole of `radius` at `p`.
    static func cuts(_ tp: Toolpath, near p: Vec2, radius r: Double) -> Bool {
        var near = false
        tp.forEachMotion { s, m in
            guard !near, m.kind != .rapid, m.kind != .dwell, min(s.z, m.end.z) < 0 else { return }
            if distancePointSegment(p, s.xy, m.end.xy) < r + tp.tool.radius + 0.25 { near = true }
        }
        return near
    }

    /// What a hole of `radius` may not go on, as Checks names it: a clamp, the design, a part the job leaves, or where
    /// one of `toolpaths` cuts. Only cutting moves `near` says to look at are checked (all of them when nil): for moving
    /// holes before they're drilled.
    static func blocker(_ project: Project, toolpaths: [Toolpath], radius r: Double, keepOuts: [KeepOut],
                        near: ((Vec2, Vec2) -> Bool)? = nil) -> RegistrationLayout.Blocker {
        let stock = project.stock
        let obstacles = Obstacles(project, radius: r)
        var cuts: [(a: Vec2, b: Vec2, reach: Double, name: String)] = []
        for tp in toolpaths {
            tp.forEachMotion { start, m in
                guard m.kind != .rapid, m.kind != .dwell, min(start.z, m.end.z) < 0, near?(start.xy, m.end.xy) ?? true else { return }
                cuts.append((start.xy, m.end.xy, r + tp.tool.radius + 0.25, tp.name))
            }
        }
        return { p in
            if underKeepOut(p, radius: r, keepOuts) { return "a clamp or keep-out area" }
            guard stock.bounds.insetBy(-r).contains(p) else { return nil }
            for o in obstacles.outlines where o.bounds.contains(p) && Obstacles.touches(o.loops, p, radius: r) {
                return "the design (“\(o.name)”)"
            }
            if let zone = obstacles.zones.first(where: { $0.contains(p) }) { return zone.drawn == nil ? "the part “\(zone.name)” leaves" : zone.label }
            if let cut = cuts.first(where: { distancePointSegment(p, $0.a, $0.b) < $0.reach }) { return "where “\(cut.name)” cuts" }
            return nil
        }
    }

    /// One drilled hole for `holeIssues`: where it is, how the messages name it ("Registration hole 3, which tile 2
    /// drills at X …, Y …,"), and what stands in it while other cuts run (", and a dowel stands in it while tile 3
    /// cuts"), if anything.
    struct Hole {
        var point: Vec2
        var place: String
        var dowel: String = ""
    }

    /// Each hole on the design, a part the job leaves, where one of `cuts` cuts, or too near the material's edge.
    /// `fix` is what to change so the holes land in waste.
    static func holeIssues(_ holes: [Hole], radius r: Double, cuts: [Toolpath], project: Project, fix: String) -> [JobIssue] {
        let u = project.displayUnits, stock = project.stock
        func fmt(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
        var issues: [JobIssue] = []
        func add(_ severity: Severity, _ message: String) { issues.append(JobIssue(severity, message, operation: name)) }
        let obstacles = Obstacles(project, radius: r)
        for hole in holes {
            let p = hole.point, place = hole.place
            let edge = min(p.x, p.y, stock.width - p.x, stock.height - p.y)
            if edge < r + 1.5 {
                add(.warning, "\(place) is \(fmt(max(0, edge - r))) from the material's edge, too close to hold a dowel. Increase "
                    + "the edge offset.")
            }
            for tp in cuts where Self.cuts(tp, near: p, radius: r) {
                add(.error, "\(place) is where “\(tp.name)” cuts\(hole.dowel). \(fix)")
            }
            for o in obstacles.outlines where Obstacles.touches(o.loops, p, radius: r) {
                add(.error, "\(place) drills through the design (“\(o.name)”). \(fix)")
            }
            for zone in obstacles.zones where zone.contains(p) {
                add(.error, "\(place) cuts into \(zone.drawn == nil ? "the part “\(zone.name)” leaves" : zone.label).")
            }
        }
        return issues
    }

    /// An error for each hole (in the material or the spoilboard) under a clamp or keep-out area.
    static func keepOutIssues(_ points: [Vec2], radius r: Double, keepOuts: [KeepOut], project: Project) -> [JobIssue] {
        let u = project.displayUnits
        var issues: [JobIssue] = []
        for p in points {
            for k in keepOuts where underKeepOut(p, radius: r, [k]) {
                issues.append(JobIssue(.error, "A registration hole at X \(u.format(p.x)), Y \(u.format(p.y)) is under a clamp or "
                    + "keep-out area. Move the clamp or change the edge offset.", operation: name))
            }
        }
        return issues
    }
}
