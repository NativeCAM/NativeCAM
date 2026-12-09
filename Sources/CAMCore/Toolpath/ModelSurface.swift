import Foundation

/// The surface of a 3D model a toolpath's depth follows (`SurfaceFollow`): flutes (#91), cuts on the line (#170) and,
/// later, V-carves. It's the tool-tip height (sheet Z) at which the toolpath's own bit just touches the model, from the
/// exact drop-cutter (`TriangleDropCutter`) on a flat job, or the rotary one (`RotaryDropCutter`) on a wrapped rotary
/// job, where sheet Y is the angle round the blank and Z the distance out from the wrap radius. Probes with no width
/// (`flatProbe`, `rotaryProbe`) say where the bit's centre is over the model's footprint.
///
/// A tip at `z(at:)` − d puts every point of the bit at most d below the model, measured straight down (on a wrapped
/// job, towards the axis), and exactly d at the contact: the bit lay on the model everywhere before it was lowered. So
/// depth is always measured from the surface the bit actually reaches, never from its centre point.
struct ModelSurface: Sendable {
    let name: String
    let flat: TriangleDropCutter?
    let rotary: RotaryDropCutter?
    let flatProbe: TriangleDropCutter?
    let rotaryProbe: RotaryDropCutter?
    /// Wrapped jobs: the sheet's radius (its Z = 0) and the line across the sheet that's on top at A0.
    let top: Double, centreY: Double

    /// Tip Z at `p` on the sheet, or -infinity where the bit doesn't reach the model.
    func z(at p: Vec2, hint: inout Int32) -> Double {
        if let flat { return flat.z(at: p, hint: &hint) }
        guard let rotary else { return -.infinity }
        let r = rotary.tipRadius(x: p.x, angle: (p.y - centreY) / top, hint: &hint)
        return r.isFinite ? r - top : -.infinity
    }

    func z(at p: Vec2) -> Double {
        var hint: Int32 = -1
        return z(at: p, hint: &hint)
    }

    /// Whether `p` on the sheet is over the model's footprint: a vertical line through it (on a wrapped job, a ray
    /// from the axis) meets the model.
    func over(_ p: Vec2, hint: inout Int32) -> Bool {
        if let flatProbe { return flatProbe.z(at: p, hint: &hint).isFinite }
        guard let rotaryProbe else { return false }
        return rotaryProbe.tipRadius(x: p.x, angle: (p.y - centreY) / top, hint: &hint).isFinite
    }

    func over(_ p: Vec2) -> Bool {
        var hint: Int32 = -1
        return over(p, hint: &hint)
    }

    /// A flat job: the model's own surface straight under `p` (design Z), or -infinity off its footprint.
    func modelZ(at p: Vec2, hint: inout Int32) -> Double {
        flatProbe?.z(at: p, hint: &hint) ?? -.infinity
    }

    /// A wrapped job: how far the model's surface is from the axis at station `x`, the blank turned to `angle`
    /// (radians), or -infinity where a ray from the axis there misses it.
    func modelRadius(x: Double, angle: Double, hint: inout Int32) -> Double {
        rotaryProbe?.tipRadius(x: x, angle: angle, hint: &hint) ?? -.infinity
    }

    /// Why a toolpath can't follow the model it's set to.
    struct Refusal: Error, Equatable {
        let message: String
    }

    /// How the refusals name the toolpath: "these flutes follow" / "Flutes can follow", or a cut on the line's.
    struct Wording: Sendable {
        /// "The 3D model <follower> isn't in the job".
        var follower: String
        /// "<Kind> can follow a 3D model on a flat job or a wrapped rotary job".
        var kind: String
        static let flutes = Wording(follower: "these flutes follow", kind: "Flutes")
        static let engraving = Wording(follower: "this cut on the line follows", kind: "A cut on the line")
        static let vcarve = Wording(follower: "this V-carve follows", kind: "A V-carve")
    }

    /// The surface of the model `modelID` in `project` under `tool`, or why there's none to follow.
    static func make(modelID: UUID, tool: Tool, project: Project?, stock: Stock, wording: Wording = .flutes) -> Result<ModelSurface, Refusal> {
        guard let model = project.flatMap({ SurfaceFollow.model(modelID, in: $0.shapes) }) else {
            return .failure(Refusal(message: "The 3D model \(wording.follower) isn't in the job. Choose one under Follow, or "
                + "follow the material top."))
        }
        if let blank = stock.rotary {
            guard blank.isWrapped else {
                return .failure(Refusal(message: "\(wording.kind) can follow a 3D model on a flat job or a wrapped rotary job, not on "
                    + "a rotary job cut on faces. Follow the material top, or wrap the job."))
            }
            var triangles: [Double] = []
            model.forEachBlankTriangle { a, b, c in
                triangles.append(contentsOf: [a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z])
            }
            guard let cutter = RotaryDropCutter(tool: tool, allowance: 0, triangles: triangles),
                  let probe = RotaryDropCutter(probe: triangles) else {
                return .failure(Refusal(message: "The 3D model '\(model.name)' has no triangles to follow."))
            }
            return .success(ModelSurface(name: model.name, flat: nil, rotary: cutter, flatProbe: nil, rotaryProbe: probe,
                                         top: blank.topRadius, centreY: stock.originPoint.y))
        }
        let triangles = Model3DGenerator.triangles(of: [model])
        guard let cutter = TriangleDropCutter(tool: tool, allowance: 0, triangles: triangles),
              let probe = TriangleDropCutter(probe: triangles) else {
            return .failure(Refusal(message: "The 3D model '\(model.name)' has no triangles to follow."))
        }
        return .success(ModelSurface(name: model.name, flat: cutter, rotary: nil, flatProbe: probe, rotaryProbe: nil, top: 0, centreY: 0))
    }

