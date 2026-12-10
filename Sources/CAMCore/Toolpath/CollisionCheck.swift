import Foundation

/// The collision checks for everything above and round the bit (#169): the bit's shank, the collet nut, the spindle's
/// nose and body (`MachineProfile.holder(for:)`), against the 3D model, the material still standing, clamps, the
/// rotary's chuck, headstock and tailstock, and the gantry. They only read toolpaths and never change one: the fix is
/// the human's (a longer stickout, a slimmer nut, roughing first).
///
/// Each part is a disc of its diameter at its height above the tip (`Probe`), checked at points along every move, no
/// more than `step` apart (`forEachSample`):
/// - **Against the model** (exact): flat 3D toolpaths drop the disc onto the model's triangles (`TriangleDropCutter`),
///   3D rotary toolpaths onto the model round the axis (`RotaryDropCutter`).
/// - **Against the stock** as it stands just before each move: the job replayed on a height grid (flat) or a radial
///   grid (a wrapped rotary job), with a two-level block maximum (`BlockMax`) so most points are cleared at a glance.
///   Run when the job has a 3D toolpath (flat) or turns the whole blank (rotary).
/// - **Against clamps** (keep-out zones and their heights), on every flat job.
/// - **Against the rotary's parts**, once they're measured (`RotaryFixtures`).
///
/// A part that would go into something is an error (`post` refuses); one that comes within the clearance a warning.
/// The dust boot only warns (its bristles give), and so does the shank against stock (as the cutting-length rule
/// does). Tiled jobs and the faces of an indexed rotary job aren't checked against the stock, nor faces against the
/// model, in this version.
enum CollisionCheck {
    /// One disc the checks drop: a spindle part, or the bit's shank where it's wider than the cutter.
    struct Probe {
        var noun: String
        var diameter: Double
        /// Height of its bottom above the tip.
        var bottom: Double
        var shank: Bool
        var flexible: Bool
        /// The bit itself (its cutter or shank, the wider): checked only against the rotary's parts past the blank's ends,
        /// where nothing should be cut.
        var bit = false
        var radius: Double { diameter / 2 }
    }

    enum Obstacle: Hashable {
        case model, stock, clamp
        case fixture(String)
    }

    /// The parts of `tool` and its holder that the checks drop, shank first.
    static func probes(_ tool: Tool, machine: MachineProfile) -> [Probe] {
        var out: [Probe] = []
        let top = tool.cuttingTop
        if tool.shankDiameter / 2 > tool.radius + 1e-6, tool.stickout > top + 1e-6 {
            out.append(Probe(noun: "shank", diameter: tool.shankDiameter, bottom: top, shank: true, flexible: false))
        }
        for p in machine.holder(for: tool).parts where p.diameter > 0 {
            out.append(Probe(noun: p.noun, diameter: p.diameter, bottom: tool.stickout + p.bottom, shank: false, flexible: p.flexible))
        }
        out.append(Probe(noun: "bit", diameter: max(tool.diameter, tool.shankDiameter), bottom: 0, shank: false, flexible: false, bit: true))
        return out
    }

    /// How far beyond the clearance a point is still worked out exactly, so the shortest stickout that clears is known
    /// (`ToolStickout.needed`) where it's within this of the bit's own. Wider costs time: at 10 mm the demo table leg's
    /// finish took 0.8 s longer to check.
    static let window = 3.0

    /// How far the stock's grids can stand above the model where the model's surface is all that's there.
    static let gridSlack = 0.5

    /// The worst point of one part against one thing, over a toolpath.
    struct Worst {
        var depth: Double
        var at: Vec3
        var move: Int
        var moves = 1
        var lastMove: Int
    }

    struct Key: Hashable {
        var probe: Int
        var obstacle: Obstacle
    }

    /// What the checks found along one toolpath.
    struct Tally {
        var probes: [Probe]
        var clearance: Double
        var shankClearance: Double
        var worst: [Key: Worst] = [:]
        /// The deepest a holder part came into anything (negative: its least gap), where it was worked out exactly.
        var deepest = -Double.infinity

        func limit(_ i: Int) -> Double { probes[i].shank ? shankClearance : clearance }

        /// The height under part `i` it's worth working out exactly: anything lower clears it with room to spare.
        func threshold(_ i: Int, base: Double) -> Double { base - limit(i) - (probes[i].shank ? 0 : CollisionCheck.window) }

        mutating func record(_ i: Int, _ obstacle: Obstacle, depth: Double, at: Vec3, move: Int) {
            if !probes[i].shank && !probes[i].flexible && !probes[i].bit { deepest = max(deepest, depth) }
            guard depth > -limit(i) + 1e-9 else { return }
            let key = Key(probe: i, obstacle: obstacle)
            if var w = worst[key] {
                if w.lastMove != move { w.moves += 1; w.lastMove = move }
                if depth > w.depth { w.depth = depth; w.at = at; w.move = move }
                worst[key] = w
            } else {
                worst[key] = Worst(depth: depth, at: at, move: move, lastMove: move)
            }
        }
    }

    // MARK: Sampling

    /// Points along every move no more than `step` apart, with the move's index (the start point is move 0's).
    /// `yScale` stretches sheet Y on a wrapped toolpath, so a turn moves the blank's surface no more than `step`.
    static func forEachSample(_ tp: Toolpath, step: Double, yScale: Double = 1, _ body: (Int, Vec3) -> Void) {
        var p = tp.start
        if !tp.motions.isEmpty { body(0, p) }
        for (i, m) in tp.motions.enumerated() {
            forEachSample(m, from: p, step: step, yScale: yScale) { body(i, $0) }
            p = m.end
        }
    }

    /// Points along one move, after its start, no more than `step` apart.
    static func forEachSample(_ m: Motion, from p: Vec3, step: Double, yScale: Double = 1, _ body: (Vec3) -> Void) {
        func line(_ a: Vec3, _ b: Vec3) {
            let d = max(abs(b.x - a.x), abs(b.y - a.y) * yScale, abs(b.z - a.z))
            let n = max(1, Int((d / step).rounded(.up)))
            for k in 1...n { body(a.lerp(to: b, Double(k) / Double(n))) }
        }
        switch m.kind {
        case .dwell: return
        case .arcCW, .arcCCW:
            var q = p
            for s in m.samples(from: p, maxStep: step) { line(q, s); q = s }
        default: line(p, m.end)
        }
    }

