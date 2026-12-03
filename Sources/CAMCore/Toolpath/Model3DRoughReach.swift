import Foundation

/// Layers 3D roughing can't reach everywhere (#365): no layer is dropped anywhere without a warning.
extension Model3DGenerator {
    /// A spot where the roughing bit doesn't fit at one or more layers, so those layers aren't roughed there and the
    /// finish meets more than a layer of stock.
    struct DroppedSpot {
        /// The spot's area, mm².
        var area: Double
        /// Where the most stock is left in it (design XY), the layers not roughed there (`top` the highest level the
        /// roughing reached there, `bottom` the deepest layer not cut), and the stock left over the target there.
        var point: Vec2
        var top: Double
        var bottom: Double
        var left: Double
        /// Points inside it, clear of the skin its walls keep, each with the highest the material may stand there and
        /// still count as roughed (design XY, then that Z): what a later toolpath must clear for the spot to be reached
        /// (`DroppedCheck`).
        var samples: [Vec3] = []
    }

    /// The spots no layer's clearing reaches, largest first. A layer clears its regions shrunk by the bit's radius and
    /// `wallMargin`, reaching the bit's radius back out; what's left of the regions past that reach (grown by
    /// `wallMargin` and a cell, the band every wall keeps by design) is dropped. A spot counts when it's at least a
    /// quarter of the bit's diameter squared, as for adaptive clearing's leftovers (`adaptiveLayer`), and leaves more
    /// than a layer over the target: less is no more than the terrace any layer leaves. `cleared` gives what earlier
    /// toolpaths cleared at a layer already.
    static func droppedSpots(_ layers: [RoughLayer], setup s: Setup, target: [Float], tool: Tool, arcTolerance tol: Double,
                             cleared: (RoughLayer) -> [Polyline]) -> [DroppedSpot] {
        let g = s.surface
        let margin = wallMargin(cell: g.cellSize)
        let smallest = 0.25 * tool.diameter * tool.diameter
        var pieces: [(layer: Int, region: Region)] = []
        for (k, layer) in layers.enumerated() where !layer.regions.isEmpty {
            let inner = layer.regions.flatMap { $0.offset(by: -(tool.radius + margin), arcTolerance: tol) }
            let reach = inner.flatMap { $0.offset(by: tool.radius + margin + g.cellSize, arcTolerance: tol) }.flatMap(\.loops)
            let gone = Clipper.union(reach + cleared(layer), fill: .nonZero)
            let left = Clipper.difference(layer.regions.flatMap(\.loops), minus: gone)
            for r in Region.nest(left) where r.area >= smallest { pieces.append((k, r)) }
        }
        guard !pieces.isEmpty else { return [] }
        let spacing = layers.first.map { abs($0.z - $0.above) } ?? 0
        var spots: [DroppedSpot] = []
        for spot in Region.nest(Clipper.union(pieces.flatMap(\.region.loops), fill: .nonZero)) {
            // The cell inside the spot with the deepest target: where most stock is left.
            let box = spot.outer.bounds
            var best: (i: Int, p: Vec2)?
            let c0 = max(0, Int(((box.min.x - g.origin.x) / g.cellSize).rounded(.down)))
            let c1 = min(g.columns - 1, Int(((box.max.x - g.origin.x) / g.cellSize).rounded(.up)))
            let r0 = max(0, Int(((box.min.y - g.origin.y) / g.cellSize).rounded(.down)))
            let r1 = min(g.rows - 1, Int(((box.max.y - g.origin.y) / g.cellSize).rounded(.up)))
            if c0 <= c1, r0 <= r1 {
                for r in r0...r1 {
                    for c in c0...c1 {
                        let i = r * g.columns + c, p = g.center(c, r)
                        guard target[i].isFinite, spot.contains(p) else { continue }
                        if best.map({ target[i] < target[$0.i] }) ?? true { best = (i, p) }
                    }
                }
            }
            guard let best else { continue }
            let at = pieces.filter { $0.region.contains(best.p) }.map(\.layer)
            guard let first = at.min(), let last = at.max() else { continue }
            let top = layers[first].above
            // A layer dropped where the target is within a layer of the level above leaves no more than the terrace
            // any layer leaves: the finish meets nothing more there.
            let left = top - Double(target[best.i])
            guard left > spacing + 0.05 else { continue }
            // Sample points clear of the skin a later bit's walls keep, at most a couple of hundred.
            let skin = margin + g.cellSize
            var samples: [Vec3] = []
            if c0 <= c1, r0 <= r1 {
                let stride = max(1, Int(((Double((c1 - c0 + 1) * (r1 - r0 + 1)) / 200).squareRoot()).rounded(.up)))
                for r in Swift.stride(from: r0, through: r1, by: stride) {
                    for c in Swift.stride(from: c0, through: c1, by: stride) {
                        let i = r * g.columns + c, p = g.center(c, r)
                        guard target[i].isFinite, spot.contains(p),
                              spot.loops.allSatisfy({ $0.closestPoint(to: p).distance > skin }) else { continue }
                        samples.append(Vec3(p.x, p.y, Double(target[i]) + spacing + 0.25))
                    }
                }
            }
            if samples.isEmpty { samples = [Vec3(best.p.x, best.p.y, Double(target[best.i]) + spacing + 0.25)] }
            spots.append(DroppedSpot(area: spot.area, point: best.p, top: top, bottom: layers[last].z,
                                     left: left, samples: samples))
        }
        return spots.sorted { $0.area > $1.area }
    }

