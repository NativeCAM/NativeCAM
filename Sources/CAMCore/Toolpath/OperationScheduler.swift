import Foundation

/// Reorders operations to minimize tool changes without breaking machining dependencies.
///
/// On a manual-change machine every tool change is a stop for a collet swap and a touch-off, minutes that dwarf any
/// air-time saving, so the fewest changes win and the user's order breaks ties. An operation stays after:
/// - everything inside the outline it cuts through (parts are cut free last, never finished while held by tabs; a
///   chamfer, flute, prism or edge profile on the outline itself counts as inside it). An edge profile that stays above
///   the tabs a cut-out leaves may run after it, the tabs still holding the part, so there the user's order stands,
///   and a new one is put before the cut-out,
/// - 3D roughing of the same model (when it's the finish; 3D rotary roughing before 3D rotary finishing),
/// - the toolpaths a rest toolpath rests on (`RestMachining.dependencies`), and
/// - any earlier operation whose area overlaps its own (the user's order may carry intent there).
/// Disabled operations aren't machined, so they keep their place next to the operation they followed.
///
/// An operation with a clearance tool (a rest-machined pocket, a V-carve's flat clearing) cuts with two tools, the
/// clearance tool first. Operations next to each other in the run order that share a clearance tool cut as one block:
/// all their clearing, then each its own tool in order (`blocks`). Several pockets cleared with the same 1/2" bit and
/// finished with the same 1/8" one change tools once each way, and a block never needs more changes than cutting
/// its operations one by one. The search counts changes the same way, so it can bring such operations together.
///
/// Toolpath groups (`Project.toolpathGroups`) stay whole and in the user's order: the search reorders inside each group
/// and inside each stretch of ungrouped toolpaths between them (`Project.runSegments`), never across. A dependency that
/// runs the wrong way across two of them isn't moved but reported (`Result.crossGroup`), for the user to move the group.
public enum OperationScheduler {
    public struct Result: Sendable, Equatable {
        public var order: [UUID]
        public var toolChangesBefore: Int
        public var toolChangesAfter: Int
        /// Operations the current order runs too late: after the cut that frees their part (`freedBy`) or, for a
        /// 3D finish, before its roughing.
        public var outOfOrder: [Late]
        /// Dependencies that run the wrong way across groups (or a group and the ungrouped toolpaths round it): the
        /// search keeps groups in the user's order, so it doesn't fix them. Empty without groups.
        public var crossGroup: [Late] = []
        public var changed: Bool { toolChangesAfter < toolChangesBefore || !outOfOrder.isEmpty }

        public struct Late: Sendable, Equatable {
            public var operation: UUID
            /// The operation it has to come before.
            public var mustPrecede: UUID
        }
    }

    /// Exact search is used up to this many enabled operations; beyond it a greedy same-tool-first pass.
    static let exactLimit = 18