    /// A flat disc as a tool, for the drop-cutters.
    static func disc(_ diameter: Double) -> Tool {
        Tool(number: 0, name: "", shape: .flatEndMill, diameter: diameter, fluteLength: 1,
             cutting: CuttingData(spindleRPM: 1, feedRate: 1, plungeRate: 1, stepdown: 1, stepoverFraction: 0.5))
    }

    // MARK: The job

    struct Result {
        var issues: [JobIssue] = []
        var stickouts: [ToolStickout] = []
    }

    static func run(_ project: Project, toolpaths: [Toolpath], tiled: Bool) -> Result {
        let stock = project.stock
        let machine = project.machine
        var result = Result()
        let ops = Dictionary(project.operations.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func op(_ tp: Toolpath) -> CAMOperation? { ops[tp.sourceOperationID] }
        var stockChecked = [Bool](repeating: false, count: toolpaths.count)
        var tallies = toolpaths.map { tp in
            Tally(probes: probes(tp.tool, machine: machine), clearance: machine.collisionClearance, shankClearance: machine.shankClearance)
        }
        let keepOuts = project.shapes.compactMap { s -> [KeepOut]? in
            guard let h = s.keepOutHeight else { return nil }
            return s.polylines(tolerance: 0.1).filter(\.isClosed).map { KeepOut(outline: $0, height: h) }
        }.flatMap { $0 }

        if let blank = stock.rotary {
            let solids = machine.rotary?.fixtures?.solids(blankLength: blank.length, jawFace: blank.jawFace) ?? []
            let wrappedJob = !toolpaths.isEmpty && toolpaths.allSatisfy { $0.wrapDiameter != nil }
            let turns = toolpaths.contains { op($0)?.kind.turnsWholeBlank == true }
            var radial = wrappedJob && turns && !tiled ? RadialStock(stock: stock) : nil
            let model = RotaryModel(project)
            for (k, tp) in toolpaths.enumerated() {
                let kind = op(tp)?.kind
                let rMax = max(blank.outerRadius, solids.map(\.radius).max() ?? 0)
                let sheetR = tp.wrapDiameter.map { $0 / 2 } ?? blank.topRadius
                let step = sampleStep(tallies[k].probes)
                let cy = stock.originPoint.y
                if kind?.is3D == true, kind?.turnsWholeBlank == true, tp.wrapDiameter != nil, let model {
                    model.check(tp, tally: &tallies[k], sheetRadius: sheetR, centerY: cy, step: step, outer: rMax)
                }
                if !solids.isEmpty {
                    fixtureCheck(tp, solids: solids, tally: &tallies[k], sheetRadius: sheetR, topRadius: blank.topRadius, centerY: cy,
                                 step: step, outer: rMax)
                }
                if radial != nil {
                    radial!.replay(tp, check: true, tally: &tallies[k], step: step, outer: rMax)
                    stockChecked[k] = true
                }
            }
            let fixtures = machine.rotary?.fixtures ?? RotaryFixtures()
            if !fixtures.unmeasured.isEmpty {
                result.issues.append(JobIssue(.info, "The rotary's \(list(fixtures.unmeasured)) \(fixtures.unmeasured.count == 1 ? "isn't" : "aren't") "
                    + "measured (Machine ▸ Rotary axis), so the bit, collet nut and spindle aren't checked against "
                    + "\(fixtures.unmeasured.count == 1 ? "it" : "them"). Jog the nut past each end of the blank before running."))
            }
        } else {
            let model = FlatModel(project)
            // A cut on the line that follows a 3D model (#170) is checked as a 3D toolpath is: its nut comes down beside
            // the relief it engraves.
            func checked(_ o: CAMOperation?) -> Bool { o.map { $0.kind.is3D || $0.projectsOntoModel } == true }
            let threeD = toolpaths.contains { checked(op($0)) }
            var flat = threeD && !tiled ? FlatStock(stock: stock) : nil
            for (k, tp) in toolpaths.enumerated() {
                let step = sampleStep(tallies[k].probes)
                // A 3D toolpath, flutes that follow a model (#412) or a cut on the line that does (#170): their bit goes
                // down into the relief, so the holder is checked against the model and, after a 3D toolpath or a cut on
                // the line on a model, the stock beside it. (`FluteReach.follows` covers both.)
                let onModel = op(tp).map { $0.kind.is3D || FluteReach.follows($0) } == true
                if onModel, let model { model.check(tp, tally: &tallies[k], step: step) }
                if !keepOuts.isEmpty { clampCheck(tp, keepOuts: keepOuts, tally: &tallies[k]) }
                if flat != nil {
                    flat!.replay(tp, check: onModel, tally: &tallies[k], step: step)
                    stockChecked[k] = onModel
                }
            }
        }

        for (k, tp) in toolpaths.enumerated() {
            result.issues += issues(tp, tally: tallies[k], project: project)
        }
        result.issues += gantryIssues(project, keepOuts: keepOuts)
        result.issues += travelIssues(project, toolpaths: toolpaths)
        result.stickouts = stickouts(project, toolpaths: toolpaths, tallies: tallies, stockChecked: stockChecked)
        return result
    }

    /// Points along the moves 1 mm apart, or a quarter of the narrowest part's radius (the shank) where that's less.
    static func sampleStep(_ probes: [Probe]) -> Double {
        min(1, max(0.25, (probes.filter { !$0.bit }.map(\.radius).min() ?? 4) / 4))
    }

    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
    }

    // MARK: Against the model

    /// A flat job's 3D models, with a disc per part's size dropped onto them.
    final class FlatModel: @unchecked Sendable {
        let triangles: [Double]
        let bound: CoarseHeights
        private var cutters: [Double: TriangleDropCutter] = [:]

        init?(_ project: Project) {
            let models = project.shapes.filter { $0.modelSpec != nil && !$0.isKeepOut }
            guard !models.isEmpty else { return nil }
            triangles = Model3DGenerator.triangles(of: models)
            guard let b = CoarseHeights(triangles: triangles) else { return nil }
            bound = b
        }

