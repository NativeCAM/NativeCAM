import Foundation

/// One solid of the spindle assembly, as the collision checks see it (#169): a cylinder on the spindle's axis, measured
/// up from the bottom face of the collet nut, which is where a bit's stickout is measured from. All lengths mm.
///
/// A box (the spindle body, the Z plate) keeps its size for drawing, and is checked as the cylinder round it
/// (`diameter`), which can only make the check stricter.
public struct SpindlePart: Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable, Identifiable {
        case nut, nose, body, mount, dustBoot
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .nut: "Collet nut"
            case .nose: "Spindle nose"
            case .body: "Spindle body"
            case .mount: "Spindle mount"
            case .dustBoot: "Dust boot"
            }
        }
    }

    public var kind: Kind
    /// Outside diameter (a box: the diameter of the cylinder round it).
    public var diameter: Double
    /// Height of its bottom above the nut's face: 0 for the nut, negative for a dust boot that hangs below it.
    public var bottom: Double
    /// How tall it is; nil when it runs up out of reach.
    public var height: Double?
    /// A box's size across X and Y, for drawing; nil for a cylinder.
    public var box: Vec2?

    public init(kind: Kind, diameter: Double, bottom: Double, height: Double? = nil, box: Vec2? = nil) {
        self.kind = kind
        self.diameter = diameter
        self.bottom = bottom
        self.height = height
        self.box = box
    }

    /// A dust boot's bristles give, so it only warns.
    public var flexible: Bool { kind == .dustBoot }

    /// The part's name in a check's message, lower case: "collet nut".
    public var noun: String { kind.label.lowercased() }
}

/// The spindle assembly from the nut up: the collet nut, the spindle's nose, its body and so on.
public struct HolderStack: Hashable, Codable, Sendable {
    /// The preset it came from or the user's name for it.
    public var name: String
    public var parts: [SpindlePart]
    /// True once the user has measured it; nil or false is a default (`MachineLayout.defaultSpindle`), and every
    /// message and the setup sheet say so.
    public var measured: Bool?

    public init(name: String, parts: [SpindlePart], measured: Bool? = nil) {
        self.name = name
        self.parts = parts
        self.measured = measured
    }

    public var isMeasured: Bool { measured == true }

    /// The name with "(default, not measured)" when it hasn't been measured.
    public var label: String { isMeasured ? name : "\(name), default, not measured" }

    /// Avid's 3 HP spindle with an ER20 nut. From Avid's drawing (Spindle-M23-2.2KW): ER20 slotted nut ø35 rounded up,
    /// with the exposed shaft, about 32 mm from the nut's face to the nose; nose ø79 × 45, rounded up to ø80 × 46; body
    /// 106 × 144.5, whose diagonal is about 179 mm.
    public static let avid3HP = HolderStack(name: "Avid 3 HP spindle, ER20 nut", parts: [
        SpindlePart(kind: .nut, diameter: 35, bottom: 0, height: 32),
        SpindlePart(kind: .nose, diameter: 80, bottom: 32, height: 46),
        SpindlePart(kind: .body, diameter: 180, bottom: 78, box: Vec2(106, 144.5)),
    ])

    /// The 3 HP with an ER20 mini nut (ø28), which reaches into narrower places.
    public static let avid3HPMini = HolderStack(name: "Avid 3 HP spindle, ER20 mini nut", parts: [
        SpindlePart(kind: .nut, diameter: 28, bottom: 0, height: 32),
        SpindlePart(kind: .nose, diameter: 80, bottom: 32, height: 46),
        SpindlePart(kind: .body, diameter: 180, bottom: 78, box: Vec2(106, 144.5)),
    ])

    /// Avid's 4 HP (Hiteco) spindle with an ER20 nut. From Avid's layout drawing (29L0498858F): nose ø75 × 46, rounded up
    /// to ø76; about 51.5 mm from the nut's tip to the nose, rounded up to 52; the body as the 3 HP's (the same base
    /// adapter).
    public static let avid4HP = HolderStack(name: "Avid 4 HP spindle, ER20 nut", parts: [
        SpindlePart(kind: .nut, diameter: 35, bottom: 0, height: 52),
        SpindlePart(kind: .nose, diameter: 76, bottom: 52, height: 46),
        SpindlePart(kind: .body, diameter: 180, bottom: 98, box: Vec2(106, 144.5)),
    ])

    public static let avid4HPMini = HolderStack(name: "Avid 4 HP spindle, ER20 mini nut", parts: [
        SpindlePart(kind: .nut, diameter: 28, bottom: 0, height: 52),
        SpindlePart(kind: .nose, diameter: 76, bottom: 52, height: 46),
        SpindlePart(kind: .body, diameter: 180, bottom: 98, box: Vec2(106, 144.5)),
    ])

