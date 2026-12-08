import Foundation

/// Whether a gouge is a **design conflict** (#404): the toolpath that cut deepest there cut to its own design, and the
/// design it went below is another toolpath's. A correct, shallow profile round a panel that a deeper roundover has
/// already cut reads as a gouge on the profile's part: the map is right that the part isn't left as the profile designs
/// it, but the cause is the two designs, not a toolpath gone wrong. It stays a gouge (`--fail-on-gouge` still exits 1);
/// the report only says why and names both toolpaths.
///
/// Each enabled 2.5D toolpath's design is built on its own (`DeviationTarget.design2D` of the project with just it
/// enabled) and read at the gouge's worst cell: its cut or sloped surface's depth there, the deepest of them, or the
/// material top where it only keeps material. Waste inside its bit's reach where its design has no say (an edge
/// profile's waste side) it cuts freely, so a cut there is to its own design too. Flat and wrapped jobs (where the depths are read on the unrolled sheet);
/// not on an indexed face.
struct DesignConflicts {
    private struct Own {
        var id: UUID
        var name: String
        var design: DeviationTarget.Design2D
    }
    private let ops: [Own]

    init(_ project: Project) {
        ops = project.operations.filter(\.enabled).compactMap { op in
            switch op.kind {
            case .rough3D, .finish3D, .rounding, .rotaryFinish, .rotaryRough, .moulding, .turning: return nil
            default: break
            }
            var q = project
            q.operations = project.operations.filter { $0.id == op.id }
            let d = DeviationTarget.design2D(q)
            return d.isEmpty ? nil : Own(id: op.id, name: op.name, design: d)
        }
    }

    private static func contains(_ loops: [Polyline], _ p: Vec2) -> Bool {
        guard !loops.isEmpty, loops.bounds.contains(p, tolerance: 1e-9) else { return false }
        return Region.nest(Clipper.union(loops)).contains { $0.bounds.contains(p) && $0.contains(p) }
    }

    /// What `d` designs at `p`.
    enum Say: Equatable {
        /// A depth below the material top, mm: 0 where it only keeps material.
        case depth(Double)
        /// Inside its bit's reach where its design has no say: waste it cuts away freely (an edge profile's waste side).
        case free
    }

    /// What `d` designs at `p`; nil where it has no say and doesn't reach (or a say the map can't judge).
    static func say(_ d: DeviationTarget.Design2D, at p: Vec2) -> Say? {
        if contains(d.unknown, p) { return nil }
        var deepest: Double?
        var reaches = false
        for c in d.cuts where contains(c.loops, p) { deepest = max(deepest ?? c.depth, c.depth) }
        for s in d.slopes where contains(s.zone, p) {
            guard let v = s.depth(p, contains(s.shape, p)) else { continue }
            if v.depth >= 0 { deepest = max(deepest ?? v.depth, v.depth) } else { reaches = true }
        }
        if let deepest { return .depth(deepest) }
        if contains(d.keep, p) { return .depth(0) }
        return reaches ? .free : nil
    }

    /// The other toolpath whose design the cut at `p` goes below, when that cut, `depth` mm below the top by the toolpath
    /// of `operation`, is within `tolerance` of that toolpath's own design there: a design conflict. nil when the cut goes
    /// below its own design too (a gouge it made), or when no other design is above it.
    func other(at p: Vec2, operation: UUID, depth cut: Double, tolerance: Double) -> String? {
        guard let own = ops.first(where: { $0.id == operation }), let ownSay = Self.say(own.design, at: p) else { return nil }
        if case let .depth(ownDepth) = ownSay, cut > ownDepth + tolerance { return nil }
        var best: (name: String, depth: Double)?
        for o in ops where o.id != operation {
            guard case let .depth(d) = Self.say(o.design, at: p), d + tolerance < cut else { continue }
            if best == nil || d < best!.depth { best = (o.name, d) }
        }
        return best?.name
    }
}
