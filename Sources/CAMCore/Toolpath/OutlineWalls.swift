import Foundation

/// The material round a model, as 3D finishing with **Boundary: Model outline** sees it: uncut stock standing at the
/// material top, with vertical walls at the model's exact outline (`ModelSections.outline`).
///
/// The height grid's drop-cutter (`DropCutter`) sees that material only as points at its uncovered cell centres. Along
/// a straight wall that's within a hair of exact, but at a convex corner of the material the nearest point can be half
/// a cell diagonal inside the true corner, so a ball came closer than its radius and cut into the corner (#214). Here
/// the tool is held off the material's real edges instead: at horizontal distance `d` from the material the tip may go
/// no lower than the top less the bit's profile height at `d`, which is exact for any bit shape whose profile rises
/// away from its axis (ball, flat, bull, tapered ball, V) against a solid with vertical sides, at convex and concave
/// corners alike.
struct OutlineWalls: Sendable {
    /// Design Z of the material's top.
    let top: Double
    let tool: Tool
    let radius: Double
    /// Boundary segments of the material, 4 doubles each (ax, ay, bx, by).
    private let seg: [Double]
    private let origin: Vec2
    private let cell: Double
    private let columns: Int
    private let rows: Int
    /// Per bucket, the segments that may pass through it (compressed rows: `cellStart[k]..<cellStart[k + 1]`).
    private let cellStart: [Int32]
    private let cellItems: [Int32]
    /// Per band (`bandsPerRow` to a row of buckets), the segments whose Y range overlaps it, for the even-odd inside test.
    private let bandStart: [Int32]
    private let bandItems: [Int32]
    /// Bands are an eighth of a bucket tall, so a nearly level edge crosses few of them.
    static let bandsPerRow = 8
    /// Per bucket with no segment in it: 1 inside the material, 2 outside; 0 where segments pass through.
    private let uniform: [UInt8]

    /// `material`: closed loops (outer and hole loops, even-odd) of where the material stands at `top`. nil when there
    /// are none.
    init?(material: [Polyline], top: Double, tool: Tool) {
        var s: [Double] = []
        var box = Rect2.empty
        for loop in material where loop.isClosed && loop.points.count >= 3 {
            for k in 0..<loop.segmentCount {
                let (a, b) = loop.segment(k)
                guard a.distanceSquared(to: b) > 0 else { continue }
                s.append(contentsOf: [a.x, a.y, b.x, b.y])
                box = box.union(a)
                box = box.union(b)
            }
        }
        guard !s.isEmpty, tool.radius > 0 else { return nil }
        self.top = top
        self.tool = tool
        radius = tool.radius
        seg = s
        // Buckets about a bit's radius across, so a query looks at 3 × 3 of them, but no more than about 4M.
        let span = max(box.width, box.height, 1e-6)
        let c = max(tool.radius, span / 2000)
        cell = c
        origin = box.min
        let cols = max(1, Int((box.width / c).rounded(.down)) + 1)
        let rws = max(1, Int((box.height / c).rounded(.down)) + 1)
        columns = cols
        rows = rws
        let n = s.count / 4
        var perCell = [[Int32]](repeating: [], count: cols * rws)
        let bpr = Self.bandsPerRow
        var perBand = [[Int32]](repeating: [], count: rws * bpr)
        func band(_ y: Double) -> Int { min(rws * bpr - 1, max(0, Int(((y - box.min.y) / c * Double(bpr)).rounded(.down)))) }
        func col(_ x: Double) -> Int { min(cols - 1, max(0, Int(((x - box.min.x) / c).rounded(.down)))) }
        func row(_ y: Double) -> Int { min(rws - 1, max(0, Int(((y - box.min.y) / c).rounded(.down)))) }
        for i in 0..<n {
            let a = Vec2(s[4 * i], s[4 * i + 1]), b = Vec2(s[4 * i + 2], s[4 * i + 3])
            for r in band(min(a.y, b.y))...band(max(a.y, b.y)) { perBand[r].append(Int32(i)) }
            // Pieces no longer than a bucket, each into the buckets its box touches (a long diagonal doesn't fill its box).
            let pieces = max(1, Int((a.distance(to: b) / c).rounded(.up)))
            var seen = Set<Int>()
            for k in 0..<pieces {
                let p = a.lerp(to: b, Double(k) / Double(pieces)), q = a.lerp(to: b, Double(k + 1) / Double(pieces))
                for r in row(min(p.y, q.y))...row(max(p.y, q.y)) {
                    for cc in col(min(p.x, q.x))...col(max(p.x, q.x)) where seen.insert(r * cols + cc).inserted {
                        perCell[r * cols + cc].append(Int32(i))
                    }
                }
            }
        }
        func compress(_ lists: [[Int32]]) -> ([Int32], [Int32]) {
            var start: [Int32] = [0]
            start.reserveCapacity(lists.count + 1)
            var items: [Int32] = []
            for l in lists {
                items.append(contentsOf: l)
                start.append(Int32(items.count))
            }
            return (start, items)
        }
        let (cs, ci) = compress(perCell), (bs, bi) = compress(perBand)
        cellStart = cs
        cellItems = ci
        bandStart = bs
        bandItems = bi
        var u = [UInt8](repeating: 0, count: cols * rws)
        for r in 0..<rws {
            for cc in 0..<cols where perCell[r * cols + cc].isEmpty {
                let centre = Vec2(box.min.x + (Double(cc) + 0.5) * c, box.min.y + (Double(r) + 0.5) * c)
                u[r * cols + cc] = Self.crossings(centre, band: band(centre.y), seg: s, bandStart: bs, bandItems: bi) ? 1 : 2
            }
        }
        uniform = u
    }

