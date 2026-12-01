import Foundation

/// The dowel holes of a two-sided job (#175): where they go, the toolpath that bores them, and the stop that turns the
/// board over.
///
/// Two pairs of holes, four in all, go in the waste and are bored on side A, through the board and into the spoilboard,
/// before any other cut. Each pair is mirrored across the line the board turns over about, so after the turn each of
/// the board's holes is over a spoilboard hole and dowels go through both. The two pairs sit off the middle along that
/// line, and not mirror images of each other along it: so a board turned over the other way, or turned round without
/// being turned over, has no hole within two hole diameters of a spoilboard hole and doesn't go onto the dowels. (A
/// board not turned over at all goes on: nothing can catch that, and the stop says which face goes down.)
public enum FlipRegistration {
    /// The operation the registration holes' toolpath belongs to (it isn't one of the project's).
    public static let operation = UUID(uuidString: "F1170000-0000-4000-8000-000000000000")!

    /// The ID of side B's keep-out over dowel `i` (from 0).
    static func dowelID(_ i: Int) -> UUID {
        var u = operation.uuid
        u.15 = UInt8(truncatingIfNeeded: i + 1)
        u.14 = 0xD0
        return UUID(uuid: u)
    }

    /// Whether `id` is one of side B's dowel keep-outs.
    static func isDowel(_ id: UUID) -> Bool {
        (0..<8).contains { dowelID($0) == id }
    }

    /// The group side B's members of group `id` move to when a group has toolpaths on both sides.
    static func splitGroupID(_ id: UUID) -> UUID {
        var u = id.uuid
        u.6 ^= 0x0B
        u.12 ^= 0xB5
        return UUID(uuid: u)
    }

    /// How far a hole under a wrong turn must stay from every spoilboard hole, in hole diameters, for automatic holes.
    static let wrongTurnMargin = 2.0

    /// Where the holes went.
    public struct Placement: Sendable {
        /// The four holes in side A's coordinates, in the order they're bored: each pair's two holes together. The same
        /// four points are the holes in side B's coordinates (each pair is its own mirror image). Empty when they
        /// couldn't be placed.
        public var holes: [Vec2]
        /// Whether they were placed automatically (not by hand in `FlipSetup.holes`).
        public var automatic: Bool
        public var issues: [JobIssue]
    }

    /// The pair of holes `t` along the flip line, `edge` in from the material's sides across it.
    static func pair(_ t: Double, edge: Double, axis: FlipSetup.Axis, stock: Stock) -> [Vec2] {
        axis == .aboutX ? [Vec2(t, edge), Vec2(t, stock.height - edge)] : [Vec2(edge, t), Vec2(stock.width - edge, t)]
    }

    /// The turns that put the board on its footprint the wrong way: turned over about the other axis, and turned round
    /// (half a turn, not turned over).
    static func wrongTurns(_ axis: FlipSetup.Axis, stock: Stock) -> [(name: String, map: (Vec2) -> Vec2)] {
        let w = stock.width, h = stock.height
        let other: (Vec2) -> Vec2 = axis == .aboutX ? { Vec2(w - $0.x, $0.y) } : { Vec2($0.x, h - $0.y) }
        return [(axis == .aboutX ? "turned over left to right" : "turned over top to bottom", other),
                ("turned round without turning it over", { Vec2(w - $0.x, h - $0.y) })]
    }

    /// The closest any hole comes to a spoilboard hole when the board is put down a wrong way (`wrongTurns`), mm, and
    /// which turn that is. The larger, the surer a wrong turn won't go onto the dowels.
    public static func wrongTurnClearance(_ holes: [Vec2], axis: FlipSetup.Axis, stock: Stock) -> (distance: Double, turn: String) {
        var best = (distance: Double.infinity, turn: "")
        for t in wrongTurns(axis, stock: stock) {
            for h in holes {
                let d = holes.map { t.map(h).distance(to: $0) }.min() ?? .infinity
                if d < best.distance { best = (d, t.name) }
            }
        }
        return best
    }