    /// A trim router's collet nut only (about ø30.5 × 15 for a PorterCable 7518, rounded up). The router's body
    /// isn't known: measure it.
    public static let router = HolderStack(name: "Router, collet nut only", parts: [
        SpindlePart(kind: .nut, diameter: 31, bottom: 0, height: 15),
    ])

    public static let presets: [HolderStack] = [avid3HP, avid3HPMini, avid4HP, avid4HPMini, router]
}

/// What the collision checks know about the machine beyond the bit (#169): the spindle assembly, the clearances they
/// keep, and the heights that place the work under the gantry. nil fields are defaults (`MachineProfile.layout` nil
/// is all defaults), which aren't written to the file.
public struct MachineLayout: Hashable, Codable, Sendable {
    /// nil: the default for the machine's spindle (`defaultSpindle`).
    public var spindle: HolderStack?
    /// How close the spindle, the nut and the rotary's parts may come to anything, mm; nil = 2 mm. Closer is a
    /// warning, touching an error.
    public var clearance: Double?
    /// How close the bit's shank may come, mm; nil = 0.5 mm.
    public var shankClearance: Double?
    /// Height of the gantry beam's underside above the spoilboard, mm; nil until it's measured.
    public var gantryClearance: Double?
    /// Height of the collet nut's face above the spoilboard with Z at the top of its travel, mm; nil until it's
    /// measured. With a bit's stickout it says how high the tip can rise.
    public var nutHeightAtZTop: Double?

    public init(spindle: HolderStack? = nil, clearance: Double? = nil, shankClearance: Double? = nil,
                gantryClearance: Double? = nil, nutHeightAtZTop: Double? = nil) {
        self.spindle = spindle
        self.clearance = clearance
        self.shankClearance = shankClearance
        self.gantryClearance = gantryClearance
        self.nutHeightAtZTop = nutHeightAtZTop
    }

    public static let defaultClearance = 2.0
    public static let defaultShankClearance = 0.5

    /// The default spindle assembly for a spindle kind: Avid's 3 HP for a VFD spindle, a router's nut for a router.
    public static func defaultSpindle(for kind: SpindleKind) -> HolderStack {
        kind == .vfdSpindle ? .avid3HP : .router
    }

    public var isEmpty: Bool {
        spindle == nil && clearance == nil && shankClearance == nil && gantryClearance == nil && nutHeightAtZTop == nil
    }
}

/// The rotary axis's parts past the ends of the blank, measured from its ends along the axis and out from the axis
/// (#169). The headstock and tailstock bodies are boxes; only their tops matter to a tool coming down from above, so
/// they're checked as cylinders that reach as far from the axis as their tops. nil until measured.
public struct RotaryFixtures: Hashable, Codable, Sendable {
    /// The chuck's outside diameter (jaws included) and its length from the jaws' face to the headstock.
    public var chuckDiameter: Double?
    public var chuckLength: Double?
    /// The headstock body's top above the axis and its length along the axis past the chuck.
    public var headstockTop: Double?
    public var headstockLength: Double?
    /// True when there's no tailstock (the blank is held in the chuck alone).
    public var noTailstock: Bool?
    /// The tailstock's live centre (or quill): its diameter and how far it reaches from the tailstock to the blank.
    public var centreDiameter: Double?
    public var centreLength: Double?
    /// The tailstock body's top above the axis and its length along the axis.
    public var tailstockTop: Double?
    public var tailstockLength: Double?

    public init(chuckDiameter: Double? = nil, chuckLength: Double? = nil, headstockTop: Double? = nil, headstockLength: Double? = nil,
                noTailstock: Bool? = nil, centreDiameter: Double? = nil, centreLength: Double? = nil, tailstockTop: Double? = nil,
                tailstockLength: Double? = nil) {
        self.chuckDiameter = chuckDiameter
        self.chuckLength = chuckLength
        self.headstockTop = headstockTop
        self.headstockLength = headstockLength
        self.noTailstock = noTailstock
        self.centreDiameter = centreDiameter
        self.centreLength = centreLength
        self.tailstockTop = tailstockTop
        self.tailstockLength = tailstockLength
    }

    /// One part as a cylinder about the axis: from x0 to x1 along the blank (its chuck end at 0), out to `radius`.
    public struct Solid: Hashable, Sendable {
        public var name: String
        public var x0: Double
        public var x1: Double
        public var radius: Double
        /// A body's flat top (the headstock, the tailstock) rather than a turning cylinder (the chuck, the centre).
        public var flatTop: Bool = false
    }

