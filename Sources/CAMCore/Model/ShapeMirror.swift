import Foundation

/// A straight line a shape is mirrored across: horizontal (y = `at`) or vertical (x = `at`), in design coordinates.
/// Two-sided jobs mirror across the middle of the material (#175); mirrored copies (#178) across a line of their own.
public struct MirrorLine: Hashable, Codable, Sendable {
    public enum Direction: String, Hashable, Codable, Sendable {
        /// A line along X (y = `at`): points move in Y.
        case horizontal
        /// A line along Y (x = `at`): points move in X.
        case vertical
    }

    public var direction: Direction
    /// The line's Y (horizontal) or X (vertical), mm.
    public var at: Double

    public init(_ direction: Direction, at: Double) {
        self.direction = direction
        self.at = at
    }

    /// `p` mirrored across the line. Mirroring twice gives `p` back exactly.
    public func reflect(_ p: Vec2) -> Vec2 {
        switch direction {
        case .horizontal: Vec2(p.x, 2 * at - p.y)
        case .vertical: Vec2(2 * at - p.x, p.y)
        }
    }

    public func reflect(_ line: Polyline) -> Polyline {
        Polyline(line.points.map(reflect), closed: line.isClosed)
    }

    /// The reflection about a line through the origin parallel to this one: what a shape's local coordinates go through
    /// when its rotation is negated (see `DesignShape.mirrored(across:text:)`).
    func localReflect(_ p: Vec2) -> Vec2 {
        direction == .horizontal ? Vec2(p.x, -p.y) : Vec2(-p.x, p.y)
    }
}

extension DesignShape {
    /// How mirrored text is made: kept as text that reads the right way at the mirrored place, or turned into vectors
    /// that are its exact mirror image (reading backwards).
    public enum MirroredText: Sendable {
        case readable
        case mirrorImage
    }

    /// A shape mirrored across a line, and how a point in the old shape's own coordinates moves into the new one's (for
    /// tabs placed by hand, chosen starts and corner choices); `localMap` is nil when such points can't follow (text
    /// kept readable, whose outline isn't a mirror image).
    public struct Mirrored: Sendable {
        public var shape: DesignShape
        public var localMap: (@Sendable (Vec2) -> Vec2)?
    }

    /// This shape mirrored across `line`, with a new ID. Its outline is the old one reflected, except for text kept
    /// `.readable`, which is moved to the mirrored place and reads the right way. A shape symmetric about its own axes
    /// (rectangle, circle, ellipse, regular polygon, star) keeps its kind and gets the opposite rotation; vectors are
    /// reflected point by point, with each loop's order reversed so it keeps its winding. nil for a shape that can't be
    /// mirrored: a 3D model (a mirror image would be a model of the other hand), a rotary spiral, or a shape derived from a
    /// model (#180), which is worked out again from its model and would land back where it was.
    public func mirrored(across line: MirrorLine, text: MirroredText = .readable, id: UUID = UUID()) -> Mirrored? {
        guard derived == nil else { return nil }
        var s = self
        s.id = id
        s.position = line.reflect(position)
        // Reflecting the placement turns rotation θ into −θ and reflects the local shape about its local x-axis
        // (horizontal line) or y-axis (vertical line).
        s.rotation = Self.normalized(-rotation)
        switch kind {
        case .rectangle, .circle, .ellipse:
            // Symmetric about both local axes: the local reflection changes nothing.
            return Mirrored(shape: s, localMap: line.localReflect)
        case .polygon, .star:
            // Symmetric about the local y-axis only (a vertex points up). Across a vertical line that's the reflection
            // needed; across a horizontal one, a half turn more makes it so.
            if line.direction == .horizontal {
                s.rotation = Self.normalized(180 - rotation)
                return Mirrored(shape: s, localMap: { Vec2(-$0.x, $0.y) })
            }
            return Mirrored(shape: s, localMap: line.localReflect)
        case let .paths(paths):
            s.kind = .paths(paths.map { Self.reflectLocal($0, line) })
            return Mirrored(shape: s, localMap: line.localReflect)
        case .text:
            switch text {
            case .readable:
                return Mirrored(shape: s, localMap: nil)
            case .mirrorImage:
                let local = DesignShape.localPolylines(kind, tolerance: 0.01)
                s.kind = .paths(local.map { Self.reflectLocal($0, line) })
                return Mirrored(shape: s, localMap: line.localReflect)
            }
        case .model, .spiral:
            return nil
        }
    }

    private static func reflectLocal(_ p: Polyline, _ line: MirrorLine) -> Polyline {
        let points = p.points.map(line.localReflect)
        return Polyline(p.isClosed ? points.reversed() : points, closed: p.isClosed)
    }

    /// An angle in degrees, in (−180, 180].
    static func normalized(_ degrees: Double) -> Double {
        var a = degrees.truncatingRemainder(dividingBy: 360)
        if a <= -180 { a += 360 }
        if a > 180 { a -= 360 }
        return a == 0 ? 0 : a
    }
}

extension CAMOperation {
    /// This toolpath's tabs placed by hand, chosen starts and corner choices on shape `old`, also put on `new` (its
    /// mirrored copy), with each point moved by `map` (`DesignShape.Mirrored.localMap`). With no map, the copy gets
    /// none (it falls back to evenly spaced tabs and the usual starts and corners). The old shape's marks are kept.
    public func addingMirroredMarks(from old: UUID, to new: UUID, map: ((Vec2) -> Vec2)?) -> CAMOperation {
        func marks(_ list: [ContourMark]?) -> [ContourMark]? {
            guard let list, let map else { return list }
            return list + list.filter { $0.shapeID == old }.map { ContourMark(shapeID: new, point: map($0.point)) }
        }
        func corners(_ settings: CornerReliefSettings?) -> CornerReliefSettings? {
            guard var s = settings, let overrides = s.overrides, let map else { return settings }
            s.overrides = overrides + overrides.filter { $0.shapeID == old }.map { o in
                var c = o
                c.shapeID = new
                c.point = map(o.point)
                // Every local reflection turns a wall at angle a (a direction, 0–180) into one at 180 − a.
                if case let .tBone(a) = o.choice { c.choice = .tBone(wallAngle: a == 0 || a == 180 ? a : 180 - a) }
                return c
            }
            return s
        }
        var op = self
        switch op.kind {
        case var .profile(q):
            q.cornerRelief = corners(q.cornerRelief)
            q.tabs.placed = marks(q.tabs.placed)
            q.startPoints = marks(q.startPoints)
            op.kind = .profile(q)
        case var .pocket(q):
            q.cornerRelief = corners(q.cornerRelief)
            op.kind = .pocket(q)
        default:
            break
        }
        return op
    }
}