        func cutter(_ diameter: Double) -> TriangleDropCutter? {
            if let c = cutters[diameter] { return c }
            let c = TriangleDropCutter(tool: CollisionCheck.disc(diameter), allowance: 0, triangles: triangles)
            cutters[diameter] = c
            return c
        }

        func check(_ tp: Toolpath, tally: inout Tally, step: Double) {
            let probes = tally.probes
            var hints = [Int32](repeating: 0, count: probes.count)
            // Built when first needed: a wide part (the spindle's body) is rarely near the model, and its bins are big.
            var cutters = [TriangleDropCutter??](repeating: nil, count: probes.count)
            forEachSample(tp, step: step) { move, p in
                for (i, probe) in probes.enumerated() where !probe.bit {
                    let base = p.z + probe.bottom
                    let t = tally.threshold(i, base: base)
                    guard bound.highest(around: p.xy, radius: probe.radius) > t else { continue }
                    if cutters[i] == nil { cutters[i] = .some(cutter(probe.diameter)) }
                    guard let c = cutters[i]! else { continue }
                    let z = c.z(at: p.xy, hint: &hints[i])
                    guard z.isFinite, z > t else { continue }
                    tally.record(i, .model, depth: z - base, at: p, move: move)
                }
            }
        }
    }

    /// A rotary job's 3D models in the blank's frame, with a disc per part's size dropped onto them round the axis.
    final class RotaryModel: @unchecked Sendable {
        let triangles: [Double]
        /// The farthest any triangle reaches from the axis.
        let maxRadius: Double
        private var cutters: [Double: RotaryDropCutter] = [:]

        init?(_ project: Project) {
            let models = project.shapes.filter { $0.modelSpec != nil && !$0.isKeepOut }
            var tris: [Double] = []
            for m in models {
                m.forEachBlankTriangle { a, b, c in tris.append(contentsOf: [a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z]) }
            }
            guard !tris.isEmpty else { return nil }
            triangles = tris
            var far = 0.0
            for i in stride(from: 0, to: tris.count - 2, by: 3) { far = max(far, (tris[i + 1] * tris[i + 1] + tris[i + 2] * tris[i + 2]).squareRoot()) }
            maxRadius = far
        }

        func cutter(_ diameter: Double) -> RotaryDropCutter? {
            if let c = cutters[diameter] { return c }
            let c = RotaryDropCutter(tool: CollisionCheck.disc(diameter), allowance: 0, triangles: triangles)
            cutters[diameter] = c
            return c
        }

        func check(_ tp: Toolpath, tally: inout Tally, sheetRadius R: Double, centerY cy: Double, step: Double, outer: Double) {
            let probes = tally.probes
            var hints = [Int32](repeating: 0, count: probes.count)
            var cutters = [RotaryDropCutter??](repeating: nil, count: probes.count)
            forEachSample(tp, step: step, yScale: outer / max(R, 1e-6)) { move, p in
                let rho = R + p.z, a = (p.y - cy) / max(R, 1e-6)
                for (i, probe) in probes.enumerated() where !probe.bit {
                    let base = rho + probe.bottom
                    let t = tally.threshold(i, base: base)
                    guard maxRadius > t else { continue }
                    if cutters[i] == nil { cutters[i] = .some(cutter(probe.diameter)) }
                    guard let c = cutters[i]! else { continue }
                    let r = c.tipRadius(x: p.x, angle: a, hint: &hints[i])
                    guard r.isFinite, r > t else { continue }
                    tally.record(i, .model, depth: r - base, at: p, move: move)
                }
            }
        }
    }

    // MARK: Against the stock

    /// The flat job's material as the toolpaths leave it, replayed move by move.
    struct FlatStock {
        var sim: MaterialSimulator
        let bound: BlockMax

        init(stock: Stock) {
            let cell = ModelRaster.cellSize(for: stock.bounds, preferred: max(0.5, min(1.0, max(stock.width, stock.height) / 600)),
                                            maxCells: 1_000_000)
            sim = MaterialSimulator(stock: stock, cellSize: cell)
            let g = sim.grid
            bound = g.heights.withUnsafeBufferPointer { BlockMax($0, columns: g.columns, rows: g.rows) }
        }

        static func column(_ g: HeightGrid, _ x: Double) -> Int { Int(((x - g.origin.x) / g.cellSize).rounded(.down)) }
        static func row(_ g: HeightGrid, _ y: Double) -> Int { Int(((y - g.origin.y) / g.cellSize).rounded(.down)) }

        /// Cuts `tp` into the material, first checking each move against it as it stands when `check` is set.
        mutating func replay(_ tp: Toolpath, check: Bool, tally: inout Tally, step: Double) {
            let probes = tally.probes
            let bound = self.bound
            var p = tp.start
            for (i, m) in tp.motions.enumerated() {
                defer { p = m.end }
                guard m.kind != .dwell else { continue }
                // The grid is read in this scope and let go before `sim` cuts: a copy of it still held then would make
                // every move copy the whole grid (#246).
                let dirtyColumns: ClosedRange<Int>, dirtyRows: ClosedRange<Int>
                do {
                    let g = sim.grid
                    if check {
                        g.heights.withUnsafeBufferPointer { heights in
                            forEachSample(m, from: p, step: step) { q in
                                for (k, probe) in probes.enumerated() where !probe.bit {
                                    let base = q.z + probe.bottom
                                    let t = tally.threshold(k, base: base)
                                    let reach = probe.radius + g.cellSize * 0.7072
                                    let reach2 = reach * reach
                                    let cs = Self.column(g, q.x - reach)...(Self.column(g, q.x + reach) + 1)
                                    let rs = Self.row(g, q.y - reach)...(Self.row(g, q.y + reach) + 1)
                                    let h = bound.highest(columns: cs, rows: rs, above: Float(t), values: heights) { c, r in
                                        let dx = g.origin.x + Double(c) * g.cellSize - q.x, dy = g.origin.y + Double(r) * g.cellSize - q.y
                                        return dx * dx + dy * dy <= reach2
                                    }
                                    if let h { tally.record(k, .stock, depth: Double(h) - base, at: q, move: i) }
                                }
                            }
                        }
                    }
                    let lo = Vec2(min(p.x, m.end.x), min(p.y, m.end.y)), hi = Vec2(max(p.x, m.end.x), max(p.y, m.end.y))
                    let r = tp.tool.radius + (m.kind.isArc ? p.xy.distance(to: m.end.xy) : 0) + g.cellSize
                    dirtyColumns = Self.column(g, lo.x - r)...(Self.column(g, hi.x + r) + 1)
                    dirtyRows = Self.row(g, lo.y - r)...(Self.row(g, hi.y + r) + 1)
                }
                sim.apply(m, from: p, tool: tp.tool)
                bound.markDirty(columns: dirtyColumns, rows: dirtyRows)
            }
        }
    }

