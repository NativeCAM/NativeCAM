import Foundation
import simd

/// The tolerances 2.5D-from-a-model works to (#180), all visible and editable rather than hidden in constants.
public struct FromModelSettings: Hashable, Codable, Sendable {
    /// How much every derived region keeps clear of the model, mm: the model's shadow is grown by this before it's
    /// taken away, so the round joins of a tool-centre offset, arc fitting and Clipper's grid all stay outside the part.
    /// Parts come out at most this much over-size, never under.
    public var clearance: Double
    /// A triangle is flat when its normal is within this of vertical, degrees.
    public var flatAngle: Double
    /// Flat triangles whose heights lie within this of each other are one floor, mm. A flat triangle that itself spans
    /// more than this (a floor tilted 0.2° over 100 mm) is a slope, not a floor.
    public var levelTolerance: Double

    public init(clearance: Double = 0.01, flatAngle: Double = 0.5, levelTolerance: Double = 0.01) {
        self.clearance = clearance
        self.flatAngle = flatAngle
        self.levelTolerance = levelTolerance
    }

    /// A floor's region is where nothing of the model is above the floor plus this, mm, so the floor's own triangles
    /// aren't in the way of a bit whose tip touches them. Anything of the model in that sliver can be cut by at most this.
    public static let floorLift = 0.001
}

/// What a flat 3D model offers 2.5D toolpaths (#180): its outline, slices at any depth, its flat floors with the
/// regions a pocket can clear at each, and its round vertical holes with their diameters and depths. Everything is
/// worked out from the model as placed (`DesignShape.forEachModelTriangle`: design XY, Z below the material top), from
/// one primitive, the shadow (`ModelSections.shadow`), so a flat cut over a derived region at its depth can't touch the
/// model. The analysis only reads the model: it makes no shapes or toolpaths.
public struct ModelFeatures: Sendable {
    /// A flat level: a cluster of flat triangles at one height that something above could see.
    public struct Level: Sendable, Equatable {
        /// Its height, design Z (mm, below the material top): the cluster's highest point, so a floor cut here is never
        /// deeper than any of it.
        public var z: Double
        /// The cluster's lowest point: up to `z − lowest` is left standing where the floor isn't quite flat.
        public var lowest: Double
        /// The area of its exposed flat triangles, mm².
        public var area: Double
        public var triangles: Int
        /// The model's top face.
        public var isTop: Bool
        /// Where a pocket at `z` may cut: the outline (its through holes filled) less the shadow above `z` grown by the
        /// clearance, only the parts holding this level's flat triangles. A deeper level inside one of them is part of it
        /// (a stepped pocket).
        public var regions: [Region]
        /// Some region reaches the part's outer edge (a rebate or a groove running off the part): an open pocket.
        public var open: Bool

        /// How far below `z` the floor's lowest point is, mm: what a flat cut at `z` leaves.
        public var proud: Double { z - lowest }
    }

    /// A loop that might be a hole, and what was decided about it.
    public struct Hole: Sendable, Equatable {
        public enum Verdict: Sendable, Equatable {
            /// Round and straight along Z: drillable.
            case hole
            /// Fewer than eight corners (a hexagon socket): left to a pocket.
            case tooFewSides(Int)
            /// A corner this far off the best circle, mm.
            case notRound(Double)
            /// Not the same circle at its top: off by this much, mm (a slanted or tapered hole).
            case notVertical(Double)
        }

        /// The fitted circle's centre, design XY.
        public var centre: Vec2
        /// The fitted circle through the corners: the size the CAD drew, mm.
        public var vertexDiameter: Double
        /// The largest circle about the centre inside the faceted loop: never larger than the hole, mm.
        public var inscribedDiameter: Double
        public var sides: Int
        /// Its floor, design Z (the level's height), or the model's bottom when it goes through.
        public var bottom: Double
        /// Where its round part starts: the next level up, or the model's top.
        public var top: Double
        public var through: Bool
        public var verdict: Verdict

        public var isHole: Bool { verdict == .hole }

        /// Its diameter by `size`: the inscribed or the vertex one, design mm.
        public func diameter(_ size: DerivedFeature.HoleSize) -> Double { size == .vertex ? vertexDiameter : inscribedDiameter }
    }

