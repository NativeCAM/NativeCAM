import Foundation
import simd

/// Exact 2D sections of a model's mesh: what 2.5D toolpaths cut to.
///
/// `outline` is the model's footprint seen from above, the union of every triangle's XY projection, so it holds every
/// point of the mesh (open meshes too) to Clipper's 0.1 µm grid. It replaces a raster silhouette that was only good to
/// about half a cell (1/800 of the model across) and could put an outside profile inside the part (issue #202).
public enum ModelSections {
    /// Triangles unioned in one Clipper call before the pieces are merged.
    static let batchSize = 2048

    /// The footprint of a mesh seen from above, in its own XY: outer loops counter-clockwise, holes clockwise.
    public static func outline(positions: [SIMD3<Float>], indices: [UInt32]) -> [Polyline] {
        var corners: [SIMD3<Double>] = []
        corners.reserveCapacity(indices.count - indices.count % 3)
        var i = 0
        while i + 2 < indices.count {
            for k in 0..<3 { corners.append(SIMD3<Double>(positions[Int(indices[i + k])])) }
            i += 3
        }
        return shadow(corners, above: -.infinity)
    }

    /// The model's *shadow* above `z0` (#180): the union of every triangle's XY projection after clipping it to
    /// z ≥ z0. `corners` holds three corners per triangle. Outer loops counter-clockwise, holes clockwise.
    ///
    /// If a point p lies outside it, nothing of the mesh is above p at z0 or higher: a point q of the mesh with
    /// q.z ≥ z0 lies on some triangle T, so in T ∩ {z ≥ z0}, whose projection is part of the union. So a bit with its
    /// tip at z0 whose cutting radius stays clear of the shadow can't touch the mesh (every bit lies inside the
    /// cylinder above its tip), whatever the mesh's undercuts, winding or open edges. The shadow shrinks as z0 rises.
    /// With z0 = −∞ it's the outline.
    public static func shadow(_ corners: [SIMD3<Double>], above z0: Double) -> [Polyline] {
        // Snap each corner to Clipper's integer grid first, so the winding used here is the one Clipper sees: a sliver
        // that turned over in rounding would count -1 under the non-zero rule and punch a hole in the outline.
        let s = Clipper.scale
        func snap(_ p: SIMD3<Double>) -> Vec2 {
            Vec2((p.x * s).rounded() / s, (p.y * s).rounded() / s)
        }
        var pieces: [Polyline] = []
        var centres: [Vec2] = []
        pieces.reserveCapacity(corners.count / 3)
        centres.reserveCapacity(corners.count / 3)
        var i = 0
        while i + 2 < corners.count {
            let t = (corners[i], corners[i + 1], corners[i + 2])
            i += 3
            if z0 == -.infinity || min(t.0.z, t.1.z, t.2.z) >= z0 {
                let a = snap(t.0), b = snap(t.1), c = snap(t.2)
                let cross = (b - a).cross(c - a)
                // Edge-on (a vertical wall): its shadow is a line on its neighbours' edges, so it adds no area.
                guard cross != 0 else { continue }
                pieces.append(Polyline(cross > 0 ? [a, b, c] : [a, c, b], closed: true))
                centres.append(Vec2((a.x + b.x + c.x) / 3, (a.y + b.y + c.y) / 3))
                continue
            }
            guard max(t.0.z, t.1.z, t.2.z) >= z0 else { continue }
            // Clipped to z ≥ z0: a triangle or a quadrilateral, still convex.
            let clipped = clipAbove([t.0, t.1, t.2], z0).map(snap)
            var poly: [Vec2] = []
            for p in clipped where poly.last != p { poly.append(p) }
            if poly.count > 1, poly.first == poly.last { poly.removeLast() }
            guard poly.count >= 3 else { continue }
            var area2 = 0.0
            for k in poly.indices { area2 += poly[k].cross(poly[(k + 1) % poly.count]) }
            guard area2 != 0 else { continue }
            if area2 < 0 { poly.reverse() }
            pieces.append(Polyline(poly, closed: true))
            var c = Vec2.zero
            for p in poly { c = c + p }
            centres.append(c / Double(poly.count))
        }
        return union(pieces, centres: centres)
    }