    private func crossings(_ p: Vec2, band r: Int) -> Bool {
        Self.crossings(p, band: r, seg: seg, bandStart: bandStart, bandItems: bandItems)
    }

    /// Even-odd test of `p` against the segments of band `r`: whether it's in the material.
    private static func crossings(_ p: Vec2, band r: Int, seg: [Double], bandStart: [Int32], bandItems: [Int32]) -> Bool {
        var inside = false
        for k in Int(bandStart[r])..<Int(bandStart[r + 1]) {
            let i = Int(bandItems[k]) * 4
            let ay = seg[i + 1], by = seg[i + 3]
            guard (ay > p.y) != (by > p.y) else { continue }
            let ax = seg[i], bx = seg[i + 2]
            if ax + (p.y - ay) / (by - ay) * (bx - ax) > p.x { inside.toggle() }
        }
        return inside
    }

    /// Whether `p` stands on the material.
    func contains(_ p: Vec2) -> Bool {
        let fx = (p.x - origin.x) / cell, fy = (p.y - origin.y) / cell
        // The buckets cover every loop's box, so off them is outside every loop.
        guard fx >= 0, fy >= 0, fx < Double(columns), fy < Double(rows) else { return false }
        let c = Int(fx), r = Int(fy)
        switch uniform[r * columns + c] {
        case 1: return true
        case 2: return false
        default: return crossings(p, band: min(rows * Self.bandsPerRow - 1, Int(fy * Double(Self.bandsPerRow))))
        }
    }

    /// Distance in plan from `p` to the material's edge, when it's under `limit`; nil otherwise.
    func edgeDistance(_ p: Vec2, within limit: Double) -> Double? {
        let c0 = Int(((p.x - limit - origin.x) / cell).rounded(.down)), c1 = Int(((p.x + limit - origin.x) / cell).rounded(.down))
        let r0 = Int(((p.y - limit - origin.y) / cell).rounded(.down)), r1 = Int(((p.y + limit - origin.y) / cell).rounded(.down))
        let lo = (max(0, c0), max(0, r0)), hi = (min(columns - 1, c1), min(rows - 1, r1))
        guard lo.0 <= hi.0, lo.1 <= hi.1 else { return nil }
        var best = limit * limit
        var found = false
        seg.withUnsafeBufferPointer { s in
            for r in lo.1...hi.1 {
                for c in lo.0...hi.0 {
                    let k = r * columns + c
                    for j in Int(cellStart[k])..<Int(cellStart[k + 1]) {
                        let i = Int(cellItems[j]) * 4
                        let ax = s[i], ay = s[i + 1], dx = s[i + 2] - ax, dy = s[i + 3] - ay
                        let px = p.x - ax, py = p.y - ay
                        let t = max(0, min(1, (px * dx + py * dy) / (dx * dx + dy * dy)))
                        let ex = px - t * dx, ey = py - t * dy
                        let d2 = ex * ex + ey * ey
                        if d2 < best { best = d2; found = true }
                    }
                }
            }
        }
        return found ? best.squareRoot() : nil
    }

    /// Lowest tip Z at `p` that keeps the bit out of the material; -infinity where it can't touch it.
    func z(at p: Vec2) -> Double {
        if contains(p) { return top - (tool.profileHeight(atRadius: 0) ?? 0) }
        guard let d = edgeDistance(p, within: radius) else { return -.infinity }
        return top - (tool.profileHeight(atRadius: d) ?? 0)
    }
}

extension Model3DGenerator {
    /// With **Boundary: Model outline**, the uncut material round the models (the stock less their exact outline) as
    /// walls for the finishing drop-cutter (#214); nil in the other boundary modes, where the material past the
    /// boundary stands farther than the bit's radius from where the tool centre may go.
    static func outlineWalls(_ s: Setup, tool: Tool) -> OutlineWalls? {
        guard s.mode == .model else { return nil }
        let b = s.stock.bounds
        let stock = Polyline([b.min, Vec2(b.max.x, b.min.y), b.max, Vec2(b.min.x, b.max.y)], closed: true)
        let material = Clipper.difference([stock], minus: s.boundary.flatMap(\.loops), fill: .nonZero)
        return OutlineWalls(material: material, top: 0, tool: tool)
    }
}
