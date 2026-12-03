import Foundation

/// The gouge gate for toolpaths on shapes derived from a 3D model (#180): a profile, pocket or drill on a model's
/// outline or slices must never cut into the model.
///
/// A derived shape keeps a clearance from the model's shadow, so by construction a flat cut over it can't touch the
/// model (`ModelSections.shadow`). This checks the toolpath itself against the model's triangles, with the bit's real
/// shape (`TriangleDropCutter`): at every sample along every cutting move (links, leads and ramps included; rapids and
/// dwells aside) the tip must be no lower than the lowest it can be without cutting the model. Samples are at most
/// `spacing` apart along a move; between two of them the bit's disc reaches past both sampled discs by at most the lens
/// h²/8R, and an arc's path past its chord by at most `arcSagitta`, so the drop is made with the bit's radius grown by
/// both: the samples then bound the whole move.
///
/// "Into the model by more than t" means the bit cuts the model even shrunk by t round its axis and lifted by t: a
/// plain vertical comparison would read a touch a micron sideways into a wall as the wall's whole height. More than
/// `errorTolerance` is an error, which `post` refuses; more than `warningTolerance`, a warning. By construction it
/// fires only on a bug, a hand-edited file or a planted gouge: it's a backstop.
enum DerivedModelCheck {
    /// Deeper into the model than this is an error, mm.
    static let errorTolerance = 0.01
    /// Deeper than this is a warning, mm.
    static let warningTolerance = 0.002
    /// Arcs are stepped finely enough that their path strays from each chord by no more than this, mm.
    static let arcSagitta = 0.0005

    /// How a toolpath kind on derived vectors is treated.
    enum Coverage: Equatable {
        /// Checked against the model, sample by sample (`worst`).
        case checked
        /// Meant to cut the part's edge (a chamfer, an edge profile): not checked, and said so.
        case edge
        /// Can't be checked (a rotary kind: derived vectors are flat): refused on derived vectors.
        case refused
    }

    /// Every flat kind is checked, apart from those whose job is to shape the part's edge; rotary kinds are refused.
    static func coverage(_ op: CAMOperation) -> Coverage {
        switch op.kind {
        case .chamfer, .edgeProfile: .edge
        case .rounding, .rotaryFinish, .rotaryRough, .turning: .refused
        case .profile, .pocket, .drill, .vcarve, .rough3D, .finish3D, .fluting, .prism, .moulding: .checked
        }
    }

    /// What a 3D roughing or finishing toolpath works to on the model's own surface, mm: its path tolerance and, where the
    /// post writes arcs, the arcs fitted to it.
    static let surfaceTolerance = 0.01

    /// The (error, warning) tolerances for `op` on `machine`, mm. A 3D roughing or finishing toolpath cuts the model's own
    /// surface (the derived shape only bounds it), so it's allowed its own path and arc-fitting tolerance on top, with no
    /// warning band; every other kind keeps clear of the model by the clearance and gets `errorTolerance` and
    /// `warningTolerance`.
    static func tolerances(_ op: CAMOperation, machine: MachineProfile) -> (error: Double, warning: Double) {
        switch op.kind {
        case .rough3D, .finish3D:
            let t = errorTolerance + surfaceTolerance + (machine.outputArcs ? machine.arcFitTolerance : 0)
            return (t, t)
        default:
            return (errorTolerance, warningTolerance)
        }
    }

    /// The worst spot of a toolpath against the model.
    struct Finding: Equatable {
        var point: Vec3
        /// How far the tip is below the lowest it may go, mm.
        var depth: Double
        var model: String
    }

    /// The command that makes derived vectors again (the app's comes with #180's last part).
    static let remake = "nativecam-cli from-model"

