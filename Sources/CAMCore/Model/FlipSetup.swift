import Foundation

/// Two-sided (flip) machining (#175): one job cut on both faces of the board. Side A is cut first, with the board as it
/// lies; then the board is turned over onto dowels in the registration holes side A bored, and side B is cut.
///
/// Side B's shapes and toolpaths are real shapes and toolpaths stored in **side B's own frame**: the board as seen from
/// above once it's turned over, which is what the machine sees. Side B is generated from them (`Project.sideProject`),
/// never by transforming side A's G-code. The one place the two frames meet is `map`, which takes a point of one side
/// to the same point of the board seen from the other: the ghost of the other side and Copy to Other Side use it, and
/// so do the checks that look through the board.
///
/// The board is turned over about the middle of the nominal material, so it lands on its own footprint and the XY zero
/// (G54) doesn't change: no G55, no work-offset word in the post.
public struct FlipSetup: Hashable, Codable, Sendable {
    /// How the board turns over.
    public enum Axis: String, Hashable, Codable, Sendable, CaseIterable, Identifiable {
        /// Top to bottom, about a line along X through the middle: (x, y) → (x, H − y).
        case aboutX
        /// Left to right, about a line along Y through the middle: (x, y) → (W − x, y).
        case aboutY
        public var id: String { rawValue }

        /// "top to bottom, about X". No brackets: the posts write it inside a comment.
        public var turn: String { self == .aboutX ? "top to bottom, about X" : "left to right, about Y" }
    }

    /// The format that adds a second side (`Project.flip`, `DesignShape.side`, `CAMOperation.side`). An older build
    /// would ignore them and cut side B's shapes on side A's face.
    public static let formatVersion = 33

    /// How far the dowel holes may go into the spoilboard by default, mm. Owner question: the spoilboard's thickness
    /// isn't known yet, so the limit stays at the default depth until it is.
    public static let defaultSpoilboardLimit = 0.25.inch

    public var axis: Axis
    /// The dowel holes: diameter, the bit (nil = the job's largest straight bit that fits), how far into the spoilboard
    /// and the edge offset. The same settings as tiling's registration holes.
    public var dowels: RegistrationHoles
    /// One hole of each pair, in side A's coordinates, placed by hand; the other is its `map`. nil = placed
    /// automatically (`FlipRegistration.place`).
    public var holes: [Vec2]?
    /// How deep the dowel holes may go into the spoilboard before it's an error, mm; nil = `defaultSpoilboardLimit`.
    public var spoilboardLimit: Double?
    /// Whether the board's thickness was measured (the 3D split, phase 2, needs it). Not used yet.
    public var measuredThickness: Bool?
    /// How close the two sides' cuts may come to meeting through the board before it's a warning, mm: a board thinner
    /// than its nominal thickness by this much would have a hole there. nil = `defaultThicknessTolerance`.
    public var thicknessTolerance: Double?

    public init(axis: Axis = .aboutX, dowels: RegistrationHoles = RegistrationHoles(), holes: [Vec2]? = nil,
                spoilboardLimit: Double? = nil) {
        self.axis = axis
        self.dowels = dowels
        self.holes = holes
        self.spoilboardLimit = spoilboardLimit
    }

    /// The deepest the holes may go into the spoilboard, mm.
    public var holeLimit: Double { spoilboardLimit ?? Self.defaultSpoilboardLimit }

    /// The meeting tolerance when none is set, mm: 0.02" in inches, 0.5 mm in millimetres.
    public static func defaultThicknessTolerance(units: LengthUnit) -> Double { units == .inch ? 0.02.inch : 0.5 }

    /// The meeting tolerance, mm (`thicknessTolerance`, or the default for `units`).
    public func meetingTolerance(units: LengthUnit) -> Double { thicknessTolerance ?? Self.defaultThicknessTolerance(units: units) }

    /// The one map between the sides: a point of one side to the same point of the board seen from the other. Its own
    /// inverse (an involution): `map(map(p))` is `p` again, to within a rounding of the last bit.
    public func map(_ p: Vec2, stock: Stock) -> Vec2 { mirrorLine(stock: stock).reflect(p) }

    /// The line the board turns over about, through the middle of the material.
    public func mirrorLine(stock: Stock) -> MirrorLine {
        axis == .aboutX ? MirrorLine(.horizontal, at: stock.height / 2) : MirrorLine(.vertical, at: stock.width / 2)
    }
}

/// Which face of a two-sided job a shape or toolpath belongs to.
public enum FlipSide: String, Hashable, Codable, Sendable, CaseIterable, Identifiable {
    /// The face up first (the board as it lies). nil means this side.
    case a
    /// The face up once the board is turned over.
    case b
    public var id: String { rawValue }

    public var label: String { self == .a ? "A" : "B" }
    public var other: FlipSide { self == .a ? .b : .a }
}

public extension DesignShape {
    /// The side the shape is on (nil = A).
    var flipSide: FlipSide { side ?? .a }
}

