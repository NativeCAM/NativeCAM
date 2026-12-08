import Foundation

/// Which move cut deepest at a point (issue #172): for a gouge on the deviation map, the toolpath and move that made it.
///
/// Worked out from the moves themselves rather than recorded while simulating, so the simulator's inner loops stay as
/// they are: each move whose reach covers the point gives the lowest the tool's bottom comes there along it (the tool's
/// profile height at its distance from the point, over the move), and the lowest of those is the move that left the
/// point where it is. Asked for a few points (each cluster's worst cell, the cell under the cursor), not every cell.
public struct CutAttribution: Sendable {
    public struct Hit: Sendable, Equatable {
        public var toolpath: Int
        /// The move within its toolpath, from 1.
        public var move: Int
        /// The lowest the tool's bottom comes at the point, mm.
        public var z: Double
        /// The move's line in the G-code file it was read from, when known.
        public var line: Int?
    }

    struct Move { var toolpath: Int; var move: Int; var a: Vec3; var m: Motion; var box: Rect2 }
    private let moves: [Move]
    private let tools: [Tool]
    private let lines: [[Int]]?
    private let period: Double?
    /// On a wrapped job, the blank's radius the sheet is unrolled at: reach is measured round the axis (#400).
    private let radius: Double?

    /// `lines`, for toolpaths read from a G-code file: each toolpath's motions' source lines. `wrap`, on a rotary job
    /// (#250): the unrolled sheet's centre Y and the length of a turn. A wrapped toolpath's Y runs on past a turn (A is
    /// cumulative, and a spiral can make hundreds), so each move is cut into pieces under a quarter turn and each piece
    /// brought within half a turn of the centre; `deepest(at:)` then also looks a turn either side.
    public init(toolpaths: [Toolpath], lines: [[Int]]? = nil, wrap: (center: Double, period: Double)? = nil) {
        var out: [Move] = []
        for (i, tp) in toolpaths.enumerated() {
            var k = 0
            let r = tp.tool.radius
            tp.forEachMotion { s, m in
                k += 1
                guard m.kind != .dwell, s.z < 0 || m.end.z < 0 else { return }
                func add(_ a: Vec3, _ m: Motion) {
                    var box = Rect2.empty.union(a.xy).union(m.end.xy)
                    if m.kind.isArc {
                        let rad = a.xy.distance(to: m.center)
                        box = box.union(Rect2(x: m.center.x - rad, y: m.center.y - rad, width: 2 * rad, height: 2 * rad))
                    }
                    // Round the axis a bit reaches further round the blank than its radius on the sheet, about R/(R + z)
                    // more at depth (#400): the box grows by that reach.
                    var reachY = r
                    if let wrap, wrap.period > 0 {
                        let R = wrap.period / (2 * .pi), tip = R + min(a.z, m.end.z)
                        reachY = R * (tip > r ? asin(r / tip) : .pi / 2)
                    }
                    out.append(Move(toolpath: i, move: k, a: a, m: m,
                                    box: Rect2(min: Vec2(box.min.x - r, box.min.y - reachY), max: Vec2(box.max.x + r, box.max.y + reachY))))
                }
                guard let wrap, wrap.period > 0 else { return add(s, m) }
                func shifted(_ v: Vec3, by d: Double) -> Vec3 { Vec3(v.x, v.y + d, v.z) }
                func shift(forMid y: Double) -> Double { -((y - wrap.center) / wrap.period).rounded() * wrap.period }
                if m.kind.isArc {
                    let d = shift(forMid: (s.y + m.end.y) / 2)
                    var mm = m
                    mm.end = shifted(m.end, by: d)
                    mm.center = Vec2(m.center.x, m.center.y + d)
                    return add(shifted(s, by: d), mm)
                }
                let n = max(1, Int((abs(m.end.y - s.y) / (wrap.period / 4)).rounded(.up)))
                var a = s
                for j in 1...n {
                    let b = j == n ? m.end : s + (m.end - s) * (Double(j) / Double(n))
                    let d = shift(forMid: (a.y + b.y) / 2)
                    var mm = m
                    mm.end = shifted(b, by: d)
                    add(shifted(a, by: d), mm)
                    a = b
                }
            }
        }
        moves = out
        tools = toolpaths.map(\.tool)
        self.lines = lines
        self.period = wrap?.period
        radius = wrap.flatMap { $0.period > 0 ? $0.period / (2 * .pi) : nil }
    }