    public static func optimize(_ project: Project) -> Result {
        let ops = project.operations
        let enabled = ops.indices.filter { ops[$0].enabled }
        let m = enabled.count
        // Per-shape boxes grown by the tool radius (the area the operation can touch), on the shape's sheet: boxes on
        // different sheets of a nested job never meet.
        let boxes: [[Area]] = enabled.map { Self.boxes(ops[$0], in: project) }
        let parts: [[Area]] = enabled.map { Self.part(ops[$0], in: project) }
        func cutsThrough(_ op: CAMOperation) -> Bool { Self.cutsThrough(op, in: project) }
        func heldByTabs(_ edge: CAMOperation, _ cutOut: CAMOperation) -> Bool { Self.heldByTabs(edge, cutOut, in: project) }
        func inside(_ inner: [Area], _ outer: [Area]) -> Bool { Self.inside(inner, outer) }
        func overlaps(_ a: [Area], _ b: [Area]) -> Bool {
            a.contains { r in b.contains { $0.sheet == r.sheet && $0.rect.intersects(r.rect) } }
        }
        /// A 3D roughing (flat or rotary) that has to come before a finish of the same model.
        func roughs(_ a: CAMOperation, before b: CAMOperation) -> Bool {
            guard !Set(a.shapeIDs).isDisjoint(with: b.shapeIDs) else { return false }
            switch (a.kind, b.kind) {
            case (.rough3D, .finish3D), (.rotaryRough, .rotaryFinish): return true
            default: return false
            }
        }
        // What each rest toolpath rests on (`RestMachining.dependencies`).
        let restsOn: [Set<UUID>] = enabled.map { Set(RestMachining.dependencies(of: ops[$0], in: project)) }
        // The run each operation is in (a group, or ungrouped toolpaths between groups): runs keep their order.
        let segmentOf = project.runSegments
        let segment = enabled.map { segmentOf[$0] }
        var crossGroup: [Result.Late] = []
        // before[j]: bit mask of the operations that must come before j (indices into `enabled`).
        // Hard rules first (machining dependencies), then the user's order wherever areas overlap.
        var before = [UInt64](repeating: 0, count: m)
        var late: [Result.Late] = []
        for j in 0..<m {
            for i in 0..<m where i != j {
                let a = ops[enabled[i]], b = ops[enabled[j]]
                let aFreesB = cutsThrough(a) && inside(parts[j], boxes[i]) && !heldByTabs(b, a)
                // Each frees the other (a 3D toolpath to the bottom round a part and the part's cut-out): whichever runs
                // first frees it, so neither order is safe and the user's stands.
                let both = aFreesB && cutsThrough(b) && inside(parts[i], boxes[j]) && !heldByTabs(a, b)
                var hard = false
                if cutsThrough(b), inside(parts[i], boxes[j]), !aFreesB, !heldByTabs(a, b) {
                    hard = true
                } else if roughs(a, before: b) {
                    hard = true
                } else if restsOn[j].contains(a.id) {
                    // A rest toolpath after what it rests on.
                    hard = true
                } else if !a.kind.needsShapes, b.kind.needsShapes {
                    // Rounding turns the blank down before anything is cut on it.
                    hard = true
                } else if i < j, !aFreesB || both, !roughs(b, before: a), !restsOn[i].contains(b.id), overlaps(boxes[i], boxes[j]) {
                    before[j] |= 1 << UInt64(i)
                }
                if segment[i] != segment[j] {
                    // Across runs only the runs' order counts; a dependency against it is reported, not fixed.
                    if segment[i] < segment[j] { before[j] |= 1 << UInt64(i) }
                    if hard, segment[i] > segment[j] { crossGroup.append(.init(operation: a.id, mustPrecede: b.id)) }
                    continue
                }
                if hard {
                    before[j] |= 1 << UInt64(i)
                    if i > j { late.append(.init(operation: a.id, mustPrecede: b.id)) }
                }
            }
        }
        let tools = enabled.map { Tools(clearance: ops[$0].clearanceTool?.number, own: ops[$0].tool.number,
                                        detail: ops[$0].detailTool?.number) }
        let original = Array(0..<m)
        let scheduled = m <= exactLimit ? exact(before: before, tools: tools) : greedy(before: before, tools: tools)
        let changesBefore = changes(original, tools)
        let changesAfter = scheduled.map { changes($0, tools) } ?? changesBefore
        // Take the new order when it fixes a dependency or saves a change; never make things worse
        // (and leave the order alone when constraints contradict each other).
        let better = scheduled.map { !late.isEmpty || changes($0, tools) < changesBefore } ?? false
        let pick = better ? scheduled! : original
        if !better { late = [] }

        // Re-insert disabled operations right after the operation they followed in their run (those at a run's start
        // at its start), so a group keeps its turned-off members.
        var order: [UUID] = []
        var k = 0
        for run in Set(segmentOf).sorted() {
            var t = segmentOf.firstIndex(of: run)!
            while t < ops.count, segmentOf[t] == run, !ops[t].enabled { order.append(ops[t].id); t += 1 }
            while k < pick.count, segment[pick[k]] == run {
                let idx = enabled[pick[k]]
                order.append(ops[idx].id)
                t = idx + 1
                while t < ops.count, segmentOf[t] == run, !ops[t].enabled { order.append(ops[t].id); t += 1 }
                k += 1
            }
        }
        return Result(order: order, toolChangesBefore: changesBefore,
                      toolChangesAfter: better ? changesAfter : changesBefore, outOfOrder: late, crossGroup: crossGroup)
    }

    /// Whether an edge profile `depth` deep (its tip below the material top) stays above the tabs `cutOut` leaves: a
    /// profile with tabs whose tops are at least that deep. Tabs are at the bottom of the cut, so a top-edge profile
    /// normally clears them.
    public static func clearsTabs(_ depth: Double, of cutOut: CAMOperation, in project: Project) -> Bool {
        guard case let .profile(p) = cutOut.kind, PartHold.holdsPart(cutOut, in: project) else { return false }
        return depth <= tabTop(p) + 1e-6
    }

