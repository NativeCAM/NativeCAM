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

    /// The kinds checked: those whose regions a derived shape is made for.
    static func applies(to op: CAMOperation) -> Bool {
        switch op.kind {
        case .profile, .pocket, .drill: true
        default: false
        }
    }

    /// The worst spot of a toolpath against the model.
    struct Finding: Equatable {
        var point: Vec3
        /// How far the tip is below the lowest it may go, mm.
        var depth: Double
        var model: String
    }

    /// Checks `tp` (generated for `op` from `project`) and returns the errors and warnings to put on it.
    static func issues(_ tp: Toolpath, operation op: CAMOperation, project: Project) -> (errors: [String], warnings: [String]) {
        guard applies(to: op) else { return ([], []) }
        let (models, orphans) = project.derivedSources(for: op)
        var errors: [String] = []
        for s in orphans {
            errors.append("“\(s.name)” was made from a 3D model that's no longer in the job (or no longer flat), so it's empty."
                          + " Run 2.5D from 3D Model again, or choose other vectors.")
        }
        for s in project.vanishedDerived(for: op) {
            let model = project.sourceModel(of: s)?.name ?? "the model"
            errors.append("“\(s.name)” is no longer in “\(model)” (the model changed), so it's empty. Run 2.5D from 3D Model again.")
        }
        guard !models.isEmpty, !tp.isEmpty else { return (errors, []) }
        let u = project.displayUnits
        func len(_ mm: Double) -> String { "\(u.format(mm + 0)) \(u.symbol)" }
        guard let bad = worst(tp, models: models, margin: errorTolerance) else {
            return (errors, ["Can't check this bit's shape against “\(models[0].name)”: the toolpath isn't checked for gouges into the model."])
        }
        func at(_ f: Finding) -> String { "at X \(len(f.point.x)) Y \(len(f.point.y)) Z \(len(f.point.z))" }
        if bad.depth > 0 {
            errors.append("Cuts more than \(len(errorTolerance)) into the 3D model “\(bad.model)” its vectors were made from, \(at(bad))"
                          + " (\(len(bad.depth + errorTolerance)) deep there): a gouge. Make the vectors again from the model"
                          + " (2.5D from 3D Model) rather than editing them, and keep the toolpath outside them.")
            return (errors, [])
        }
        if let near = worst(tp, models: models, margin: warningTolerance), near.depth > 0 {
            return (errors, ["Cuts up to \(len(errorTolerance)) into the 3D model “\(near.model)” its vectors were made from, \(at(near)):"
                             + " more than the \(len(warningTolerance)) the check allows without saying so."])
        }
        return (errors, [])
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