    /// Checks `tp` (generated for `op` from `project`, `wrapped` round a rotary blank or not) and returns the errors,
    /// warnings and notes to put on it.
    static func issues(_ tp: Toolpath, operation op: CAMOperation, project: Project, wrapped: Bool = false)
        -> (errors: [String], warnings: [String], notes: [String]) {
        let (models, orphans) = project.derivedSources(for: op)
        var errors: [String] = []
        for s in orphans {
            errors.append("“\(s.name)” was made from a 3D model that's no longer in the job (or no longer flat), so it's empty."
                          + " Make it again with \(remake), or choose other vectors.")
        }
        for s in project.vanishedDerived(for: op) {
            let model = project.sourceModel(of: s)?.name ?? "the model"
            errors.append("“\(s.name)” is no longer in “\(model)” (the model changed), so it's empty. Delete this toolpath, or take"
                          + " “\(s.name)” out of its vectors: making the shapes again with \(remake) adds what the model has now, but"
                          + " leaves this one as it is.")
        }
        guard !models.isEmpty else { return (errors, [], []) }
        let u = project.displayUnits
        // Enough digits that a depth just past the tolerance doesn't read as the tolerance itself.
        func len(_ mm: Double) -> String { "\(u.format(mm, decimals: u == .inch ? 5 : 3)) \(u.symbol)" }
        let name = models.map { "“\($0.name)”" }.joined(separator: ", ")
        switch wrapped ? .refused : coverage(op) {
        case .refused:
            errors.append("\(op.kind.label) toolpaths can't be checked against the 3D model \(name) these vectors were made from, so they"
                          + " can't cut them. Choose other vectors.")
            return (errors, [], [])
        case .edge:
            return (errors, [], ["Not checked against the 3D model \(name): \(op.kind.label) toolpaths shape the part's edge."])
        case .checked:
            break
        }
        guard !tp.isEmpty else { return (errors, [], []) }
        let (errorAt, warnAt) = tolerances(op, machine: project.machine)
        guard let bad = worst(tp, models: models, margin: errorAt) else {
            errors.append("Can't check this bit's shape (T\(tp.tool.number) \(tp.tool.name)) against the 3D model \(name) its vectors were"
                          + " made from, so it can't cut them. Choose another bit.")
            return (errors, [], [])
        }
        func at(_ f: Finding) -> String { "at X \(len(f.point.x)) Y \(len(f.point.y)) Z \(len(f.point.z))" }
        if bad.depth > 0 {
            let model = models.first { $0.name == bad.model } ?? models[0]
            let into = penetration(at: bad.point, tool: tp.tool, model: model, grow: between(tp.tool))
            errors.append("Cuts up to about \(len(into)) into the 3D model “\(bad.model)” its vectors were made from, \(at(bad)): a gouge (more"
                          + " than the \(len(errorAt)) allowed). "
                          + advice(op, onFloorsOrHoles: project.shapes(for: op).contains { $0.derived?.feature.isFloorOrHoles == true },
                                   vertexHoles: project.shapes(for: op).contains { if case .holes(_, _, _, .vertex) = $0.derived?.feature { true } else { false } }))
            return (errors, [], [])
        }
        if warnAt < errorAt, let near = worst(tp, models: models, margin: warnAt), near.depth > 0 {
            let model = models.first { $0.name == near.model } ?? models[0]
            let into = penetration(at: near.point, tool: tp.tool, model: model, grow: between(tp.tool))
            return (errors, ["Cuts up to about \(len(into)) into the 3D model “\(near.model)” its vectors were made from, \(at(near)),"
                             + " counting the \(len(between(tp.tool))) a move can stray between the check's samples: within the"
                             + " \(len(errorAt)) allowed, but past the \(len(warnAt)) it allows without saying so."], [])
        }
        return (errors, [], [])
    }

    /// What to do about a gouge by `op`, for its kind.
    static func advice(_ op: CAMOperation, onFloorsOrHoles: Bool = false, vertexHoles: Bool = false) -> String {
        // Corner reliefs cut past the corners the vectors keep round to the bit, into the model (#349).
        let reliefs: Bool = switch op.kind {
        case let .pocket(p): p.cornerRelief != nil
        case let .profile(p): p.cornerRelief != nil
        default: false
        }
        if reliefs {
            return "Turn off its corner reliefs (dogbones and T-bones): they cut past the corners, which the model's vectors keep"
                + " round to the bit's radius."
        }
        if vertexHoles, case .drill = op.kind {
            return "The holes are at the vertex size, round the facets' corners: make them again at the inscribed size"
                + " (\(remake) --hole-size inscribed)."
        }
        if onFloorsOrHoles, case .pocket = op.kind {
            return "Keep its depth following the model's floor and its allowance at 0 or more, and make the vectors again with \(remake)"
                + " rather than editing them."
        }
        if onFloorsOrHoles, case .drill = op.kind {
            return "Keep the holes' depth following the model and the bit no larger than the holes as cut, and make the vectors again"
                + " with \(remake) rather than editing them."
        }
        return switch op.kind {
        case .rough3D, .finish3D:
            "Keep its allowance at 0 or more: the model's own surface is as deep as it may go."
        case .profile:
            "Cut outside the vectors, with an allowance of 0 or more, and make them again with \(remake) rather than editing them."
        default:
            "A \(op.kind.label.lowercased()) cuts inside or along its vectors, and these only keep a clearance from the model: choose a"
                + " toolpath that stays outside them (an outside profile), with an allowance of 0 or more, or make the vectors again with"
                + " \(remake) if they were edited."
        }
    }

    /// How far a move can stray past its samples sideways, mm: the lens between two samples `spacing` apart (as `worst`
    /// takes them), and an arc's sagitta from its chords.
    static func between(_ tool: Tool, spacing: Double? = nil) -> Double {
        let r = tool.radius, h = spacing ?? min(0.25, r / 4)
        return r > 0 ? h * h / (8 * r) + arcSagitta : 0
    }