    /// How far below the material top a profile's tabs reach up to, mm.
    public static func tabTop(_ p: ProfileParams) -> Double { p.depth.cutDepth - p.tabs.thickness }

    /// A box on one sheet of the job.
    struct Area {
        var sheet: Int
        var rect: Rect2
    }

    // MARK: Which cut frees which part

    /// An operation's shapes' boxes, grown by `grow`, on each shape's sheet: boxes on different sheets of a nested job
    /// never meet.
    static func areas(_ op: CAMOperation, grow: Double, in project: Project) -> [Area] {
        project.shapes(for: op).compactMap { shape in
            let b = shape.bounds
            return b.isEmpty ? nil : Area(sheet: project.sheetIndex(of: shape), rect: b.insetBy(-grow))
        }
    }

    /// The area an operation can touch: its shapes' boxes grown by the tool's radius.
    static func boxes(_ op: CAMOperation, in project: Project) -> [Area] { areas(op, grow: op.tool.radius, in: project) }

    /// The part an operation works on, for whether a cut-out frees it: its area, but a chamfer, flute or prism shapes the
    /// part drawn, however wide its V-bit (a chamfer on a part's outline comes before its cut-out).
    static func part(_ op: CAMOperation, in project: Project) -> [Area] {
        op.kind.followsVectors ? areas(op, grow: 0, in: project) : boxes(op, in: project)
    }

    /// Whether `op` reaches the material's bottom, freeing what it cuts round: a profile, a pocket's islands, and a 3D
    /// toolpath cutting round its model down to its base there. A 3D toolpath a tabbed cut-out holds stops above the
    /// tabs (`PartHold`), so it frees nothing; one that can't be held is an error in the checks, and is kept after what
    /// it would free here too. On rotary stock a profile to the full thickness only reaches the axis, and the blank stays
    /// in the chuck.
    static func cutsThrough(_ op: CAMOperation, in project: Project) -> Bool {
        guard project.stock.rotary == nil else { return false }
        let thickness = project.stock.thickness
        switch op.kind {
        case let .profile(p): return p.depth.cutDepth >= thickness - 0.01
        case let .pocket(p): return p.depth.cutDepth >= thickness - 0.01
        case .rough3D, .finish3D:
            guard PartHold.reachesBottom(op, in: project) else { return false }
            return PartHold.hold(for: op, in: project)?.possible != true
        default: return false
        }
    }

    /// An edge profile on a part a cut-out leaves on tabs, clear of them: the tabs still hold the part after the cut-out,
    /// so the edge profile may run on either side of it (the user's order stands).
    static func heldByTabs(_ edge: CAMOperation, _ cutOut: CAMOperation, in project: Project) -> Bool {
        guard case let .edgeProfile(e) = edge.kind else { return false }
        return clearsTabs(e.depth(for: edge.tool), of: cutOut, in: project)
    }

    static func inside(_ inner: [Area], _ outer: [Area]) -> Bool {
        !inner.isEmpty && inner.allSatisfy { r in
            outer.contains { $0.sheet == r.sheet && $0.rect.contains(r.rect.min, tolerance: 1e-6) && $0.rect.contains(r.rect.max, tolerance: 1e-6) }
        }
    }

    /// Whether `cut` frees the part `op` works on (so `op` has to run before it): `cut` reaches the material's bottom
    /// round an area holding all of `op`'s part, and doesn't leave it on tabs `op` stays clear of (#345). The rule
    /// `optimize` keeps.
    public static func frees(_ cut: CAMOperation, _ op: CAMOperation, in project: Project) -> Bool {
        cut.id != op.id && cut.enabled && cutsThrough(cut, in: project) && inside(part(op, in: project), boxes(cut, in: project))
            && !heldByTabs(op, cut, in: project)
    }

    /// The tool numbers an operation cuts with: its clearance tool's (if any), its own, then a V-carve's detail V-bit's
    /// (if any).
    struct Tools: Hashable {
        var clearance: Int?
        var own: Int
        var detail: Int? = nil

        /// The block this operation joins its neighbours in: nil when it cuts on its own.
        var block: BlockKey? { BlockKey(clearance: clearance, detail: detail) }
    }