public extension CAMOperation {
    /// The side the toolpath cuts (nil = A).
    var flipSide: FlipSide { side ?? .a }
}

public extension Project {
    /// Whether the job is cut on two sides.
    var isTwoSided: Bool { flip != nil }

    /// Whether anything is on side B: shapes or toolpaths. With two sides off it's refused (`FlipChecks`).
    var usesSideB: Bool { shapes.contains { $0.side == .b } || operations.contains { $0.side == .b } }

    /// " - side A of 2".
    static func sideSuffix(_ side: FlipSide) -> String { " - side \(side.label) of 2" }

    /// One side as a job of its own, as its file is posted: the stock, that side's shapes (keep-outs included: clamps
    /// are physical, so they're per side and never mirrored) and that side's toolpaths, with two sides off. Side B also
    /// gets a keep-out over each dowel (`dowels`, in side B's coordinates), so its links go over the dowels at safe Z.
    func sideProject(_ side: FlipSide, dowels: [Vec2] = [], dowelRadius: Double = 0) -> Project {
        var p = self
        p.flip = nil
        p.shapes = shapes.filter { $0.flipSide == side }.map { s in
            var s = s
            s.side = nil
            return s
        }
        if side == .b {
            for (i, d) in dowels.enumerated() {
                var s = DesignShape(id: FlipRegistration.dowelID(i), name: "Dowel \(i + 1)", kind: .circle(radius: dowelRadius + 0.5),
                                    position: d, layer: "Dowels")
                // Links go over the dowels at safe Z: their length isn't known (owner question), so the keep-out says
                // nothing about their height and the links take the clearance height, as tiling's do.
                s.keepOutHeight = 0
                p.shapes.append(s)
            }
        }
        p.operations = operations.filter { $0.flipSide == side }.map { op in
            var o = op
            o.side = nil
            return o
        }
        p.toolpathGroups = toolpathGroups.filter { g in p.operations.contains { $0.groupID == g.id } }
        p.name = (name.isEmpty ? "Untitled" : name) + Project.sideSuffix(side)
        return p
    }

    /// Turns two sides on, about `axis`: side B gets a copy of each of side A's clamps and keep-outs at the same place on
    /// the machine (they're physical, so they aren't mirrored), which can then be moved there.
    mutating func enableTwoSides(axis: FlipSetup.Axis, dowels: RegistrationHoles = RegistrationHoles()) {
        let had = flip != nil
        flip = FlipSetup(axis: axis, dowels: dowels)
        guard !had else { return }
        let clamps = shapes.filter { $0.isKeepOut && $0.flipSide == .a }
        for c in clamps {
            var copy = c
            copy.id = UUID()
            copy.side = .b
            shapes.append(copy)
        }
    }

    /// Copies `ids` to the other side of the board, each where it lines up through the board (`FlipSetup.map`), with new
    /// IDs, and returns the copies' IDs. Text reads the right way from the back unless `text` is `.mirrorImage`. 3D
    /// models and spirals can't be mirrored and are skipped. Needs two sides on.
    @discardableResult
    mutating func copyToOtherSide(_ ids: [UUID], text: DesignShape.MirroredText = .readable) -> [(from: UUID, to: UUID)] {
        guard let flip else { return [] }
        let line = flip.mirrorLine(stock: stock)
        var made: [(UUID, UUID)] = []
        for id in ids {
            guard let s = shape(id: id), let m = s.mirrored(across: line, text: text) else { continue }
            var copy = m.shape
            copy.side = s.flipSide == .a ? .b : nil
            copy.name = s.name + (text == .mirrorImage && { if case .text = s.kind { true } else { false } }() ? " (mirrored)" : "")
            shapes.append(copy)
            made.append((id, copy.id))
        }
        return made
    }

    /// The side groups' toolpaths need: every group's members on one side, side A's toolpaths before side B's. A group
    /// with toolpaths on both sides is split, its side B members moving to a group of their own. Called by
    /// `normalizeGroups()`; does nothing when nothing is on side B.
    internal mutating func keepSidesApart() {
        guard operations.contains(where: { $0.side == .b }) else { return }
        var ops = operations
        var groups = toolpathGroups
        for g in groups {
            let members = ops.filter { $0.groupID == g.id }
            guard members.contains(where: { $0.flipSide == .a }), members.contains(where: { $0.flipSide == .b }) else { continue }
            let split = ToolpathGroup(id: FlipRegistration.splitGroupID(g.id), name: g.name + " (side B)")
            if !groups.contains(where: { $0.id == split.id }) { groups.append(split) }
            for i in ops.indices where ops[i].groupID == g.id && ops[i].flipSide == .b { ops[i].groupID = split.id }
        }
        ops = ops.filter { $0.flipSide == .a } + ops.filter { $0.flipSide == .b }
        if groups != toolpathGroups { toolpathGroups = groups }
        if ops != operations { operations = ops }
    }
}
