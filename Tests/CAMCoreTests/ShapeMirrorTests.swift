import Foundation
import Testing
@testable import CAMCore

/// The mirrored-shape helper (`DesignShape.mirrored(across:text:)`), shared by two-sided jobs (#175) and mirrored copies
/// (#178). Every kind of shape that can be mirrored is in `Fixtures/shape-mirror/mirror-shapes.nativecam` (see its
/// README), placed at several rotations, with a profile holding tabs placed by hand, chosen starts and corner choices.
struct ShapeMirrorTests {
    static let folder = GoldenPostTests.fixtures.appendingPathComponent("shape-mirror")

    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "175A0000-0000-4000-8000-%012d", n))! }

    /// Loads the fixture. Update mode writes it when it's missing, but never replaces it.
    static func fixture() throws -> Project {
        let url = folder.appendingPathComponent("mirror-shapes.nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try make().encoded().write(to: url, options: .atomic)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    static let lShape = Polyline([Vec2(-20, -15), Vec2(20, -15), Vec2(20, -5), Vec2(-10, -5), Vec2(-10, 15), Vec2(-20, 15)], closed: true)
    static let hook = Polyline([Vec2(-15, 0), Vec2(0, 10), Vec2(15, 4)], closed: false)

    static func make() -> Project {
        let kinds: [(String, ShapeKind)] = [
            ("Rounded rectangle", .rectangle(width: 60, height: 30, cornerRadius: 5)),
            ("Circle", .circle(radius: 12)),
            ("Ellipse", .ellipse(radiusX: 25, radiusY: 10)),
            ("Pentagon", .polygon(sides: 5, radius: 15)),
            ("Star", .star(points: 5, outerRadius: 18, innerRadius: 8)),
            ("L-shaped vectors", .paths([lShape, hook])),
            ("Text", .text(TextSpec(string: "FR", capHeight: 20))),
        ]
        let rotations: [Double] = [0, 30, -75, 140]
        var shapes: [DesignShape] = []
        for (k, (name, kind)) in kinds.enumerated() {
            for (r, rotation) in rotations.enumerated() {
                shapes.append(DesignShape(id: id(100 * (k + 1) + r), name: "\(name) \(Int(rotation))°", kind: kind,
                                          position: Vec2(60 + 90 * Double(r), 40 + 55 * Double(k)), rotation: rotation,
                                          scale: k == 0 ? 1.5 : 1))
            }
        }
        let part = shapes[1]   // the rounded rectangle at 30°, scaled 1.5
        let tabs = TabSettings(enabled: true, placed: [ContourMark(shapeID: part.id, point: Vec2(-30, 0)),
                                                       ContourMark(shapeID: part.id, point: Vec2(10, 15))])
        let corners = CornerReliefSettings(overrides: [
            CornerOverride(shapeID: part.id, point: Vec2(30, 15), choice: .tBone(wallAngle: 30)),
            CornerOverride(shapeID: part.id, point: Vec2(-30, -15), choice: .asCut),
        ])
        let op = CAMOperation(id: id(1), name: "Cut out",
                              kind: .profile(ProfileParams(depth: DepthSettings(cutDepth: 5), tabs: tabs, cornerRelief: corners,
                                                           startPoints: [ContourMark(shapeID: part.id, point: Vec2(0, -15))])),
                              shapeIDs: [part.id], tool: ToolLibrary.starter.tool(number: 1)!)
        let stock = Stock(width: 400, height: 420, thickness: 0.75.inch, materialName: "Plywood", clearanceHeight: 10, plungeHeight: 2,
                          materialKind: .plywood)
        return Project(name: "Mirror shapes", displayUnits: .inch, stock: stock, machine: .avidPRO6060, shapes: shapes, operations: [op])
    }

    static let lines = [MirrorLine(.horizontal, at: 210), MirrorLine(.vertical, at: 200), MirrorLine(.horizontal, at: -33.3)]

    /// The furthest any point of `a` is from `b`'s outlines, both ways round.
    static func distance(_ a: [Polyline], _ b: [Polyline]) -> Double {
        func oneWay(_ a: [Polyline], _ b: [Polyline]) -> Double {
            var worst = 0.0
            for p in a { for v in p.points {
                worst = max(worst, b.map { $0.closestPoint(to: v).distance }.min() ?? .infinity)
            } }
            return worst
        }
        return max(oneWay(a, b), oneWay(b, a))
    }

    static func isText(_ s: DesignShape) -> Bool { if case .text = s.kind { true } else { false } }

    @Test func outlinesAreTheReflectedOutlines() throws {
        let p = try Self.fixture()
        for line in Self.lines {
            for shape in p.shapes {
                let text: DesignShape.MirroredText = Self.isText(shape) ? .mirrorImage : .readable
                let m = try #require(shape.mirrored(across: line, text: text), "\(shape.name)")
                let expected = shape.polylines().map(line.reflect)
                let got = m.shape.polylines()
                #expect(Self.distance(got, expected) < 0.02, "\(shape.name) across \(line)")
                #expect(m.shape.id != shape.id)
                #expect(m.shape.scale == shape.scale)
            }
        }
    }

    @Test func loopsKeepTheirWinding() throws {
        let p = try Self.fixture()
        for line in Self.lines {
            for shape in p.shapes where !Self.isText(shape) {
                let m = try #require(shape.mirrored(across: line))
                let before = shape.polylines().filter(\.isClosed).map(\.isCounterClockwise)
                let after = m.shape.polylines().filter(\.isClosed).map(\.isCounterClockwise)
                #expect(before == after, "\(shape.name) across \(line)")
            }
        }
    }

    @Test func mirroringTwiceGivesTheShapeBack() throws {
        let p = try Self.fixture()
        for line in Self.lines {
            for shape in p.shapes {
                let twice = try #require(shape.mirrored(across: line)?.shape.mirrored(across: line, id: shape.id)?.shape)
                #expect(twice.position.distance(to: shape.position) < 1e-9)
                #expect(Self.distance(twice.polylines(), shape.polylines()) < 1e-6, "\(shape.name)")
                #expect(twice.kind == shape.kind, "\(shape.name)")
            }
        }
    }

    @Test func readableTextMovesButIsNotReflected() throws {
        let p = try Self.fixture()
        let line = MirrorLine(.vertical, at: 200)
        for shape in p.shapes where Self.isText(shape) {
            let m = try #require(shape.mirrored(across: line, text: .readable))
            #expect(m.shape.kind == shape.kind)
            #expect(m.shape.position == line.reflect(shape.position))
            #expect(abs(m.shape.rotation + shape.rotation) < 1e-9 || abs(abs(m.shape.rotation) - 180) < 1e-9)
            #expect(m.localMap == nil)
        }
    }

    @Test func modelsAndSpiralsAreRefused() {
        let spiral = DesignShape(kind: .spiral(SpiralSpec(pitch: 50, length: 200, around: 150)), position: Vec2(100, 75))
        #expect(spiral.mirrored(across: MirrorLine(.horizontal, at: 0)) == nil)
        let mesh = MeshModel(name: "Wedge", positions: [0, 0, 0, 10, 0, 0, 0, 10, 5], indices: [0, 1, 2])
        let model = DesignShape(kind: .model(ModelSpec(mesh: mesh, depth: 5)), position: Vec2(50, 50))
        #expect(model.mirrored(across: MirrorLine(.vertical, at: 0)) == nil)
    }

    /// Tabs, starts and corner choices land on the copy at the mirror image of where they are on the original.
    @Test func marksFollowTheMirror() throws {
        let p = try Self.fixture()
        let op = try #require(p.operations.first)
        let part = try #require(p.shapes.first { $0.id == op.shapeIDs.first })
        for line in Self.lines {
            let m = try #require(part.mirrored(across: line))
            let moved = op.addingMirroredMarks(from: part.id, to: m.shape.id, map: m.localMap)
            guard case let .profile(before) = op.kind, case let .profile(after) = moved.kind else { Issue.record("not a profile"); return }
            func check(_ old: [Vec2], _ new: [Vec2]) {
                #expect(old.count == new.count && !old.isEmpty)
                for (o, n) in zip(old, new) {
                    let want = line.reflect(part.transform.apply(o)), got = m.shape.transform.apply(n)
                    #expect(got.distance(to: want) < 1e-9, "\(o) across \(line)")
                }
            }
            func on(_ marks: [ContourMark]?, _ id: UUID) -> [Vec2] { (marks ?? []).filter { $0.shapeID == id }.map(\.point) }
            check(on(before.tabs.placed, part.id), on(after.tabs.placed, m.shape.id))
            check(on(before.startPoints, part.id), on(after.startPoints, m.shape.id))
            let oldCorners = before.cornerRelief?.overrides ?? [], newCorners = (after.cornerRelief?.overrides ?? []).filter { $0.shapeID == m.shape.id }
            check(oldCorners.map(\.point), newCorners.map(\.point))
            // The original's marks are kept.
            #expect(on(after.tabs.placed, part.id) == on(before.tabs.placed, part.id))
            // A T-bone's wall direction is mirrored too: the mirrored wall direction, in design coordinates.
            if case let .tBone(a) = oldCorners[0].choice, case let .tBone(b) = newCorners[0].choice {
                let wall = part.transform.applyLinear(Vec2.fromAngle(a * .pi / 180, length: 1))
                let mirroredWall = line.reflect(wall) - line.reflect(.zero)
                let got = m.shape.transform.applyLinear(Vec2.fromAngle(b * .pi / 180, length: 1))
                #expect(abs(abs(got.normalized.dot(mirroredWall.normalized)) - 1) < 1e-9)
            } else {
                Issue.record("lost the T-bone")
            }
        }
    }

    @Test func noMapMeansNoMarksOnTheCopy() throws {
        let p = try Self.fixture()
        let op = try #require(p.operations.first)
        let moved = op.addingMirroredMarks(from: op.shapeIDs[0], to: Self.id(999), map: nil)
        #expect(moved == op)
    }

    @Test func angleNormalisation() {
        #expect(DesignShape.normalized(-0.0) == 0)
        #expect(DesignShape.normalized(180) == 180)
        #expect(DesignShape.normalized(-180) == 180)
        #expect(DesignShape.normalized(270) == -90)
        #expect(DesignShape.normalized(-400) == -40)
    }
}
