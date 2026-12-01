import Foundation

/// The simulated stock against its target (`DeviationTarget`), cell by cell (issue #172): + is material left, − a gouge.
///
/// What the numbers can and can't say. Every simulated height is a point the tool really reaches (a horizontal move is
/// an exact sweep; a sloped one is stamped at real positions every half cell), so the simulation can only leave a cell
/// *higher* than the true cut: a gouge narrower than a cell, or between two stamps, can be missed or read shallower
/// than it is, but cell size doesn't make one up. A gouge's depth here is therefore "at least". What can read as a
/// false gouge, and how it's handled:
/// - a steep wall, where a small sideways error is a large vertical one: the value is the vertical one times the slope's
///   cosine (`DeviationTarget.cosine`, from the model's own triangle), an estimate of the distance across the surface;
///   steep cells are still compared, and flagged;
/// - an arc stepped as chords in the simulation, which cut a hair inside the arc: part of `toleranceFloor`.
public struct DeviationMap: Sendable {
    public let columns: Int
    public let rows: Int
    public let cellSize: Double
    public let origin: Vec2
    /// Slope-corrected deviation per cell, mm (+ left, − gouge); NaN where nothing is compared. A surround or part cell
    /// is never positive: only gouges count there.
    public let values: [Float]
    /// Cells steeper than `steepAngle`.
    public let steep: [Bool]
    public let tolerance: Double

    /// Cells steeper than this (degrees from level) are flagged as estimated.
    public static let steepAngle = 80.0
    /// The default tolerance before the grid's own floor: 0.1 mm, or 0.004 in a project in inches.
    public static func defaultTolerance(_ units: LengthUnit) -> Double { units == .inch ? 0.004.inch : 0.1 }

    /// The smallest tolerance the comparison can honestly use on `cellSize` cells: a cell centre can be about 0.7 of a
    /// cell from where the tool's tip passed, which leaves the tool's profile height there standing (the same allowance
    /// `MaterialSimulator.checkRapid` makes), and an arc stepped as chords cuts inside the arc by the chord's sagitta.
    public static func toleranceFloor(tools: [Tool], toolpaths: [Toolpath], cellSize: Double) -> Double {
        let grid = tools.map { $0.profileHeight(atRadius: min($0.radius, cellSize * 0.75)) ?? 0 }.max() ?? 0
        var sagitta = 0.0
        let step = max(cellSize, 0.25)
        for tp in toolpaths {
            tp.forEachMotion { s, m in
                guard m.kind.isArc, s.z < 0 || m.end.z < 0 else { return }
                let r = s.xy.distance(to: m.center)
                let sweep = abs(m.arcSweep(from: s))
                guard r > 1e-9, sweep > 0 else { return }
                let n = max(2, Int((sweep * r / step).rounded(.up)))
                sagitta = max(sagitta, r * (1 - cos(sweep / Double(n) / 2)))
            }
        }
        return grid + sagitta
    }

    /// `toleranceFloor` for `target`'s tools, plus its 2.5D sloped surfaces' share (`DeviationTarget.slopeFloor`).
    public static func toleranceFloor(target: DeviationTarget, toolpaths: [Toolpath], cellSize: Double) -> Double {
        toleranceFloor(tools: target.tools, toolpaths: toolpaths, cellSize: cellSize) + target.slopeFloor
    }

    public init(grid: HeightGrid, target: DeviationTarget, tolerance: Double) {
        precondition(grid.columns == target.columns && grid.rows == target.rows, "the target must be built on the grid's cells")
        columns = grid.columns
        rows = grid.rows
        cellSize = grid.cellSize
        origin = grid.origin
        self.tolerance = tolerance
        let steepCos = Float(cos(Self.steepAngle * .pi / 180))
        let floor = grid.floorZ
        var v = [Float](repeating: .nan, count: grid.heights.count)
        var st = [Bool](repeating: false, count: grid.heights.count)
        for i in v.indices {
            let k = target.kind[i]
            guard k != .none else { continue }
            let h = max(grid.heights[i], floor)
            var d = (h - target.z[i]) * target.cosine[i]
            if k.gougeOnly { d = min(d, 0) }
            v[i] = d
            st[i] = target.cosine[i] < steepCos
        }
        values = v
        steep = st
    }

