import Foundation

/// A Turned Profile (#176): an open vector drawn along a rotary blank in the side view, its height above the blank's
/// centreline the radius, turned into a surface of revolution and cut with the existing 3D rotary roughing (optional,
/// its own end mill) and 3D rotary finishing (the operation's bit), as a moulding is cut with the 3D strategies.
/// Format 36.
///
/// Outside the profile's ends the blank is left whole, as stubs for the chuck's jaws and the tailstock's live centre.
/// The cutter keeps `chuckClearance` from the jaw face (`RotaryStock.jawFace`) and `tailstockClearance` from the blank's
/// tailstock end (see `TurnedProfile` for the geometry and its refusals).
public struct TurningParams: Hashable, Codable, Sendable {
    /// The shape drawn as the half-profile.
    public var profileID: UUID
    /// A roughing pass with its own end mill before the finish; nil = finish only.
    public var roughing: TurningRoughing?
    /// The finish, with the operation's bit. Its start and end are the turning's own (`startX` and `endX` are ignored).
    public var finish: RotaryFinishParams
    /// The gap between the jaw face and the nearest cutter edge, mm; nil = `defaultClearance`.
    public var chuckClearance: Double?
    /// The gap between the blank's tailstock end and the nearest cutter edge, mm; nil = `defaultClearance`. 0 only
    /// with no tailstock (`RotaryFixtures.noTailstock`).
    public var tailstockClearance: Double?

    public init(profileID: UUID, roughing: TurningRoughing? = nil, finish: RotaryFinishParams = TurningParams.defaultFinish,
                chuckClearance: Double? = nil, tailstockClearance: Double? = nil) {
        self.profileID = profileID
        self.roughing = roughing
        self.finish = finish
        self.chuckClearance = chuckClearance
        self.tailstockClearance = tailstockClearance
    }

    /// The project file format a turning needs: an older build can't read it.
    public static let formatVersion = 36

    /// Each end's clearance when none is set: half an inch, as a model is fitted to the blank
    /// (`RotaryPlacement.endClearance`).
    public static let defaultClearance = RotaryPlacement.endClearance

    /// A new turning's finish: one spiral, 15% of the bit per turn, as the demo table leg's.
    public static let defaultFinish = RotaryFinishParams(pattern: .spiral, stepoverFraction: 0.15)

    public var chuckGap: Double { max(0, chuckClearance ?? Self.defaultClearance) }
    public var tailstockGap: Double { max(0, tailstockClearance ?? Self.defaultClearance) }
}

/// A turning's roughing: the stock round the turned surface cleared in layers with an end mill
/// (`Rotary3DRoughing`), leaving its allowance for the finish.
public struct TurningRoughing: Hashable, Codable, Sendable {
    public var tool: Tool
    /// Its start and end are the turning's own (`startX` and `endX` are ignored).
    public var params: RotaryRoughParams

    public init(tool: Tool, params: RotaryRoughParams = RotaryRoughParams()) {
        self.tool = tool
        self.params = params
    }
}

/// A turning's half-profile as a radius along the blank, and the surface it's cut to.
///
/// **Why it can't gouge.** The surface the drop-cutter works on lies on or outside the drawn profile everywhere:
/// 1. the profile is flattened within `tolerance`, so the drawn curve lies within `tolerance` of the polyline; the radius
///    used (`envelope`) is the upper edge of the polyline grown by `tolerance` all round (each segment moved out square
///    to itself, joined round convex corners from outside), so it covers steep and vertical spans too;
/// 2. the mesh is circumscribed (`mesh`): each ring's vertices are at r / cos(π/n), so its flat facets touch the circle
///    of radius r at their middles and lie outside it everywhere, and between rings the facets are planar trapezoids
///    whose trace at each X is the polygon edge at the envelope's radius there.
/// The cost is material left: at most twice `tolerance` beside the curve plus the facets' r(1/cos(π/n) − 1).
public struct TurnedProfile: Sendable {
    /// Why a profile can't be turned.
    public typealias Refusal = MouldingSweep.Refusal

