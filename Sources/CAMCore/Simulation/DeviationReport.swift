import Foundation

/// The deviation map's findings for people and scripts (issue #172): the summary `nativecam-cli sim --deviation` prints
/// and the JSON `--deviation-report` writes. Lengths in the text are in the project's units; the JSON gives mm.
public struct DeviationReport: Sendable, Codable, Equatable {
    public struct Spot: Sendable, Codable, Equatable {
        public var kind: String
        /// Design X; on a rotary job (#250), X along the blank as the G-code gives it.
        public var x: Double
        /// Design Y; on a rotary job, the unrolled sheet's Y.
        public var y: Double
        /// On a rotary job, the angle round the blank, degrees (−180…180, A0 at the top); nil (left out) on a flat job
        /// and on a face.
        public var a: Double? = nil
        /// On a rotary job's indexed face (#250), the face's index angle, degrees; x and y are then the face's own
        /// design XY. nil (left out) elsewhere.
        public var face: Double? = nil
        /// Slope-corrected deviation at the worst cell, mm (+ left, − gouge). A gouge is at least this deep.
        public var deviation: Double
        public var area: Double
        public var cells: Int
        public var steep: Bool
        public var toolpath: String?
        public var move: Int?
        public var line: Int?
        /// A design conflict (#404): the other toolpath whose design `toolpath`, cutting to its own design, goes below
        /// here. Still a gouge. nil (left out) otherwise.
        public var conflict: String? = nil
    }

    /// What the stock was compared with, the designs joined by " and ": "model" (or "model + allowance"), "turned
    /// profile", "rounding", "2.5D design" (#355). A report over several grids joins its sections' with "; ".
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
    /// Compared cells judged against the 2.5D design (profiles, pockets, holes, V-carves, prisms, chamfers, edge profiles, flutes), gouges only; nil (left out of the JSON)
    /// when there are none.
    public var design: Int?
    /// On a rotary job (#250): rays not compared because the axis isn't inside the model there, cells near a 3D
    /// toolpath's model ends, and cells in the chuck's jaws; nil (left out) on a flat job.
    public var hidden: Int?
    public var nearEnds: Int?
    public var jaws: Int?
    /// On a rotary job, indexed-face toolpaths whose cuts weren't compared (they're on the faces' own grids); nil
    /// (left out) when there are none or on a flat job.
    public var indexedToolpaths: Int?
    /// On a rotary job with indexed faces (#250): this section's face angle, degrees (nil round the blank and on the
    /// whole report).
    public var face: Double?
    /// On a rotary job with indexed faces, each grid's own report: round the blank first, then the faces. The whole
    /// report's counts and spots are theirs added up. nil (left out) on a job compared on one grid.
    public var sections: [DeviationReport]?
    /// Faces whose cuts aren't compared, because nothing the map judges is cut there; nil (left out) when there are none.
    public var uncomparedFaces: [Double]?
    /// The uncompared faces that have a 3D toolpath, which isn't compared on a face yet; nil (left out) when there are
    /// none.
    public var faces3D: [Double]?
    /// On a job compared only on its faces, toolpaths round the blank whose cuts aren't compared; nil (left out) when
    /// there are none.
    public var uncomparedRoundToolpaths: Int?
    /// On a wrapped rotary job, the 2.5D operations whose cuts aren't judged round the blank (V-carves, prisms, or one
    /// whose design can't be built from its drawing); nil (left out) when there are none.
    public var wrappedNotJudged: [String]?
    /// On a wrapped rotary job, cells past a profile's toolpath on the waste side that no other toolpath designs, where
    /// its leads may go, not compared; nil (left out) when there are none.
    public var leadCells: Int?
    /// On a wrapped rotary job, cells on the waste side of an edge profile's edges that no other toolpath designs, where
    /// its passes' leads and entries go (#379), not compared; nil (left out) when there are none.
    public var edgeWasteCells: Int?
    /// On a rotary job with indexed faces (#378), the face cuts the design round the blank removes, entirely or in part
    /// (at least `FaceConflict.threshold` of the cut): design conflicts, not gouges, and not compared. nil (left out)
    /// when there are none, and in each section.
    public var faceConflicts: [FaceConflict]?
    /// Cells per band, from gouge beyond 4× the tolerance to left beyond 4×.
    public var bands: [Int]
    public var gougeClusters: Int
    public var leftoverClusters: Int
    /// Up to `listed` gouge clusters, worst first, then up to `listed` leftover clusters.
    public var gouges: [Spot]
    public var leftovers: [Spot]