    /// What neighbours share to cut as one block (`blocks`): the clearance tool and the detail V-bit, by number. nil
    /// (from the initialisers) when an operation has neither and cuts on its own.
    public struct BlockKey: Hashable, Sendable {
        public var clearance: Int?
        public var detail: Int?

        public init?(clearance: Int?, detail: Int?) {
            guard clearance != nil || detail != nil else { return nil }
            self.clearance = clearance
            self.detail = detail
        }

        public init?(_ op: CAMOperation) { self.init(clearance: op.clearanceTool?.number, detail: op.detailTool?.number) }
    }

    /// Where a run order stands: the tool in the spindle once the open block's own tools are cut (-1 before the first),
    /// and the open block (nil when the last operation has none). The block's detail V-bit comes after all its own tools,
    /// when the block closes.
    struct State: Hashable {
        var tool = -1
        var block: BlockKey?
    }

    /// Tool changes for cutting an operation with `t` next, and the state after it. Joining the open block (the same
    /// clearance tool and detail V-bit) slips its clearing in with the block's others, and its detail pass with theirs,
    /// so only its own tool can add a change. Starting another closes the open block, cutting its detail passes.
    static func step(_ s: State, _ t: Tools) -> (changes: Int, state: State) {
        func change(_ a: Int, _ b: Int) -> Int { a >= 0 && a != b ? 1 : 0 }
        let key = t.block
        if let key, s.block == key { return (change(s.tool, t.own), State(tool: t.own, block: key)) }
        var (total, tool) = close(s)
        if let c = t.clearance { total += change(tool, c); tool = c }
        return (total + change(tool, t.own), State(tool: t.own, block: key))
    }

    /// Tool changes to close the open block (its detail passes), and the tool in the spindle after.
    static func close(_ s: State) -> (changes: Int, tool: Int) {
        guard let d = s.block?.detail else { return (0, s.tool) }
        return (s.tool >= 0 && s.tool != d ? 1 : 0, d)
    }

    /// The order operations cut in, given each one's block key (nil for none), in run order: runs of neighbours sharing
    /// a key form a block that cuts all its clearing first and all its detail passes last; each other operation is a
    /// block of its own.
    public static func blocks<Key: Equatable>(_ keys: [Key?]) -> [[Int]] { group(keys) }

    /// `blocks` by clearance tool number alone.
    public static func blocks(_ clearance: [Int?]) -> [[Int]] { group(clearance) }

    private static func group<Key: Equatable>(_ keys: [Key?]) -> [[Int]] {
        var out: [[Int]] = []
        for (k, c) in keys.enumerated() {
            if let c, let last = out.last?.last, keys[last] == c { out[out.count - 1].append(k) } else { out.append([k]) }
        }
        return out
    }

    static func changes(_ seq: [Int], _ tools: [Tools]) -> Int {
        var state = State(), total = 0
        for k in seq {
            let (c, next) = step(state, tools[k])
            total += c
            state = next
        }
        return total + close(state).changes
    }

    /// Fewest tool changes over all orders that respect `before`; among those, the one closest to the user's order
    /// (lexicographically smallest). Memoized over (done set, state).
    static func exact(before: [UInt64], tools: [Tools]) -> [Int]? {
        let m = before.count
        guard m > 0 else { return [] }
        let full: UInt64 = m == 64 ? .max : (1 << UInt64(m)) - 1
        struct Key: Hashable { var done: UInt64; var state: State }
        var memo: [Key: Int] = [:]
        func cost(_ done: UInt64, _ state: State) -> Int {
            if done == full { return close(state).changes }
            let key = Key(done: done, state: state)
            if let c = memo[key] { return c }
            var best = Int.max
            for k in 0..<m where done & (1 << UInt64(k)) == 0 && before[k] & ~done == 0 {
                let (step, next) = step(state, tools[k])
                let rest = cost(done | (1 << UInt64(k)), next)
                if rest != .max { best = min(best, step + rest) }
            }
            memo[key] = best
            return best
        }
        guard cost(0, State()) != .max else { return nil }
        var seq: [Int] = []
        var done: UInt64 = 0, state = State()
        while done != full {
            let target = cost(done, state)
            guard let k = (0..<m).first(where: { k in
                let (c, next) = step(state, tools[k])
                return done & (1 << UInt64(k)) == 0 && before[k] & ~done == 0 && c + cost(done | (1 << UInt64(k)), next) == target
            }) else { return nil }
            seq.append(k)
            done |= 1 << UInt64(k)
            state = step(state, tools[k]).state
        }
        return seq
    }