    /// A slice at one depth.
    public struct Slice: Sendable {
        public var z: Double
        /// Nothing of the model above `z` outside these loops: the safe one to cut round.
        public var shadow: [Polyline]
        /// The true cross-section (closed loops only), for reference.
        public var section: [Polyline]
        /// Chains of the cross-section that don't close (an open mesh).
        public var openChains: Int
        /// The shadow's area beyond the cross-section, mm²: where the model overhangs the slice (an undercut). Cut at
        /// the shadow it stays; cut at the section it would be cut away.
        public var undercutArea: Double
    }

    public let settings: FromModelSettings
    /// Three corners per triangle, design coordinates.
    public let corners: [SIMD3<Double>]
    /// The model's footprint from above, exact (not grown).
    public let outline: [Polyline]
    /// The model's highest and lowest points, design Z.
    public let top: Double
    public let bottom: Double
    public let levels: [Level]
    public let holes: [Hole]
    /// Flat areas facing down, above the model's bottom (a dado on the underside): they need the part flipped.
    public let downFacing: (count: Int, area: Double)
    /// Nearly flat triangles (within the flat angle) that slope more than the level tolerance across themselves.
    public let nearlyFlat: (count: Int, area: Double)

    /// Analyses a flat model shape; nil for anything else (a vector, or a model on a rotary blank).
    public static func analyse(_ shape: DesignShape, settings: FromModelSettings = FromModelSettings()) -> ModelFeatures? {
        guard let spec = shape.modelSpec, spec.rotary == nil else { return nil }
        var corners: [SIMD3<Double>] = []
        shape.forEachModelTriangle { a, b, c in corners += [a, b, c] }
        guard !corners.isEmpty else { return nil }
        return ModelFeatures(corners: corners, settings: settings)
    }

