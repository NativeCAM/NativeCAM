import Foundation
import Testing
@testable import CAMCore

/// The app's edits to a two-sided job (#175 PR 5): turning two sides off with side B moved to side A or deleted, new
/// toolpaths on the side shown, and the registration holes moved by hand. Saved projects in `Fixtures/flip-app`.
struct FlipSideEditingTests {
    static let folder = GoldenPostTests.fixtures.appendingPathComponent("flip-app")
    static func id(_ n: Int) -> UUID { FlipCatalogTests.id(500 + n) }

    /// Loads a saved project. Update mode writes a missing one from `make`, but never replaces one.
    static func saved(_ name: String, make: () -> Project) throws -> Project {
        let url = folder.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    /// A 24 × 12" panel with a clamp, two sides on (so side B has a copy of the clamp), then a clamp moved on side B,
    /// side B's own pocket and cut-out in a group with a side A toolpath (split by the groups), and a side A drilling.
    static func panel() -> Project {
        let st = FlipCatalogTests.stock(24.inch, 12.inch)
        var clamp = DesignShape(id: id(1), name: "Clamp", kind: .rectangle(width: 2.inch, height: 1.inch, cornerRadius: 0),
                                position: Vec2(12.inch, 0.75.inch))
        clamp.keepOutHeight = 1.inch
        let holes = FlipCatalogTests.circle(502, "Holes", diameter: 0.25.inch, at: Vec2(6.inch, 6.inch))
        let outline = FlipCatalogTests.rect(503, "Outline", w: 18.inch, h: 8.inch, at: Vec2(12.inch, 6.inch), side: .b)
        let recess = FlipCatalogTests.rect(504, "Recess", w: 4.inch, h: 2.inch, at: Vec2(12.inch, 6.inch), side: .b)
        var p = Project(name: "Flip panel", displayUnits: .inch, stock: st, machine: .avidPRO6060, shapes: [clamp, holes])
        p.enableTwoSides(axis: .aboutX)
        // The copy two sides made gets a fixed ID, so the saved project doesn't change each time it's made.
        if let k = p.shapes.firstIndex(where: { $0.side == .b }) { p.shapes[k].id = id(5) }
        var moved = clamp
        moved.id = id(6)
        moved.name = "Clamp (side B)"
        moved.position = Vec2(4.inch, 11.25.inch)
        moved.side = .b
        p.shapes += [outline, recess, moved]
        p.operations = [
            FlipCatalogTests.op(510, "Holes", .drill(DrillParams(depth: 0.375.inch, peckDepth: 0.125.inch)), shapes: [holes]),
            FlipCatalogTests.op(511, "Recess", FlipCatalogTests.pocket(0.25.inch), shapes: [recess], side: .b),
            FlipCatalogTests.op(512, "Cut out", FlipCatalogTests.through(tabs: true), shapes: [outline], side: .b),
        ]
        let g = ToolpathGroup(id: id(20), name: "Panel")
        p.toolpathGroups = [g]
        for i in p.operations.indices { p.operations[i].groupID = g.id }
        p.normalizeGroups()
        return p
    }

    @Test func savedPanelHasSideBContent() throws {
        let p = try Self.saved("panel-side-b", make: Self.panel)
        #expect(p.formatVersion == FlipSetup.formatVersion)
        #expect(p.usesSideB)
        #expect(p.shapes.filter { $0.side == .b }.count == 4)
        // The group was split: side B's toolpaths are in a group of their own, after side A's.
        let groups = Set(p.operations.compactMap(\.groupID))
        #expect(groups.count == 2)
        #expect(p.operations.map(\.flipSide) == [.a, .b, .b])
    }

    @Test func turnedOffMovesSideBToSideAUnmirrored() throws {
        let p = try Self.saved("panel-side-b", make: Self.panel)
        var q = p
        q.disableTwoSides(.moveToSideA)
        #expect(q.flip == nil && !q.usesSideB)
        // Side B's copy of the clamp went: side A has the clamp already. The clamp moved on side B stays, as a keep-out.
        #expect(q.shape(id: Self.id(5)) == nil)
        #expect(q.shape(id: Self.id(6))?.isKeepOut == true)
        #expect(q.shapes.filter(\.isKeepOut).count == 2)
        // Not mirrored: every shape where it was.
        for s in q.shapes { #expect(s.position == p.shape(id: s.id)?.position) }
        #expect(q.operations.map(\.id) == p.operations.map(\.id))
        #expect(q.operations.allSatisfy { $0.side == nil })
        // No check refuses side B's content any more, and the job generates as a job of one side.
        let job = CAMEngine.generate(q)
        #expect(job.sides == nil)
        #expect(!job.issues.contains { $0.message.localizedCaseInsensitiveContains("side B") })
        let expected = try Self.saved("panel-moved-to-side-a") { q }
        #expect(q == expected)
    }

    @Test func turnedOffDeletesSideB() throws {
        let p = try Self.saved("panel-side-b", make: Self.panel)
        var q = p
        q.disableTwoSides(.delete)
        #expect(q.flip == nil && !q.usesSideB)
        #expect(q.shapes.map(\.id) == [Self.id(1), Self.id(2)])
        #expect(q.operations.map(\.id) == [Self.id(10)])
        // Side B's group went with its toolpaths.
        #expect(q.toolpathGroups.count == 1)
        let expected = try Self.saved("panel-deleted-side-b") { q }
        #expect(q == expected)
    }

    @Test func newToolpathsGoToTheSideShown() throws {
        var p = try Self.saved("panel-side-b", make: Self.panel)
        let added = FlipCatalogTests.op(513, "Chamfer", .chamfer(ChamferParams(side: .outside, edge: .top, width: 0.1.inch)),
                                        shapes: [p.shape(id: Self.id(2))!], tool: FlipCatalogTests.vBit)
        p.addOperation(added)
        p.putOperations([added.id], on: .b)
        #expect(p.operations.first { $0.id == added.id }?.side == .b)
        // Side A's toolpaths still run first.
        let sides = p.operations.map(\.flipSide)
        #expect(sides == sides.sorted { $0 == .a && $1 == .b })
        p.putOperations([added.id], on: .a)
        #expect(p.operations.first { $0.id == added.id }?.side == nil)
        #expect(p.operations.first { $0.id == added.id } != nil)
        // On a job of one side nothing changes.
        var one = p
        one.disableTwoSides(.moveToSideA)
        let before = one
        one.putOperations(one.operations.map(\.id), on: .b)
        #expect(one == before)
        let shape = DesignShape(kind: .circle(radius: 5), position: Vec2(10, 10))
        #expect(one.placedOnSide(shape, .b).side == nil)
        #expect(p.placedOnSide(shape, .b).side == .b)
        #expect(p.placedOnSide(shape, .a).side == nil)
    }

    @Test func draggedHoleMovesItsPairOnly() throws {
        let p = try Self.saved("panel-side-b", make: Self.panel)
        let job = CAMEngine.generate(p)
        let holes = job.registrationHoles
        try #require(holes.count == 4)
        // The holes reported are the ones bored: side A's first toolpath starts over the first.
        #expect(job.sides?.first?.job.toolpaths.first?.sourceOperationID == FlipRegistration.operation)
        let flip = try #require(p.flip)
        #expect(flip.map(holes[0], stock: p.stock).distance(to: holes[1]) < 1e-9)
        #expect(flip.map(holes[2], stock: p.stock).distance(to: holes[3]) < 1e-9)
        var q = p
        let target = holes[3] + Vec2(-1.inch, 0)
        q.moveRegistrationHole(3, to: target, holes: holes)
        #expect(q.flip?.holes?.count == 2)
        let moved = CAMEngine.generate(q).registrationHoles
        try #require(moved.count == 4)
        #expect(moved[0].distance(to: holes[0]) < 1e-9 && moved[1].distance(to: holes[1]) < 1e-9)
        #expect(Set([moved[2], moved[3]].map { [$0.x, $0.y] }) == Set([target, flip.map(target, stock: p.stock)].map { [$0.x, $0.y] }))
        q.placeRegistrationHolesAutomatically()
        #expect(q.flip?.holes == nil)
        #expect(CAMEngine.generate(q).registrationHoles == holes)
        // Not four holes: nothing moves.
        var r = p
        r.moveRegistrationHole(0, to: .zero, holes: Array(holes.prefix(2)))
        #expect(r == p)
    }
}