    /// A wrapped rotary job's blank as the toolpaths leave it, replayed move by move.
    struct RadialStock {
        var sim: RadialSimulator
        let bound: BlockMax

        init(stock: Stock) {
            // 1 mm cells: 0.5 mm takes about seven times as long, for less than the clearance.
            sim = RadialSimulator(stock: stock, cellSize: 1.0, maxCells: 1_000_000)
            let g = sim.grid
            bound = g.radii.withUnsafeBufferPointer { BlockMax($0, columns: g.columns, rows: g.rows) }
        }

        mutating func replay(_ tp: Toolpath, check: Bool, tally: inout Tally, step: Double, outer: Double) {
            let probes = tally.probes
            let bound = self.bound
            var p = tp.start
            for (i, m) in tp.motions.enumerated() {
                defer { p = m.end }
                guard m.kind != .dwell else { continue }
                // As in `FlatStock.replay`: the grid is let go before `sim` cuts (#246).
                let dirtyColumns: ClosedRange<Int>, allRows: ClosedRange<Int>
                do {
                    let g = sim.grid
                    if check {
                        g.radii.withUnsafeBufferPointer { radii in
                            forEachSample(m, from: p, step: step, yScale: outer / max(g.radius, 1e-6)) { q in
                                let rho = g.radius + q.z, a = (q.y - g.centerY) / max(g.radius, 1e-6)
                                for (k, probe) in probes.enumerated() where !probe.bit {
                                    let base = rho + probe.bottom
                                    let t = tally.threshold(k, base: base)
                                    guard t < outer,
                                          let h = Self.highest(g, bound: bound, radii: radii, x: q.x, angle: a, radius: probe.radius,
                                                               above: t, outer: outer)
                                    else { continue }
                                    tally.record(k, .stock, depth: h - base, at: q, move: i)
                                }
                            }
                        }
                    }
                    let r = tp.tool.radius + g.cellSize
                    let c0 = Int(((min(p.x, m.end.x) - r - g.originX) / g.cellSize).rounded(.down))
                    let c1 = Int(((max(p.x, m.end.x) + r - g.originX) / g.cellSize).rounded(.up))
                    dirtyColumns = c0...max(c0, c1)
                    allRows = 0...(g.rows - 1)
                }
                sim.apply(m, from: p, tool: tp.tool)
                bound.markDirty(columns: dirtyColumns, rows: allRows)
            }
        }

        /// The most material under a disc at station x, the blank turned to `angle`, measured along the tool's axis from
        /// the rotation axis, when it's above `t`.
        static func highest(_ g: RadialGrid, bound: BlockMax, radii: UnsafeBufferPointer<Float>, x: Double, angle a: Double,
                            radius: Double, above t: Double, outer: Double) -> Double? {
            let c0 = Int(((x - radius - g.originX) / g.cellSize).rounded(.down))
            let c1 = Int(((x + radius - g.originX) / g.cellSize).rounded(.up))
            // Only material within this angle of the tool's axis can reach above t.
            let phi = t > 0 ? acos(min(1, t / outer)) : .pi / 2
            let span = min(g.rows / 2, Int((phi / g.angleStep).rounded(.up)) + 1)
            let center = g.row(atAngle: a)
            let half = g.angleStep / 2
            let lo = center - span, hi = center + span
            let ranges: [ClosedRange<Int>]
            if hi - lo + 1 >= g.rows {
                ranges = [0...(g.rows - 1)]
            } else if lo < 0 {
                ranges = [0...hi, (lo + g.rows)...(g.rows - 1)]
            } else if hi >= g.rows {
                ranges = [lo...(g.rows - 1), 0...(hi - g.rows)]
            } else {
                ranges = [lo...hi]
            }
            var best: Double?
            for rows in ranges {
                _ = bound.highest(columns: c0...max(c0, c1), rows: rows, above: Float(t), values: radii) { c, j in
                    let off = max(0, abs((g.angle(row: j) - a).remainder(dividingBy: 2 * .pi)) - half)
                    guard off < .pi / 2 else { return false }
                    let dx = abs(g.originX + Double(c) * g.cellSize - x) - g.cellSize / 2
                    guard dx <= radius else { return false }
                    let r = Double(radii[j * g.columns + c])
                    guard r * sin(off) <= radius else { return false }
                    let along = r * cos(off)
                    if along > max(t, best ?? -.infinity) { best = along }
                    return false
                }
            }
            return best
        }
    }

    // MARK: Clamps and the rotary's parts

    /// How far past the bit's edge a part of `tool`'s holder (or its shank) reaches sideways, plus that part's clearance,
    /// counting only the parts that come within their clearance of a clamp `clampHeight` tall when the tip is at
    /// `lowestTip` (both from the material's top, as the toolpaths and `KeepOut.height` are). It's the same probes and
    /// clearances `clampCheck` uses, so Nest Parts (#240) can grow each clamp by it and a part it places can't come
    /// close enough for the check to find the nut, the spindle or the shank. 0 when no part reaches down that far, or
    /// none is set up (`MachineProfile.holder(for:)` has no parts).
    static func clampMargin(_ tool: Tool, machine: MachineProfile, lowestTip: Double, clampHeight: Double) -> Double {
        let tally = Tally(probes: probes(tool, machine: machine), clearance: machine.collisionClearance,
                          shankClearance: machine.shankClearance)
        var margin = 0.0
        for (i, probe) in tally.probes.enumerated() where !probe.bit {
            let limit = tally.limit(i)
            // `Tally.record` keeps a point once its depth is more than `-limit`: anything that could reach that.
            guard clampHeight - (lowestTip + probe.bottom) > -limit - 1e-6 else { continue }
            margin = max(margin, probe.radius + limit - tool.radius)
        }
        return margin
    }

