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
            spots.append(DroppedSpot(area: spot.area, point: best.p, top: top, bottom: layers[last].z,
                                     left: left))
        }
        return spots.sorted { $0.area > $1.area }
    }

    /// The warning for `spots` (nil when there are none), in the project's units.
    static func droppedWarning(_ spots: [DroppedSpot], tool: Tool, context: GenerationContext) -> String? {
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
        return "'\(tool.name)' doesn't fit at every layer: \(count) roughed at some layer, so the finish meets more "
            + "than a layer of stock there. The largest is at \(place), where it isn't roughed from \(context.length(-first.top)) to \(context.length(-first.bottom)) deep, leaving "
            + "\(context.length(first.left)) over the target (the model plus the allowance). A smaller roughing bit reaches them."
    }
}