    /// The flattened profile, (x along the blank, radius), x never decreasing.
    public var points: [Vec2]
    /// Upper envelope of `points` grown by the flattening tolerance, as (x, radius) stations, x increasing.
    public var envelope: [Vec2]
    /// X ranges drawn on the blank's surface, left uncut (taken out to the blank's corners).
    public var surfaceSpans: [ClosedRange<Double>]
    /// Surface spans found only by `measuredSlack` (#331): level runs drawn at the drawing's own face, which is off the
    /// entered blank's by more than `onSurface`, with the radius they're drawn at.
    public var measuredSpans: [(span: ClosedRange<Double>, drawn: Double)] = []
    /// Level runs on a square bar drawn just under its faces, past `measuredSlack` but within `nearFace`: turned round
    /// there, which loses the square (#331).
    public var nearFaceRuns: [(span: ClosedRange<Double>, drawn: Double)] = []
    public var minX: Double { points.first?.x ?? 0 }
    public var maxX: Double { points.last?.x ?? 0 }
    public var maxRadius: Double { points.map(\.y).max() ?? 0 }
    public var minRadius: Double { points.map(\.y).min() ?? 0 }

    /// How close to the blank's surface a span counts as drawn on it, mm.
    public static let onSurface = 0.05
    /// How far a level run at the drawing's top may sit from the entered blank's face and still count as drawn on the
    /// surface, mm (#331): about 1/32 in, so a blank entered at its measured size (2.010 in, 1.990 in) leaves a pommel
    /// drawn on a 2.000 in bar's faces uncut. Erring this way leaves wood, never cuts what was drawn to stay square.
    public static let measuredSlack = 0.8
    /// The shortest level run `measuredSlack` applies to, mm: shorter than a pommel, longer than a bead's top chord.
    public static let measuredRun = 3.0
    /// Below a square bar's faces, how far a level run is warned as turning it round, mm.
    public static let nearFace = 2.0
    /// How far past the blank's outer radius (a square bar's corners) the stubs and surface spans are taken, so the
    /// drop-cutter never cuts them. Both the roughing and the finish ride over them at least this far clear of the blank
    /// as entered. It was 0.05 mm, and the finish passed that close to a square pommel's corners, so a bar a hundredth of an
    /// inch oversize had its "uncut" corners shaved (#324). A tenth of an inch leaves a square bar up to 0.14 in oversize
    /// across its flats (a round blank up to 0.2 in across) untouched there.
    public static let aboveStock = 0.1 * 25.4
    /// Allowance for the mesh's single-precision vertices, mm.
    public static let floatAllowance = 1e-4