    /// How far the bit at `p`, its radius grown by `grow` (what can lie between samples), cuts into `model`: the least t
    /// for which it, shrunk by t round its axis and lifted by t, clears it. A touch sideways into a wall is the overcut
    /// into the wall, not the wall's height.
    static func penetration(at p: Vec3, tool: Tool, model: DesignShape, grow: Double = 0) -> Double {
        var tool = tool
        tool.diameter += 2 * grow
        let r = tool.radius
        var tris: [Double] = []
        model.forEachModelTriangle { a, b, c in
            let lo = Vec2(min(a.x, b.x, c.x), min(a.y, b.y, c.y)), hi = Vec2(max(a.x, b.x, c.x), max(a.y, b.y, c.y))
            guard lo.x <= p.x + r + 1, hi.x >= p.x - r - 1, lo.y <= p.y + r + 1, hi.y >= p.y - r - 1 else { return }
            tris += [a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z]
        }
        func gap(_ t: Double) -> Double {
            var shrunk = tool
            shrunk.diameter = max(1e-4, tool.diameter - 2 * t)
            guard let drop = TriangleDropCutter(tool: shrunk, allowance: 0, triangles: tris) else { return -.infinity }
            var hint: Int32 = -1
            let z = drop.z(at: Vec2(p.x, p.y), hint: &hint)
            return z.isFinite ? z - p.z - t : -.infinity
        }
        func cuts(_ t: Double) -> Bool { gap(t) > 0 }
        // Lifted by the whole vertical gap, the bit clears whatever its width: the answer is no more than that.
        let vertical = gap(0)
        guard vertical > 0 else { return 0 }
        var lo = 0.0, hi = vertical
        for _ in 0..<40 {
            let mid = (lo + hi) / 2
            if cuts(mid) { lo = mid } else { hi = mid }
        }
        return hi
    }

    /// The deepest any sample of `tp`'s cutting moves goes below where `models` hold its bit, shrunk by `margin` round
    /// its axis, less `margin`; nil when the bit's shape can't be dropped. A depth ≤ 0 means it never cuts more than
    /// `margin` into them.
    static func worst(_ tp: Toolpath, models: [DesignShape], spacing: Double? = nil, margin: Double = 0) -> Finding? {
        let r = tp.tool.radius
        guard r > margin else { return nil }
        let h = spacing ?? min(0.25, r / 4)
        var grown = tp.tool
        grown.diameter += 2 * (h * h / (8 * r) + arcSagitta - margin)
        var best = Finding(point: Vec3(0, 0, 0), depth: -.infinity, model: models[0].name)
        for model in models {
            var tris: [Double] = []
            model.forEachModelTriangle { a, b, c in tris += [a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z] }
            guard let drop = TriangleDropCutter(tool: grown, allowance: 0, triangles: tris) else { return nil }
            var hint: Int32 = -1
            func sample(_ p: Vec3) {
                let z = drop.z(at: Vec2(p.x, p.y), hint: &hint)
                guard z.isFinite else { return }
                if z - p.z - margin > best.depth { best = Finding(point: p, depth: z - p.z - margin, model: model.name) }
            }
            tp.forEachMotion { s, m in
                guard m.kind != .rapid, m.kind != .dwell else { return }
                if m.kind.isArc {
                    let a = Vec2(s.x, s.y), b = Vec2(m.end.x, m.end.y)
                    let rho = a.distance(to: m.center)
                    let a0 = atan2(a.y - m.center.y, a.x - m.center.x)
                    var a1 = atan2(b.y - m.center.y, b.x - m.center.x)
                    if m.kind == .arcCCW { while a1 <= a0 + 1e-12 { a1 += 2 * .pi } } else { while a1 >= a0 - 1e-12 { a1 -= 2 * .pi } }
                    if a.isApprox(b, tolerance: 1e-9) { a1 = a0 + (m.kind == .arcCCW ? 2 : -2) * .pi }
                    let sweep = abs(a1 - a0)
                    let byLength = rho * sweep / h
                    let bySag = rho > arcSagitta ? sweep / (2 * acos(max(-1, 1 - arcSagitta / rho))) : 1
                    let n = max(1, Int(max(byLength, bySag).rounded(.up)))
                    for k in 0...n {
                        let t = Double(k) / Double(n), ang = a0 + (a1 - a0) * t
                        let p = m.center + Vec2(cos(ang), sin(ang)) * rho
                        sample(Vec3(p.x, p.y, s.z + (m.end.z - s.z) * t))
                    }
                } else {
                    let d = Vec2(m.end.x - s.x, m.end.y - s.y).length
                    let n = max(1, Int((d / h).rounded(.up)))
                    for k in 0...n {
                        let t = Double(k) / Double(n)
                        sample(Vec3(s.x + (m.end.x - s.x) * t, s.y + (m.end.y - s.y) * t, s.z + (m.end.z - s.z) * t))
                    }
                }
            }
        }
        return best
    }
}
