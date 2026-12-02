import Foundation

/// A run-time check that a V-carve's V-bit stays on or above the surface it carves (#177, #279).
///
/// The carve's design is the cone's surface, tangent to the outline at the start depth. A tool position with centre c,
/// whose signed distance in from the outline is d(c), is on or above it when its tip is no deeper than
///
///     S + max(0, (min(d(c), rCap) − tip) / tan α)
///
/// (S the start depth, tip the tip's radius, rCap the widest circle the carve uses, tip + depth cap · tan α). Below
/// that the cone's edge at the top, or the flat's edge below it, reaches past the outline: a nick in the carve's top
/// edge or walls. Signed distance changes no faster than the cone widens, so a tip on or above this bound keeps the
/// whole bit (flat and cone, and any bit no blunter than α) on or above the surface; a tip below it by ε cuts past the
/// outline by about ε·tan α.
///
/// The generator keeps every sample on that bound; between samples it's off by a little: `simplify3D`'s 0.01 mm, which
/// on a 60° bit's steep walls is up to 0.017 mm in depth, and the straight move between two inscribed circles' centres
/// where the medial axis curves, which grows with the sample spacing. On every saved project in the test fixtures, at
/// the default 0.25 mm spacing, that's at most 0.025 mm; at 1 mm spacing the demo sign's carve goes 0.06 mm below its
/// walls, and at 2 mm 0.24 mm. So the check warns past `warningTolerance` and refuses the job past the deviation map's
/// own gouge tolerance (`DeviationMap.defaultTolerance`). It's there to catch a regression in the generator (the
/// straight rise of #279 was one), and the gouges planted by the tests.
///
/// It walks every cutting move of the toolpath (rapids and dwells aside), sampled finely.
enum VCarveSurfaceCheck {
    /// Below the surface by more than this is a warning, mm: past the generator's own error at a sensible spacing.
    static let warningTolerance = 0.03

    /// Below the surface by more than this is an error: what the deviation map calls a gouge.
    static func errorTolerance(_ units: LengthUnit) -> Double { DeviationMap.defaultTolerance(units) }

    /// A tool position deeper than the surface allows.
    struct Violation: Sendable, Equatable {
        /// The tip's centre (below the material top: z < 0).
        var point: Vec3
        /// How far the tip is below the deepest it may go, mm.
        var excess: Double
    }

    /// The carve's outline: every loop of its regions, outer loops counter-clockwise and holes clockwise (as `Region`
    /// keeps them), so the inside is on each segment's left.
    struct Outline {
        let segments: [(Vec2, Vec2)]
        /// Each segment's neighbours in its loop, for the side a point is on when its nearest point is a vertex.
        let previous: [Int]
        let next: [Int]
        let grid: VCarveGenerator.SegmentGrid

        init(regions: [Region], reach: Double) {
            var segs: [(Vec2, Vec2)] = []
            var prev: [Int] = [], nxt: [Int] = []
            for region in regions {
                for loop in region.loops where loop.count >= 2 {
                    let base = segs.count, n = loop.segmentCount
                    for i in 0..<n {
                        segs.append(loop.segment(i))
                        prev.append(base + (i + n - 1) % n)
                        nxt.append(base + (i + 1) % n)
                    }
                }
            }
            segments = segs
            previous = prev
            next = nxt
            grid = VCarveGenerator.SegmentGrid(segments: segs, cell: max(2 * reach, 0.5))
        }

        /// The signed distance from `c` to the outline, positive inside, clamped to ±`reach` (only the sign matters past
        /// it, and only inside: outside, every distance is as bad as any other).
        func signedDistance(_ c: Vec2, reach: Double, scratch: inout VCarveGenerator.SegmentGrid.Scratch,
                            inside: (Vec2) -> Bool) -> Double {
            var best = Double.infinity, bestIndex = -1, bestU = 0.0
            for idx in grid.query(c, radius: reach + 1e-6, scratch: &scratch) {
                let (a, b) = segments[idx]
                let ab = b - a
                let l2 = ab.lengthSquared
                let u = l2 > 1e-18 ? min(1, max(0, (c - a).dot(ab) / l2)) : 0
                let d = c.distance(to: a + ab * u)
                if d < best { best = d; bestIndex = idx; bestU = u }
            }
            guard bestIndex >= 0, best < reach else { return inside(c) ? reach : -reach }
            let (a, b) = segments[bestIndex]
            if best < 1e-9 { return 0 }
            func inwardNormal(_ i: Int) -> Vec2 { let (p, q) = segments[i]; return (q - p).normalized.perpLeft }
            let side: Double
            if bestU > 1e-9 && bestU < 1 - 1e-9 {
                side = (b - a).cross(c - a)
            } else {
                // Nearest at a vertex: the side of the bisector of the two edges' inward normals, right at a convex
                // vertex and a reflex one alike (the point is in the vertex's own cone of nearest points).
                let (vertex, other) = bestU <= 1e-9 ? (a, previous[bestIndex]) : (b, next[bestIndex])
                side = (c - vertex).dot(inwardNormal(bestIndex) + inwardNormal(other))
            }
            return side >= 0 ? best : -best
        }
    }