    /// Reads `line` (design coordinates) as a half-profile on `stock`'s rotary blank: its height above the blank's
    /// centreline (sheet Y = `stock.height / 2`) is the radius. A line drawn wholly below the centreline is read as its
    /// mirror.
    public init(_ line: Polyline, stock: Stock, tolerance: Double, units: LengthUnit = .mm) throws(Refusal) {
        func fmt(_ mm: Double) -> String { "\(units.format(mm)) \(units.symbol)" }
        // Positions along the blank as the G-code gives them, from X zero (#296).
        func at(_ x: Double) -> String { fmt(stock.workAlong(x)) }
        func both(_ mm: Double) -> String {
            "\(LengthUnit.inch.format(mm)) in (\(LengthUnit.mm.format(mm)) mm)"
        }
        guard let blank = stock.rotary else { throw Refusal(message: "A Turned Profile needs a rotary blank.") }
        guard !line.isClosed else {
            throw Refusal(message: "The profile has to be an open line along the blank; the one chosen is closed. Draw only the "
                + "half-profile, from one end of the part to the other, above the blank's centreline.")
        }
        let axis = stock.height / 2
        var pts = line.deduplicated(tolerance: 1e-6).points.map { Vec2($0.x, $0.y - axis) }
        guard pts.count >= 2 else { throw Refusal(message: "The profile has no length.") }
        let above = pts.contains { $0.y > 1e-6 }, below = pts.contains { $0.y < -1e-6 }
        if above && below {
            let cross = zip(pts, pts.dropFirst()).first { ($0.y > 0) != ($1.y > 0) }.map { $0.0.x } ?? pts[0].x
            throw Refusal(message: "The profile crosses the blank's centreline (near X \(at(cross))): it would cut the part in "
                + "two. Draw only the half above the centreline; it must stay off the axis.")
        }
        if below { pts = pts.map { Vec2($0.x, -$0.y) } }
        if pts[pts.count - 1].x < pts[0].x { pts.reverse() }
        // Undercuts: a tool pointing at the axis can't reach under a profile that runs back along the blank.
        for i in 1..<pts.count where pts[i].x < pts[i - 1].x - 1e-6 {
            let back = pts[i...].prefix { $0.x < pts[i - 1].x }.map(\.x).min() ?? pts[i].x
            throw Refusal(message: "The profile runs back along the blank between X \(at(back)) and \(at(pts[i - 1].x)): an undercut a "
                + "tool pointing at the axis can't reach. Draw it so it only moves one way along the blank (straight up or down "
                + "steps are fine).")
        }
        for i in pts.indices { pts[i].x = max(pts[i].x, i > 0 ? pts[i - 1].x : -.infinity) }
        guard pts[pts.count - 1].x - pts[0].x > 0.1 else {
            throw Refusal(message: "The profile has no length along the blank: draw it with its length along X.")
        }
        if let low = pts.min(by: { $0.y < $1.y }), low.y <= 0.01 {
            throw Refusal(message: "The profile touches the blank's centreline (at X \(at(low.x))): the part would come apart "
                + "there. Keep every point of it above the axis.")
        }
        let top = pts.map(\.y).max() ?? 0
        // Level runs (#331): consecutive segments rising or falling no more than `onSurface` overall, at least
        // `measuredRun` long, as (span, the radius they're drawn at).
        var runs: [(span: ClosedRange<Double>, drawn: Double)] = []
        var i = 1
        while i < pts.count {
            var j = i, lo = min(pts[i - 1].y, pts[i].y), hi = max(pts[i - 1].y, pts[i].y)
            guard pts[i].x > pts[i - 1].x, hi - lo <= Self.onSurface else { i += 1; continue }
            while j + 1 < pts.count, pts[j + 1].x > pts[j].x,
                  max(hi, pts[j + 1].y) - min(lo, pts[j + 1].y) <= Self.onSurface {
                j += 1
                lo = min(lo, pts[j].y)
                hi = max(hi, pts[j].y)
            }
            if pts[j].x - pts[i - 1].x >= Self.measuredRun { runs.append((pts[i - 1].x...pts[j].x, (lo + hi) / 2)) }
            i = j + 1
        }
        // Read as drawn on the surface: level runs at the drawing's top, its own face, within `measuredSlack` of the
        // entered blank's.
        let measured = runs.filter { abs($0.drawn - blank.radius) > Self.onSurface && abs($0.drawn - blank.radius) <= Self.measuredSlack
            && top - $0.drawn <= Self.onSurface }
        func inMeasured(_ p: Vec2) -> Bool { measured.contains { $0.span.contains(p.x) && abs(p.y - $0.drawn) <= Self.onSurface } }
        if let over = pts.filter({ $0.y > blank.radius + Self.onSurface && !inMeasured($0) }).map(\.y).max() {
            throw Refusal(message: "The profile is bigger than the blank: it reaches \(both(over)) from the axis, and the blank's "
                + (blank.shape == .cylinder ? "radius" : "faces are") + " \(both(blank.radius)) from it. If it was imported, check the "
                + "unit it was read in (a drawing in millimetres read as inches comes out 25.4 times too big). On a square bar, a "
                + "span drawn on the faces is left square.")
        }
        if pts[0].x < -1e-6 || pts[pts.count - 1].x > blank.length + 1e-6 {
            throw Refusal(message: "The profile runs past an end of the blank (from X \(at(pts[0].x)) to \(at(pts[pts.count - 1].x)); "
                + "the blank is \(fmt(blank.length)) long).")
        }
        points = pts
        // Spans drawn on the surface: both ends of a segment within `onSurface` of the face radius.
        var spans: [ClosedRange<Double>] = []
        for i in 1..<pts.count where abs(pts[i - 1].y - blank.radius) <= Self.onSurface && abs(pts[i].y - blank.radius) <= Self.onSurface
            && pts[i].x > pts[i - 1].x {
            if let last = spans.last, abs(last.upperBound - pts[i - 1].x) < 1e-9 {
                spans[spans.count - 1] = last.lowerBound...pts[i].x
            } else {
                spans.append(pts[i - 1].x...pts[i].x)
            }
        }
        for run in measured {
            if let k = spans.firstIndex(where: { $0.overlaps(run.span) }) {
                spans[k] = min(spans[k].lowerBound, run.span.lowerBound)...max(spans[k].upperBound, run.span.upperBound)
            } else {
                spans.append(run.span)
            }
        }
        spans.sort { $0.lowerBound < $1.lowerBound }
        // Spans that now touch or overlap are one.
        var merged: [ClosedRange<Double>] = []
        for sp in spans {
            if let last = merged.last, sp.lowerBound <= last.upperBound + 1e-9 {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, sp.upperBound)
            } else {
                merged.append(sp)
            }
        }
        surfaceSpans = merged
        measuredSpans = measured
        if blank.shape == .squareBar {
            nearFaceRuns = runs.filter { blank.radius - $0.drawn > Self.measuredSlack && blank.radius - $0.drawn <= Self.nearFace }
        }
        envelope = Self.upperEnvelope(pts, grownBy: tolerance)
    }

    /// The upper edge of `pts` (x never decreasing) grown by `t` all round, as stations whose straight interpolation
    /// lies on or above it.
    ///
    /// Each segment's offset (moved `t` out along its left normal, which points away from the part) is a straight piece;
    /// at a corner where the profile turns down (convex), the gap between the two offsets is covered from outside by
    /// tangent pieces (the mitre, or several where the turn is sharp). The envelope is the highest piece over each X.
    /// Every piece's ends are stations, so between two stations the same pieces are present, each straight, and their
    /// highest is a convex function of X, which lies on or below the straight line between its values at the stations.
    static func upperEnvelope(_ pts: [Vec2], grownBy t: Double) -> [Vec2] {
        var pieces: [(Vec2, Vec2)] = []
        func normal(_ a: Vec2, _ b: Vec2) -> Vec2? {
            let d = b - a
            let l = d.length
            return l < 1e-12 ? nil : Vec2(-d.y / l, d.x / l)
        }
        var normals: [Vec2?] = []
        for i in 0..<(pts.count - 1) {
            let n = normal(pts[i], pts[i + 1])
            normals.append(n)
            if let n { pieces.append((pts[i] + n * t, pts[i + 1] + n * t)) }
        }
        // Round each vertex (and the two ends) from outside: tangent pieces to the circle of radius t, each spanning at
        // most 45°, from the incoming normal to the outgoing one (turning clockwise, the convex way), so the circle is
        // inside them.
        func cap(_ c: Vec2, from a0: Double, to a1: Double) {
            var sweep = a0 - a1
            while sweep < 0 { sweep += 2 * .pi }
            guard sweep > 1e-9 else { return }
            let k = max(1, Int((sweep / (Double.pi / 4)).rounded(.up)))
            let step = sweep / Double(k), reach = t / cos(step / 2)
            var prev = c + Vec2(cos(a0), sin(a0)) * t
            for j in 0..<k {
                let mid = a0 - step * (Double(j) + 0.5)
                let corner = c + Vec2(cos(mid), sin(mid)) * reach
                pieces.append((prev, corner))
                prev = corner
            }
            pieces.append((prev, c + Vec2(cos(a1), sin(a1)) * t))
        }
        let valid = normals.compactMap { $0 }
        guard let firstN = valid.first, let lastN = valid.last else { return pts }
        // The ends: round from straight down... the start from pointing back along the blank (−X) over the top to the
        // first normal, the end from the last normal over to pointing on along it (+X).
        cap(pts[0], from: Double.pi, to: atan2(firstN.y, firstN.x))
        cap(pts[pts.count - 1], from: atan2(lastN.y, lastN.x), to: 0)
        var incoming: Vec2? = nil
        for i in 0..<(pts.count - 1) {
            guard let n = normals[i] else { continue }
            if let m = incoming {
                let a0 = atan2(m.y, m.x), a1 = atan2(n.y, n.x)
                // Convex (turning clockwise, right): the offsets part, and the gap is capped. Concave: they cross.
                let cross = m.x * n.y - m.y * n.x
                if cross < -1e-12 { cap(pts[i], from: a0, to: a1) }
            }
            incoming = n
        }
        // Stations: every piece's ends, inside the profile's span grown by t.
        var xs = pieces.flatMap { [$0.0.x, $0.1.x] }
        xs.sort()
        var stations: [Double] = []
        for x in xs where stations.last.map({ x - $0 > 1e-9 }) ?? true { stations.append(x) }
        // Highest piece over each station, with a sweep over the pieces sorted by their low end. Each station gives the
        // highest from the left (pieces running into it), at it (every piece touching it, a vertical one included) and
        // to the right (pieces running on from it), so a vertical jump stays vertical: between two stations only the
        // pieces spanning the gap count, and the straight line between their limits is on or above them.
        let sorted = pieces.map { $0.0.x <= $0.1.x ? $0 : ($0.1, $0.0) }.sorted { $0.0.x < $1.0.x }
        var out: [Vec2] = []
        out.reserveCapacity(stations.count * 2)
        var next = 0
        var active: [(Vec2, Vec2)] = []
        let eps = 1e-9
        for x in stations {
            while next < sorted.count, sorted[next].0.x <= x + eps { active.append(sorted[next]); next += 1 }
            active.removeAll { $0.1.x < x - eps }
            var left = -Double.infinity, at = -Double.infinity, right = -Double.infinity
            for (a, b) in active {
                let w = b.x - a.x
                let y = w < 1e-12 ? max(a.y, b.y) : a.y + (b.y - a.y) * min(1, max(0, (x - a.x) / w))
                at = max(at, y)
                if w >= 1e-12, a.x < x - eps { left = max(left, y) }
                if w >= 1e-12, b.x > x + eps { right = max(right, y) }
            }
            guard at.isFinite else { continue }
            for v in [left, at, right] where v.isFinite {
                if let last = out.last, abs(last.x - x) < 1e-12, abs(last.y - v) < 1e-12 { continue }
                out.append(Vec2(x, v))
            }
        }
        return out
    }

    /// The stretches of the profile that are turned: from its start to its end, less the spans drawn on the blank's
    /// surface, which are left uncut. Empty when the whole profile is on the surface.
    public var turnedStretches: [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        var from = minX
        for span in surfaceSpans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if span.lowerBound > from + 1e-6 { out.append(from...span.lowerBound) }
            from = max(from, span.upperBound)
        }
        if maxX > from + 1e-6 { out.append(from...maxX) }
        return out
    }

    /// The drawn radius at `x` (the flattened polyline's), or nil outside the profile.
    public func radius(at x: Double) -> Double? {
        guard x >= minX - 1e-9, x <= maxX + 1e-9 else { return nil }
        var best: Double?
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            guard x >= a.x - 1e-9, x <= b.x + 1e-9 else { continue }
            let y = b.x - a.x < 1e-12 ? max(a.y, b.y) : a.y + (b.y - a.y) * (x - a.x) / (b.x - a.x)
            best = max(best ?? y, y)
        }
        return best
    }

    /// The mesh's radius profile along the whole blank: the stubs (from the blank's chuck end to the profile, and from it
    /// to the tailstock end) and the surface spans out past the blank's corners, the rest the envelope.
    public func meshProfile(blank: RotaryStock) -> [(x: Double, r: Double)] {
        let stub = blank.outerRadius + Self.aboveStock
        func inSpan(_ x: Double) -> Bool { surfaceSpans.contains { $0.contains(x) } }
        // The envelope stations inside the profile's ends, plus a station just outside each span so the profile's own
        // radius resumes right at its end.
        var stations = envelope.filter { $0.x >= minX && $0.x <= maxX }
        func envelopeAt(_ x: Double) -> Double {
            let here = envelope.filter { abs($0.x - x) < 1e-12 }.map(\.y)
            if let top = here.max() { return top }
            guard let j = envelope.firstIndex(where: { $0.x >= x }) else { return envelope.last?.y ?? 0 }
            guard j > 0 else { return envelope[0].y }
            let a = envelope[j - 1], b = envelope[j]
            return b.x - a.x < 1e-12 ? max(a.y, b.y) : a.y + (b.y - a.y) * (x - a.x) / (b.x - a.x)
        }
        for span in surfaceSpans {
            for x in [span.lowerBound - 1e-3, span.upperBound + 1e-3] where x > minX && x < maxX {
                stations.append(Vec2(x, envelopeAt(x)))
            }
        }
        for x in [minX, maxX] where !stations.contains(where: { abs($0.x - x) < 1e-12 }) {
            stations.append(Vec2(x, envelopeAt(x)))
        }
        // Stable by X: a station's left, at and right values stay in that order.
        stations = stations.enumerated().sorted { ($0.element.x, $0.offset) < ($1.element.x, $1.offset) }.map(\.element)
        var out: [(x: Double, r: Double)] = [(0, stub)]
        if minX > 1e-9 { out.append((minX, stub)) }
        for s in stations { out.append((s.x, inSpan(s.x) ? stub : max(s.y, 0.01))) }
        if maxX < blank.length - 1e-9 { out.append((maxX, stub)) }
        out.append((blank.length, stub))
        // Drop exact repeats.
        var clean: [(x: Double, r: Double)] = []
        for p in out where clean.last.map({ abs($0.x - p.x) > 1e-12 || abs($0.r - p.r) > 1e-12 }) ?? true { clean.append(p) }
        return clean
    }

    /// Segments round the axis so the facets leave no more than `tolerance` at radius `maxRadius`.
    public static func segments(maxRadius: Double, tolerance: Double) -> Int {
        guard maxRadius > 0, tolerance > 0 else { return 96 }
        let c = 1 / (1 + tolerance / maxRadius)   // circumscribed: r / cos(π/n) − r ≤ tol
        let n = Int((Double.pi / acos(min(c, 1 - 1e-12))).rounded(.up))
        return min(720, max(96, n))
    }

    /// The closed surface of revolution the toolpaths cut to, about +X in the blank's frame (x along the blank from its
    /// chuck end), circumscribed (`inscribed` is for the planted-gouge test only).
    /// `dip` is how far the generator lets the middle of a move between two drop-cutter points sag below the surface
    /// (`Rotary3DGenerator.refine`, and the merge after it): the surface is grown by it too, so even there the cutter
    /// stays on or outside the drawn profile.
    public func mesh(blank: RotaryStock, tolerance: Double, name: String, dip: Double = 0, inscribed: Bool = false,
                     segments forced: Int? = nil) -> MeshModel {
        let profile = meshProfile(blank: blank)
        // The facets' tolerance matters where the cutter cuts: no farther out than the blank's corners. The stubs and spans,
        // `aboveStock` past them, only have to stay outside the blank.
        let n = forced ?? Self.segments(maxRadius: blank.outerRadius, tolerance: tolerance)
        let grow = inscribed ? 1 : 1 / cos(Double.pi / Double(n))
        let pad = inscribed ? 0 : Self.floatAllowance + max(0, dip)
        return MeshModel.revolvedSurface(name: name, profile: profile.map { ($0.x, ($0.r + pad) * grow) }, segments: n)
    }
}