    // MARK: Following a vector over the surface

    /// Spacing of the drop-cutter samples along a vector on a model, mm.
    static let spacing = 0.2
    /// How far below the depth asked for a straight move between samples may dip before it's split, mm.
    static let sagTolerance = 0.0001

    /// A vector followed over a model: the pieces of it the bit reaches the model along, each with its passes (the
    /// points each feeds through). `trimmed` when some of the vector is off the model.
    struct Pieces {
        struct Piece {
            /// The whole of a closed vector, cut round from its start.
            var closed: Bool
            var passes: [[Vec3]]
        }
        var pieces: [Piece] = []
        var trimmed = false
        /// Somewhere the surface was above `ceiling` (the material top), and the depth counted from the ceiling.
        var clampedTop = false
        /// Somewhere a pass's depth was cut short at `floor` (the material's bottom).
        var cappedBottom = false
    }

    /// `line` followed over this surface: dropped at stations every `spacing` (and at the vector's corners and
    /// `extraStations(L)` along each piece of length L), cut into the pieces where the bit's centre is over the model's
    /// footprint and the bit reaches it. Each pass is `scales[k]` × `depth(t, L)` below the surface at the point t along
    /// its piece. A move between stations is split until none dips more than `sagTolerance` below the depth asked for;
    /// then moves are merged only where the merged move stays between that depth and `tolerance` above it
    /// (`mergeAbove`). So no move goes deeper than its pass's depth below the surface.
    ///
    /// With a `ceiling`, the surface is taken no higher than it (the material top: above it there's no wood, so the depth
    /// counts from the top); with a `floor`, no pass goes below it (the material's bottom).
    func follow(_ line: Polyline, scales: [Double], depth: (_ t: Double, _ length: Double) -> Double,
                extraStations: (_ length: Double) -> [Double], tolerance: Double, ceiling: Double? = nil,
                floor: Double? = nil) -> Pieces {
        var pts = line.points
        if line.isClosed { pts.append(pts[0]) }
        var arc = [0.0]
        for (a, c) in zip(pts, pts.dropFirst()) { arc.append(arc[arc.count - 1] + a.distance(to: c)) }
        let length = arc[arc.count - 1]
        guard length > 1e-9 else { return Pieces() }
        func point(_ s: Double) -> Vec2 {
            var lo = 0, hi = arc.count - 1
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if arc[mid] <= s { lo = mid } else { hi = mid }
            }
            let span = arc[hi] - arc[lo]
            return span > 1e-12 ? pts[lo].lerp(to: pts[hi], min(1, max(0, (s - arc[lo]) / span))) : pts[lo]
        }
        var hint: Int32 = -1, probeHint: Int32 = -1
        func z(_ s: Double) -> Double { self.z(at: point(s), hint: &hint) }
        /// Whether the bit is on the model at `s`: its centre over the footprint, and touching the model there. Past the
        /// footprint the drop-cutter still reaches the model's edge with the side of the bit, its tip below the edge.
        func on(_ s: Double) -> Bool { over(point(s), hint: &probeHint) && z(s).isFinite }

        // Stations: the corners, and every `spacing` along each segment between them.
        var stations: [Double] = []
        for k in 0..<(arc.count - 1) {
            let span = arc[k + 1] - arc[k]
            guard span > 1e-9 else { continue }
            let n = max(1, Int((span / Self.spacing).rounded(.up)))
            for j in 0..<n { stations.append(arc[k] + span * Double(j) / Double(n)) }
        }
        stations.append(length)
        let onModel = stations.map(on)

