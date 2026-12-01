import Foundation

/// The deviation map's findings for people and scripts (issue #172): the summary `nativecam-cli sim --deviation` prints
/// and the JSON `--deviation-report` writes. Lengths in the text are in the project's units; the JSON gives mm.
public struct DeviationReport: Sendable, Codable, Equatable {
    public struct Spot: Sendable, Codable, Equatable {
        public var kind: String
        public var x: Double
        public var y: Double
        /// Slope-corrected deviation at the worst cell, mm (+ left, − gouge). A gouge is at least this deep.
        public var deviation: Double
        public var area: Double
        public var cells: Int
        public var steep: Bool
        public var toolpath: String?
        public var move: Int?
        public var line: Int?
    }

    public var against: String
    public var allowance: Double
    public var cellSize: Double
    public var tolerance: Double
    public var toleranceFloor: Double
    /// Narrowest feature the cells can be trusted to show, mm (about two cells).
    public var narrowest: Double
    public var compared: Int
    public var within: Int
    public var left: Int
    public var gouged: Int
    public var steep: Int
    public var excludedCut: Int
    /// Compared cells judged against the 2.5D design (profiles, pockets, holes, V-carves, prisms, chamfers, edge profiles), gouges only; nil (left out of the JSON)
    /// when there are none.
    public var design: Int?
    /// Cells per band, from gouge beyond 4× the tolerance to left beyond 4×.
    public var bands: [Int]
    public var gougeClusters: Int
    public var leftoverClusters: Int
    /// Up to `listed` gouge clusters, worst first, then up to `listed` leftover clusters.
    public var gouges: [Spot]
    public var leftovers: [Spot]

    public static let listed = 10

    public init(map: DeviationMap, target: DeviationTarget, toleranceFloor: Double, toolpaths: [Toolpath], lines: [[Int]]? = nil) {
        let s = map.summary()
        let attribution = CutAttribution(toolpaths: toolpaths, lines: lines)
        func r(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        func spot(_ p: DeviationMap.Spot) -> Spot {
            let hit = attribution.deepest(at: p.point)
            return Spot(kind: p.gouge ? "gouge" : "left", x: r(p.point.x), y: r(p.point.y), deviation: r(p.value), area: r(p.area),
                        cells: p.cells, steep: p.steep, toolpath: hit.map { toolpaths[$0.toolpath].name }, move: hit?.move, line: hit?.line)
        }
        switch (target.hasModel, target.against) {
        case (false, _): against = "2.5D design"
        case (true, .model): against = target.designCells > 0 ? "model and 2.5D design" : "model"
        case (true, .allowance): against = target.designCells > 0 ? "model + allowance and 2.5D design" : "model + allowance"
        }
        allowance = r(target.against.allowance)
        cellSize = r(map.cellSize)
        tolerance = r(map.tolerance)
        self.toleranceFloor = r(toleranceFloor)
        narrowest = r(2 * map.cellSize)
        compared = s.compared
        within = s.within
        left = s.left
        gouged = s.gouged
        steep = s.steep
        excludedCut = target.excludedCut
        design = target.designCells > 0 ? target.designCells : nil
        bands = s.bands
        gougeClusters = s.gouges.count
        leftoverClusters = s.leftovers.count
        gouges = s.gouges.prefix(Self.listed).map(spot)
        leftovers = s.leftovers.prefix(Self.listed).map(spot)
    }

    /// True when a gouge cluster goes beyond the tolerance.
    public var hasGouge: Bool { gougeClusters > 0 }

    /// The summary as `sim --deviation` prints it.
    public func lines(units u: LengthUnit) -> [String] {
        let d = u == .inch ? 4 : 3
        func len(_ mm: Double) -> String { u.format(mm, decimals: d) }
        func pct(_ n: Int) -> String { String(format: "%.1f%%", compared > 0 ? Double(n) / Double(compared) * 100 : 0) }
        func area(_ mm2: Double) -> String { String(format: "%.\(u == .inch ? 3 : 1)f", mm2 / (u.mmPerUnit * u.mmPerUnit)) }
        let designCells = self.design ?? 0
        let design = designCells > 0 ? " and 2.5D design" : ""
        let target = switch against {
        case "2.5D design": "2.5D design (gouges only)"
        case "model", "model and 2.5D design": "model\(design)"
        default: "model + \(len(allowance)) \(u.symbol) allowance\(design)"
        }
        var out = [
            "Deviation vs \(target) on \(String(format: "%.2f", cellSize)) mm cells (tolerance ±\(len(tolerance)) \(u.symbol);"
                + " gouges narrower than about \(len(narrowest)) \(u.symbol) may not show, and show no deeper than they are)",
            "  Compared \(compared) cells: \(pct(within)) within tolerance, \(pct(left)) left, \(pct(gouged)) gouged",
        ]
        func describe(_ s: Spot) -> String {
            var text = "\(s.deviation < 0 ? "at least " : "")\(len(abs(s.deviation))) \(u.symbol) at X \(len(s.x)) Y \(len(s.y)) \(u.symbol),"
                + " \(area(s.area)) \(u.symbol)²"
            if s.steep { text += " (steep: estimated across the surface)" }
            if let t = s.toolpath {
                text += ", cut deepest by \"\(t)\" move \(s.move ?? 0)"
                if let l = s.line { text += " (line \(l))" }
            }
            return text
        }
        if let g = gouges.first {
            out.append("  [warning] Gouge: \(gougeClusters) place(s) beyond tolerance; worst \(describe(g))")
            for s in gouges.dropFirst() { out.append("    also \(describe(s))") }
        } else {
            out.append("  Gouge: none beyond tolerance")
        }
        if let l = leftovers.first {
            out.append("  Left: \(leftoverClusters) place(s) beyond tolerance; most \(describe(l))")
        } else {
            out.append("  Left: none beyond tolerance")
        }
        if steep > 0 { out.append("  Steep (over \(Int(DeviationMap.steepAngle))°, estimated): \(pct(steep)) of compared cells") }
        if designCells > 0, against != "2.5D design" {
            out.append("  2.5D design (gouges only): \(pct(designCells)) of compared cells, from the job's profiles, pockets, holes, V-carves, prisms, chamfers and edge profiles")
        }
        if excludedCut > 0 { out.append("  Not compared: \(excludedCut) cells off the model that 2.5D toolpaths cut by design") }
        return out
    }

    /// The JSON `--deviation-report` writes: keys sorted, lengths in mm.
    public func json() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }
}