    public init(corners: [SIMD3<Double>], settings: FromModelSettings = FromModelSettings()) {
        self.settings = settings
        self.corners = corners
        var lo = Double.infinity, hi = -Double.infinity
        for p in corners { lo = min(lo, p.z); hi = max(hi, p.z) }
        top = hi
        bottom = lo
        let outline = ModelSections.shadow(corners, above: -.infinity)
        self.outline = outline
        let cache = ShadowCache(corners: corners)
        let lift = FromModelSettings.floorLift
        // Regions are taken from the outline with its through holes filled: nothing of the model is there at any
        // height, so cutting over them is harmless, and a pocket needn't keep clear of them (a counterbore round a
        // through hole is cleared as one disc, not a ring round an island).
        let solid = outline.filter { $0.signedArea > 0 }

        // Flat triangles, clustered by height.
        struct Flat { var minZ: Double; var maxZ: Double; var area: Double; var centre: Vec2; var down: Bool }
        let cosLimit = cos(settings.flatAngle * .pi / 180)
        var flats: [Flat] = []
        var tilted = (count: 0, area: 0.0)
        var i = 0
        while i + 2 < corners.count {
            let a = corners[i], b = corners[i + 1], c = corners[i + 2]
            i += 3
            let n = simd_cross(b - a, c - a)
            let len = simd_length(n)
            guard len > 1e-12, abs(n.z) / len >= cosLimit else { continue }
            let zs = (min(a.z, b.z, c.z), max(a.z, b.z, c.z))
            if zs.1 - zs.0 > settings.levelTolerance {
                tilted.count += 1
                tilted.area += len / 2
                continue
            }
            flats.append(Flat(minZ: zs.0, maxZ: zs.1, area: len / 2, centre: Vec2((a.x + b.x + c.x) / 3, (a.y + b.y + c.y) / 3),
                              down: n.z < 0))
        }
        nearlyFlat = tilted
        flats.sort { $0.maxZ < $1.maxZ }
        var clusters: [[Flat]] = []
        for f in flats {
            if var last = clusters.last, let lowest = last.map(\.minZ).min(), f.maxZ <= lowest + settings.levelTolerance {
                last.append(f)
                clusters[clusters.count - 1] = last
            } else {
                clusters.append([f])
            }
        }
        let clusterHeights = clusters.map { $0.map(\.maxZ).max()! }

        // A level is a cluster with triangles nothing is above. The rest face down (or are the bottom).
        var levels: [Level] = []
        var exposedCentres: [[Vec2]] = []
        var down = (count: 0, area: 0.0)
        for (k, cluster) in clusters.enumerated() {
            let z = clusterHeights[k]
            let above = cache.shadow(z + lift)
            let exposed = cluster.filter { ModelFeatures.winding($0.centre, above) == 0 }
            for f in cluster where f.down && f.minZ > lo + settings.levelTolerance && ModelFeatures.winding(f.centre, above) != 0 {
                down.count += 1
                down.area += f.area
            }
            guard !exposed.isEmpty else { continue }
            let free = Region.build(from: Clipper.difference(solid, minus: above), fill: .nonZero)
            let held = free.filter { r in exposed.contains { r.contains($0.centre) } }
            let grown = Clipper.offset(above, delta: settings.clearance, join: .round, arcTolerance: 0.001)
            var regions: [Region] = []
            var open = false
            let inner = Clipper.offset(solid, delta: -0.001, join: .miter)
            for r in held {
                regions += Region.build(from: Clipper.difference(r.loops, minus: grown), fill: .nonZero)
                if !Clipper.difference(r.loops, minus: inner).isEmpty { open = true }
            }
            levels.append(Level(z: z, lowest: cluster.map(\.minZ).min()!, area: exposed.reduce(0) { $0 + $1.area },
                                triangles: exposed.count, isTop: k == clusters.count - 1 && abs(z - hi) <= settings.levelTolerance,
                                regions: regions, open: open))
            exposedCentres.append(exposed.map(\.centre))
        }
        self.levels = levels
        self.downFacing = down

        // Holes: the outline's own holes go through; a level's closed single-loop region is a blind hole or a counterbore.
        let box = outline.bounds.insetBy(-1)
        let frame = Polyline([box.min, Vec2(box.max.x, box.min.y), box.max, Vec2(box.min.x, box.max.y)], closed: true)
        func freeLoop(at z: Double, around c: Vec2) -> Polyline? {
            let free = Region.build(from: Clipper.difference([frame], minus: cache.shadow(z)), fill: .nonZero)
            return free.first { $0.contains(c) }?.outer
        }
        let heights = (clusterHeights + [hi]).sorted()
        var holes: [Hole] = []
        func consider(_ loop: Polyline, bottom zb: Double, through: Bool) {
            let pts = ModelFeatures.corners(of: loop)
            // Rectangles and triangles are plainly pockets, not holes.
            guard pts.count >= 5, let fit = ModelFeatures.fitCircle(pts) else { return }
            let d = 2 * fit.radius
            let tol = max(0.01, 0.005 * d)
            let deviation = pts.map { abs($0.distance(to: fit.centre) - fit.radius) }.max() ?? 0
            let inscribed = 2 * ModelFeatures.distance(fit.centre, toLoop: loop.points)
            var verdict = Hole.Verdict.hole
            var zt = zb
            if pts.count < 8 {
                verdict = .tooFewSides(pts.count)
            } else if deviation > tol {
                verdict = .notRound(deviation)
            } else {
                // Climb level by level: just below each, the free area round the centre must be the same circle. The
                // first level where it isn't (a counterbore, the top) is where the hole starts; a mismatch just above
                // the floor means it isn't straight along Z.
                for z in heights where z > zb + settings.levelTolerance {
                    var off = Double.infinity
                    if let upper = freeLoop(at: z - lift, around: fit.centre).map(ModelFeatures.corners(of:)),
                       let f2 = ModelFeatures.fitCircle(upper) {
                        off = max(f2.centre.distance(to: fit.centre), abs(f2.radius - fit.radius),
                                  upper.map { abs($0.distance(to: f2.centre) - f2.radius) }.max() ?? 0)
                    }
                    if off <= tol {
                        zt = z
                    } else {
                        if zt == zb { verdict = .notVertical(off) }
                        break
                    }
                }
            }
            holes.append(Hole(centre: fit.centre, vertexDiameter: d, inscribedDiameter: inscribed, sides: pts.count,
                              bottom: zb, top: zt, through: through, verdict: verdict))
        }
        for loop in outline where loop.signedArea < 0 { consider(loop.reversed, bottom: lo, through: true) }
        for (k, level) in levels.enumerated() where !level.isTop {
            let above = cache.shadow(level.z + lift)
            for r in Region.build(from: Clipper.difference([frame], minus: above), fill: .nonZero)
            where r.holes.isEmpty && !r.outer.points.contains(where: { !box.insetBy(0.5).contains($0) })
                && exposedCentres[k].contains(where: { r.contains($0) }) {
                consider(r.outer, bottom: level.z, through: false)
            }
        }
        self.holes = holes.sorted { ($0.bottom, $0.centre.x, $0.centre.y) > ($1.bottom, $1.centre.x, $1.centre.y) }
    }