    public func center(_ c: Int, _ r: Int) -> Vec2 { Vec2(origin.x + Double(c) * cellSize, origin.y + Double(r) * cellSize) }

    /// The band a value falls in: −3…−1 gouge beyond 4×, 2× and 1× the tolerance, 0 within it, 1…3 left beyond 1×, 2×
    /// and 4×; nil for NaN.
    public static func band(_ d: Float, tolerance: Double) -> Int? {
        guard !d.isNaN else { return nil }
        let t = Float(tolerance), a = abs(d)
        guard a > t else { return 0 }
        let level = a > 4 * t ? 3 : a > 2 * t ? 2 : 1
        return d < 0 ? -level : level
    }

    // MARK: Summary

    public struct Spot: Sendable, Equatable {
        public var gouge: Bool
        /// The worst cell's centre, design XY.
        public var point: Vec2
        /// The worst cell's slope-corrected value, mm.
        public var value: Double
        public var cells: Int
        public var area: Double
        public var bounds: Rect2
        /// The worst cell is steeper than `steepAngle`: its value is an estimate.
        public var steep: Bool
        /// Column and row of the worst cell.
        public var cell: (Int, Int)

        public static func == (a: Spot, b: Spot) -> Bool {
            a.gouge == b.gouge && a.point == b.point && a.value == b.value && a.cells == b.cells && a.cell == b.cell
        }
    }

    public struct Summary: Sendable {
        public var compared = 0
        public var within = 0
        public var left = 0
        public var gouged = 0
        public var steep = 0
        /// Cells per band, −3…3 at index band + 3.
        public var bands = [Int](repeating: 0, count: 7)
        /// Every gouge cluster beyond the tolerance, worst first.
        public var gouges: [Spot] = []
        /// Every leftover cluster beyond the tolerance, most left first.
        public var leftovers: [Spot] = []
    }

    /// Counts per band, and clusters of 8-connected cells beyond the tolerance, gouges and leftovers apart.
    public func summary() -> Summary {
        var s = Summary()
        for (i, d) in values.enumerated() {
            guard let b = Self.band(d, tolerance: tolerance) else { continue }
            s.compared += 1
            s.bands[b + 3] += 1
            if b == 0 { s.within += 1 } else if b < 0 { s.gouged += 1 } else { s.left += 1 }
            if steep[i] { s.steep += 1 }
        }
        s.gouges = clusters(gouge: true)
        s.leftovers = clusters(gouge: false)
        return s
    }

    private func clusters(gouge: Bool) -> [Spot] {
        let t = Float(tolerance)
        func beyond(_ i: Int) -> Bool {
            let d = values[i]
            return !d.isNaN && (gouge ? d < -t : d > t)
        }
        var seen = [Bool](repeating: false, count: values.count)
        var spots: [Spot] = []
        var stack: [Int] = []
        for start in values.indices where !seen[start] && beyond(start) {
            seen[start] = true
            stack.append(start)
            var worst = start, cells = 0
            var box = Rect2.empty
            while let i = stack.popLast() {
                cells += 1
                let c = i % columns, r = i / columns
                box = box.union(center(c, r))
                if abs(values[i]) > abs(values[worst]) { worst = i }
                for dr in -1...1 {
                    for dc in -1...1 where dr != 0 || dc != 0 {
                        let cc = c + dc, rr = r + dr
                        guard cc >= 0, rr >= 0, cc < columns, rr < rows else { continue }
                        let k = rr * columns + cc
                        if !seen[k] && beyond(k) { seen[k] = true; stack.append(k) }
                    }
                }
            }
            let wc = worst % columns, wr = worst / columns
            spots.append(Spot(gouge: gouge, point: center(wc, wr), value: Double(values[worst]), cells: cells,
                              area: Double(cells) * cellSize * cellSize, bounds: box, steep: steep[worst], cell: (wc, wr)))
        }
        // Worst first; the same depth in XY order, so the list is the same every run.
        return spots.sorted {
            abs($0.value) != abs($1.value) ? abs($0.value) > abs($1.value) : ($0.point.y, $0.point.x) < ($1.point.y, $1.point.x)
        }
    }
}