    /// Each part against each clamp: a disc swept along every move (in pieces no longer than 5 mm), at its lowest.
    static func clampCheck(_ tp: Toolpath, keepOuts: [KeepOut], tally: inout Tally) {
        let tallest = keepOuts.map(\.height).max() ?? 0
        let probes = tally.probes
        var p = tp.start
        for (i, m) in tp.motions.enumerated() {
            defer { p = m.end }
            guard m.kind != .dwell else { continue }
            let pts = m.kind.isArc ? m.samples(from: p, maxStep: 1) : [m.end]
            var a = p
            for b in pts {
                defer { a = b }
                let n = max(1, Int((a.xy.distance(to: b.xy) / 5).rounded(.up)))
                for s in 0..<n {
                    let u = a.lerp(to: b, Double(s) / Double(n)), v = a.lerp(to: b, Double(s + 1) / Double(n))
                    let low = min(u.z, v.z)
                    for (k, probe) in probes.enumerated() where !probe.bit {
                        let base = low + probe.bottom
                        guard tallest > tally.threshold(k, base: base) else { continue }
                        for ko in keepOuts where ko.height > tally.threshold(k, base: base) {
                            guard LinkOptimizer.crosses(ko, from: u.xy, to: v.xy, radius: probe.radius) else { continue }
                            tally.record(k, .clamp, depth: ko.height - base, at: u.z <= v.z ? u : v, move: i)
                        }
                    }
                }
            }
        }
    }

    /// The bit and each part against the rotary's measured parts. A wrapped toolpath stays over the axis; a face of an
    /// indexed job moves across it, so its lateral offset counts. The chuck and the live centre turn (cylinders); the
    /// headstock and tailstock bodies have flat tops.
    static func fixtureCheck(_ tp: Toolpath, solids: [RotaryFixtures.Solid], tally: inout Tally, sheetRadius R: Double,
                             topRadius: Double, centerY cy: Double, step: Double, outer: Double) {
        let probes = tally.probes
        let wrapped = tp.wrapDiameter != nil
        forEachSample(tp, step: step, yScale: wrapped ? outer / max(R, 1e-6) : 1) { move, p in
            let above = wrapped ? R + p.z : topRadius + p.z
            let lateral = wrapped ? 0 : abs(p.y - cy)
            for (k, probe) in probes.enumerated() {
                let base = above + probe.bottom
                let t = tally.threshold(k, base: base)
                for s in solids where s.radius > t && p.x + probe.radius > s.x0 && p.x - probe.radius < s.x1 {
                    let y = max(0, lateral - probe.radius)
                    let h: Double
                    if s.flatTop {
                        h = s.radius
                    } else {
                        guard y < s.radius else { continue }
                        h = (s.radius * s.radius - y * y).squareRoot()
                    }
                    guard h > t else { continue }
                    tally.record(k, .fixture(s.name), depth: h - base, at: p, move: move)
                }
            }
        }
    }

    // MARK: The gantry and Z travel