    /// The shadow above `z` (`ModelSections.shadow`).
    public func shadow(above z: Double) -> [Polyline] { ModelSections.shadow(corners, above: z) }

    /// The slice at `z`: its shadow, its true cross-section and how far the model overhangs it.
    public func slice(at z: Double) -> Slice {
        let shadow = self.shadow(above: z)
        let (section, open) = ModelFeatures.crossSection(corners, at: z)
        let undercut = section.isEmpty ? 0
            : Region.build(from: Clipper.difference(shadow, minus: section, fill: .evenOdd)).reduce(0) { $0 + $1.area }
        return Slice(z: z, shadow: shadow, section: section, openChains: open, undercutArea: undercut)
    }

    // MARK: Cross-sections

    /// The mesh cut by the plane z = `z0`: closed loops (as the edges chain, either winding) and the number of chains
    /// that don't close. A corner exactly on the plane counts as above it, so each triangle gives one segment or none.
    public static func crossSection(_ corners: [SIMD3<Double>], at z0: Double) -> (loops: [Polyline], open: Int) {
        struct Key: Hashable { var x: Int64; var y: Int64 }
        func key(_ p: Vec2) -> Key { Key(x: Int64((p.x * Clipper.scale).rounded()), y: Int64((p.y * Clipper.scale).rounded())) }
        var segments: [(Vec2, Vec2)] = []
        var i = 0
        while i + 2 < corners.count {
            let t = [corners[i], corners[i + 1], corners[i + 2]]
            i += 3
            var pts: [Vec2] = []
            for k in 0..<3 {
                let p = t[k], q = t[(k + 1) % 3]
                if (p.z >= z0) != (q.z >= z0) {
                    let c = ModelSections.crossing(p, q, z0)
                    pts.append(Vec2(c.x, c.y))
                }
            }
            if pts.count == 2, key(pts[0]) != key(pts[1]) { segments.append((pts[0], pts[1])) }
        }
        var ends: [Key: [Int]] = [:]
        for (k, s) in segments.enumerated() {
            ends[key(s.0), default: []].append(k)
            ends[key(s.1), default: []].append(k)
        }
        var used = [Bool](repeating: false, count: segments.count)
        var loops: [Polyline] = []
        var open = 0
        for start in segments.indices where !used[start] {
            used[start] = true
            var chain = [segments[start].0, segments[start].1]
            // Walk forward from the chain's end, then backward from its start.
            for direction in 0..<2 {
                while true {
                    let tip = direction == 0 ? chain.last! : chain.first!
                    guard let k = ends[key(tip)]?.first(where: { !used[$0] }) else { break }
                    used[k] = true
                    let s = segments[k]
                    let other = key(s.0) == key(tip) ? s.1 : s.0
                    if direction == 0 { chain.append(other) } else { chain.insert(other, at: 0) }
                }
            }
            if chain.count >= 4, key(chain.first!) == key(chain.last!) {
                chain.removeLast()
                loops.append(Polyline(chain, closed: true))
            } else {
                open += 1
            }
        }
        return (loops, open)
    }

    // MARK: Circles

    /// A loop's corners with points on a straight edge dropped: seams, and the extra corners a mesh puts along an edge
    /// (off it by the `Float` rounding of its vertices, well under 0.1 µm at a metre).
    static func corners(of loop: Polyline) -> [Vec2] {
        var pts = loop.points
        if pts.count > 1, pts.first == pts.last { pts.removeLast() }
        var changed = true
        while changed && pts.count > 3 {
            changed = false
            for k in pts.indices {
                let a = pts[(k + pts.count - 1) % pts.count], b = pts[k], c = pts[(k + 1) % pts.count]
                let len = a.distance(to: c)
                if len > 0, abs((c - a).cross(b - a)) / len < 1e-4 {
                    pts.remove(at: k)
                    changed = true
                    break
                }
            }
        }
        return pts
    }

