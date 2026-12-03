import Foundation

/// Turned Profile toolpaths (`TurningParams`, #176): the half-profile becomes a surface of revolution
/// (`TurnedProfile.mesh`), laid along the blank with full-size stubs to both ends, which `Rotary3DRoughing` roughs (when
/// asked, with the roughing's end mill) and `Rotary3DGenerator` finishes with the operation's bit, from what the roughing
/// left. Neither generator changes: the turning passes them the cutter's range between the clearances.
///
/// The range along the blank: X 0 is the blank's chuck end and the jaw face is at `RotaryStock.jawFace`. The cutter's
/// whole width stays between the jaw face plus `chuckGap` and the blank's end less `tailstockGap`, and the profile has to
/// lie inside that too. The stubs outside the profile are part of the surface, so they're never cut, and the output is
/// checked against the range again (`envelopeError`).
public enum TurningGenerator {
    /// What a turning's surface needs that isn't in the toolpaths: the profile read, the surface placed, its warnings and
    /// the range the cutter's centre runs over for a cutter of radius `cutterRadius`.
    public struct Surface: Sendable {
        public var profile: TurnedProfile
        public var shape: DesignShape
        public var notes: [String]
        public var warnings: [String]
        /// The cutter's whole width stays inside this, mm along the blank.
        public var envelope: ClosedRange<Double>
    }

    public typealias Refusal = TurnedProfile.Refusal

