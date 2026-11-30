import Foundation

/// A part that comes off a sheet (`NestJob.cutOut`), with the ID it's labelled with (#179). Worked out from the job as
/// it's posted every time, never saved: re-nesting changes the IDs, and every page that shows them carries the date.
public struct IdentifiedPart: Sendable, Equatable {
    /// "2-07": the sheet's number, then the part's on that sheet, in reading order.
    public var id: String
    /// The sheet it's on, from 0 (`SheetJob.index`).
    public var sheet: Int
    /// Its number on the sheet, from 1.
    public var number: Int
    /// Its largest shape's name.
    public var name: String
    public var shapeIDs: [UUID]
    /// Its outer outlines, in the sheet's coordinates.
    public var outlines: [Polyline]
    /// Openings in it cut right through (part in part takes these), in the sheet's coordinates.
    public var holes: [Polyline]
    /// Where its ID is drawn: the point inside it farthest from its edges and holes.
    public var labelPoint: Vec2
    /// How far the label point is from the part's nearest edge or hole, mm: the room an ID drawn there has.
    public var labelRoom: Double
    public var bounds: Rect2
    /// Its area less the openings cut through it, mm².
    public var area: Double
    /// The ID of the part whose hole it sits in (part in part).
    public var insideOf: String?
    /// The tiles it touches on a tiled job, from 0; empty when the job isn't tiled.
    public var tiles: [Int] = []
}

/// A closed part on a sheet that isn't counted, with why (`NestJob.CutOut`).
public struct UncountedPart: Sendable, Equatable {
    public var name: String
    public var sheet: Int
    public var status: NestJob.CutOut
    public var shapeIDs: [UUID]
    public var labelPoint: Vec2
}

/// The parts of a job as it's posted, each with its ID, and the closed shapes that aren't parts.
///
/// Identity is always read from what is posted: each sheet's project and job (`SheetJob`, from `CAMEngine.generate`),
/// or the job of one sheet. It's never taken from a nest's result, nor from the project's own shapes on a job of
/// several sheets, so copies (#178) made while the sheets are generated are counted with no more code.
public struct PartIdentity: Sendable {
    public var parts: [IdentifiedPart]
    public var uncounted: [UncountedPart]
    /// How many sheets the job has (1 when it isn't nested).
    public var sheetCount: Int

    /// Rows are 1 in tall, read from the sheet's front edge (Y = 0) back, each left to right.
    public static let rowHeight = 1.inch

    public static func identify(_ project: Project, job: JobResult) -> PartIdentity {
        guard project.stock.rotary == nil else { return PartIdentity(parts: [], uncounted: [], sheetCount: 1) }
        if let sheets = job.sheets {
            var parts: [IdentifiedPart] = [], uncounted: [UncountedPart] = []
            for s in sheets {
                let found = identify(sheet: s.index, project: s.project, toolpaths: s.job.toolpaths)
                parts += found.parts
                uncounted += found.uncounted
            }
            return PartIdentity(parts: parts, uncounted: uncounted, sheetCount: sheets.count)
        }
        var found = identify(sheet: 0, project: project, toolpaths: job.toolpaths)
        if let layout = job.tiling?.layout {
            for i in found.parts.indices {
                let b = found.parts[i].bounds
                found.parts[i].tiles = layout.tiles.filter { $0.core.intersects(b) }.map(\.index)
            }
        }
        return PartIdentity(parts: found.parts, uncounted: found.uncounted, sheetCount: 1)
    }