    /// The work's top against the gantry beam's underside, once that's measured.
    static func gantryIssues(_ project: Project, keepOuts: [KeepOut]) -> [JobIssue] {
        let machine = project.machine, stock = project.stock
        guard let beam = machine.layout?.gantryClearance else { return [] }
        let u = project.displayUnits
        func len(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
        let top: Double
        let what: String
        if let blank = stock.rotary {
            guard let center = machine.rotary?.centerHeight else {
                return [JobIssue(.info, "The rotary's centre height isn't measured (Machine ▸ Rotary axis), so the blank isn't checked "
                    + "against the gantry's underside.")]
            }
            let solids = machine.rotary?.fixtures?.solids(blankLength: blank.length, jawFace: blank.jawFace) ?? []
            top = center + max(blank.outerRadius, solids.map(\.radius).max() ?? 0)
            what = "The top of the rotary (its blank, chuck and tailstock) is"
        } else {
            top = stock.thickness + max(0, keepOuts.map(\.height).max() ?? 0)
            what = keepOuts.isEmpty ? "The top of the material is" : "The top of the clamps is"
        }
        let gap = beam - top
        let clearance = machine.collisionClearance
        if gap < 0 {
            return [JobIssue(.error, "\(what) \(len(top)) above the spoilboard, but the gantry's underside is only \(len(beam)) above "
                + "it: the gantry would hit it as it moves.")]
        } else if gap < clearance {
            return [JobIssue(.warning, "\(what) \(len(top)) above the spoilboard, within \(len(gap)) of the gantry's underside (the "
                + "clearance is \(len(clearance))).")]
        }
        return []
    }

    /// Whether each bit's tip can reach every height its toolpaths go to, once the nut's height at the top of Z is
    /// measured; on a rotary job before then, a reminder (the rotary lifts the work toward the spindle).
    static func travelIssues(_ project: Project, toolpaths: [Toolpath]) -> [JobIssue] {
        let machine = project.machine, stock = project.stock
        let u = project.displayUnits
        func len(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
        guard let topOfZ = machine.layout?.nutHeightAtZTop else {
            guard stock.rotary != nil, !toolpaths.isEmpty else { return [] }
            return [JobIssue(.info, "The collet nut's height at the top of Z isn't measured (Machine ▸ Spindle and holder), so NativeCAM "
                + "can't check that safe Z over the rotary is in reach. The rotary lifts the work toward the spindle: jog to safe Z "
                + "over the blank with the bit in before running.")]
        }
        let work: Double
        if let blank = stock.rotary {
            guard let center = machine.rotary?.centerHeight else { return [] }
            work = center + blank.topRadius
        } else {
            work = stock.thickness
        }
        var issues: [JobIssue] = []
        for tp in toolpaths where !tp.motions.isEmpty {
            var hi = tp.start.z, lo = tp.start.z
            tp.forEachMotion { _, m in
                guard m.kind != .dwell else { return }
                hi = max(hi, m.end.z)
                lo = min(lo, m.end.z)
            }
            let s = tp.tool.stickout
            let highest = topOfZ - s
            let lowest = topOfZ - machine.travel.z - s
            if work + hi > highest + 1e-6 {
                issues.append(JobIssue(.error, "At its highest (safe Z) the tip has to be \(len(work + hi)) above the spoilboard, but with "
                    + "Z at the top of its travel the collet nut's face is \(len(topOfZ)) above it, so with \(len(s)) sticking out the tip "
                    + "rises only to \(len(highest)). Lower Safe Z, or let the bit out less.", operation: tp.name))
            }
            if work + lo < lowest - 1e-6 {
                issues.append(JobIssue(.error, "At its lowest the tip has to be \(len(work + lo)) above the spoilboard, but with Z at the "
                    + "bottom of its travel it only gets down to \(len(lowest)). Let the bit out further, or raise the work.",
                    operation: tp.name))
            }
        }
        return issues
    }

    // MARK: Messages

    /// A stickout rounded up to the next 1/16" (inch projects) or 1 mm.
    static func roundedUp(_ mm: Double, units: LengthUnit) -> Double {
        let step = units == .inch ? 25.4 / 16 : 1
        return ((mm - 1e-6) / step).rounded(.up) * step
    }

    /// A length to 1/16": 1-3/8", 3/4", 2".
    static func sixteenths(_ mm: Double) -> String {
        let n = Int((mm / 25.4 * 16).rounded())
        let whole = n / 16, rest = n % 16
        guard rest != 0 else { return "\(whole)\"" }
        var num = rest, den = 16
        while num % 2 == 0 { num /= 2; den /= 2 }
        return whole == 0 ? "\(num)/\(den)\"" : "\(whole)-\(num)/\(den)\""
    }

    static func issues(_ tp: Toolpath, tally: Tally, project: Project) -> [JobIssue] {
        guard !tally.worst.isEmpty else { return [] }
        let stock = project.stock, machine = project.machine, u = project.displayUnits
        func len(_ mm: Double) -> String { "\(u.format(mm)) \(u.symbol)" }
        func stickout(_ mm: Double) -> String { u == .inch ? sixteenths(mm) : len(mm) }
        let holder = machine.holder(for: tp.tool)
        let wrapped = tp.wrapDiameter.map { $0 / 2 }
        func place(_ p: Vec3) -> String {
            let w = stock.toWork(p)
            if let R = wrapped {
                // The program's A counts on round the turns; round the blank it's the angle within one.
                let a = (p.y - stock.originPoint.y) / max(R, 1e-6) * 180 / .pi
                let round = (a.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
                let turns = abs(a - round) > 0.05 ? " in the program, \(String(format: "%.1f", round))° round the blank" : ""
                return "X \(len(w.x)), A \(String(format: "%.1f", a))°\(turns) (\(len(R + p.z)) from the axis)"
            }
            let face = tp.indexAngle.map { " on the face at A\(RotaryIndex.label($0))" } ?? ""
            return "X \(u.format(w.x)), Y \(u.format(w.y)), Z \(u.format(w.z)) \(u.symbol)\(face)"
        }
        // The program's Z span, for whether a longer stickout still fits the machine's Z.
        var span = (lo: tp.start.z, hi: tp.start.z)
        tp.forEachMotion { _, m in if m.kind != .dwell { span = (min(span.lo, m.end.z), max(span.hi, m.end.z)) } }

        func name(_ probe: Probe) -> String {
            if probe.shank { return "The shank of '\(tp.tool.name)' (ø\(len(probe.diameter))) above its flutes" }
            if probe.bit { return "'\(tp.tool.name)'" }
            return "The \(probe.noun) (ø\(len(probe.diameter)), \(holder.label))"
        }
        func what(_ o: Obstacle) -> String {
            switch o {
            case .model: "the model"
            case .stock: "material still standing here (not the model)"
            case .clamp: "a clamp"
            case let .fixture(n): "the rotary's \(n)"
            }
        }
        func order(_ o: Obstacle) -> String {
            switch o {
            case .model: "0"
            case .stock: "1"
            case .clamp: "2"
            case let .fixture(n): "3" + n
            }
        }

        var issues: [JobIssue] = []
        for (i, probe) in tally.probes.enumerated() {
            var found: [(Obstacle, Worst)] = []
            // The model's exact answer stands for the material over it, unless the material still standing goes deeper
            // (by more than its grid can be out): an unroughed blank, stock left round a boundary. Then both are said, the
            // material's with the stickout that clears it.
            let m = tally.worst[Key(probe: i, obstacle: .model)], s = tally.worst[Key(probe: i, obstacle: .stock)]
            if let m { found.append((.model, m)) }
            if let s, m == nil || (s.depth > 0 && s.depth > m!.depth + Self.gridSlack) { found.append((.stock, s)) }
            for (key, w) in tally.worst where key.probe == i && key.obstacle != .model && key.obstacle != .stock {
                found.append((key.obstacle, w))
            }
            found.sort { order($0.0) < order($1.0) }
            for (obstacle, w) in found {
                let clearance = tally.limit(i)
                let moves = w.moves == 1 ? "move \(w.move + 1)" : "move \(w.move + 1); \(w.moves) moves in all"
                let error = w.depth > 0 && !probe.flexible && !(probe.shank && obstacle == .stock)
                var text: String
                if w.depth > 0 {
                    let verb = probe.flexible ? "would press into" : (probe.shank ? "would rub" : "would hit")
                    text = "\(name(probe)) \(verb) \(what(obstacle)) \(len(w.depth)) deep at \(place(w.at)) (\(moves))."
                } else {
                    text = "\(name(probe)) comes within \(len(-w.depth)) of \(what(obstacle)) at \(place(w.at)) (\(moves)); the "
                        + "clearance is \(len(clearance))."
                }
                var value: Double?
                if probe.shank {
                    text += " A longer stickout doesn't move the shank: use a bit with longer flutes or a thinner shank."
                } else if probe.bit {
                    text += " Keep the toolpath farther from that end of the blank."
                } else {
                    let need = roundedUp(tp.tool.stickout + w.depth + clearance, units: u)
                    value = need
                    var lengthen = "let the bit out to at least \(stickout(need)) (it's \(stickout(tp.tool.stickout)) now) and set its stickout"
                    var notes: [String] = []
                    if let most = tp.tool.longestStickout {
                        if need > most + 1e-6 {
                            notes.append("'\(tp.tool.name)' can stick out at most \(stickout(most)) (its length less the shank it keeps "
                                + "in the collet), so that needs a longer bit.")
                        }
                    } else if let l = tp.tool.overallLength {
                        lengthen += " (that leaves \(len(max(0, l - need))) of its \(len(l)) in the collet)"
                    } else {
                        lengthen += ", if the bit is long enough"
                    }
                    if span.hi - span.lo + need > machine.travel.z + 1e-3 {
                        notes.append("With that stickout the program's Z span is more than the machine's \(len(machine.travel.z)) of Z travel.")
                    }
                    var options: [String] = []
                    if probe.flexible { options.append("raise the dust boot") }
                    switch obstacle {
                    case .stock: options.append("rough that material away first, or closer to the model (or widen the toolpath's boundary)")
                    case .clamp: options.append("move the clamp")
                    case .fixture: options.append("keep the toolpath farther from that end of the blank")
                    case .model: break
                    }
                    options.append(lengthen)
                    if probe.noun == "collet nut" { options.append("use a slimmer nut") }
                    let joined = options.joined(separator: ", or ")
                    text += " " + joined.prefix(1).uppercased() + joined.dropFirst() + "."
                    if !notes.isEmpty { text += " " + notes.joined(separator: " ") }
                }
                var issue = JobIssue(error ? .error : .warning, text, operation: tp.name)
                issue.isCollision = true
                if let value { issue.fix = .setStickout(tool: tp.tool.id, number: tp.tool.number, to: value) }
                issues.append(issue)
            }
        }
        return issues
    }

    // MARK: The setup sheet's figures

    /// Each bit's stickout and the shortest that clears what the checks found, in the order the bits are first used.
    static func stickouts(_ project: Project, toolpaths: [Toolpath], tallies: [Tally], stockChecked: [Bool]) -> [ToolStickout] {
        let machine = project.machine, u = project.displayUnits
        let over = project.stock.rotary.map { $0.outerRadius - $0.topRadius } ?? 0
        var out: [ToolStickout] = []
        for (k, tp) in toolpaths.enumerated() where !tp.isEmpty {
            let tool = tp.tool
            let clearance = machine.collisionClearance
            // With nothing above the top of the material: the nut clears it at the deepest cut.
            let flat = -(tp.cuttingExtents?.min.z ?? 0) + over + clearance
            let exact = tallies[k].deepest > -.infinity ? tool.stickout + tallies[k].deepest + clearance : nil
            var need: Double
            if stockChecked[k] {
                // Checked against the material as it stands, which is never above its top: exactly where a holder part
                // came within the window, and otherwise less than the window short of the bit's stickout.
                need = exact ?? min(flat, tool.stickout - window)
            } else {
                need = max(flat, exact ?? -.infinity)
            }
            need = roundedUp(max(need, tool.cuttingTop), units: u)
            if let i = out.firstIndex(where: { $0.number == tool.number && $0.toolID == tool.id }) {
                out[i].needed = max(out[i].needed, need)
            } else {
                out.append(ToolStickout(toolID: tool.id, number: tool.number, name: tool.name, stickout: tool.stickout, needed: need,
                                        holder: machine.holder(for: tool).label))
            }
        }
        return out
    }
}

/// One bit's stickout beside the shortest the collision checks found clears (#169), for the setup sheet.
public struct ToolStickout: Hashable, Sendable {
    public var toolID: UUID
    public var number: Int
    public var name: String
    public var stickout: Double
    /// The shortest stickout that clears everything the checks know of, rounded up to 1/16" or 1 mm, and never less
    /// than the bit's cutting length.
    public var needed: Double
    /// The spindle assembly assumed, with "(default, not measured)" when it is.
    public var holder: String
}

/// A coarse, conservative height map of triangles: each cell holds the highest corner of every triangle whose bounds
/// reach it, so the highest under a disc can be told at a glance and the exact drop-cutter run only where it matters.
struct CoarseHeights: Sendable {
    let origin: Vec2
    let cell: Double
    let columns: Int
    let rows: Int
    let heights: [Float]

    init?(triangles t: [Double], cell: Double = 2) {
        guard t.count >= 9 else { return nil }
        var lo = Vec2(.infinity, .infinity), hi = Vec2(-.infinity, -.infinity)
        for i in stride(from: 0, to: t.count - 8, by: 3) {
            lo = Vec2(min(lo.x, t[i]), min(lo.y, t[i + 1]))
            hi = Vec2(max(hi.x, t[i]), max(hi.y, t[i + 1]))
        }
        guard lo.x.isFinite else { return nil }
        let size = max(cell, ((hi.x - lo.x) * (hi.y - lo.y) / 4_000_000).squareRoot())
        self.cell = size
        origin = lo
        columns = max(1, Int(((hi.x - lo.x) / size).rounded(.up)) + 1)
        rows = max(1, Int(((hi.y - lo.y) / size).rounded(.up)) + 1)
        var h = [Float](repeating: -.infinity, count: columns * rows)
        for i in stride(from: 0, to: t.count - 8, by: 9) {
            let x0 = min(t[i], t[i + 3], t[i + 6]), x1 = max(t[i], t[i + 3], t[i + 6])
            let y0 = min(t[i + 1], t[i + 4], t[i + 7]), y1 = max(t[i + 1], t[i + 4], t[i + 7])
            let z = Float(max(t[i + 2], t[i + 5], t[i + 8]))
            let c0 = max(0, Int((x0 - lo.x) / size)), c1 = min(columns - 1, Int((x1 - lo.x) / size))
            let r0 = max(0, Int((y0 - lo.y) / size)), r1 = min(rows - 1, Int((y1 - lo.y) / size))
            for r in r0...r1 { for c in c0...c1 where h[r * columns + c] < z { h[r * columns + c] = z } }
        }
        heights = h
    }

    /// The highest any triangle could be under a disc at `p` (over its bounding square); -infinity off the model.
    func highest(around p: Vec2, radius: Double) -> Double {
        let c0 = max(0, Int(((p.x - radius - origin.x) / cell).rounded(.down)))
        let c1 = min(columns - 1, Int(((p.x + radius - origin.x) / cell).rounded(.down)))
        let r0 = max(0, Int(((p.y - radius - origin.y) / cell).rounded(.down)))
        let r1 = min(rows - 1, Int(((p.y + radius - origin.y) / cell).rounded(.down)))
        guard c0 <= c1, r0 <= r1 else { return -.infinity }
        var best: Float = -.infinity
        for r in r0...r1 { for c in c0...c1 { best = max(best, heights[r * columns + c]) } }
        return Double(best)
    }
}

/// Two levels of block maxima over a grid of values that only ever fall (material being cut away): 8 × 8 cells, then
/// 8 × 8 blocks. A block a cut has touched is marked dirty and worked out again only when its old value (which can
/// only be too high) would matter, so a query looks at a few dozen numbers where nothing is near. A class, so the
/// grid it describes can be read in place while it's updated.
final class BlockMax: @unchecked Sendable {
    static let side = 8
    let columns: Int
    let rows: Int
    let blockColumns: Int
    let blockRows: Int
    let superColumns: Int
    let superRows: Int
    private var blocks: [Float]
    private var blockDirty: [Bool]
    private var supers: [Float]
    private var superDirty: [Bool]

    init(_ values: UnsafeBufferPointer<Float>, columns: Int, rows: Int) {
        let s = Self.side
        self.columns = columns
        self.rows = rows
        blockColumns = (columns + s - 1) / s
        blockRows = (rows + s - 1) / s
        superColumns = (blockColumns + s - 1) / s
        superRows = (blockRows + s - 1) / s
        blocks = [Float](repeating: -.infinity, count: blockColumns * blockRows)
        blockDirty = [Bool](repeating: true, count: blockColumns * blockRows)
        supers = [Float](repeating: .infinity, count: superColumns * superRows)
        superDirty = [Bool](repeating: true, count: superColumns * superRows)
        for sj in 0..<superRows { for si in 0..<superColumns { refreshSuper(si, sj, values) } }
    }

    private func refreshBlock(_ bi: Int, _ bj: Int, _ values: UnsafeBufferPointer<Float>) {
        let s = Self.side
        var m: Float = -.infinity
        for r in (bj * s)..<min(rows, bj * s + s) {
            let row = r * columns
            for c in (bi * s)..<min(columns, bi * s + s) where values[row + c] > m { m = values[row + c] }
        }
        blocks[bj * blockColumns + bi] = m
        blockDirty[bj * blockColumns + bi] = false
    }

    private func refreshSuper(_ si: Int, _ sj: Int, _ values: UnsafeBufferPointer<Float>) {
        let s = Self.side
        var m: Float = -.infinity
        for bj in (sj * s)..<min(blockRows, sj * s + s) {
            for bi in (si * s)..<min(blockColumns, si * s + s) {
                if blockDirty[bj * blockColumns + bi] { refreshBlock(bi, bj, values) }
                m = max(m, blocks[bj * blockColumns + bi])
            }
        }
        supers[sj * superColumns + si] = m
        superDirty[sj * superColumns + si] = false
    }

    func markDirty(columns cs: ClosedRange<Int>, rows rs: ClosedRange<Int>) {
        let s = Self.side
        let c0 = max(0, cs.lowerBound), c1 = min(columns - 1, cs.upperBound)
        let r0 = max(0, rs.lowerBound), r1 = min(rows - 1, rs.upperBound)
        guard c0 <= c1, r0 <= r1 else { return }
        for bj in (r0 / s)...(r1 / s) { for bi in (c0 / s)...(c1 / s) { blockDirty[bj * blockColumns + bi] = true } }
        for sj in (r0 / s / s)...(r1 / s / s) { for si in (c0 / s / s)...(c1 / s / s) { superDirty[sj * superColumns + si] = true } }
    }

    /// The highest value above `t` among the cells in range that `inside` accepts; nil when none is above it. Cells
    /// whose value isn't above `t` (or the best so far) are never shown to `inside`.
    func highest(columns cs: ClosedRange<Int>, rows rs: ClosedRange<Int>, above t: Float, values: UnsafeBufferPointer<Float>,
                 inside: (Int, Int) -> Bool) -> Float? {
        let s = Self.side
        let c0 = max(0, cs.lowerBound), c1 = min(columns - 1, cs.upperBound)
        let r0 = max(0, rs.lowerBound), r1 = min(rows - 1, rs.upperBound)
        guard c0 <= c1, r0 <= r1 else { return nil }
        var best: Float?
        for sj in (r0 / s / s)...(r1 / s / s) {
            for si in (c0 / s / s)...(c1 / s / s) {
                let sk = sj * superColumns + si
                // A stale value is only ever too high, so one at or below t needs no second look.
                if supers[sk] <= t { continue }
                if superDirty[sk] { refreshSuper(si, sj, values); if supers[sk] <= t { continue } }
                for bj in max(r0 / s, sj * s)...min(r1 / s, sj * s + s - 1) {
                    for bi in max(c0 / s, si * s)...min(c1 / s, si * s + s - 1) {
                        let bk = bj * blockColumns + bi
                        if blocks[bk] <= t { continue }
                        if blockDirty[bk] { refreshBlock(bi, bj, values); if blocks[bk] <= t { continue } }
                        for r in max(r0, bj * s)...min(r1, bj * s + s - 1) {
                            let row = r * columns
                            for c in max(c0, bi * s)...min(c1, bi * s + s - 1) {
                                let v = values[row + c]
                                guard v > (best ?? t), inside(c, r) else { continue }
                                best = v
                            }
                        }
                    }
                }
            }
        }
        return best
    }
}
