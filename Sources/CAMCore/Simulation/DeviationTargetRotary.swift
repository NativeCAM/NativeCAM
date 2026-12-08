import Foundation
import simd

/// The deviation map on a rotary blank (#250): the target on the rotary simulation's own cells (`RadialGrid`), laid
/// flat as its unrolled sheet (`RadialGrid.unrolled`) so `DeviationMap`, its clusters and its image work on it as they
/// do on a flat job. A cell's target Z is the target's distance from the axis less the sheet's radius, so the value is
/// the radial difference: + material left, − a gouge.
///
/// What's compared (indexed faces are compared on their own grids, `DeviationTargetFaces.swift`):
/// - **3D rotary roughing and finishing:** the model's outside along the ray from the axis (`RotaryDropCutter`'s
///   farthest crossing, as the preview shows it), grown by the roughing allowance all round when comparing against it
///   (`GrownRotaryModel`, as rotary roughing grows its bit). A ray that
///   crosses the model an even number of times (the axis isn't inside it there) is hidden: counted, not compared.
/// - **Turned Profile:** the drawn profile itself (`TurnedProfile.radius(at:)`), not the surface the cutter follows,
///   which is built a little outside it. Its spans drawn on the blank's surface are gouges only. Never grown by the
///   roughing allowance (#355): a Turned Profile's finish always runs with its roughing, so its stock is finished.
/// - **Rounding:** the diameter it turns the blank down to, over the stretch its cutter's centre covers.
/// - **Wrapped profiles, pockets, drilled holes, flutes, chamfers and edge profiles:** each bit's own envelope round the
///   axis, stamped from the drawing (`DeviationTargetWrapped.swift`); gouges only, but a flute over a model or a turned
///   profile stays two-sided. An edge profile's waste side isn't compared (counted). Wrapped V-carves and prisms aren't
///   judged: the cells their cutter reaches are counted.
/// - **Stubs and the rest of the blank:** gouges only, against the blank as entered (a square bar keeps its square) or
///   the rounding's diameter where a rounding covers it. Inside the chuck's jaws nothing is compared.
///
/// Where a 3D toolpath's cutter reaches past its model's ends, nothing is compared (counted as near an end): the
/// cutter rides the model's end face there, and the stock beyond isn't the design's.
///
/// The slope correction is radial: the difference times n·r̂ = 1 / √(1 + (∂r/∂x)² + (∂r/(r∂θ))²), from the target's
/// own cells by central differences (across the seam too).
///
/// It compares NativeCAM's toolpaths, or a file read back under NativeCAM's own A convention, with the design: it can't
/// tell whether A turns the way the machine does, or whether Reversed is set right.
extension DeviationTarget {
    /// The rotary part of a target: how to read its unrolled cells back as positions on the blank.
    public struct Radial: Sendable, Equatable {
        /// The sheet's Z = 0 is this far from the axis, mm (`RadialGrid.radius`).
        public let radius: Double
        /// Sheet Y of A0 (`RadialGrid.centerY`).
        public let centerY: Double
        /// Design X of the G-code's X zero along the blank (the jaw face).
        public let xZero: Double
        /// Rays that miss the model or cross it an even number of times: not compared.
        public let hidden: Int
        /// Cells within a cutter's reach past the end of a 3D toolpath's model or of a Rounding: not compared.
        public let nearEnds: Int
        /// Cells inside the chuck's jaws: not compared.
        public let jaws: Int
        /// Indexed-face toolpaths whose cuts aren't compared: on faces with nothing the map judges (`DeviationJob`
        /// counts them; `buildRotary` alone counts every indexed toolpath).
        public var indexed: Int = 0
        /// Whether a Rounding is among the designs.
        public var rounding = false
        /// Whether a 3D rotary toolpath's model is among the designs (#355: the report names what it compared with).
        public var model = false
        /// Whether a Turned Profile is among the designs.
        public var turned = false
        /// Wrapped 2.5D operations whose cuts aren't judged round the blank (`stampWrapped` doesn't design them): their
        /// names, in the job's order.
        public var notJudged: [String] = []
        /// Cells past a profile's toolpath on the waste side, where its leads may go, that no other toolpath designs: not
        /// compared.
        public var leads = 0
        /// Cells on the waste side of a wrapped edge profile's edges, where its passes' leads and entries go, that no other
        /// toolpath designs (#379): not compared.
        public var edgeWaste = 0