    /// One sheet's parts (`project` is the sheet's own, `toolpaths` its toolpaths), numbered in reading order.
    static func identify(sheet: Int, project: Project, toolpaths: [Toolpath]) -> (parts: [IdentifiedPart], uncounted: [UncountedPart]) {
        var found = NestJob.cutOut(of: project, toolpaths: toolpaths)
        var all = found.map(\.part)
        NestJob.measureHoles(&all, toolpaths: toolpaths, in: project)
        for i in found.indices { found[i].part.holes = all[i].holes }
        var counted: [(part: NestJob.Part, label: Vec2, room: Double, key: String)] = []
        var uncounted: [UncountedPart] = []
        for (part, status) in found {
            let (label, room) = labelPoint(part.outlines, holes: part.holes.map(\.outline))
            if status == .cutFree {
                counted.append((part, label, room, part.shapeIDs.map(\.uuidString).min() ?? ""))
            } else {
                uncounted.append(UncountedPart(name: part.name, sheet: sheet, status: status, shapeIDs: part.shapeIDs, labelPoint: label))
            }
        }
        // Reading order from the front-left corner: rows 1 in tall from the front, left to right, ties on the smallest
        // shape ID. Rounded to 0.01 mm first, so float noise can't swap two parts.
        func r(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        func row(_ p: Vec2) -> Int { Int((r(p.y) / rowHeight).rounded(.down)) }
        counted.sort { a, b in
            let ra = row(a.label), rb = row(b.label)
            if ra != rb { return ra < rb }
            if r(a.label.x) != r(b.label.x) { return r(a.label.x) < r(b.label.x) }
            return a.key < b.key
        }
        let width = max(2, String(counted.count).count)
        var parts: [IdentifiedPart] = counted.enumerated().map { n, c in
            let number = String(n + 1)
            let id = "\(sheet + 1)-" + String(repeating: "0", count: width - number.count) + number
            let holes = c.part.holes.map(\.outline)
            return IdentifiedPart(id: id, sheet: sheet, number: n + 1, name: c.part.name, shapeIDs: c.part.shapeIDs,
                                  outlines: c.part.outlines, holes: holes, labelPoint: c.label, labelRoom: c.room, bounds: c.part.bounds,
                                  area: max(0, c.part.area - holes.reduce(0) { $0 + $1.area }))
        }
        // Part in part: the part whose hole holds this one's label point.
        for i in parts.indices {
            let p = parts[i].labelPoint
            parts[i].insideOf = parts.first { other in
                other.id != parts[i].id && other.holes.contains { $0.bounds.contains(p) && $0.contains(p) }
            }?.id
        }
        return (parts, uncounted)
    }

    /// The point inside `outlines` (less `holes`) farthest from every edge, near enough: the region shrunk as far as it
    /// goes, by halving, and a point inside what's left of its largest piece; with how far it was shrunk.
    static func labelPoint(_ outlines: [Polyline], holes: [Polyline]) -> (point: Vec2, room: Double) {
        let region = outlines.map { $0.oriented(counterClockwise: true) } + holes.map { $0.oriented(counterClockwise: false) }
        let fallback = outlines.max { $0.area < $1.area }.map { $0.interiorPoint() ?? $0.bounds.center } ?? .zero
        guard !region.isEmpty else { return (fallback, 0) }
        let box = outlines.bounds
        var lo = 0.0, hi = max(box.width, box.height) / 2
        var best: [Polyline] = region
        for _ in 0..<14 {
            let mid = (lo + hi) / 2
            let shrunk = Clipper.offset(region, delta: -mid, join: .round, arcTolerance: 0.05).filter { $0.signedArea > 0 }
            if shrunk.isEmpty { hi = mid } else { lo = mid; best = shrunk }
        }
        guard let piece = best.filter({ $0.signedArea > 0 }).max(by: { $0.area < $1.area }) else { return (fallback, 0) }
        let c = piece.bounds.center
        return (piece.contains(c) ? c : (piece.interiorPoint() ?? fallback), lo)
    }

    /// Counted parts on sheet `k`, in ID order.
    public func parts(onSheet k: Int) -> [IdentifiedPart] { parts.filter { $0.sheet == k } }

    /// "Shelf × 4, Side × 2": the counted parts by name, most first, then by name.
    public static func counts(_ parts: [IdentifiedPart]) -> [(name: String, count: Int)] {
        Dictionary(grouping: parts, by: \.name).map { ($0.key, $0.value.count) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
    }

    /// Whether the parts mostly have a default name ("Rectangle", "Vectors", "Text"…), for the report's hint.
    public var hasDefaultNames: Bool {
        let defaults = ["Rectangle", "Circle", "Ellipse", "Polygon", "Star", "Text", "Vectors", "Path", "Shape"]
        return parts.contains { p in defaults.contains { p.name == $0 || p.name.hasPrefix($0 + " ") } }
    }
}