    /// Stable topological order that takes whatever adds no tool change first (for very long job lists).
    static func greedy(before: [UInt64], tools: [Tools]) -> [Int]? {
        let m = before.count
        guard m <= 64 else { return nil }
        var done: UInt64 = 0
        var seq: [Int] = []
        var state = State()
        while seq.count < m {
            let ready = (0..<m).filter { done & (1 << UInt64($0)) == 0 && before[$0] & ~done == 0 }
            guard let first = ready.first else { return nil }
            let k = ready.first { step(state, tools[$0]).changes == 0 } ?? first
            seq.append(k)
            done |= 1 << UInt64(k)
            state = step(state, tools[k]).state
        }
        return seq
    }
}

public extension Project {
    /// Adds a new operation to the run order: at the end, except an edge profile, which goes just before the first
    /// profile that cuts one of its parts out (inside or outside, on the same shapes), so the part is still held while
    /// its edge is shaped. Returns where it went.
    @discardableResult
    mutating func addOperation(_ op: CAMOperation) -> Int {
        if op.kind.isEdgeProfile, let k = operations.firstIndex(where: { other in
            guard case let .profile(p) = other.kind, p.side != .on else { return false }
            return !Set(other.shapeIDs).isDisjoint(with: op.shapeIDs)
        }) {
            operations.insert(op, at: k)
            return k
        }
        operations.append(op)
        // Never after the cut that frees its part (#345).
        placeBeforeFreeingCuts([op.id])
        return operations.firstIndex { $0.id == op.id } ?? operations.count - 1
    }

    /// Moves each of `ids`, toolpaths just added, to just before the earliest other toolpath that frees its part
    /// (`OperationScheduler.frees`), so nothing NativeCAM adds runs after the cut-out that frees its part (#345). A group
    /// whose members are all new moves whole; a freeing toolpath in a group the added one isn't in is passed before its
    /// group's first member, so no group is split. Toolpaths nothing frees, and the order among the new ones, stay.
    mutating func placeBeforeFreeingCuts(_ ids: [UUID]) {
        let new = Set(ids)
        var placed = Set<UUID>()
        for id in ids where !placed.contains(id) {
            guard let op = operations.first(where: { $0.id == id }) else { continue }
            // The unit that moves: the toolpath, or its whole group when every member is new.
            var unit = [id]
            if let g = op.groupID {
                let members = operations.filter { $0.groupID == g }.map(\.id)
                if members.allSatisfy(new.contains) { unit = members }
            }
            placed.formUnion(unit)
            guard let first = operations.firstIndex(where: { unit.contains($0.id) }) else { continue }
            let unitOps = operations.filter { unit.contains($0.id) }
            guard let f = operations.indices.first(where: { i in
                i < first && !new.contains(operations[i].id) && unitOps.contains { OperationScheduler.frees(operations[i], $0, in: self) }
            }) else { continue }
            var at = f
            if let g = operations[f].groupID, !unitOps.contains(where: { $0.groupID == g }) {
                at = operations.firstIndex { $0.groupID == g } ?? f
            }
            var ops = operations
            ops.removeAll { unit.contains($0.id) }
            ops.insert(contentsOf: unitOps, at: at)
            operations = ops
        }
        normalizeGroups()
    }

    /// Puts the operations in the given order (ids not listed keep their relative order at the end).
    mutating func applyRunOrder(_ ids: [UUID]) {
        let rank = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let indexed = operations.enumerated().map { (rank[$1.id] ?? ids.count + $0, $1) }
        operations = indexed.sorted { $0.0 < $1.0 }.map(\.1)
    }
}

/// When an operation's toolpath is cut within its block (`OperationScheduler.blocks`): clearing with a larger tool
/// first, then the operation's own tool, then a V-carve's detail V-bit (#177), which must follow its main bit's walls.
enum CutPhase: Hashable, Sendable {
    case clearing, own, detail

    /// The phase of a toolpath `operation` generated: its own ID is its own tool's, the detail toolpath's is
    /// `VCarveGenerator.deterministicID(_, salt: 2)`, and any other is clearing.
    static func of(_ tp: Toolpath, operation: UUID) -> CutPhase {
        if tp.id == operation { return .own }
        return tp.id == VCarveGenerator.deterministicID(operation, salt: 2) ? .detail : .clearing
    }
}