    /// Every sample of `toolpath`'s cutting moves deeper than the bound, in order. `start` is the start depth S, `tip`
    /// the tip's radius, `tanHalfAngle` tan α of the angle the carve is laid out at, and `rCap` the widest circle the
    /// carve uses (infinite when nothing caps its depth). `step` is how finely to sample, mm.
    static func violations(_ toolpath: Toolpath, regions: [Region], start: Double, tip: Double, tanHalfAngle t: Double,
                           rCap: Double, step: Double, tolerance: Double = warningTolerance) -> [Violation] {
        guard t > 1e-9, !regions.isEmpty else { return [] }
        // Past this far in, the bound is the cap (or as deep as the toolpath goes, which nothing deeper can exceed).
        let deepest = -(toolpath.cuttingExtents?.min.z ?? 0)
        let reach = max(tip, min(rCap, tip + max(0, deepest - start) * t)) + tolerance * t + 0.01
        let outline = Outline(regions: regions, reach: reach)
        var scratch = VCarveGenerator.SegmentGrid.Scratch(count: outline.segments.count)
        let inside: (Vec2) -> Bool = { p in regions.contains { $0.bounds.contains(p) && $0.contains(p) } }
        let s = max(0.002, step)
        var found: [Violation] = []
        toolpath.forEachMotion { from, m in
            guard m.kind != .rapid, m.kind != .dwell else { return }
            // `samples` divides only arcs: a straight move is divided here.
            let points: [Vec3]
            if m.kind.isArc {
                points = [from] + m.samples(from: from, maxStep: s)
            } else {
                let n = max(1, Int((from.distance(to: m.end) / s).rounded(.up)))
                points = (0...n).map { from + (m.end - from) * (Double($0) / Double(n)) }
            }
            for p in points {
                let depth = -p.z
                // At or above the start plane the bit is in the earlier pocket (or above the top) wherever it is.
                guard depth > start + tolerance else { continue }
                let d = outline.signedDistance(p.xy, reach: reach, scratch: &scratch, inside: inside)
                let allowed = start + max(0, (min(d, rCap) - tip) / t)
                if depth > allowed + tolerance { found.append(Violation(point: p, excess: depth - allowed)) }
            }
        }
        return found
    }

    /// Why a carve goes below its walls that's the design's, not NativeCAM's (#321): its flat (a plug's floor, S + C, or
    /// a flat depth) is deeper than the bit's V reaches, so clearing it, the bit's side cuts the walls.
    struct DeeperThanV: Sendable {
        /// How deep the flat is, and how far below the material top the V reaches, mm.
        var depth: Double
        var reach: Double
        /// An inlay plug (its depth is the start depth plus surface clearance).
        var plug: Bool
    }

    /// The issue a toolpath with `found` gets: an error past `errorTolerance`, a warning short of it, saying where the
    /// worst one is, how deep, and how many places. `spacing` is the carve's sample spacing, mm. With `deeperThanV` it
    /// says the flat is deeper than the bit's V and what to change, rather than blaming NativeCAM.
    static func issue(_ found: [Violation], units: LengthUnit, spacing: Double,
                      deeperThanV: DeeperThanV? = nil) -> (severity: Severity, message: String)? {
        guard let worst = found.max(by: { $0.excess < $1.excess }) else { return nil }
        // Count places, not samples: a run of samples each within 1 mm of the last is one place, and so is a sample
        // within 1 mm of a place already counted (a later pass over it).
        var places: [Vec2] = []
        var last: Vec2?
        for v in found {
            let p = v.point.xy
            defer { last = p }
            if let l = last, l.distance(to: p) < 1 { continue }
            if !places.contains(where: { $0.distance(to: p) < 1 }) { places.append(p) }
        }
        let more = places.count > 1 ? " (and \(places.count - 1) other place\(places.count == 2 ? "" : "s"))" : ""
        let error = worst.excess > errorTolerance(units)
        var message = "The V-bit goes \(units.format(worst.excess)) \(units.symbol) below the carving's walls at "
            + "X\(units.format(worst.point.x)) Y\(units.format(worst.point.y))\(more), "
            + (error ? "so it would cut past the outline." : "cutting a little past the outline.")
        if let deep = deeperThanV {
            let what = deep.plug ? "The plug is cut" : "The flat bottom is"
            let change = deep.plug ? "a smaller pocket depth or surface clearance" : "a shallower flat depth"
            message += " \(what) \(units.format(deep.depth)) \(units.symbol) deep, but the bit's V reaches only "
                + "\(units.format(deep.reach)) \(units.symbol) below the material top, so clearing it the bit's side cuts into the walls. "
                + "Use \(change), or a V-bit with a taller V."
        } else if spacing > 0.5 + 1e-9 {
            message += " The sample spacing (\(units.format(spacing)) \(units.symbol)) is coarse: between samples the bit moves "
                + "straight where the carve curves. A smaller spacing keeps it on the walls."
        } else if error {
            message += " This is a NativeCAM bug, not your design: please report it with the project."
        }
        return (error ? .error : .warning, message)
    }
}
