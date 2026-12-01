import Foundation
import Testing
@testable import CAMCore

/// Two-sided jobs (#175) through the board: the per-side simulation (side B starts with side A's through-cuts empty),
/// Both Sides, the cuts that meet through the board (#6; at a through-cut's tabs, an error) and whether side A leaves anything flat to sit on (#12). The
/// saved projects are in `Fixtures/flip` (new files only).
struct FlipSimulationTests {
    typealias C = FlipCatalogTests

    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "F1750004-0000-4000-8000-%012d", n))! }

    static func rect(_ n: Int, _ name: String, w: Double, h: Double, at p: Vec2, side: FlipSide? = nil) -> DesignShape {
        var s = DesignShape(id: id(n), name: name, kind: .rectangle(width: w, height: h, cornerRadius: 0), position: p)
        s.side = side
        return s
    }

    static func circle(_ n: Int, _ name: String, diameter: Double, at p: Vec2, side: FlipSide? = nil) -> DesignShape {
        var s = DesignShape(id: id(n), name: name, kind: .circle(radius: diameter / 2), position: p)
        s.side = side
        return s
    }

    static func op(_ n: Int, _ name: String, _ kind: OperationKind, shapes: [DesignShape], side: FlipSide? = nil) -> CAMOperation {
        var o = CAMOperation(id: id(n), name: name, kind: kind, shapeIDs: shapes.map(\.id), tool: C.quarter)
        o.side = side
        return o
    }

    /// An 18 × 12" board turned over about X, with a 3 × 2" pocket `depthA` deep on side A and one `depthB` deep on side
    /// B lined up under it, in a board `thickness` thick.
    static func meeting(_ name: String, depthA: Double, depthB: Double, thickness: Double = 0.75.inch) -> Project {
        var st = C.stock(18.inch, 12.inch)
        st.thickness = thickness
        let flip = FlipSetup(axis: .aboutX)
        let spot = Vec2(9.inch, 5.inch)
        let a = rect(1, "Front recess", w: 3.inch, h: 2.inch, at: spot)
        let b = rect(2, "Back recess", w: 3.inch, h: 2.inch, at: flip.map(spot, stock: st), side: .b)
        var p = Project(name: name, displayUnits: .inch, stock: st, machine: .avidPRO6060, shapes: [a, b], operations: [
            op(10, "Front pocket", C.pocket(depthA), shapes: [a]),
            op(11, "Back pocket", C.pocket(depthB), shapes: [b], side: .b),
        ])
        p.flip = flip
        return p
    }

    /// A 1" hole pocketed through from both faces, lined up: an intended through-hole.
    static func throughHoles() -> Project {
        let st = C.stock(18.inch, 12.inch)
        let flip = FlipSetup(axis: .aboutX)
        let spot = Vec2(6.inch, 4.inch)
        let a = circle(1, "Hole (front)", diameter: 1.inch, at: spot)
        let b = circle(2, "Hole (back)", diameter: 1.inch, at: flip.map(spot, stock: st), side: .b)
        let recess = rect(3, "Back recess", w: 3.inch, h: 2.inch, at: Vec2(12.inch, 6.inch), side: .b)
        var p = Project(name: "Meet through holes", displayUnits: .inch, stock: st, machine: .avidPRO6060, shapes: [a, b, recess],
                        operations: [
            op(10, "Front hole", C.pocket(0.77.inch), shapes: [a]),
            op(11, "Back hole", C.pocket(0.77.inch), shapes: [b], side: .b),
            op(12, "Back recess", C.pocket(0.25.inch), shapes: [recess], side: .b),
        ])
        p.flip = flip
        return p
    }

    /// Side A roughs a dome with its boundary the whole material; side B pockets a recess.
    static func sideA3DWholeMaterial() -> Project {
        let st = C.stock(10.inch, 8.inch)
        let flip = FlipSetup(axis: .aboutX)
        let dome = DesignShape(id: id(1), name: "Dome", kind: .model(ModelSpec(mesh: hemisphereMesh(radius: 30, rings: 12, segments: 24),
                                                                                depth: 0.375.inch)),
                               position: Vec2(5.inch, 4.inch))
        let recess = rect(2, "Back recess", w: 2.inch, h: 1.inch, at: Vec2(5.inch, 4.inch), side: .b)
        var o = op(10, "Rough dome", .rough3D(Rough3DParams(boundary: .material)), shapes: [dome])
        o.tool = C.quarter
        var p = Project(name: "Side A 3D whole material", displayUnits: .inch, stock: st, machine: .avidPRO6060, shapes: [dome, recess],
                        operations: [o, op(11, "Back pocket", C.pocket(0.25.inch), shapes: [recess], side: .b)])
        p.flip = flip
        return p
    }

    static func issues(_ p: Project) -> [JobIssue] { CAMEngine.generate(p).issues }

    // MARK: Meeting through the board (6)

    @Test func pocketsMeetingThroughTheBoardWarn() throws {
        let p = try C.edgeCase("meet-through") { Self.meeting("Meet through", depthA: 0.4.inch, depthB: 0.4.inch) }
        let found = Self.issues(p).filter { $0.message.contains("meets through the board at") }
        #expect(found.count == 1)
        let w = try #require(found.first)
        #expect(w.severity == .warning)
        #expect(w.operation == "Back pocket")
        #expect(w.message.contains("side A's “Front pocket”"))
    }

    @Test func pocketsWithinTheToleranceWarn() throws {
        // 0.36" + 0.36" in a 0.73" board leaves 0.01", inside the default 0.02" tolerance.
        let p = try C.edgeCase("meet-within-tol") {
            Self.meeting("Meet within tolerance", depthA: 0.36.inch, depthB: 0.36.inch, thickness: 0.73.inch)
        }
        let all = Self.issues(p)
        #expect(!all.contains { $0.message.contains("meets through the board") })
        let w = try #require(all.first { $0.message.contains("comes within") })
        #expect(w.severity == .warning)
        #expect(w.operation == "Back pocket")
        #expect(w.message.contains("comes within 0.0100 in of side A's “Front pocket”"))
        #expect(w.message.contains("the meeting tolerance is 0.0200 in"))
    }

    @Test func theToleranceIsTheSetting() {
        // 0.36" + 0.36" in 0.75" leaves 0.03": clear of the default 0.02", but not of a 0.04" tolerance.
        var p = Self.meeting("Tolerance", depthA: 0.36.inch, depthB: 0.36.inch)
        #expect(!Self.issues(p).contains { $0.message.contains("comes within") || $0.message.contains("meets through") })
        p.flip?.thicknessTolerance = 0.04.inch
        #expect(Self.issues(p).contains { $0.severity == .warning && $0.message.contains("comes within 0.0300 in") })
        #expect(FlipSetup.defaultThicknessTolerance(units: .mm) == 0.5)
        #expect(abs(FlipSetup.defaultThicknessTolerance(units: .inch) - 0.508) < 1e-9)
    }

    @Test func throughCutsOnThroughCutsAreInfo() throws {
        let p = try C.edgeCase("meet-through-holes", make: Self.throughHoles)
        let all = Self.issues(p)
        let i = try #require(all.first { $0.message.contains("cuts through where") })
        #expect(i.severity == .info)
        #expect(i.operation == "Back hole")
        #expect(i.message.contains("side A's “Front hole”"))
        #expect(!all.contains { $0.message.contains("meets through the board") || $0.message.contains("comes within") })
    }

    @Test func pocketsThatDontMeetSayNothing() {
        let p = Self.meeting("Clear", depthA: 0.25.inch, depthB: 0.25.inch)
        let all = Self.issues(p)
        #expect(!all.contains { $0.message.contains("meets through") || $0.message.contains("comes within") || $0.message.contains("cuts through where") })
        #expect(!all.contains { $0.message.contains("nothing flat to sit on") || $0.message.contains("bounded to the whole material") })
    }

    @Test func cuttingThroughTabsIsAnError() throws {
        // The shelf as format 33 first saved it: side A's 0.125" chamfer over side B's tabs, 0.105" of board (#272, #273).
        let old = try GoldenPostTests.savedProject("flip-shelf-v33", make: C.shelf)
        let job = CAMEngine.generate(old)
        let e = try #require(job.issues.first { $0.message.contains("the tabs are cut through and the part comes free") })
        #expect(e.severity == .error)
        #expect(e.operation == "Cut out side")
        #expect(e.message.contains("meets through the board at"))
        // The near miss beside it stays a warning.
        #expect(job.issues.contains { $0.severity == .warning && $0.message.contains("comes within") && $0.operation == "Cut out side" })
        // Thick enough tabs: nothing.
        let fixed = CAMEngine.generate(C.shelf())
        #expect(!fixed.issues.contains { $0.message.contains("meets through the board") || $0.message.contains("comes within") })
    }

    // MARK: Something to sit on (12)

    @Test func sideA3DBoundedToTheWholeMaterialWarns() throws {
        let p = try C.edgeCase("side-a-3d-whole-material", make: Self.sideA3DWholeMaterial)
        let w = try #require(Self.issues(p).first { $0.message.contains("bounded to the whole material") })
        #expect(w.severity == .warning)
        #expect(w.operation == "Rough dome")
        #expect(w.message.hasPrefix("Side A:"))
    }

    @Test func sideALeavingNoFrameWarns() throws {
        // A shallow pocket over all of side A but a 0.05" rim: less than a 0.25" frame.
        var p = Self.meeting("No frame", depthA: 0.1.inch, depthB: 0.1.inch)
        p.shapes[0].kind = .rectangle(width: 17.9.inch, height: 11.9.inch, cornerRadius: 0)
        p.shapes[0].position = Vec2(9.inch, 6.inch)
        p.flip?.dowels.enabled = false
        let w = try #require(Self.issues(p).first { $0.message.contains("nothing flat to sit on") })
        #expect(w.severity == .warning)
        #expect(w.message.contains("less than a frame 0.2500 in wide"))
        // A frame 1" wide all round is enough.
        p.shapes[0].kind = .rectangle(width: 16.inch, height: 10.inch, cornerRadius: 0)
        #expect(!Self.issues(p).contains { $0.message.contains("nothing flat to sit on") })
    }

    @Test func catalogJobsHaveSomethingToSitOn() {
        for p in [C.shelf(), C.signBack()] {
            #expect(!Self.issues(p).contains { $0.message.contains("nothing flat to sit on") || $0.message.contains("bounded to the whole material") },
                    "\(p.name)")
        }
    }

    // MARK: Simulation

    @Test func sideBStartsWithSideAsThroughCuts() throws {
        let p = try C.edgeCase("meet-through-holes", make: Self.throughHoles)
        let flip = try #require(p.flip)
        let job = CAMEngine.generate(p)
        let sides = try #require(job.sides)
        let sim = FlipSimulation(flip: flip, stock: p.stock, toolpathsA: sides[0].job.toolpaths, toolpathsB: [], cellSize: 0.5)
        let hole = Vec2(6.inch, 4.inch)
        let floor = sim.a.floorZ
        // Side A cut the hole through; side B starts with it empty at the mapped place, and whole elsewhere.
        #expect(try #require(sim.a.height(at: hole)) <= floor + 0.01)
        #expect(sim.bStart.height(at: flip.map(hole, stock: p.stock)) == floor)
        #expect(sim.bStart.height(at: hole) == 0)
        #expect(sim.bStart.height(at: Vec2(12.inch, 6.inch)) == 0)
        // So does a simulation session started from it, and resetting returns to it.
        var session = SimulationSession(toolpaths: sides[1].job.toolpaths, stock: p.stock, rapidRate: 5000, start: sim.bStart)
        #expect(session.grid.height(at: flip.map(hole, stock: p.stock)) == floor)
        session.runToEnd()
        #expect(try #require(session.grid.height(at: Vec2(12.inch, 6.inch))) < -6)
        session.seek(to: 0)
        #expect(session.grid.height(at: flip.map(hole, stock: p.stock)) == floor)
        #expect(session.grid.height(at: Vec2(12.inch, 6.inch)) == 0)
    }

    @Test func sideAsPartialCutsAreUnderneathSideB() throws {
        let p = try C.edgeCase("meet-through") { Self.meeting("Meet through", depthA: 0.4.inch, depthB: 0.4.inch) }
        let flip = try #require(p.flip)
        let sides = try #require(CAMEngine.generate(p).sides)
        let sim = FlipSimulation(flip: flip, stock: p.stock, toolpathsA: sides[0].job.toolpaths, toolpathsB: sides[1].job.toolpaths,
                                 cellSize: 0.5)
        let spot = Vec2(9.inch, 5.inch)
        // Side A's 0.4" pocket doesn't show on side B's starting top.
        #expect(abs(Double(try #require(sim.a.height(at: spot))) + 0.4.inch) < 0.01)
        #expect(sim.bStart.height(at: flip.map(spot, stock: p.stock)) == 0)
        // Both Sides: side B's pocket lines up under side A's, and together they leave nothing there.
        let under = sim.underside
        #expect(abs(Double(try #require(under.height(at: spot))) + 0.4.inch) < 0.01)
        let i = FlipSimulation.cell(sim.a, at: spot)
        #expect(sim.remaining[i] == 0)
        #expect(sim.remaining[FlipSimulation.cell(sim.a, at: Vec2(2.inch, 2.inch))] == Float(p.stock.thickness))
        // Built from the two finished grids, it's the same.
        let again = FlipSimulation(flip: flip, stock: p.stock, a: sim.a, b: sim.b)
        #expect(abs(again.removedVolume - sim.removedVolume) < 1e-6)
        #expect(again.bothSidesImageGrid.rows > 2 * sim.a.rows)
    }

    @Test func theMapIsItsOwnInverseOnTheGrid() {
        // Exact when the cells tile the board: 400 × 300 mm in 0.5 mm cells.
        let stock = Stock(width: 400, height: 300, thickness: 18)
        for flip in [FlipSetup(axis: .aboutX), FlipSetup(axis: .aboutY)] {
            var g = HeightGrid(stock: stock, cellSize: 0.5)
            for i in g.heights.indices { g.heights[i] = -Float(i % 97) / 10 }
            let once = FlipSimulation.mapped(g, flip: flip, stock: stock)
            #expect(once.heights != g.heights)
            #expect(FlipSimulation.mapped(once, flip: flip, stock: stock).heights == g.heights)
        }
    }

    // MARK: CLI

    @Test func simTakesASide() throws {
        let dir = try CommandLineTests.folder()
        let job = C.folder.appendingPathComponent("meet-through.nativecam").path
        _ = try C.edgeCase("meet-through") { Self.meeting("Meet through", depthA: 0.4.inch, depthB: 0.4.inch) }
        let png = dir.appendingPathComponent("sim.png").path
        let both = try CommandLineTests.run(["sim", job, "--png", png])
        #expect(both.status == 0, "\(both.output)")
        #expect(both.output.contains("Side A: simulated") && both.output.contains("Side B: simulated"))
        #expect(both.output.contains("Both sides: removed"))
        #expect(!both.output.contains("side A only"))
        for name in ["sim.png", "sim - side A of 2.png", "sim - side B of 2.png"] {
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path), "\(name)")
        }
        let b = try CommandLineTests.run(["sim", job, "--side", "B", "--png", dir.appendingPathComponent("b.png").path])
        #expect(b.status == 0, "\(b.output)")
        #expect(b.output.contains("Side B: simulated") && !b.output.contains("Both sides"))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("b.png").path))
        let a = try CommandLineTests.run(["sim", job, "--side", "a"])
        #expect(a.status == 0 && a.output.contains("Side A: simulated") && !a.output.contains("Side B: simulated"), "\(a.output)")
        let bad = try CommandLineTests.run(["sim", job, "--side", "C"])
        #expect(bad.status == 1 && bad.output.contains("--side takes A, B or both"))
        let oneSided = try CommandLineTests.run(["sim", GoldenPostTests.fixtures.appendingPathComponent("projects/chamfer-v19.nativecam").path,
                                                 "--side", "B"])
        #expect(oneSided.status == 1 && oneSided.output.contains("--side is for a two-sided job"), "\(oneSided.output)")
        let deviation = try CommandLineTests.run(["sim", job, "--deviation"])
        #expect(deviation.status == 1 && deviation.output.contains("pass --side A or --side B"))
    }
}