    /// The move that brings the tool's bottom lowest at `p`, nil when none reaches it. A tie (within a micron) goes to
    /// the earlier move, which cut it first.
    public func deepest(at q: Vec2) -> Hit? {
        var best: Hit?
        let points = period.map { [q, Vec2(q.x, q.y - $0), Vec2(q.x, q.y + $0)] } ?? [q]
        for p in points {
        for mv in moves where mv.box.contains(p) {
            let tool = tools[mv.toolpath]
            let z: Double?
            if mv.m.kind.isArc {
                var low: Double?
                var a = mv.a
                for b in mv.m.samples(from: mv.a, maxStep: 0.05) {
                    if let v = lowest(tool, from: a, to: b, at: p) { low = min(low ?? v, v) }
                    a = b
                }
                z = low
            } else {
                z = lowest(tool, from: mv.a, to: mv.m.end, at: p)
            }
            guard let z, z < (best?.z ?? .infinity) - 1e-3 else { continue }
            let line = lines.flatMap { l in mv.toolpath < l.count && mv.move - 1 < l[mv.toolpath].count ? l[mv.toolpath][mv.move - 1] : nil }
            best = Hit(toolpath: mv.toolpath, move: mv.move, z: z, line: line)
        }
        }
        return best
    }

    /// On a flat sheet `lowest(_:from:to:at:)`; on a wrapped job `radialLowest`.
    private func lowest(_ tool: Tool, from a: Vec3, to b: Vec3, at p: Vec2) -> Double? {
        guard let radius else { return Self.lowest(tool, from: a, to: b, at: p) }
        return Self.radialLowest(tool, from: a, to: b, at: p, radius: radius)
    }

    /// On a wrapped job (#400), the lowest `tool` cuts the material's ray through `p` as its tip moves straight from `a`
    /// to `b` on the unrolled sheet (a helix on the blank of `radius`), as depth below the blank's surface (negative), with
    /// the geometry `RadialSimulator` stamps the tool with (`RadialSimulator.rayRadius`); nil when it doesn't reach the
    /// ray. A bit pointing at the axis reaches further round the blank at depth than its radius on the sheet.
    static func radialLowest(_ tool: Tool, from a: Vec3, to b: Vec3, at p: Vec2, radius R: Double) -> Double? {
        let r = tool.radius
        let len = a.distance(to: b)
        let n = max(1, min(8192, Int((len / 0.02).rounded(.up))))
        let flat = tool.isFlatBottomed
        var best: Double?
        for k in 0...n {
            let q = a.lerp(to: b, Double(k) / Double(n))
            let dx = p.x - q.x
            guard abs(dx) <= r else { continue }
            guard let t = RadialSimulator.rayRadius(dx: dx, phi: (p.y - q.y) / R, tip: R + q.z, toolRadius: r, flat: flat,
                                                    height: { tool.profileHeight(atRadius: $0) ?? 0 }) else { continue }
            best = min(best ?? (t - R), t - R)
        }
        return best
    }

    /// The lowest the bottom of `tool` comes over `p` as its tip moves straight from `a` to `b`; nil when it doesn't
    /// pass within its radius.
    static func lowest(_ tool: Tool, from a: Vec3, to b: Vec3, at p: Vec2) -> Double? {
        let R = tool.radius
        let ab = b.xy - a.xy
        let l2 = ab.lengthSquared
        func at(_ t: Double) -> Double? {
            let q = a.lerp(to: b, t)
            guard let h = tool.profileHeight(atRadius: q.xy.distance(to: p)) else { return nil }
            return q.z + h
        }
        if l2 < 1e-12 { return at(a.z < b.z ? 0 : 1) }
        // Where the tool's axis passes nearest, and the stretch either side of it within the radius.
        let t0 = max(0, min(1, ((p - a.xy).x * ab.x + (p - a.xy).y * ab.y) / l2))
        if abs(a.z - b.z) < 1e-9 { return at(t0) }
        let len = l2.squareRoot()
        let span = R / len
        let lo = max(0, t0 - span), hi = min(1, t0 + span)
        let n = max(8, min(4096, Int(((hi - lo) * len / 0.01).rounded(.up))))
        var best: Double?
        for k in 0...n {
            if let v = at(lo + (hi - lo) * Double(k) / Double(n)) { best = min(best ?? v, v) }
        }
        return best
    }
}