    /// The least-squares circle through `pts` (Kåsa's fit), about their centroid for conditioning.
    static func fitCircle(_ pts: [Vec2]) -> (centre: Vec2, radius: Double)? {
        guard pts.count >= 3 else { return nil }
        var m = Vec2.zero
        for p in pts { m += p }
        m = m / Double(pts.count)
        var sxx = 0.0, sxy = 0.0, syy = 0.0, sx = 0.0, sy = 0.0, sxz = 0.0, syz = 0.0, sz = 0.0
        for p in pts {
            let x = p.x - m.x, y = p.y - m.y, z = x * x + y * y
            sxx += x * x; sxy += x * y; syy += y * y; sx += x; sy += y
            sxz += x * z; syz += y * z; sz += z
        }
        let n = Double(pts.count)
        // Solve [sxx sxy sx; sxy syy sy; sx sy n] [D E F]ᵀ = −[sxz syz sz]ᵀ.
        let a = simd_double3x3(rows: [SIMD3(sxx, sxy, sx), SIMD3(sxy, syy, sy), SIMD3(sx, sy, n)])
        guard abs(a.determinant) > 1e-18 else { return nil }
        let s = a.inverse * SIMD3(-sxz, -syz, -sz)
        let c = Vec2(-s.x / 2, -s.y / 2)
        let r2 = c.x * c.x + c.y * c.y - s.z
        guard r2 > 0 else { return nil }
        return (m + c, r2.squareRoot())
    }

    static func distance(_ p: Vec2, toLoop pts: [Vec2]) -> Double {
        var best = Double.infinity
        for k in pts.indices {
            let a = pts[k], b = pts[(k + 1) % pts.count]
            let d = b - a, l2 = d.dot(d)
            let t = l2 > 0 ? max(0, min(1, (p - a).dot(d) / l2)) : 0
            best = min(best, p.distance(to: a + d * t))
        }
        return best
    }

    /// The non-zero winding number of `p` round `loops`.
    static func winding(_ p: Vec2, _ loops: [Polyline]) -> Int {
        var w = 0
        for loop in loops {
            let n = loop.count
            for k in 0..<n {
                let a = loop.points[k], b = loop.points[(k + 1) % n]
                if a.y <= p.y {
                    if b.y > p.y, (b - a).cross(p - a) > 0 { w += 1 }
                } else if b.y <= p.y, (b - a).cross(p - a) < 0 {
                    w -= 1
                }
            }
        }
        return w
    }

    /// Shadows already worked out, by height.
    private final class ShadowCache: @unchecked Sendable {
        let corners: [SIMD3<Double>]
        var made: [Double: [Polyline]] = [:]
        init(corners: [SIMD3<Double>]) { self.corners = corners }
        func shadow(_ z: Double) -> [Polyline] {
            if let hit = made[z] { return hit }
            let s = ModelSections.shadow(corners, above: z)
            made[z] = s
            return s
        }
    }
}

// MARK: Reports