    /// The parts that are measured, for a blank `length` long whose jaw face is `jawFace` along it from its chuck end
    /// (`RotaryStock.jawFace`): the chuck runs back from the jaw face, over the gripped part of the blank (#284).
    public func solids(blankLength length: Double, jawFace: Double = 0) -> [Solid] {
        var out: [Solid] = []
        let chuck = chuckLength ?? 0
        if let d = chuckDiameter, let l = chuckLength, d > 0, l > 0 {
            out.append(Solid(name: "chuck", x0: jawFace - l, x1: jawFace, radius: d / 2))
        }
        if let t = headstockTop, let l = headstockLength, t > 0, l > 0, chuckLength != nil {
            out.append(Solid(name: "headstock", x0: jawFace - chuck - l, x1: jawFace - chuck, radius: t, flatTop: true))
        }
        guard noTailstock != true else { return out }
        let gap = centreLength ?? 0
        if let d = centreDiameter, let l = centreLength, d > 0, l > 0 {
            out.append(Solid(name: "tailstock centre", x0: length, x1: length + l, radius: d / 2))
        }
        if let t = tailstockTop, let l = tailstockLength, t > 0, l > 0, centreLength != nil {
            out.append(Solid(name: "tailstock", x0: length + gap, x1: length + gap + l, radius: t, flatTop: true))
        }
        return out
    }

    /// Which parts are still to be measured, by name, for the job's checks: empty when all are.
    public var unmeasured: [String] {
        var out: [String] = []
        if chuckDiameter == nil || chuckLength == nil { out.append("chuck") }
        if headstockTop == nil || headstockLength == nil { out.append("headstock") }
        if noTailstock != true {
            if centreDiameter == nil || centreLength == nil { out.append("tailstock centre") }
            if tailstockTop == nil || tailstockLength == nil { out.append("tailstock") }
        }
        return out
    }

    public var isEmpty: Bool { self == RotaryFixtures() }
}

/// The project file format the machine layout, a tool's holder or length, and the rotary's parts need: written as
/// format 32 when any is set, so a build without the collision checks refuses the file rather than posting it
/// unchecked.
public enum MachineLayoutFormat {
    public static let version = 32
}

public extension MachineProfile {
    /// The spindle assembly the checks use: the machine's own, or the default for its spindle kind.
    var spindleStack: HolderStack { layout?.spindle ?? MachineLayout.defaultSpindle(for: spindle) }
    var collisionClearance: Double { max(0, layout?.clearance ?? MachineLayout.defaultClearance) }
    var shankClearance: Double { max(0, layout?.shankClearance ?? MachineLayout.defaultShankClearance) }

    /// The spindle assembly a tool sits in: its own holder, or the machine's.
    func holder(for tool: Tool) -> HolderStack { tool.holder ?? spindleStack }
}

public extension Tool {
    /// Format 32 once a holder, overall length or grip is set (`MachineLayoutFormat`).
    var requiredFormatVersion: Int {
        holder != nil || overallLength != nil || minimumGrip != nil ? MachineLayoutFormat.version : shape.requiredFormatVersion
    }

    /// Height of the top of the cutting edge above the tip: where the plain shank starts.
    var cuttingTop: Double {
        // Every silhouette ends at the shank: (shank, top of the flutes), then (shank, stickout).
        let s = silhouette(segments: 4)
        return max(fluteLength, s.count >= 2 ? s[s.count - 2].y : fluteLength)
    }

    /// The longest stickout the bit can give: its length less the shank it must keep in the collet. nil unless both
    /// are set.
    var longestStickout: Double? {
        guard let l = overallLength, let g = minimumGrip, l > 0 else { return nil }
        return max(0, l - g)
    }
}

public extension Project {
    /// Sets the stickout of every copy of the bit `toolID` (T `number`) in the toolpaths, their clearance and roughing
    /// tools included, to `mm`: the one-click fix a collision check offers (`JobIssue.Fix.setStickout`), applied only
    /// when the human clicks it. Returns how many copies changed.
    @discardableResult
    mutating func setStickout(tool toolID: UUID, number: Int, to mm: Double) -> Int {
        var changed = 0
        func fix(_ t: inout Tool) {
            guard t.id == toolID, t.number == number, abs(t.stickout - mm) > 1e-9 else { return }
            t.stickout = mm
            changed += 1
        }
        for i in operations.indices {
            fix(&operations[i].tool)
            switch operations[i].kind {
            case var .pocket(p):
                if var t = p.clearanceTool { fix(&t); p.clearanceTool = t; operations[i].kind = .pocket(p) }
            case var .vcarve(p):
                if var t = p.clearanceTool { fix(&t); p.clearanceTool = t; operations[i].kind = .vcarve(p) }
            case var .moulding(p):
                if var r = p.roughing { fix(&r.tool); p.roughing = r; operations[i].kind = .moulding(p) }
            case var .turning(p):
                if var r = p.roughing { fix(&r.tool); p.roughing = r; operations[i].kind = .turning(p) }
            default: break
            }
        }
        return changed
    }
}