    /// The four holes for `project` (two sides on), and what went wrong placing them. `sideA` and `sideB` are the sides'
    /// own projects (`Project.sideProject`, side B without its dowels); `toolpathsA` side A's toolpaths, which the holes
    /// keep clear of. Side B's design and parts are kept clear of too (its toolpaths are generated after, with the dowels
    /// as keep-outs, and its checks report a cut that reaches one).
    public static func place(_ project: Project, sideA: Project, sideB: Project, toolpathsA: [Toolpath]) -> Placement {
        guard let flip = project.flip else { return Placement(holes: [], automatic: true, issues: []) }
        let stock = project.stock, u = project.displayUnits
        func fmt(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
        let d = flip.dowels.diameter, r = flip.dowels.radius
        let name = Registration.name
        if let hand = flip.holes, !hand.isEmpty {
            var issues: [JobIssue] = []
            var holes: [Vec2] = []
            for h in hand.prefix(2) {
                let other = flip.map(h, stock: stock)
                if h.distance(to: other) < 2 * d {
                    issues.append(JobIssue(.error, "The registration hole at X \(u.format(h.x)), Y \(u.format(h.y)) is too near the line the "
                        + "board turns over about: its pair would be on top of it. Move it toward the material's edge.", operation: name))
                }
                holes += [h, other]
            }
            if hand.count != 2 {
                issues.append(JobIssue(.error, "Two registration holes are placed by hand (one of each pair), not \(hand.count). Place "
                    + "two, or clear them to place the holes automatically.", operation: name))
            }
            let clear = wrongTurnClearance(holes, axis: flip.axis, stock: stock)
            if clear.distance < d {
                issues.append(JobIssue(.warning, "With the registration holes where they're placed, a board \(clear.turn) would also go "
                    + "onto the dowels, so a wrong turn isn't caught. Move one pair along the edge so the pairs aren't mirror "
                    + "images of each other, or clear them to place the holes automatically.", operation: name))
            }
            return Placement(holes: holes, automatic: false, issues: issues)
        }
        let edge = flip.dowels.edgeOffset
        let length = flip.axis == .aboutX ? stock.width : stock.height
        let across = flip.axis == .aboutX ? stock.height : stock.width
        guard edge >= r + 1, 2 * edge + 2 * d <= across else {
            return Placement(holes: [], automatic: true, issues: [JobIssue(.error, "The registration holes' edge offset (\(fmt(edge))) "
                + "doesn't leave room for a pair of \(fmt(d)) holes across the material. Change the edge offset.", operation: name)])
        }
        let blockA = Registration.blocker(sideA, toolpaths: toolpathsA, radius: r, keepOuts: CAMEngine.keepOuts(sideA))
        let blockB = Registration.blocker(sideB, toolpaths: [], radius: r, keepOuts: CAMEngine.keepOuts(sideB))
        // A pair is clear when neither hole is on anything on either side. Each pair is its own mirror image, so side B's
        // holes are the same two points.
        func clear(_ t: Double) -> Bool {
            pair(t, edge: edge, axis: flip.axis, stock: stock).allSatisfy { blockA($0) == nil && blockB($0) == nil }
        }
        let margin = wrongTurnMargin * d
        let step = max(1.0, d / 2)
        let lo = edge, hi = length - edge
        // The first pair as near the start of the line as it fits, short of the middle.
        var first: Double?
        var t = lo
        while t <= length / 2 - margin / 2 + 1e-9 {
            if clear(t) { first = t; break }
            t += step
        }
        guard let t1 = first else {
            return Placement(holes: [], automatic: true, issues: [JobIssue(.error, "There's no room in the waste for the registration "
                + "holes: \(fmt(edge)) in from the edges they go along, every place is on the design, a part, a clamp or a cut. "
                + "Leave more waste round the parts, or change the edge offset.", operation: name)])
        }
        // The second as near the far end as it fits, where a wrong turn puts neither pair on a spoilboard hole: not the first
        // pair's mirror image along the line, nor its own.
        func asymmetric(_ t2: Double) -> Bool {
            abs(length - t1 - t2) >= margin && abs(length - 2 * t2) >= margin && abs(length - 2 * t1) >= margin && abs(t2 - t1) >= margin
        }
        var second: Double?
        t = hi
        while t >= t1 + margin - 1e-9 {
            if asymmetric(t) && clear(t) { second = t; break }
            t -= step
        }
        guard let t2 = second else {
            return Placement(holes: [], automatic: true, issues: [JobIssue(.error, "The registration holes only fit where a board "
                + "turned the wrong way would also go onto the dowels: the waste along the edges is free only at places that "
                + "mirror each other. Leave more waste along the edges, or place the holes by hand where a wrong turn misses "
                + "them.", operation: name)])
        }
        let holes = pair(t1, edge: edge, axis: flip.axis, stock: stock) + pair(t2, edge: edge, axis: flip.axis, stock: stock).reversed()
        return Placement(holes: holes, automatic: true, issues: [])
    }

    /// Side A's first toolpath: the holes bored to the material's thickness plus the depth into the spoilboard, plunged
    /// in pecks when the bit is the hole's size, otherwise bored in helixes (`BoreHelix.registrationHoles`). nil with an
    /// error when no bit can bore them. The bit is the one chosen, or the largest straight bit in the whole job that fits
    /// (side B's included: side A then changes to it first). `project` is side A's.
    static func bore(_ holes: [Vec2], flip: FlipSetup, project: Project, job: Project, issues: inout [JobIssue]) -> Toolpath? {
        guard !holes.isEmpty else { return nil }
        let stock = project.stock
        let depth = stock.thickness + flip.dowels.spoilboardDepth
        guard let tool = Registration.tool(flip.dowels, depth: depth, project: job, setup: "the two sides' dowel settings "
            + "(nativecam-cli flip --dowel, flip.dowels.tool)", issues: &issues) else { return nil }
        let motions = BoreHelix.registrationHoles(holes, radius: flip.dowels.radius, depth: depth, tool: tool, stock: stock, id: operation)
        var tp = Toolpath(id: operation, name: Registration.name, tool: tool, spindleRPM: tool.cutting.spindleRPM,
                          start: Vec3(holes[0], max(stock.clearanceHeight, stock.plungeHeight)), motions: motions, operationID: operation)
        if project.machine.outputArcs { tp = ArcFitter.fit(tp, for: nil, project: project) }
        return tp
    }

    /// The stop at the start of side B's file, before its first tool change. No brackets: the posts write it inside a
    /// comment.
    public static func turnMessage(_ flip: FlipSetup, stock: Stock) -> String {
        let z = stock.zZero == .materialTop ? "Re-zero Z on the new top." : "Z zero stays on the spoilboard: don't re-zero Z."
        return "Side B of 2, spindle off: turn the board over \(flip.axis.turn), the side A face down. Fit dowels in the 4 holes. "
            + "Don't zero X or Y. \(z) Then resume."
    }

    /// The header lines of a side's files (without comment marks). Each short enough for a controller's line limit.
    static func header(_ side: FlipSide, flip: FlipSetup, stock: Stock) -> [String] {
        switch side {
        case .a:
            return ["Side A of 2: bores the 4 registration holes first",
                    "After this file: turn the board over \(flip.axis.turn)",
                    "Then run side B"]
        case .b:
            return ["Side B of 2: run after side A",
                    "The board turned over \(flip.axis.turn)",
                    "Dowels through the 4 holes into the spoilboard",
                    stock.zZero == .materialTop ? "Z zero: top of side B, the face that was on the spoilboard"
                        : "Z zero: spoilboard, no re-zero needed"]
        }
    }
}