extension MeshModel {
    /// A closed surface of revolution about +X: `profile` gives (x, distance from the axis) from one end to the other
    /// (mm), turned through `segments` steps round the axis, with flat ends. The vertices of each ring are at the given
    /// distance (so a circle of that radius is inscribed in it only after `TurnedProfile.mesh` grows it). Angles
    /// follow the rotary blank's (from +Z toward +Y), and the triangles face outward.
    static func revolvedSurface(name: String, profile: [(x: Double, r: Double)], segments: Int) -> MeshModel {
        let n = max(3, segments)
        var pos: [Float] = []
        var idx: [UInt32] = []
        pos.reserveCapacity(profile.count * n * 3 + 6)
        for (x, r) in profile {
            for j in 0..<n {
                let a = 2 * Double.pi * Double(j) / Double(n)
                pos += [Float(x), Float(r * sin(a)), Float(r * cos(a))]
            }
        }
        func v(_ i: Int, _ j: Int) -> UInt32 { UInt32(i * n + (j % n)) }
        for i in 0..<(profile.count - 1) {
            for j in 0..<n {
                idx += [v(i, j), v(i + 1, j), v(i + 1, j + 1), v(i, j), v(i + 1, j + 1), v(i, j + 1)]
            }
        }
        for (i, outward) in [(0, -1.0), (profile.count - 1, 1.0)] where profile[i].r > 1e-9 {
            let c = UInt32(pos.count / 3)
            pos += [Float(profile[i].x), 0, 0]
            for j in 0..<n {
                idx += outward > 0 ? [c, v(i, j + 1), v(i, j)] : [c, v(i, j), v(i, j + 1)]
            }
        }
        return MeshModel(name: name, positions: pos, indices: idx)
    }
}