        /// The angle (degrees, −180…180) of sheet Y `y`.
        public func degrees(atY y: Double) -> Double {
            var a = (y - centerY) / radius * 180 / .pi
            while a > 180 { a -= 360 }
            while a <= -180 { a += 360 }
            return a
        }

        /// The G-code's X along the blank of design X `x`.
        public func along(_ x: Double) -> Double { x - xZero }
    }

    /// Whether a rotary job has anything the deviation map judges: round the blank (`radialComparable`), or on an
    /// indexed face (`facesComparable`).
    public static func rotaryComparable(_ project: Project) -> Bool {
        radialComparable(project) || facesComparable(project)
    }

    /// Whether a rotary job has anything the radial comparison judges: a 3D rotary toolpath on a model, a Turned Profile
    /// or a Rounding.
    public static func radialComparable(_ project: Project) -> Bool {
        project.operations.contains { op in
            guard op.enabled else { return false }
            switch op.kind {
            case .rotaryFinish, .rotaryRough: return project.shapes(for: op).contains { !$0.isKeepOut && $0.modelSpec?.rotary != nil }
            case .turning, .rounding: return true
            default: return project.stock.rotary?.isWrapped == true && wrappedDesignable(op)
            }
        }
    }

    /// Builds the rotary target for `project` on `grid`'s cells. `job` is the project's generated job: it gives each
    /// toolpath's reach along the blank. As on a flat job, the simulated toolpaths themselves (a G-code file's) play no
    /// part.
    public static func buildRotary(project: Project, job: JobResult, grid: RadialGrid, against: Against = .model) throws -> DeviationTarget {
        guard let blank = project.stock.rotary else { throw Refusal.nothing }
        guard radialComparable(project) else { throw Refusal.rotary }
        let stock = project.stock
        let cols = grid.columns, rws = grid.rows, n = cols * rws
        let a = against.allowance
        func x(_ c: Int) -> Double { grid.originX + Double(c) * grid.cellSize }

        // The blank as entered: what the stubs keep, and the only clamp on a design (#348 tryout: never a Rounding's
        // diameter, which would let a Rounding cut too small read as within tolerance).
        let base = (0..<n).map { Double(grid.initial[$0 / cols]) }
        var r = [Double](repeating: .infinity, count: n)
        var kind = [Kind](repeating: .none, count: n)
        var skipped = [Bool](repeating: false, count: n)
        // Cells a 3D model or a Turned Profile designs. Where several do, the outermost wins, whatever the job's order:
        // a toolpath that cuts below it is a gouge into what another design keeps.
        var designed = [Bool](repeating: false, count: n)
        var isHidden = [Bool](repeating: false, count: n)
        var tools: [Tool] = []
        /// Takes `v` as cell `i`'s design when it's further out than the design it has (`surround` wins a tie).
        func design(_ i: Int, _ v: Double, _ k: Kind) {
            if !designed[i] || v > r[i] || (v == r[i] && k == .surround) {
                r[i] = v
                kind[i] = k
            }
            designed[i] = true
            skipped[i] = false
            isHidden[i] = false
        }

        /// The X range a toolpath's cutter centre covers while feeding, from the job.
        func reach(_ op: CAMOperation, tool: Tool? = nil) -> ClosedRange<Double>? {
            var lo = Double.infinity, hi = -Double.infinity
            for tp in job.toolpaths where tp.sourceOperationID == op.id && (tool == nil || tp.tool == tool) {
                tp.forEachMotion { s, m in
                    guard m.kind != .rapid, m.kind != .dwell else { return }
                    lo = min(lo, s.x, m.end.x)
                    hi = max(hi, s.x, m.end.x)
                }
            }
            return lo <= hi ? lo...hi : nil
        }

        let ops = project.operations.filter(\.enabled)

        // 3D rotary roughing and finishing on models: the model's outside along each ray.
        var hidden = 0, nearEnds = 0
        var hasModel = false, hasTurned = false
        for op in ops {
            switch op.kind {
            case .rotaryFinish, .rotaryRough: break
            default: continue
            }
            let models = project.shapes(for: op).filter { !$0.isKeepOut && $0.modelSpec?.rotary != nil }
            guard !models.isEmpty, let span = reach(op) else { continue }
            tools.append(op.tool)
            var tri: [Double] = []
            for m in models { m.forEachBlankTriangle { p, q, s in tri.append(contentsOf: [p.x, p.y, p.z, q.x, q.y, q.z, s.x, s.y, s.z]) } }
            guard let probe = RotaryDropCutter(probe: tri, angleBins: 360) else { continue }
            hasModel = true
            let onModel = max(probe.minX, span.lowerBound)...min(probe.maxX, span.upperBound)
            let reachLo = span.lowerBound - op.tool.radius, reachHi = span.upperBound + op.tool.radius
            let hits = ParallelResults<SIMD2<Float>>(count: n, initial: SIMD2(.nan, 0))
            let g = grid
            RotaryDropCutter.concurrently(n, chunk: 512) { range in
                for i in range {
                    let xc = g.originX + Double(i % cols) * g.cellSize
                    guard onModel.lowerBound <= onModel.upperBound, onModel.contains(xc) else { continue }
                    let hit = probe.crossings(x: xc, angle: g.angle(row: i / cols))
                    hits[i] = SIMD2(hit.outer.map(Float.init) ?? .nan, Float(hit.count))
                }
            }
            let found = hits.array
            // Against the allowance: the model grown by it all round, as rotary roughing grows its bit (`GrownRotaryModel`,
            // #362), at each cell whose ray meets the model.
            var grownRadius: [Double]? = nil
            if let grown = GrownRotaryModel(triangles: tri, allowance: a) {
                let cells = (0..<n).filter { i in
                    let xc = g.originX + Double(i % cols) * g.cellSize
                    return onModel.lowerBound <= onModel.upperBound && onModel.contains(xc) && !found[i].x.isNaN
                }
                let radii = grown.radii(cells.map { (g.originX + Double($0 % cols) * g.cellSize, g.angle(row: $0 / cols)) })
                var all = [Double](repeating: -.infinity, count: n)
                for (k, i) in cells.enumerated() { all[i] = radii[k] }
                grownRadius = all
            }
            for c in 0..<cols {
                let xc = x(c)
                let inModel = onModel.lowerBound <= onModel.upperBound && onModel.contains(xc)
                let inReach = xc > reachLo && xc < reachHi
                guard inModel || inReach else { continue }
                for j in 0..<rws {
                    let i = j * cols + c
                    guard inModel else {
                        // Past the model's ends, within the cutter's reach: the cutter rides the end face; not the design's.
                        if !designed[i] { skipped[i] = true }
                        continue
                    }
                    let h = found[i]
                    if h.x.isNaN || Int(h.y) % 2 == 0 {
                        if !designed[i] {
                            skipped[i] = false
                            isHidden[i] = true
                        }
                        continue
                    }
                    design(i, min(max(Double(h.x) + a, grownRadius?[i] ?? -.infinity), base[i]), .model)
                }
            }
        }

        // Turned Profiles: the drawn profile, + and −; spans drawn on the surface, gouges only against the blank.
        for op in ops {
            guard case let .turning(p) = op.kind,
                  case let .success(s) = TurningGenerator.surface(op: op, params: p, shapes: project.shapes(for: op), stock: stock,
                                                                 machine: project.machine) else { continue }
            tools.append(op.tool)
            if let rough = p.roughing { tools.append(rough.tool) }
            hasTurned = true
            let profile = s.profile
            for c in 0..<cols {
                let xc = x(c)
                guard xc >= profile.minX, xc <= profile.maxX else { continue }
                let span = profile.surfaceSpans.contains { $0.contains(xc) }
                // The drawn profile, without the roughing allowance even against it (#355): the Turned Profile's finish
                // runs with its roughing in one toolpath, so what's simulated is finished, and the allowance would read
                // as a gouge all along it.
                let drawn = profile.radius(at: xc) ?? 0
                for j in 0..<rws {
                    let i = j * cols + c
                    if span { design(i, base[i], .surround) } else { design(i, min(drawn, base[i]), .model) }
                }
            }
        }

        // Rounding: its diameter, + and −, where its cutter's centre went, only where no model or profile designs the
        // cell (there the design is the target, so a Rounding cut inside it is a gouge). Within a cutter radius of
        // either end, not compared. Where Roundings overlap, the smallest: like a 2.5D design on a flat job, a Rounding is
        // material to take away, so the deepest is what's meant (a model or profile is material to keep: the outermost).
        var nearRounding = [Bool](repeating: false, count: n)
        for op in ops {
            guard case let .rounding(p) = op.kind, let span = reach(op) else { continue }
            tools.append(op.tool)
            let target = min(p.finishedDiameter(on: blank) / 2, Double(grid.initial.max() ?? 0))
            for c in 0..<cols {
                let xc = x(c)
                let inSpan = span.contains(xc)
                let nearEnd = !inSpan && xc > span.lowerBound - op.tool.radius && xc < span.upperBound + op.tool.radius
                guard inSpan || nearEnd else { continue }
                for j in 0..<rws {
                    let i = j * cols + c
                    // A 3D toolpath's end band stays uncompared: its cutter rides off the model's end below the Rounding.
                    guard !designed[i], !isHidden[i], !skipped[i] || nearRounding[i] else { continue }
                    if inSpan {
                        let v = min(target, base[i])
                        if kind[i] != .model || v < r[i] { r[i] = v; kind[i] = .model }
                        skipped[i] = false
                        nearRounding[i] = false
                    } else if kind[i] == .none {
                        skipped[i] = true
                        nearRounding[i] = true
                    }
                }
            }
        }

        // Wrapped profiles, pockets, drilled holes, flutes, chamfers and edge profiles: their bit's own envelope round the
        // axis, stamped from the drawing onto what the designs above keep (`stampWrapped`).
        var wallEdge = [Bool](repeating: false, count: n)
        var stamped = [Bool](repeating: false, count: n)
        var leadBand = [Bool](repeating: false, count: n)
        var wasteBand = [Bool](repeating: false, count: n)
        var handled = Set<UUID>()
        if blank.isWrapped {
            let start = (0..<n).map { kind[$0] == .none || !r[$0].isFinite ? base[$0] : min(r[$0], base[$0]) }
            let s = stampWrapped(project: project, ops: ops, grid: grid, start: start, designed: designed)
            handled = s.handled
            tools += s.tools
            for i in 0..<n where !skipped[i] && !isHidden[i] {
                if s.waste[i] { wasteBand[i] = true; continue }
                if s.edge[i] { wallEdge[i] = true; continue }
                if s.leads[i] { leadBand[i] = true; continue }
                guard s.lowered[i] else { continue }
                r[i] = s.radius[i]
                stamped[i] = true
                // A flute over a model or a turned profile is an exact sweep: the cell stays two-sided.
                if s.cut[i] || kind[i] != .model { kind[i] = .part }
            }
            let keeps = ops.contains {
                switch $0.kind { case .rotaryFinish, .rotaryRough, .turning, .rounding: true; default: false }
            }
            // Only wrapped 2.5D toolpaths, and none of them designed: nothing judges what they cut.
            guard keeps || !handled.isEmpty else { throw Refusal.rotary }
        }

        // Cells any other wrapped 2.5D toolpath (a V-carve, a prism, or one whose design can't be built from its
        // drawing) cuts: not compared, rather than read as gouges into the turned surface.
        var cutBy2D = [Bool](repeating: false, count: n)
        let comparableIDs = Set(ops.filter {
            switch $0.kind { case .rotaryFinish, .rotaryRough, .turning, .rounding: true; default: false }
        }.map(\.id)).union(handled)
        for tp in job.toolpaths where tp.wrapDiameter != nil && !comparableIDs.contains(tp.sourceOperationID) {
            let tr = tp.tool.radius
            let tool = tp.tool
            let margin = grid.cellSize
            func mark(_ p: Vec3) {
                // Only the cells whose target surface the cutter actually reaches, by its own shape, plus one cell
                // (`margin`, a posted file's chords): a gouge beside a flute is still compared (#348 tryout).
                let rt = grid.radius + p.z
                let tipAngle = (p.y - grid.centerY) / grid.radius
                let u = (cos(tipAngle), sin(tipAngle))
                let tip = (rt * u.0, rt * u.1)
                let reachR = tr + margin
                let lo = max(0, Int(((p.x - reachR - grid.originX) / grid.cellSize).rounded(.down)))
                let hi = min(cols - 1, Int(((p.x + reachR - grid.originX) / grid.cellSize).rounded(.up)))
                guard lo <= hi else { return }
                // Rows whose angle could be within reach anywhere outside the tip's radius.
                let half = min(.pi, 1.5 * reachR / max(rt, reachR))
                let steps = Int((2 * half / grid.angleStep).rounded(.up))
                var seenRows = Set<Int>()
                for k in 0...steps {
                    let j = grid.row(atAngle: tipAngle - half + 2 * half * Double(k) / Double(max(steps, 1)))
                    guard seenRows.insert(j).inserted else { continue }
                    let theta = grid.angle(row: j)
                    let ct = cos(theta), st = sin(theta)
                    for c in lo...hi {
                        let i = j * cols + c
                        guard !cutBy2D[i] else { continue }
                        let target = kind[i] == .none ? base[i] : r[i]
                        guard target.isFinite else { continue }
                        // The cell's target point relative to the tip, split along the tool's axis (pointing out from
                        // the axis of the blank) and across it.
                        let qx = x(c) - p.x, qy = target * ct - tip.0, qz = target * st - tip.1
                        let along = qy * u.0 + qz * u.1
                        let ay = qy - along * u.0, az = qz - along * u.1
                        let across = (qx * qx + ay * ay + az * az).squareRoot()
                        guard across <= reachR else { continue }
                        let floorAt = tool.profileHeight(atRadius: min(across, tr)) ?? 0
                        if along >= floorAt - margin { cutBy2D[i] = true }
                    }
                }
            }
            tp.forEachMotion { a, m in
                guard m.kind != .rapid, m.kind != .dwell, a.z < 0 || m.end.z < 0 else { return }
                var prev = a
                let pts = m.kind.isArc ? m.samples(from: a, maxStep: grid.cellSize) : [m.end]
                for b in pts {
                    let len = max(abs(b.x - prev.x), abs(b.y - prev.y) / max(grid.radius, 1e-6) * max(grid.radius + min(prev.z, b.z), tr))
                    let k = max(1, Int((len / (grid.cellSize / 2)).rounded(.up)))
                    for q in 0...k { mark(prev + (b - prev) * (Double(q) / Double(k))) }
                    prev = b
                }
            }
        }

        // Everything else on the blank: gouges only against what it should keep. Inside the jaws: nothing.
        let grip = blank.chuckGrip ?? 0
        var jaws = 0
        var excluded = 0, leads = 0, waste = 0
        for c in 0..<cols {
            let xc = x(c)
            for j in 0..<rws {
                let i = j * cols + c
                if xc < grip {
                    jaws += 1
                    kind[i] = .none
                    r[i] = .infinity
                } else if wasteBand[i] {
                    waste += 1
                    kind[i] = .none
                    r[i] = .infinity
                } else if wallEdge[i] {
                    kind[i] = .none
                    r[i] = .infinity
                } else if cutBy2D[i] || leadBand[i] {
                    if cutBy2D[i] { excluded += 1 } else { leads += 1 }
                    kind[i] = .none
                    r[i] = .infinity
                } else if isHidden[i] {
                    hidden += 1
                } else if skipped[i] {
                    kind[i] = .none
                    r[i] = .infinity
                    nearEnds += 1
                } else if kind[i] == .none {
                    r[i] = base[i]
                    kind[i] = .surround
                }
            }
        }

        // The radial slope factor, from the target's own cells.
        var cosine = [Float](repeating: 1, count: n)
        let dTheta = grid.angleStep
        for j in 0..<rws {
            let up = (j + 1) % rws, down = (j - 1 + rws) % rws
            for c in 0..<cols {
                let i = j * cols + c
                guard kind[i] != .none else { continue }
                func at(_ cc: Int, _ jj: Int) -> Double? {
                    guard cc >= 0, cc < cols else { return nil }
                    let k = jj * cols + cc
                    return kind[k] == .none ? nil : r[k]
                }
                var gx = 0.0, gy = 0.0
                if let l = at(c - 1, j), let rr = at(c + 1, j) { gx = (rr - l) / (2 * grid.cellSize) }
                else if let l = at(c - 1, j) { gx = (r[i] - l) / grid.cellSize }
                else if let rr = at(c + 1, j) { gx = (rr - r[i]) / grid.cellSize }
                if let d = at(c, down), let u = at(c, up) { gy = (u - d) / (2 * dTheta * max(r[i], 1e-3)) }
                cosine[i] = Float(1 / (1 + gx * gx + gy * gy).squareRoot())
            }
        }

        guard kind.contains(where: { $0 != .none }) else { throw Refusal.nothing }
        let u = grid.unrolled
        let radius = grid.radius
        let z = (0..<n).map { kind[$0] == .none ? Float.infinity : Float(r[$0] - radius) }
        let modelOps = ops.contains {
            switch $0.kind { case .rotaryFinish, .rotaryRough, .turning: true; default: false }
        }
        let designCells = (0..<n).filter { stamped[$0] && kind[$0] != .none }.count
        var t = DeviationTarget(columns: cols, rows: rws, cellSize: grid.cellSize, origin: u.origin, z: z, cosine: cosine, kind: kind,
                                against: against, excludedCut: excluded, designCells: designCells, hasModel: modelOps, tools: tools,
                                slopeFloor: 0)
        var radial = Radial(radius: radius, centerY: grid.centerY, xZero: stock.originPoint.x, hidden: hidden, nearEnds: nearEnds,
                            jaws: jaws, indexed: job.toolpaths.filter { $0.wrapDiameter == nil && !$0.isEmpty }.count)
        radial.rounding = ops.contains { if case .rounding = $0.kind { true } else { false } }
        radial.model = hasModel
        radial.turned = hasTurned
        let cutting = Set(job.toolpaths.filter { $0.wrapDiameter != nil && !$0.isEmpty }.map(\.sourceOperationID))
        radial.notJudged = ops.filter { cutting.contains($0.id) && !comparableIDs.contains($0.id) }.map(\.name)
        radial.leads = leads
        radial.edgeWaste = waste
        t.radial = radial
        if designCells > 0 { t.designProject = project }
        return t
    }
}