        // The spans over the model, their ends found to within 0.005 mm of where the bit stops being on it (and on its
        // side of that, so a piece never starts or ends with its centre past the model's footprint).
        func edge(inside: Double, outside: Double) -> Double {
            var a = inside, b = outside
            while abs(b - a) > 0.005 {
                let m = (a + b) / 2
                if on(m) { a = m } else { b = m }
            }
            return a
        }
        var spans: [(start: Double, end: Double)] = []
        var i = 0
        while i < stations.count {
            guard onModel[i] else { i += 1; continue }
            var j = i
            while j + 1 < stations.count, onModel[j + 1] { j += 1 }
            let a = i > 0 ? edge(inside: stations[i], outside: stations[i - 1]) : stations[i]
            let b = j + 1 < stations.count ? edge(inside: stations[j], outside: stations[j + 1]) : stations[j]
            if b - a > 1e-3 { spans.append((a, b)) }
            i = j + 1
        }
        var out = Pieces()
        let whole = spans.count == 1 && spans[0].start < 1e-9 && spans[0].end > length - 1e-9
        out.trimmed = !whole && !spans.isEmpty
        // A closed vector that's off the model somewhere is cut as open pieces, the one across its start in one piece.
        if line.isClosed, spans.count >= 2, spans[0].start < 1e-9, spans[spans.count - 1].end > length - 1e-9 {
            let last = spans.removeLast()
            spans[0] = (last.start - length, spans[0].end)
        }
        for (a, b) in spans {
            let L = b - a
            /// Distance along the vector of the point `t` along the piece.
            func along(_ t: Double) -> Double {
                let s = a + t
                return s < 0 ? s + length : s
            }
            /// Distance along the piece of the point `s` along the vector.
            func into(_ s: Double) -> Double { a < 0 && s > length + a - 1e-12 ? s - length - a : s - a }
            var ts: Set<Double> = [0, L]
            var corners: Set<Double> = []
            for s in stations {
                let t = into(s)
                if t > 1e-9 && t < L - 1e-9 { ts.insert(t) }
            }
            for s in arc {
                let t = into(s)
                if t > 1e-9 && t < L - 1e-9 { ts.insert(t); corners.insert(t) }
            }
            for t in extraStations(L) { ts.insert(t) }
            let stationsHere = ts.filter { $0 >= 0 && $0 <= L }.sorted()
            func target(_ zs: Double, _ t: Double, _ scale: Double) -> Double {
                let z = (ceiling.map { min(zs, $0) } ?? zs) - scale * depth(t, L)
                return floor.map { max(z, $0) } ?? z
            }
            // Split each gap until the straight move across it dips no more than the sag tolerance below the target.
            var ordered: [Double] = [], zs: [Double] = []
            func add(_ t: Double, _ zt: Double) {
                ordered.append(t)
                zs.append(zt)
            }
            func split(_ t0: Double, _ z0: Double, _ t1: Double, _ z1: Double, _ level: Int) {
                let tm = (t0 + t1) / 2, zm = z(along(tm))
                let sags = level < 10 && zm.isFinite && scales.contains { s in
                    (target(z0, t0, s) + target(z1, t1, s)) / 2 < target(zm, tm, s) - Self.sagTolerance
                }
                if sags {
                    split(t0, z0, tm, zm, level + 1)
                    split(tm, zm, t1, z1, level + 1)
                } else {
                    add(t1, z1)
                }
            }
            var previous: (t: Double, z: Double)?
            for t in stationsHere {
                let zt = z(along(t))
                guard zt.isFinite else { continue }
                if let p = previous { split(p.t, p.z, t, zt, 0) } else { add(t, zt) }
                previous = (t, zt)
            }
            guard ordered.count >= 2 else { continue }
            let xy = ordered.map { point(along($0)) }
            if let ceiling, zs.contains(where: { $0 > ceiling + 1e-9 }) { out.clampedTop = true }
            if let floor, let deepest = scales.max(),
               ordered.indices.contains(where: { zs[$0] - deepest * depth(ordered[$0], L) < floor - 1e-9 }) { out.cappedBottom = true }
            let breaks = Set(ordered.indices.filter { corners.contains(ordered[$0]) })
            let piecePasses = scales.map { scale in
                Self.mergeAbove(ordered.indices.map { Vec3(xy[$0], target(zs[$0], ordered[$0], scale)) }, breaks: breaks,
                                tolerance: tolerance)
            }
            out.pieces.append(Pieces.Piece(closed: line.isClosed && whole, passes: piecePasses))
        }
        return out
    }

    /// Drops points of `pts` where the straight move that replaces them passes on or above each dropped point and no
    /// more than `tolerance` above it: a one-sided simplification, so the path never goes below the points it was given.
    /// The points at `breaks` (indices: the vector's corners, where the path turns in plan) are always kept, and a merged
    /// move replaces at most `longest` points.
    static func mergeAbove(_ pts: [Vec3], breaks: Set<Int>, tolerance: Double, longest: Int = 400) -> [Vec3] {
        guard pts.count > 2 else { return pts }
        var out = [pts[0]]
        var anchor = 0
        while anchor < pts.count - 1 {
            var best = anchor + 1
            var j = anchor + 2
            while j < pts.count, j - anchor <= longest, !breaks.contains(j - 1) {
                let a = pts[anchor], c = pts[j]
                let total = a.xy.distance(to: c.xy)
                guard total > 1e-12 else { break }
                var fits = true
                for m in (anchor + 1)..<j {
                    let zc = a.z + (c.z - a.z) * (a.xy.distance(to: pts[m].xy) / total)
                    let gap = zc - pts[m].z
                    if gap < -1e-7 || gap > tolerance {
                        fits = false
                        break
                    }
                }
                if !fits { break }
                best = j
                j += 1
            }
            out.append(pts[best])
            anchor = best
        }
        return out
    }
}