public extension ModelFeatures {
    /// Notes on how a model is placed against its true size and the material (#180): the part's size, and a warning
    /// when it's scaled, carved shallower or deeper than its true height (File ▸ Import fits large models to the material
    /// and caps their depth), or a different thickness from the material's (often the wrong up axis or unit).
    static func sizeNotes(_ shape: DesignShape, stock: Stock, units u: LengthUnit,
                          advice: FromModelAdvice = .commandLine) -> (info: String, warnings: [String])? {
        guard let spec = shape.modelSpec, spec.rotary == nil else { return nil }
        let natural = spec.naturalSize
        let box = shape.modelBounds ?? shape.bounds
        func len(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
        let info = "“\(shape.name)” is \(u.format(box.width)) × \(u.format(box.height)) × \(u.format(spec.depth)) \(u.symbol)"
            + " as placed; its true size is \(u.format(natural.x)) × \(u.format(natural.y)) × \(u.format(natural.z)) \(u.symbol);"
            + " the material is \(len(stock.thickness)) thick"
        var warnings: [String] = []
        let scaled = abs(shape.scale - 1) > 1e-9
        let squashed = abs(spec.depth - natural.z * shape.scale) > 0.001
        if scaled || abs(spec.depth - natural.z) > 0.001 {
            var what: [String] = []
            if abs(spec.depth - natural.z) > 0.001 { what.append("carved \(len(spec.depth)) deep, not its true \(len(natural.z))") }
            if scaled { what.append("scaled \(String(format: "%.4g", shape.scale))") }
            if squashed && scaled { what.append("its depth out of proportion") }
            warnings.append("“\(shape.name)” is \(what.joined(separator: " and ")): every depth and diameter taken from it is"
                            + " scaled too. " + (advice == .dialog ? "Press Place at True Size for a part's real dimensions."
                                                          : "Import it with --true-size (Place at true size) for a part's real dimensions."))
        }
        if abs(spec.depth - stock.thickness) > 1.0 / 16 * LengthUnit.mmPerInch {
            warnings.append("“\(shape.name)” is \(len(spec.depth)) thick but the material is \(len(stock.thickness)):"
                            + " check the model's up axis and unit.")
        }
        return (info, warnings)
    }

    /// The analysis as lines of text, in `u`: each level, each hole candidate and what was decided, and what's left.
    func report(units u: LengthUnit) -> [String] {
        func len(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
        func area(_ mm2: Double) -> String {
            String(format: u == .inch ? "%.3f in²" : "%.1f mm²", mm2 / (u.mmPerUnit * u.mmPerUnit))
        }
        func xy(_ p: Vec2) -> String { "(\(u.format(p.x)), \(u.format(p.y)))" }
        var lines: [String] = []
        let b = outline.bounds
        let outers = outline.filter { $0.signedArea > 0 }.count, inners = outline.count - outers
        lines.append("Outline: \(outers) loop\(outers == 1 ? "" : "s"), \(inners) hole\(inners == 1 ? "" : "s"),"
                     + " \(u.format(b.width)) × \(u.format(b.height)) \(u.symbol) from \(xy(b.min))")
        lines.append("Model from Z \(len(top)) to \(len(bottom))")
        lines.append("Settings: clearance \(len(settings.clearance)), flat within \(String(format: "%g", settings.flatAngle))°,"
                     + " levels within \(len(settings.levelTolerance))")
        for level in levels {
            var line = "Level Z \(len(level.z))\(level.isTop ? " (top)" : ""): \(area(level.area)) of floor,"
                + " \(level.regions.count) region\(level.regions.count == 1 ? "" : "s")"
            if !level.regions.isEmpty {
                line += " (" + level.regions.map { area($0.area) }.joined(separator: ", ") + ")"
            }
            if level.open { line += ", open at the outline" }
            if level.proud > 1e-6 { line += ", left up to \(u.format(level.proud, decimals: 4)) \(u.symbol): not quite flat" }
            lines.append(line)
        }
        for h in holes {
            let size = "Ø \(u.format(h.vertexDiameter, decimals: 4)) (inscribed \(u.format(h.inscribedDiameter, decimals: 4))) \(u.symbol)"
            let depth = h.through ? "through" : "to Z \(len(h.bottom))"
            let decision: String = switch h.verdict {
            case .hole: "a hole"
            case let .tooFewSides(n): "not a hole: \(n) sides"
            case let .notRound(d): "not a hole: a corner \(u.format(d, decimals: 4)) \(u.symbol) off round"
            case let .notVertical(d): d.isFinite ? "not drilled: not straight along Z (off \(u.format(d, decimals: 4)) \(u.symbol))"
                : "not drilled: not straight along Z"
            }
            lines.append("Hole at \(xy(h.centre)): \(size), \(h.sides) sides, \(depth), from Z \(len(h.top)): \(decision)")
        }
        if downFacing.count > 0 {
            lines.append("\(downFacing.count) flat triangle\(downFacing.count == 1 ? "" : "s") (\(area(downFacing.area))) face down:"
                         + " they can't be cut from the top; the part needs flipping")
        }
        if nearlyFlat.count > 0 {
            lines.append("\(nearlyFlat.count) nearly flat triangle\(nearlyFlat.count == 1 ? "" : "s") (\(area(nearlyFlat.area)))"
                         + " slope more than \(len(settings.levelTolerance)) across: not floors")
        }
        return lines
    }
}