    public static let listed = 10

    public init(map: DeviationMap, target: DeviationTarget, toleranceFloor: Double, toolpaths: [Toolpath], lines: [[Int]]? = nil,
                face: Double? = nil) {
        let s = map.summary()
        let radial = target.radial
        let attribution = CutAttribution(toolpaths: toolpaths, lines: lines,
                                         wrap: radial.map { ($0.centerY, 2 * .pi * $0.radius) })
        func r(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        // Built only when a gouge is attributed to a toolpath (#404).
        var conflicts: DesignConflicts?
        let slack = max(map.tolerance, toleranceFloor, map.cellSize)
        func spot(_ p: DeviationMap.Spot) -> Spot {
            let hit = attribution.deepest(at: p.point)
            var out = Spot(kind: p.gouge ? "gouge" : "left", x: r(radial?.along(p.point.x) ?? p.point.x), y: r(p.point.y),
                           a: radial.map { r($0.degrees(atY: p.point.y)) }, face: face, deviation: r(p.value), area: r(p.area),
                           cells: p.cells, steep: p.steep, toolpath: hit.map { toolpaths[$0.toolpath].name }, move: hit?.move, line: hit?.line)
            if p.gouge, let hit, let project = target.designProject, face == nil {
                if conflicts == nil { conflicts = DesignConflicts(project) }
                out.conflict = conflicts?.other(at: p.point, operation: toolpaths[hit.toolpath].sourceOperationID, depth: -hit.z,
                                                tolerance: slack)
            }
            return out
        }
        hidden = radial?.hidden
        nearEnds = radial?.nearEnds
        jaws = radial?.jaws
        indexedToolpaths = radial.flatMap { $0.indexed > 0 ? $0.indexed : nil }
        wrappedNotJudged = radial.flatMap { $0.notJudged.isEmpty ? nil : $0.notJudged }
        leadCells = radial.flatMap { $0.leads > 0 ? $0.leads : nil }
        edgeWasteCells = radial.flatMap { $0.edgeWaste > 0 ? $0.edgeWaste : nil }
        self.face = face
        if let radial {
            // Round the blank, every design compared (#355): a Turned Profile is its own, not a model.
            var parts: [String] = []
            if radial.model {
                if case .allowance = target.against { parts.append("model + allowance") } else { parts.append("model") }
            }
            if radial.turned { parts.append("turned profile") }
            if radial.rounding { parts.append("rounding") }
            if target.designCells > 0 || parts.isEmpty { parts.append("2.5D design") }
            against = parts.joined(separator: " and ")
        } else {
            switch (target.hasModel, target.against) {
            case (false, _): against = "2.5D design"
            case (true, .model): against = target.designCells > 0 ? "model and 2.5D design" : "model"
            case (true, .allowance): against = target.designCells > 0 ? "model + allowance and 2.5D design" : "model + allowance"
            }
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

    /// A rotary job's report over several grids (#250): round the blank and each indexed face, `sections` in that order
    /// (each built with its `face`). The counts are the sections' added up, the spots the worst of all of them, and what
    /// only the blank has (hidden rays, the cutter's reach past a model's ends, the jaws) is the blank's section's.
    public init(sections: [DeviationReport], uncomparedFaces: [Double] = [], faces3D: [Double] = [], uncomparedFaceToolpaths: Int = 0,
                uncomparedRoundToolpaths: Int = 0, faceConflicts: [FaceConflict] = []) {
        precondition(!sections.isEmpty, "a report needs a section")
        let round = sections.first { $0.face == nil }
        var names: [String] = []
        for s in sections where !names.contains(s.against) { names.append(s.against) }
        against = names.joined(separator: "; ")
        allowance = sections.map(\.allowance).max() ?? 0
        cellSize = sections.map(\.cellSize).min() ?? 0
        tolerance = sections[0].tolerance
        toleranceFloor = sections.map(\.toleranceFloor).max() ?? 0
        narrowest = sections.map(\.narrowest).max() ?? 0
        compared = sections.reduce(0) { $0 + $1.compared }
        within = sections.reduce(0) { $0 + $1.within }
        left = sections.reduce(0) { $0 + $1.left }
        gouged = sections.reduce(0) { $0 + $1.gouged }
        steep = sections.reduce(0) { $0 + $1.steep }
        excludedCut = sections.reduce(0) { $0 + $1.excludedCut }
        let designCells = sections.reduce(0) { $0 + ($1.design ?? 0) }
        design = designCells > 0 ? designCells : nil
        hidden = round?.hidden
        nearEnds = round?.nearEnds
        jaws = round?.jaws
        indexedToolpaths = uncomparedFaceToolpaths > 0 ? uncomparedFaceToolpaths : nil
        wrappedNotJudged = round?.wrappedNotJudged
        leadCells = round?.leadCells
        edgeWasteCells = round?.edgeWasteCells
        face = nil
        var plain = sections
        for i in plain.indices { plain[i].indexedToolpaths = nil }
        self.sections = plain
        self.uncomparedFaces = uncomparedFaces.isEmpty ? nil : uncomparedFaces
        self.faces3D = faces3D.isEmpty ? nil : faces3D
        self.uncomparedRoundToolpaths = uncomparedRoundToolpaths > 0 ? uncomparedRoundToolpaths : nil
        self.faceConflicts = faceConflicts.isEmpty ? nil : faceConflicts
        bands = sections.reduce([Int](repeating: 0, count: 7)) { sum, s in zip(sum, s.bands).map { $0 + $1 } }
        gougeClusters = sections.reduce(0) { $0 + $1.gougeClusters }
        leftoverClusters = sections.reduce(0) { $0 + $1.leftoverClusters }
        // Each section lists its own worst `listed`, so the worst `listed` of all are among them. The same depth keeps
        // the sections' order, so the list is the same every run.
        func worst(_ spots: [Spot]) -> [Spot] {
            Array(spots.enumerated().sorted {
                abs($0.element.deviation) != abs($1.element.deviation) ? abs($0.element.deviation) > abs($1.element.deviation) : $0.offset < $1.offset
            }.prefix(Self.listed).map(\.element))
        }
        gouges = worst(sections.flatMap(\.gouges))
        leftovers = worst(sections.flatMap(\.leftovers))
    }

    /// True when a gouge cluster goes beyond the tolerance.
    public var hasGouge: Bool { gougeClusters > 0 }

    /// The summary as `sim --deviation` prints it.
    public func lines(units u: LengthUnit) -> [String] {
        guard let sections else { return sectionLines(units: u) }
        let round = sections.first { $0.face == nil }
        func len(_ mm: Double) -> String { u.format(mm, decimals: u == .inch ? 4 : 3) }
        func label(_ s: DeviationReport) -> String { s.face.map { "Face at \(RotaryIndex.label($0))" } ?? "Round the blank" }
        var out = ["Deviation on a rotary blank, compared on \(sections.count) grid\(sections.count == 1 ? "" : "s") ("
            + sections.map { label($0).lowercased() }.joined(separator: ", ") + "), tolerance ±\(len(tolerance)) \(u.symbol):"]
        if let g = gouges.first {
            let per = sections.filter { $0.gougeClusters > 0 }.map { "\(label($0).lowercased()) \($0.gougeClusters)" }
            out.append("  [warning] Gouge: \(gougeClusters) place(s) beyond tolerance (\(per.joined(separator: ", "))); worst "
                + Self.describe(g, units: u))
        } else {
            out.append("  Gouge: none beyond tolerance on any grid")
        }
        for s in sections {
            out.append("\(label(s)):")
            out += s.sectionLines(units: u).map { "  " + $0 }
        }
        if let conflicts = faceConflicts {
            for c in conflicts { out.append("[warning] Design conflict: \(c.line)") }
            let one = conflicts.count == 1
            out.append("  \(one ? "A face's cut" : "Face cuts") the design round the blank removes \(one ? "isn't" : "aren't") compared there,"
                + " and \(one ? "isn't a gouge" : "aren't gouges"): the part won't have \(one ? "it" : "them") as drawn. Check the drawing.")
        }
        if let n = indexedToolpaths, let faces = uncomparedFaces {
            let threeD = faces3D ?? []
            var why: [String] = []
            if !threeD.isEmpty {
                why.append("a 3D toolpath on a face isn't compared yet, nor anything else on that face: " + threeD.map(RotaryIndex.label).joined(separator: ", "))
            }
            if threeD.count < faces.count { why.append("nothing cut on the others is a design the map judges") }
            out.append("Not compared: what \(n) indexed-face toolpath\(n == 1 ? "" : "s") cut on the face\(faces.count == 1 ? "" : "s") at "
                + faces.map(RotaryIndex.label).joined(separator: ", ") + " (" + why.joined(separator: "; ") + ")")
        }
        if let n = uncomparedRoundToolpaths {
            out.append("Not compared: what \(n) toolpath\(n == 1 ? "" : "s") cut round the blank (nothing cut there is a design the map judges)")
        }
        out.append("Each face is compared with its own toolpaths' design only: a cut one face's toolpaths make into another face's"
            + " part isn't seen on that face." + (round == nil ? "" : " A pass round the blank is judged round the blank against its"
            + " own design, over the faces' cuts too."))
        if hidden == nil {
            out.append("Faces are turned to by NativeCAM's own A convention: the map doesn't check that A turns the way your machine"
                + " does, or that Reversed is set right.")
        }
        return out
    }

    /// One spot as the summary gives it: how far, where, how big and what cut it.
    static func describe(_ s: Spot, units u: LengthUnit) -> String {
        let d = u == .inch ? 4 : 3
        func len(_ mm: Double) -> String { u.format(mm, decimals: d) }
        func area(_ mm2: Double) -> String { String(format: "%.\(u == .inch ? 3 : 1)f", mm2 / (u.mmPerUnit * u.mmPerUnit)) }
        var at = s.a.map { "X \(len(s.x)) \(u.symbol) A\(String(format: "%.1f", $0))°" } ?? "X \(len(s.x)) Y \(len(s.y)) \(u.symbol)"
        if let f = s.face { at += " on the face at \(RotaryIndex.label(f))" }
        var text = "\(s.deviation < 0 ? "at least " : "")\(len(abs(s.deviation))) \(u.symbol) at \(at),"
            + " \(area(s.area)) \(u.symbol)²"
        if s.steep { text += " (steep: estimated across the surface)" }
        if let t = s.toolpath {
            text += ", cut deepest by \"\(t)\" move \(s.move ?? 0)"
            if let l = s.line { text += " (line \(l))" }
            if let o = s.conflict {
                text += ": a design conflict, \"\(t)\" cuts to its own design here, below what \"\(o)\" designs"
            }
        }
        return text
    }

    /// The words for `against` in the summary's first line: each design in full, "model + 0.0200 in allowance", "the
    /// turned profile", "the rounding's diameter", and 2.5D design alone marked as gouges only.
    static func describe(against: String, allowance: String) -> String {
        against.components(separatedBy: "; ").map { section in
            let parts = section.components(separatedBy: " and ")
            return parts.map { part in
                switch part {
                case "model + allowance": "model + \(allowance) allowance"
                case "turned profile": "the turned profile"
                case "rounding": "the rounding's diameter"
                case "2.5D design" where parts.count == 1: "2.5D design (gouges only)"
                default: part
                }
            }.joined(separator: " and ")
        }.joined(separator: "; ")
    }

    /// One grid's summary.
    func sectionLines(units u: LengthUnit) -> [String] {
        let d = u == .inch ? 4 : 3
        func len(_ mm: Double) -> String { u.format(mm, decimals: d) }
        func pct(_ n: Int) -> String { String(format: "%.1f%%", compared > 0 ? Double(n) / Double(compared) * 100 : 0) }
        let designCells = self.design ?? 0
        let target = Self.describe(against: against, allowance: "\(len(allowance)) \(u.symbol)")
        var out = [
            "Deviation vs \(target) on \(String(format: "%.2f", cellSize)) mm cells (tolerance ±\(len(tolerance)) \(u.symbol);"
                + " gouges narrower than about \(len(narrowest)) \(u.symbol) may not show, and show no deeper than they are)",
            "  Compared \(compared) cells: \(pct(within)) within tolerance, \(pct(left)) left, \(pct(gouged)) gouged",
        ]
        func describe(_ s: Spot) -> String { Self.describe(s, units: u) }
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
        if against.contains("model + allowance") && against.contains("turned profile") {
            out.append("  A Turned Profile is compared without the allowance: its finish always runs with its roughing, so its stock is finished")
        }
        if designCells > 0, against != "2.5D design" {
            out.append("  2.5D design (gouges only): \(pct(designCells)) of compared cells, from the job's 2.5D toolpaths")
        }
        if excludedCut > 0 {
            if hidden != nil {
                let names = (wrappedNotJudged ?? []).map { "\"\($0)\"" }.joined(separator: ", ")
                out.append("  Not compared: \(excludedCut) cells that wrapped toolpaths the map doesn't judge round the blank cut by design"
                    + (names.isEmpty ? "" : ": \(names)") + " (V-carves and prisms aren't judged round the blank yet, nor a pocket or"
                    + " inside profile narrower than its bit)")
            } else {
                out.append("  Not compared: \(excludedCut) cells off the model that 2.5D toolpaths cut by design")
            }
        }
        if let n = edgeWasteCells {
            out.append("  Not compared: \(n) cells on the waste side of an edge profile's edges that no other toolpath designs, where its"
                + " passes' leads and entries go (a part or cut another toolpath designs there is still compared)")
        }
        if let n = leadCells {
            out.append("  Not compared: \(n) cells past a profile's toolpath on the waste side that no other toolpath designs, where its"
                + " leads may go (a part or cut another toolpath designs there is still compared)")
        }
        if let hidden, let nearEnds, let jaws {
            var skipped: [String] = []
            if jaws > 0 { skipped.append("\(jaws) in the chuck's jaws") }
            if nearEnds > 0 { skipped.append("\(nearEnds) within a cutter's reach past the end of a 3D toolpath's model or a Rounding") }
            if hidden > 0 { skipped.append("\(hidden) on rays the model doesn't close round (the axis isn't inside it there)") }
            if !skipped.isEmpty { out.append("  Not compared: " + skipped.joined(separator: "; ")) }
            if let n = indexedToolpaths {
                out.append("  Not compared: what \(n) indexed-face toolpath\(n == 1 ? "" : "s") cut (nothing cut on their faces is a design the map judges)")
            }
            out.append("  Stubs, and spans drawn on the blank's surface, count gouges only. The map compares NativeCAM's own A "
                + "convention: it doesn't check that A turns the way your machine does, or that Reversed is set right.")
        }
        return out
    }

    /// The JSON `--deviation-report` writes: keys sorted, lengths in mm.
    public func json() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }
}