    /// The turned surface of `op` among `shapes`, or why it can't be turned.
    public static func surface(op: CAMOperation, params: TurningParams, shapes: [DesignShape], stock: Stock, machine: MachineProfile? = nil,
                               tolerance: Double = 0.01, finishTolerance: Double = 0.005, units: LengthUnit = .mm,
                               inscribed: Bool = false, segments: Int? = nil) -> Result<Surface, Refusal> {
        func fmt(_ mm: Double) -> String { "\(units.format(mm)) \(units.symbol)" }
        // Positions along the blank as the G-code gives them, from X zero (#296); lengths stay lengths.
        let axis = machine.map { RotaryFrame(stock: stock, machine: $0).alignment.axisName } ?? "X"
        func at(_ x: Double) -> String { "\(axis) \(fmt(stock.workAlong(x)))" }
        guard let blank = stock.rotary else { return .failure(.init(message: "A Turned Profile needs a rotary blank.")) }
        guard let shape = shapes.first(where: { $0.id == params.profileID }) else {
            return .failure(.init(message: "Choose the turning's profile: the open vector drawn along the blank as its half-profile."))
        }
        let lines = shape.polylines(tolerance: tolerance)
        guard lines.count == 1, let line = lines.first else {
            return .failure(.init(message: "The profile '\(shape.name)' is \(lines.count) separate vectors; a Turned Profile's "
                + "profile is one open line."))
        }
        guard let grip = blank.chuckGrip else {
            return .failure(.init(message: "Enter Held in chuck (Job Setup ▸ Rotary blank) before turning: the cutter keeps its "
                + "clearance from the jaw face, which is that far along the blank."))
        }
        let profile: TurnedProfile
        do { profile = try TurnedProfile(line, stock: stock, tolerance: tolerance, units: units) } catch { return .failure(error) }
        let noTailstock = machine?.rotary?.fixtures?.noTailstock == true
        if params.tailstockGap <= 1e-9, !noTailstock {
            return .failure(.init(message: "The tailstock clearance is 0, but the rotary has a tailstock: the cutter would run to the "
                + "live centre. Give it a clearance, or tick No tailstock (Machine ▸ Rotary axis) if the blank is held in the "
                + "chuck alone."))
        }
        let near = grip + params.chuckGap, far = blank.length - params.tailstockGap
        if profile.minX < near - 1e-6 {
            return .failure(.init(message: "The profile starts at \(at(profile.minX)), \(fmt(near - profile.minX)) inside the chuck "
                + "clearance: the jaws hold the first \(fmt(grip)) of the blank, and the cutter keeps \(fmt(params.chuckGap)) clear of "
                + "the jaw face. Move the profile along the blank, or use a longer blank."))
        }
        if profile.maxX > far + 1e-6 {
            return .failure(.init(message: "The profile ends at \(at(profile.maxX)), \(fmt(profile.maxX - far)) inside the tailstock "
                + "clearance: the cutter keeps \(fmt(params.tailstockGap)) clear of the blank's end at \(fmt(blank.length)), where the "
                + "live centre is. Move the profile along the blank, or use a longer blank."))
        }
        // The finish lets a move's middle sag up to its split tolerance below the surface, and merging moves half the
        // flattening tolerance more (`Rotary3DGenerator`): the surface is grown by both.
        let dip = max(0.002, tolerance) + tolerance / 2
        let mesh = profile.mesh(blank: blank, tolerance: finishTolerance, name: "\(op.name) surface", dip: dip, inscribed: inscribed,
                                segments: segments)
        var withID = mesh
        withID.id = MouldingSweep.contentID(mesh.positions, mesh.indices)
        let spec = ModelSpec(mesh: withID, depth: 1, rotary: RotaryPlacement(alongAxis: .x))
        // The mesh runs from the blank's chuck end to its far end, so its middle is the blank's.
        let placed = DesignShape(id: withID.id, name: "\(op.name) surface", kind: .model(spec),
                                 position: Vec2(blank.length / 2, stock.height / 2))
        var notes: [String] = []
        var warnings: [String] = []
        for span in profile.surfaceSpans {
            notes.append("Left uncut from \(at(span.lowerBound)) to \(fmt(stock.workAlong(span.upperBound))), where the profile is drawn on the "
                + "blank's surface\(blank.shape == .squareBar ? " (it stays square there)" : ""); the bit passes \(fmt(TurnedProfile.aboveStock)) "
                + "clear of the blank\(blank.shape == .squareBar ? "'s corners" : "") there, so stock that much oversize isn't cut.")
        }
        // #331: the blank entered at its measured size, off the size the profile was drawn on.
        let faces = blank.shape == .squareBar ? "faces are" : "surface is"
        for m in profile.measuredSpans {
            warnings.append("The profile from \(at(m.span.lowerBound)) to \(fmt(stock.workAlong(m.span.upperBound))) is drawn "
                + "\(fmt(m.drawn)) from the axis, but the blank's \(faces) \(fmt(blank.radius)) from it: the drawing and the blank "
                + "you entered differ by \(fmt(abs(m.drawn - blank.radius))). It's read as drawn on the surface and left uncut"
                + (blank.shape == .squareBar ? " (square)" : "") + ". If it's meant to be turned, draw it more than "
                + "\(fmt(TurnedProfile.measuredSlack)) under the blank's \(blank.shape == .squareBar ? "faces" : "surface").")
        }
        for r in profile.nearFaceRuns {
            warnings.append("The profile from \(at(r.span.lowerBound)) to \(fmt(stock.workAlong(r.span.upperBound))) is drawn "
                + "\(fmt(r.drawn)) from the axis, \(fmt(blank.radius - r.drawn)) under the square bar's faces: it's turned round "
                + "there, and the corners are cut away. If it's meant to stay square, draw it on the faces, or enter the blank's "
                + "measured size.")
        }
        // A thin neck or a slender part flexes away from the cut or snaps: heuristics, to be tuned on real turnings.
        let neck = 3.0
        if profile.minRadius < neck {
            warnings.append("The profile's narrowest point is \(fmt(2 * profile.minRadius)) across: a neck under \(fmt(2 * neck)) can "
                + "snap or chatter under the cut. Take light passes there, or thicken it.")
        }
        let length = profile.maxX - profile.minX, slender = noTailstock ? 6.0 : 12.0
        if length / max(2 * profile.minRadius, 1e-6) > slender {
            warnings.append("The part is \(Int((length / (2 * profile.minRadius)).rounded())) times as long as its narrowest diameter"
                + (noTailstock ? ", held in the chuck alone" : "") + ": over \(Int(slender)):1 it can flex away from the cut. "
                + (noTailstock ? "Support it with the tailstock, or " : "") + "take lighter passes.")
        }
        return .success(Surface(profile: profile, shape: placed, notes: notes, warnings: warnings, envelope: near...far))
    }

    struct Output {
        var toolpaths: [Toolpath]
        /// The stock as the turning's roughing leaves it, for its finish and the toolpaths after it.
        var left: RadialGrid?
    }

    static func refused(_ op: CAMOperation, _ message: String, context: GenerationContext) -> Output {
        var tp = ToolpathBuilder(stock: context.stock, tool: op.tool, startXY: nil)
            .build(id: op.id, name: op.name, tool: op.tool, rpm: op.tool.cutting.spindleRPM, warnings: [])
        tp.errors = [message]
        return Output(toolpaths: [tp], left: nil)
    }

    /// A length in the job's unit and then the other one: "0.6000 in (15.240 mm)", "15.240 mm (0.6000 in)".
    static func bothUnits(_ mm: Double, _ units: LengthUnit) -> String {
        let other: LengthUnit = units == .inch ? .mm : .inch
        return "\(units.format(mm)) \(units.symbol) (\(other.format(mm)) \(other.symbol))"
    }

    static func generate(op: CAMOperation, params: TurningParams, shapes: [DesignShape], context ctx: GenerationContext) -> Output {
        let made = surface(op: op, params: params, shapes: shapes, stock: ctx.stock, machine: ctx.machine,
                           tolerance: ctx.flattenTolerance, units: ctx.units)
        let s: Surface
        switch made {
        case let .failure(refusal): return refused(op, refusal.message, context: ctx)
        case let .success(v): s = v
        }
        var out: [Toolpath] = []
        var left: RadialGrid?
        var finishCtx = ctx
        if let rough = params.roughing {
            var roughOp = op
            roughOp.tool = rough.tool
            var p = rough.params
            // A negative allowance is taken as 0 here, with the turning's own warning, not 3D rotary roughing's (#350).
            let negative = Rotary3DGenerator.negativeAllowanceWarning(p.allowance, label: "The roughing allowance",
                                                                      what: "a Turned Profile", inside: "the drawn profile",
                                                                      length: ctx.length)
            p.allowance = max(0, p.allowance)
            let r = rough.tool.radius
            p.startX = max(s.profile.minX, s.envelope.lowerBound + r)
            p.endX = min(s.profile.maxX, s.envelope.upperBound - r)
            if p.endX! <= p.startX! + 1e-6 {
                // The lengths, not where they are (#297): positions along the blank wait for #296's single X origin.
                let span = max(0, min(s.profile.maxX, s.envelope.upperBound) - max(s.profile.minX, s.envelope.lowerBound))
                return refused(op, "The profile is \(bothUnits(span, ctx.units)) long between the clearances, shorter than "
                    + "the roughing bit's \(bothUnits(rough.tool.diameter, ctx.units)) width. Rough with a narrower bit, or "
                    + "lengthen the profile.", context: ctx)
            }
            let result = Rotary3DRoughing.generate(op: roughOp, params: p, shapes: [s.shape], context: ctx)
            var tp = result.toolpath
            tp.id = VCarveGenerator.deterministicID(op.id, salt: 1)
            // Its operation's toolpath (#311): exporting part of the job, nesting, the checks and the app find it by this.
            tp.operationID = op.id
            tp.name = "\(op.name) – roughing"
            tp.warnings = (negative.map { [$0] } ?? []) + ownWarnings(tp.warnings, surface: s.shape)
            if let e = envelopeError(tp, envelope: s.envelope, units: ctx.units, along: ctx.stock.workAlong) { tp.errors = (tp.errors ?? []) + [e] }
            out.append(tp)
            if let grid = result.left {
                left = grid
                // As the engine hands a roughing's stock to the toolpaths after it.
                let between = grid.angleStep * Double(grid.initial.max() ?? 0) + 0.01
                finishCtx.rotaryMaterial = { x, a, r in grid.highest(x: x, angle: a, reach: r) + between }
            }
        }
        switch op.tool.shape {
        case .ballNose, .flatEndMill, .bullNose, .surfacing: break
        default:
            return refused(op, "A Turned Profile finishes with a ball nose (or an end mill): '\(op.tool.name)' is a "
                + "\(op.tool.shape.label.lowercased()).", context: ctx)
        }
        var finish = params.finish
        // A negative allowance would finish inside the drawing, which a turning never does: the exact guard below would
        // lift it back onto the drawing anyway. Taken as 0 here, and said (#350).
        let negative = Rotary3DGenerator.negativeAllowanceWarning(finish.allowance, label: "The finish allowance",
                                                                  what: "a Turned Profile", inside: "the drawn profile",
                                                                  length: ctx.length)
        finish.allowance = max(0, finish.allowance)
        let r = op.tool.radius
        finish.startX = max(s.profile.minX, s.envelope.lowerBound + r)
        finish.endX = min(s.profile.maxX, s.envelope.upperBound - r)
        if finish.endX! <= finish.startX! + 1e-6 {
            return refused(op, "The profile is shorter than the bit's width between the clearances.", context: ctx)
        }
        var tp = Rotary3DGenerator.generate(op: op, params: finish, shapes: [s.shape], context: finishCtx)
        if let blank = ctx.stock.rotary {
            tp = guardMoves(tp, profile: s.profile, sheetRadius: blank.topRadius, ball: op.tool.shape == .ballNose)
        }
        tp.warnings = s.warnings + (negative.map { [$0] } ?? []) + ownWarnings(tp.warnings, surface: s.shape)
        tp.notes = (tp.notes ?? []) + s.notes
        if let e = envelopeError(tp, envelope: s.envelope, units: ctx.units, along: ctx.stock.workAlong) { tp.errors = (tp.errors ?? []) + [e] }
        out.append(tp)
        return Output(toolpaths: out, left: left)
    }

    // MARK: The exact guard

    /// How far the guard keeps a re-laid move from the part, square to its surface, beyond the cutter's radius, mm: more
    /// than the spacing it re-lays the move at, so a straight piece between two of its points can't reach the part.
    static let guardMargin = 0.06
    static let guardStep = 0.05

    /// The lowest the tip of a radial cutter of radius `R` may be at station `x` so it keeps `R + margin` from the part
    /// (the drawn profile and its end faces down to the axis), exact for a surface of revolution: in the plane through
    /// the axis the cutter's section is a circle (`ball`) or a rectangle (an end mill), and off that plane the part only
    /// falls away. nil when no part is in reach.
    static func tipFloor(_ profile: TurnedProfile, x: Double, R: Double, ball: Bool, margin: Double) -> Double? {
        let outline = [Vec2(profile.minX, 0)] + profile.points + [Vec2(profile.maxX, 0)]
        let rho = R + margin
        var best: Double?
        func take(_ v: Double) { best = max(best ?? v, v) }
        for i in 1..<outline.count {
            let a = outline[i - 1], b = outline[i]
            if ball {
                // The centre's lowest height at x that keeps ρ from the segment: above its ends, or above the line.
                for v in [a, b] where abs(v.x - x) <= rho { take(v.y + (rho * rho - (v.x - x) * (v.x - x)).squareRoot() - R) }
                let d = b - a, l = d.length
                guard l > 1e-12, abs(d.x) > 1e-12 else { continue }
                var n = Vec2(-d.y / l, d.x / l)
                if n.y < 0 { n = Vec2(-n.x, -n.y) }
                // The point of the offset line at x, and where its foot falls on the segment.
                let lineY = a.y + (x - n.x * rho - a.x) * d.y / d.x + n.y * rho
                let foot = x - n.x * rho
                if foot >= min(a.x, b.x) - 1e-12, foot <= max(a.x, b.x) + 1e-12 { take(lineY - R) }
            } else {
                // An end mill's flat bottom spans x ± ρ: the highest of the segment under it.
                let lo = max(min(a.x, b.x), x - rho), hi = min(max(a.x, b.x), x + rho)
                guard lo <= hi + 1e-12 else { continue }
                func y(_ t: Double) -> Double { abs(b.x - a.x) < 1e-12 ? max(a.y, b.y) : a.y + (b.y - a.y) * (t - a.x) / (b.x - a.x) }
                take(max(y(lo), y(hi)))
            }
        }
        return best
    }

    /// The finish with every feed move checked against the drawn profile exactly (`tipFloor`). The 3D rotary finish keeps
    /// its points on or outside the turned surface and splits moves whose middle sags below it, measured toward the axis;
    /// beside a vertical wall a near-vertical move can still clip the wall's corner between two points. Each move that
    /// would come closer to the part than the cutter's radius is re-laid through points every `guardStep` mm, each lifted
    /// to keep `guardMargin` clear, so no piece between them reaches the part.
    static func guardMoves(_ tp: Toolpath, profile: TurnedProfile, sheetRadius: Double, ball: Bool) -> Toolpath {
        let R = tp.tool.radius
        var out = tp
        var motions: [Motion] = []
        motions.reserveCapacity(tp.motions.count)
        var p = tp.start
        for m in tp.motions {
            defer { p = m.end }
            guard m.kind == .feed else { motions.append(m); continue }
            let e = m.end
            let n = max(1, Int((max(abs(e.x - p.x), abs(e.z - p.z)) / guardStep).rounded(.up)))
            var dips = false
            for k in 0...n {
                let t = Double(k) / Double(n)
                let x = p.x + (e.x - p.x) * t, r = sheetRadius + p.z + (e.z - p.z) * t
                if let f = tipFloor(profile, x: x, R: R, ball: ball, margin: 0), r < f - 1e-6 { dips = true; break }
            }
            guard dips else { motions.append(m); continue }
            for k in 1...n {
                let t = Double(k) / Double(n)
                let x = p.x + (e.x - p.x) * t, y = p.y + (e.y - p.y) * t
                var r = sheetRadius + p.z + (e.z - p.z) * t
                if k < n, let f = tipFloor(profile, x: x, R: R, ball: ball, margin: guardMargin) { r = max(r, f) }
                var piece = m
                piece.end = k == n ? e : Vec3(x, y, r - sheetRadius)
                motions.append(piece)
            }
        }
        out.motions = motions
        return out
    }

    /// The 3D rotary generators' warnings that don't apply to the turning's own surface: its stubs and surface spans
    /// stand past the blank on purpose (so they're never cut), and a profile bigger than the blank is refused instead.
    static func ownWarnings(_ warnings: [String], surface: DesignShape) -> [String] {
        warnings.filter { !$0.hasPrefix("The model “\(surface.name)” is up to") && !$0.hasPrefix("The model “\(surface.name)” runs past") }
    }

    /// An error when any cutting move's cutter reaches outside `envelope` along the blank: checked on the output, so a
    /// generator that ran past its range is caught as well as a profile placed too close to an end.
    /// Positions are given as the G-code gives them (`along`, design X to X from X zero: `Stock.workAlong`).
    static func envelopeError(_ tp: Toolpath, envelope: ClosedRange<Double>, units: LengthUnit,
                              along: (Double) -> Double = { $0 }) -> String? {
        guard let ext = tp.cuttingExtents else { return nil }
        let r = tp.tool.radius
        let lo = ext.min.x - r, hi = ext.max.x + r
        guard lo < envelope.lowerBound - 1e-6 || hi > envelope.upperBound + 1e-6 else { return nil }
        func fmt(_ mm: Double) -> String { "\(units.format(mm)) \(units.symbol)" }
        return "Cuts from X \(fmt(along(lo))) to \(fmt(along(hi))) with the cutter's edge, outside the turning's clearances "
            + "(X \(fmt(along(envelope.lowerBound))) to \(fmt(along(envelope.upperBound)))): too close to the chuck's jaws or the tailstock."
    }
}

public extension Project {
    /// The turned surface of every enabled Turned Profile that can be turned, as placed 3D models on the blank (for the
    /// 3D preview before anything is cut).
    var turnedSurfaces: [DesignShape] {
        operations.compactMap { op -> DesignShape? in
            guard op.enabled, case let .turning(p) = op.kind,
                  case let .success(s) = TurningGenerator.surface(op: op, params: p, shapes: shapes(for: op), stock: stock, machine: machine)
            else { return nil }
            return s.shape
        }
    }
}
