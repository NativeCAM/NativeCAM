import Foundation

/// The edits the app makes to a two-sided job (#175): turning two sides off with side B's content kept or deleted,
/// putting new toolpaths on the side being worked on, and moving the registration holes by hand.
public extension Project {
    /// What happens to side B's shapes and toolpaths when two sides are turned off.
    enum SideBContent: Sendable {
        /// Moved to side A as they are, not mirrored. Side B's copies of side A's clamps and keep-outs, still where they
        /// were copied, go: side A has them already.
        case moveToSideA
        /// Deleted, and taken off the toolpaths that used them.
        case delete
    }

    /// Turns two sides off. Side B's shapes and toolpaths are moved to side A or deleted, as `content` says, so nothing is
    /// left on a side the job no longer has (the checks refuse that). One change, for one Undo.
    mutating func disableTwoSides(_ content: SideBContent) {
        flip = nil
        switch content {
        case .moveToSideA:
            let clampsA = shapes.filter { $0.isKeepOut && $0.flipSide == .a }
            // A side B keep-out identical to one of side A's but for its ID: the copy two sides made, never moved.
            func isCopy(_ s: DesignShape) -> Bool {
                clampsA.contains { a in
                    var c = s
                    c.id = a.id
                    c.side = nil
                    return c == a
                }
            }
            let dropped = Set(shapes.filter { $0.side == .b && $0.isKeepOut && isCopy($0) }.map(\.id))
            shapes.removeAll { dropped.contains($0.id) }
            for i in shapes.indices where shapes[i].side != nil { shapes[i].side = nil }
            for i in operations.indices {
                operations[i].shapeIDs.removeAll { dropped.contains($0) }
                if operations[i].side != nil { operations[i].side = nil }
            }
        case .delete:
            let gone = Set(shapes.filter { $0.side == .b }.map(\.id))
            shapes.removeAll { gone.contains($0.id) }
            operations.removeAll { $0.side == .b }
            for i in operations.indices where operations[i].shapeIDs.contains(where: gone.contains) {
                operations[i].shapeIDs.removeAll { gone.contains($0) }
            }
            for i in shapes.indices where shapes[i].side != nil { shapes[i].side = nil }
        }
        normalizeGroups()
    }

    /// Puts the toolpaths `ids` on `side`: what a toolpath or template added while that side is shown gets. Does nothing
    /// on a job of one side. Groups stay on one side and side A's toolpaths before side B's (`normalizeGroups`).
    mutating func putOperations(_ ids: some Collection<UUID>, on side: FlipSide) {
        guard isTwoSided else { return }
        let ids = Set(ids)
        let value: FlipSide? = side == .b ? .b : nil
        var changed = false
        for i in operations.indices where ids.contains(operations[i].id) && operations[i].side != value {
            operations[i].side = value
            changed = true
        }
        if changed { normalizeGroups() }
    }

    /// Puts the shape on `side`: a shape drawn, pasted or imported while that side is shown. Unchanged on a job of one
    /// side.
    func placedOnSide(_ shape: DesignShape, _ side: FlipSide) -> DesignShape {
        guard isTwoSided else { return shape }
        var s = shape
        s.side = side == .b ? .b : nil
        return s
    }

    /// Moves registration hole `index` (of the four, `holes`, in side A's coordinates: each pair's two holes together)
    /// to `point`: its pair's other hole follows it, mirrored across the turn line, and the other pair stays where it
    /// is. The holes are then placed by hand (`FlipSetup.holes`, one of each pair). Does nothing without two sides, or
    /// when `holes` isn't the four.
    mutating func moveRegistrationHole(_ index: Int, to point: Vec2, holes: [Vec2]) {
        guard var f = flip, holes.count == 4, holes.indices.contains(index) else { return }
        let pair = index / 2
        f.holes = (0..<2).map { k in k == pair ? point : holes[2 * k] }
        flip = f
    }

    /// Why two sides can't be cut with the rest of the job's setup (a rotary blank, tiling, several sheets), as Job Setup
    /// shows it: the checks' refusals (`FlipChecks.refusals`). Empty when nothing refuses.
    var twoSidesRefusals: [String] { FlipChecks.refusals(self).map(\.message) }

    /// Puts the registration holes back where NativeCAM places them.
    mutating func placeRegistrationHolesAutomatically() {
        guard flip?.holes != nil else { return }
        flip?.holes = nil
    }
}