    /// The warning for `spots` (nil when there are none), in the project's units, with what a later toolpath must
    /// clear to reach them.
    static func droppedWarning(_ spots: [DroppedSpot], tool: Tool, context: GenerationContext) -> DroppedCheck? {
        guard let first = spots.first else { return nil }
        let stock = context.stock
        let place: String
        if stock.rotary == nil {
            let w = stock.toWork(Vec3(first.point.x, first.point.y, 0))
            place = "X \(context.units.format(w.x)), Y \(context.length(w.y))"
        } else {
            place = "X \(context.length(first.point.x)) along this face"
        }
        let count = spots.count == 1 ? "1 spot isn't" : "\(spots.count) spots aren't"
        let largest = "The largest is at \(place), where it isn't roughed from \(context.length(-first.top)) to "
            + "\(context.length(-first.bottom)) deep, leaving \(context.length(first.left)) over the target (the model plus the allowance)."
        let head = "'\(tool.name)' doesn't fit at every layer: \(count) roughed at some layer"
        return DroppedCheck(
            warning: head + ", so the finish meets more than a layer of stock there. " + largest
                + " Add a 3D roughing with a smaller bit after this one, before the finish, or use a smaller bit for this "
                + "roughing; a second roughing re-cuts the whole area, so it may take longer.",
            reachedLead: head + ". " + largest,
            samples: spots.map(\.samples))
    }
}

/// A 3D roughing's dropped spots (#365), carried on its toolpath until the job's later toolpaths are cut: when a later
/// one (a smaller rest roughing, say) clears them before any 3D finish, the warning becomes a note naming it (#371).
struct DroppedCheck: Hashable, Codable, Sendable {
    /// The warning, as the toolpath carries it.
    var warning: String
    /// The note's opening, when a later toolpath reaches them: "… roughed at some layer. The largest is at …".
    var reachedLead: String
    /// Per spot, its sample points with the highest the material may stand at each (`DroppedSpot.samples`).
    var samples: [[Vec3]]

    /// The note when `name` reaches them.
    func note(reachedBy name: String) -> String {
        reachedLead + " '\(name)' roughs them after it, before any finish meets them."
    }

    /// Whether `grid` (the material) is down to every sample's height, in every spot.
    func reached(_ grid: HeightGrid) -> Bool {
        samples.allSatisfy { spot in
            spot.allSatisfy { q in
                let c = Int(((q.x - grid.origin.x) / grid.cellSize).rounded()), r = Int(((q.y - grid.origin.y) / grid.cellSize).rounded())
                guard c >= 0, r >= 0, c < grid.columns, r < grid.rows else { return true }
                return Double(grid.heights[grid.index(c, r)]) <= q.z
            }
        }
    }
}
