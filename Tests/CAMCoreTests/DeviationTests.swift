import Foundation
import Testing
@testable import CAMCore

/// #172: the deviation map, the simulated stock against the model (`DeviationTarget`, `DeviationMap`, `CutAttribution`,
/// `DeviationReport`) and `nativecam-cli sim --deviation`. Fixtures in `Fixtures/deviation` (listed in its README); the
/// command line's summary and JSON report are compared with `Fixtures/golden/deviation-*`.
struct DeviationTests {
    static let dir = GoldenPostTests.fixtures.appendingPathComponent("deviation")

    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "172D0000-0000-4000-8000-%012d", n))! }

    struct Compared {
        var grid: HeightGrid
        var target: DeviationTarget
        var map: DeviationMap
        var summary: DeviationMap.Summary
        var report: DeviationReport
        var toolpaths: [Toolpath]
    }

    /// Simulates `toolpaths` (the job's by default) and compares the stock with `p`'s model.
    static func compare(_ p: Project, toolpaths given: [Toolpath]? = nil, cell: Double? = nil,
                        against: DeviationTarget.Against = .model, tolerance: Double? = nil) throws -> Compared {
        let job = CAMEngine.generate(p)
        let toolpaths = given ?? job.toolpaths
        var session = SimulationSession(toolpaths: toolpaths, stock: p.stock, rapidRate: p.machine.rapidRateForEstimates, cellSize: cell)
        session.runToEnd()
        let grid = session.grid
        let target = try DeviationTarget.build(project: p, job: job, grid: grid, against: against)
        let floor = DeviationMap.toleranceFloor(target: target, toolpaths: toolpaths, cellSize: grid.cellSize)
        let map = DeviationMap(grid: grid, target: target, tolerance: tolerance ?? max(DeviationMap.defaultTolerance(p.displayUnits), floor))
        let report = DeviationReport(map: map, target: target, toleranceFloor: floor, toolpaths: toolpaths)
        return Compared(grid: grid, target: target, map: map, summary: map.summary(), report: report, toolpaths: toolpaths)
    }

    /// The catalog's shaped project with only its flutes on, cut with a flat end mill: square-bottomed flutes, a bit
    /// fluting isn't meant for, so the map has no target for them.
    static func nothingToJudge() throws -> Project {
        var p = try Project.decode(Data(contentsOf: GoldenPostTests.fixtures.appendingPathComponent("projects/shaped-v8.nativecam")))
        for i in p.operations.indices {
            if case .fluting = p.operations[i].kind { p.operations[i].tool.shape = .flatEndMill } else { p.operations[i].enabled = false }
        }
        return p
    }

    static func relief() throws -> Project {
        try Project.decode(Data(contentsOf: dir.appendingPathComponent("relief.nativecam")))
    }

    /// `toolpaths` with a plunge added to the end of the one at `index`: up to clearance, over to `p`, straight down to
    /// `z`, and back up. Returns them and the plunge's move number in that toolpath.
    static func planted(_ toolpaths: [Toolpath], index: Int, at p: Vec2, z: Double) -> ([Toolpath], move: Int) {
        var out = toolpaths
        var tp = out[index]
        let last = tp.motions.last?.end ?? tp.start
        tp.motions += [.rapid(Vec3(last.xy, 10)), .rapid(Vec3(p, 2)), .feed(Vec3(p, z), 300), .feed(Vec3(p, 2), 300)]
        out[index] = tp
        return (out, tp.motions.count - 1)
    }

    // MARK: The target

    @Test func theTargetIsOnTheSimulationsOwnCells() throws {
        let p = try Self.relief()
        let c = try Self.compare(p)
        #expect(c.target.columns == c.grid.columns && c.target.rows == c.grid.rows)
        #expect(c.target.cellSize == c.grid.cellSize)
        for (col, row) in [(0, 0), (c.grid.columns - 1, c.grid.rows - 1), (c.grid.columns / 2, c.grid.rows / 3)] {
            let a = c.target.center(col, row)
            let b = Vec2(c.grid.origin.x + Double(col) * c.grid.cellSize, c.grid.origin.y + Double(row) * c.grid.cellSize)
            #expect(a.distance(to: b) < 1e-9)
        }
        // A covered cell's target is the model's top there, as the generators' own raster sees it.
        let models = p.shapes.filter { $0.modelSpec != nil }
        let mid = (c.grid.columns / 2, c.grid.rows / 2)
        let i = c.target.index(mid.0, mid.1)
        #expect(c.target.kind[i] == .model)
        let pt = c.target.center(mid.0, mid.1)
        let raster = ModelRaster.surface(of: models, over: Rect2(min: pt, max: pt), cellSize: c.grid.cellSize)
        #expect(abs(Double(raster.heights[0]) - Double(c.target.z[i])) < 1e-4)
    }

    @Test func aJobWithNothingToCompareIsRefused() throws {
        // Only fluted with a flat end mill: no model and no 2.5D design to judge (`DeviationDesignTests` and
        // `DeviationSlopeTests` have the rest).
        let fluted = try Self.nothingToJudge()
        let job = CAMEngine.generate(fluted)
        let grid = HeightGrid(stock: fluted.stock)
        #expect(throws: DeviationTarget.Refusal.nothing) { try DeviationTarget.build(project: fluted, job: job, grid: grid) }
        var rotary = try Self.relief()
        rotary.stock.rotary = RotaryStock(chuckGrip: 0)
        #expect(throws: DeviationTarget.Refusal.rotary) {
            try DeviationTarget.build(project: rotary, job: JobResult(toolpaths: [], issues: []), grid: grid)
        }
    }

    // MARK: Bands and the tolerance floor

    @Test func bandsAreSymmetricWithTheToleranceInTheMiddle() {
        let t = 0.1
        #expect(DeviationMap.band(0.05, tolerance: t) == 0)
        #expect(DeviationMap.band(-0.1, tolerance: t) == 0)
        #expect(DeviationMap.band(-0.15, tolerance: t) == -1)
        #expect(DeviationMap.band(-0.3, tolerance: t) == -2)
        #expect(DeviationMap.band(-0.5, tolerance: t) == -3)
        #expect(DeviationMap.band(0.15, tolerance: t) == 1)
        #expect(DeviationMap.band(0.5, tolerance: t) == 3)
        #expect(DeviationMap.band(.nan, tolerance: t) == nil)
    }

    @Test func theToleranceFloorIsTheGridsOwnSamplingError() {
        let flat = ToolLibrary.starter.tool(number: 1)!
        let ball = ToolLibrary.starter.tool(number: 7)!
        let vee = Tool(number: 9, name: "60° V-bit", shape: .vBit, diameter: 0.5.inch, fluteLength: 0.5.inch, includedAngle: 60,
                       cutting: flat.cutting)
        #expect(DeviationMap.toleranceFloor(tools: [flat], toolpaths: [], cellSize: 1) == 0)
        // A 1/4" ball 0.75 of a 0.2 mm cell off its tip: a few microns.
        let b = DeviationMap.toleranceFloor(tools: [ball], toolpaths: [], cellSize: 0.2)
        #expect(b > 0 && b < 0.01)
        // A 60° V-bit 0.75 mm off its tip stands 1.3 mm high: a 1 mm grid can't judge a V-carve to 0.1 mm.
        let v = DeviationMap.toleranceFloor(tools: [vee], toolpaths: [], cellSize: 1)
        #expect(abs(v - 0.75 / tan(30 * Double.pi / 180)) < 0.01)
    }

    // MARK: The catalog

    /// The demo relief, finished: no gouge, and the material left is where a 1/4" ball can't reach (the relief's foot).
    @Test func theFinishedReliefHasNoGouge() throws {
        let c = try Self.compare(try Self.relief())
        #expect(c.summary.gouges.isEmpty, "\(c.summary.gouges.first.map { "\($0.value) at \($0.point)" } ?? "")")
        #expect(Double(c.summary.within) / Double(c.summary.compared) > 0.9)
        #expect(c.target.excludedCut > 0) // the cut-out's kerf round the medallion, cut by design
    }

    /// Roughing only: against the model and its allowance there's no gouge, and against the model itself the relief is
    /// left at least the allowance thick (less the tolerance) wherever the roughing reached.
    @Test func theRoughedReliefLeavesItsAllowance() throws {
        var p = try Self.relief()
        for i in p.operations.indices { if case .finish3D = p.operations[i].kind { p.operations[i].enabled = false } }
        let allowance = try #require(DeviationTarget.roughingAllowance(p))
        let a = try Self.compare(p, against: .allowance(allowance))
        #expect(a.summary.gouges.isEmpty)
        let m = try Self.compare(p)
        #expect(m.summary.gouges.isEmpty)
        var onModel: [Float] = []
        for i in m.map.values.indices where m.target.kind[i] == .model && !m.map.values[i].isNaN { onModel.append(m.map.values[i]) }
        onModel.sort()
        let tenth = Double(onModel[onModel.count / 10])
        #expect(tenth > allowance * 0.5, "the thinnest tenth of the relief is left \(tenth) mm, allowance \(allowance) mm")
    }

    /// A 0.5 mm plunge into the finished relief: one gouge, the worst, at the plunge, at least 0.4 mm deep, naming the move.
    @Test func aPlantedGougeIsFoundFirstWhereItIsAndNamed() throws {
        let p = try Self.relief()
        let base = try Self.compare(p)
        let finish = try #require(base.toolpaths.firstIndex { $0.name == "Finish relief" })
        // A point on the relief, inside the medallion near its middle.
        let col = base.grid.columns / 2 + 37, row = base.grid.rows / 2 - 21
        let at = base.target.center(col, row)
        let top = Double(base.target.z[base.target.index(col, row)])
        let (toolpaths, move) = Self.planted(base.toolpaths, index: finish, at: at, z: top - 0.5)
        let c = try Self.compare(p, toolpaths: toolpaths)
        let worst = try #require(c.summary.gouges.first)
        #expect(c.summary.gouges.count == 1)
        // On a slope a ball's worst penetration lies a little downhill of its tip, within a fraction of its radius.
        #expect(worst.point.distance(to: at) <= 1, "\(worst.point) vs \(at)")
        #expect(worst.value < -0.4 && worst.value > -0.55, "\(worst.value)")
        let hit = try #require(c.report.gouges.first)
        #expect(hit.toolpath == "Finish relief")
        #expect(hit.move == move)
        #expect(c.report.hasGouge)
    }

    /// Model outline round a sunk cross (#214): finished, the panel round it is untouched; a 0.5 mm nick into a convex
    /// corner of the panel shows as a gouge in the surround, named.
    @Test func theMaterialRoundAModelOutlineModelIsWatchedForGouges() throws {
        let p = MaterialCornerTests.sunkCross(MaterialCornerTests.ball)
        let clean = try Self.compare(p)
        #expect(clean.target.kind.contains(.surround))
        #expect(clean.summary.gouges.isEmpty, "\(clean.summary.gouges.first.map { "\($0.value) at \($0.point)" } ?? "")")
        let at = Vec2(96, 96) // the panel's corner between two arms is at (95, 95)
        let (toolpaths, move) = Self.planted(clean.toolpaths, index: 0, at: at, z: -0.5)
        let c = try Self.compare(p, toolpaths: toolpaths)
        let worst = try #require(c.summary.gouges.first)
        let k = c.target.index(worst.cell.0, worst.cell.1)
        #expect(c.target.kind[k] == .surround)
        #expect(worst.point.distance(to: at) < MaterialCornerTests.ball.radius + c.grid.cellSize)
        #expect(worst.value < -0.4)
        #expect(c.report.gouges.first?.move == move)
    }

    /// A boss with 85° sides: the walls are compared across their slope, flagged as steep, and a finish leaves no false
    /// gouge on them however far apart its passes land vertically.
    @Test func steepWallsAreComparedAcrossTheirSlopeWithoutFalseGouges() throws {
        let p = Self.boss()
        let c = try Self.compare(p, cell: 0.2)
        #expect(c.summary.steep > 0)
        #expect(c.summary.gouges.isEmpty, "\(c.summary.gouges.first.map { "\($0.value) at \($0.point), steep \($0.steep)" } ?? "")")
        // The steep cells really are on the walls: their uncorrected values would be far larger.
        let steepCells = c.map.steep.indices.filter { c.map.steep[$0] }
        #expect(steepCells.allSatisfy { c.target.cosine[$0] < Float(cos(80 * Double.pi / 180)) })
    }

    /// A V-groove narrower than a tapered ball's tip: material left along the groove's floor, and no gouge.
    @Test func aGrooveTheBitCantReachIsLeftoverNotAGouge() throws {
        let p = Self.groove()
        let c = try Self.compare(p, cell: 0.1)
        #expect(c.summary.gouges.isEmpty, "\(c.summary.gouges.first.map { "\($0.value) at \($0.point)" } ?? "")")
        let left = try #require(c.summary.leftovers.first)
        // Along the groove's floor (the groove runs along X through the plate's middle).
        #expect(abs(left.point.y - 20) < 1)
        #expect(left.value > 0.1)
    }

    // MARK: The command line

    static let cliBuilt = CLIImportTests.cliBuilt

    static func scrubbed(_ text: String) -> String {
        text.replacingOccurrences(of: #" in [0-9]+\.[0-9]+s"#, with: " in <time>", options: .regularExpression)
    }

    @Test(.enabled(if: cliBuilt)) func theSummaryAndReportOfTheFinishedRelief() throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("deviation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let t = try CLIImportTests.run(["sim", "deviation/relief.nativecam", "--deviation", "--fail-on-gouge",
                                        "--deviation-report", "<out>/relief.json", "--deviation-png", "<out>/relief.png"], out: out)
        #expect(t.status == 0)
        try CLIImportTests.checkText(Self.scrubbed(t.text), golden: "deviation-relief-cli.txt")
        try CLIImportTests.checkText(String(decoding: Data(contentsOf: out.appendingPathComponent("relief.json")), as: UTF8.self),
                                     golden: "deviation-relief.json")
        #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("relief.png").path))
        // Without the deviation flags `sim` prints what it always has.
        let plain = try CLIImportTests.run(["sim", "deviation/relief.nativecam"], out: out)
        #expect(!plain.text.contains("Deviation"))
    }

    /// The posted file against the project: clean as posted; with a 0.5 mm plunge written into it, --fail-on-gouge exits
    /// 1 and the gouge names the plunge's line.
    @Test(.enabled(if: cliBuilt)) func thePostedFileIsComparedWithTheProject() throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("deviation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let clean = try CLIImportTests.run(["sim", "golden/relief-inch.tap", "--project", "deviation/relief.nativecam", "--fail-on-gouge"], out: out)
        #expect(clean.status == 0, "\(clean.text)")
        #expect(clean.text.contains("Gouge: none beyond tolerance"))

        // Plant a plunge after the 3000th finishing move: down 0.02" (0.51 mm) from where it is, and back.
        var lines = try String(contentsOf: GoldenPostTests.goldens.appendingPathComponent("relief-inch.tap"), encoding: .utf8)
            .components(separatedBy: "\n")
        let start = try #require(lines.firstIndex { $0.hasPrefix("(Toolpath: Finish relief") })
        let k = try #require(lines.indices.first { $0 > start + 3000 && $0 < lines.count && lines[$0].hasPrefix("G01 X") && lines[$0].contains(" Z") })
        let z = try #require(Double(lines[k].components(separatedBy: " Z").last!.trimmingCharacters(in: .whitespacesAndNewlines)))
        lines.insert(contentsOf: [String(format: "G01 Z%.4f", z - 0.02), String(format: "G01 Z%.4f", z)], at: k + 1)
        try lines.joined(separator: "\n").write(to: out.appendingPathComponent("planted.tap"), atomically: true, encoding: .utf8)
        let t = try CLIImportTests.run(["sim", "<out>/planted.tap", "--project", "deviation/relief.nativecam", "--fail-on-gouge"], out: out)
        #expect(t.status == 1)
        #expect(t.text.contains("(line \(k + 2))"), "\(t.text)") // the plunge, 1-based
        #expect(t.text.contains("[error] 1 gouge(s) beyond the tolerance"))
    }

    @Test(.enabled(if: cliBuilt)) func theCommandLineRefusesWhatItCantCompare() throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("deviation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        // A job that's only fluted with a flat end mill has nothing to judge.
        try Self.nothingToJudge().encoded().write(to: out.appendingPathComponent("fluted.nativecam"))
        let flat = try CLIImportTests.run(["sim", "<out>/fluted.nativecam", "--fail-on-gouge"], out: out)
        #expect(flat.status == 1 && flat.text.contains("nothing to compare"), "\(flat.text)")
        // Indexed faces alone aren't compared yet (#250 compares 3D rotary, Turned Profile and Rounding so far).
        let rotary = try CLIImportTests.run(["sim", "projects/rotary-by-hand-v4.nativecam", "--deviation"], out: out)
        #expect(rotary.status == 1 && rotary.text.contains("rotary"), "\(rotary.text)")
        let noProject = try CLIImportTests.run(["sim", "golden/relief-inch.tap", "--deviation"], out: out)
        #expect(noProject.status == 1 && noProject.text.contains("--project"))
        let fine = try CLIImportTests.run(["sim", "deviation/relief.nativecam", "--tolerance", "0.000001"], out: out)
        #expect(fine.status == 1 && fine.text.contains("finer than"))
    }

    // MARK: Models built for these tests

    /// Loads an STL from the fixtures, writing it from `make` in update mode when it's missing (never replaced).
    static func stl(_ name: String, id n: Int, make: () -> Data) -> MeshModel {
        let url = dir.appendingPathComponent(name)
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try? make().write(to: url, options: .atomic)
        }
        // swiftlint:disable:next force_try
        var mesh = try! STLImporter.importSTL(data: Data(contentsOf: url), name: name).mesh
        mesh.id = id(n)
        return mesh
    }

    /// A square boss 20 mm across its top, 10 mm high, with 85° sides, on a 50 mm square base 1 mm thick.
    static func bossSTL() -> Data {
        let h: Float = 10, top: Float = 10, foot = top + h * Float(tan(5 * Double.pi / 180)), base: Float = 25
        func q(_ s: Float, _ z: Float) -> [SIMD3<Float>] { [SIMD3(-s, -s, z), SIMD3(s, -s, z), SIMD3(s, s, z), SIMD3(-s, s, z)] }
        let t = q(top, h + 1), f = q(foot, 1), b = q(base, 1), bottom = q(base, 0)
        var tris: [MeshImportTests.Tri] = [(t[0], t[1], t[2]), (t[0], t[2], t[3]), (bottom[0], bottom[2], bottom[1]), (bottom[0], bottom[3], bottom[2])]
        for k in 0..<4 {
            let n = (k + 1) % 4
            tris += [(f[k], f[n], t[n]), (f[k], t[n], t[k])]                     // the steep side
            tris += [(b[k], b[n], f[n]), (b[k], f[n], f[k])]                     // the base's top round the foot
            tris += [(bottom[k], bottom[n], b[n]), (bottom[k], b[n], b[k])]      // the base's edge
        }
        return MeshImportTests.binarySTL(tris, header: "NativeCAM test boss, 20 mm top, 10 mm high, 85 deg sides, mm")
    }

    static func boss() -> Project {
        let mesh = stl("steep-boss.stl", id: 1, make: bossSTL)
        let model = DesignShape(id: id(2), name: "Boss", kind: .model(ModelSpec(mesh: mesh, upAxis: .z, depth: 11, topOffset: 0)),
                                position: Vec2(30, 30))
        let op = CAMOperation(id: id(3), name: "Finish boss",
                              kind: .finish3D(Finish3DParams(stepoverFraction: 0.1, boundary: .material)), shapeIDs: [model.id],
                              tool: ToolLibrary.starter.tool(number: 7)!)
        let stock = Stock(width: 60, height: 60, thickness: 19, materialName: "MDF", clearanceHeight: 10, plungeHeight: 2, materialKind: .mdf)
        return Project(name: "Steep boss", displayUnits: .mm, stock: stock, machine: .avidPRO6060, shapes: [model], operations: [op])
    }

    /// A plate 60 × 40 mm, 6 mm thick, with a V-groove along X through its middle, 3 mm deep and 2 mm wide at the top.
    static func grooveSTL() -> Data {
        let w: Float = 30, d: Float = 20, h: Float = 6, half: Float = 1, deep: Float = 3
        func p(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3(x, y, z) }
        // The top's cross-section along Y: plate, groove wall down, groove wall up, plate.
        let ys: [Float] = [-d, -half, 0, half, d], zs: [Float] = [h, h, h - deep, h, h]
        var tris: [MeshImportTests.Tri] = []
        for k in 0..<4 {
            let a = p(-w, ys[k], zs[k]), b = p(w, ys[k], zs[k]), c = p(w, ys[k + 1], zs[k + 1]), e = p(-w, ys[k + 1], zs[k + 1])
            tris += [(a, b, c), (a, c, e)]
            // The ends.
            tris += [(p(-w, ys[k], 0), a, e), (p(-w, ys[k], 0), e, p(-w, ys[k + 1], 0))]
            tris += [(p(w, ys[k], 0), c, b), (p(w, ys[k], 0), p(w, ys[k + 1], 0), c)]
        }
        tris += [(p(-w, -d, 0), p(w, d, 0), p(w, -d, 0)), (p(-w, -d, 0), p(-w, d, 0), p(w, d, 0))]
        tris += [(p(-w, -d, 0), p(w, -d, 0), p(w, -d, h)), (p(-w, -d, 0), p(w, -d, h), p(-w, -d, h))]
        tris += [(p(-w, d, 0), p(w, d, h), p(w, d, 0)), (p(-w, d, 0), p(-w, d, h), p(w, d, h))]
        return MeshImportTests.binarySTL(tris, header: "NativeCAM test plate with a V-groove 3 mm deep, 2 mm wide, mm")
    }

    static func groove() -> Project {
        let mesh = stl("v-groove.stl", id: 4, make: grooveSTL)
        let model = DesignShape(id: id(5), name: "Grooved plate", kind: .model(ModelSpec(mesh: mesh, upAxis: .z, depth: 6, topOffset: 0)),
                                position: Vec2(30, 20))
        let op = CAMOperation(id: id(6), name: "Finish groove",
                              kind: .finish3D(Finish3DParams(stepoverFraction: 0.1, rasterAngle: 90, boundary: .material)),
                              shapeIDs: [model.id], tool: BitShapeTests.taperedBall(tipRadius: 0.75, perSide: 5, flute: 20, shank: 6.35))
        let stock = Stock(width: 60, height: 40, thickness: 12, materialName: "MDF", clearanceHeight: 10, plungeHeight: 2, materialKind: .mdf)
        return Project(name: "V-groove", displayUnits: .mm, stock: stock, machine: .avidPRO6060, shapes: [model], operations: [op])
    }
}