    /// The part of a triangle (or any convex polygon) at or above `z0` (Sutherland–Hodgman against one plane). Each
    /// crossing is worked out from the edge's endpoints in a fixed order, so two triangles sharing an edge get the
    /// same point.
    static func clipAbove(_ poly: [SIMD3<Double>], _ z0: Double) -> [SIMD3<Double>] {
        var out: [SIMD3<Double>] = []
        for k in poly.indices {
            let p = poly[k], q = poly[(k + 1) % poly.count]
            let pIn = p.z >= z0, qIn = q.z >= z0
            if pIn { out.append(p) }
            if pIn != qIn { out.append(crossing(p, q, z0)) }
        }
        return out
    }

    /// Where the segment pq crosses the plane z = z0, worked out the same way whichever way round it's given.
    static func crossing(_ p: SIMD3<Double>, _ q: SIMD3<Double>, _ z0: Double) -> SIMD3<Double> {
        let (a, b) = (p.z < q.z || (p.z == q.z && (p.x, p.y) < (q.x, q.y))) ? (p, q) : (q, p)
        let t = (z0 - a.z) / (b.z - a.z)
        return SIMD3(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, z0)
    }

    /// The non-zero union of convex counter-clockwise pieces, in Morton-ordered batches merged pairwise.
    static func union(_ pieces: [Polyline], centres: [Vec2]) -> [Polyline] {
        guard !pieces.isEmpty else { return [] }
        // Batches of neighbouring triangles union into a few compact loops each, so the merges stay small. Order them
        // along a Morton curve over the centres.
        var box = Rect2.empty
        for c in centres { box = box.union(c) }
        let span = max(box.width, box.height, 1e-9)
        func morton(_ p: Vec2) -> UInt64 {
            func spread(_ v: UInt32) -> UInt64 {
                var x = UInt64(v) & 0xFFFF_FFFF
                x = (x | (x << 16)) & 0x0000_FFFF_0000_FFFF
                x = (x | (x << 8)) & 0x00FF_00FF_00FF_00FF
                x = (x | (x << 4)) & 0x0F0F_0F0F_0F0F_0F0F
                x = (x | (x << 2)) & 0x3333_3333_3333_3333
                x = (x | (x << 1)) & 0x5555_5555_5555_5555
                return x
            }
            let q = Double(UInt32.max >> 1)
            let x = UInt32(max(0, min(q, (p.x - box.min.x) / span * q)))
            let y = UInt32(max(0, min(q, (p.y - box.min.y) / span * q)))
            return spread(x) | (spread(y) << 1)
        }
        let order = centres.indices.map { (morton(centres[$0]), $0) }.sorted { $0.0 < $1.0 }.map(\.1)
        var batches: [[Polyline]] = stride(from: 0, to: order.count, by: batchSize).map { start in
            order[start..<min(order.count, start + batchSize)].map { pieces[$0] }
        }
        // Union each batch, then neighbouring pairs, until one is left.
        while true {
            let input = batches
            let merged = Merged(count: input.count)
            DispatchQueue.concurrentPerform(iterations: input.count) { k in
                merged.set(k, Clipper.union(input[k], fill: .nonZero))
            }
            batches = merged.values
            if batches.count == 1 { break }
            batches = stride(from: 0, to: batches.count, by: 2).map { k in
                k + 1 < batches.count ? batches[k] + batches[k + 1] : batches[k]
            }
        }
        // Where two batches' outlines meet, each was rounded to Clipper's grid on its own, so a seam can open into a
        // hole a fraction of a micron across. A hole no wider than 2 µm anywhere is one of those (or a crack between
        // triangles that don't quite meet): fill it. Dropping a hole only makes the outline larger, never smaller.
        return batches[0].filter { loop in
            guard loop.count >= 3 else { return false }
            guard loop.signedArea < 0 else { return true }
            return !Clipper.offset([loop.reversed], delta: -0.001, join: .miter).isEmpty
        }
    }

    /// Results written from `concurrentPerform`, each to its own slot.
    private final class Merged: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var values: [[Polyline]]
        init(count: Int) { values = Array(repeating: [], count: count) }
        func set(_ k: Int, _ v: [Polyline]) { lock.lock(); values[k] = v; lock.unlock() }
    }
}
