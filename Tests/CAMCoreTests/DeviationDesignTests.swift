import Foundation
import Testing
@testable import CAMCore

/// The deviation map's 2.5D design target (#172): a job's profiles, pockets and holes, judged for gouges only, wherever no
/// 3D toolpath reaches. Fixtures in `Fixtures/deviation/` (see its README).
struct DeviationDesignTests {
    static func sign() throws -> Project {
        try Project.decode(Data(contentsOf: DeviationTests.dir.appendingPathComponent("sign-2d.nativecam")))
    }

    static func overcut() throws -> Project {
        try Project.decode(Data(contentsOf: DeviationTests.dir.appendingPathComponent("overcut-2d.nativecam")))
    }

    static func op(_ p: Project, _ name: String) throws -> Int {
        try #require(p.operations.firstIndex { $0.name == name })
    }

    /// The demo sign, as designed: no gouge, every compared cell judged against the design, and each part of it where it
    /// should be: the pocket's floor at its depth, the sign's face at the top, the V-carved title compared, and the waste
    /// round the sign not.
    @Test func theDesignedSignHasNoGouge() throws {
        let p = try Self.sign()
        #expect(DeviationTarget.refusal(for: p) == nil)
        let c = try DeviationTests.compare(p)
        #expect(c.summary.gouges.isEmpty, "\(c.summary.gouges.first.map { "\($0.value) at \($0.point)" } ?? "")")
        #expect(!c.target.hasModel)
        #expect(c.target.designCells == c.summary.compared)
        #expect(c.target.kind.allSatisfy { $0 == .none || $0 == .part })
        #expect(c.report.against == "2.5D design")
        #expect(c.report.lines(units: .inch)[0].contains("Deviation vs 2.5D design (gouges only)"))

        func kind(at pt: Vec2) -> (DeviationTarget.Kind, Float) {
            let col = Int(((pt.x - c.target.origin.x) / c.target.cellSize).rounded())
            let row = Int(((pt.y - c.target.origin.y) / c.target.cellSize).rounded())
            let i = c.target.index(col, row)
            return (c.target.kind[i], c.target.z[i])
        }
        let pocket = p.operations[try Self.op(p, "Pocket plaque")]
        let plaque = try #require(p.shapes(for: pocket).first).polylines(tolerance: 0.01).bounds
        let floor = kind(at: plaque.center)
        #expect(floor.0 == .part)
        if case let .pocket(pp) = pocket.kind { #expect(abs(Double(floor.1) + pp.depth.cutDepth) < 1e-4) }
        // The sign's face, between the plaque and the cut-out, stays at the top.
        let face = kind(at: Vec2(plaque.center.x, plaque.min.y - 20))
        #expect(face.0 == .part && face.1 == 0)
        // The title is V-carved: judged too (`DeviationSlopeTests`).
        let title = p.shapes(for: p.operations[try Self.op(p, "V-carve title")]).flatMap { $0.polylines(tolerance: 0.01) }
        let stroke = try #require(title.first { $0.isClosed })
        #expect(kind(at: stroke.points[0]).0 == .part)
        // Outside the cut-out is waste.
        #expect(kind(at: Vec2(2, 2)).0 == .none)
    }

    /// The sign cut out 0.5 mm inside its drawn outline (a negative allowance): a gouge along the wall, through the
    /// material, named for the cut-out, and nowhere farther from the drawn wall than the overcut.
    @Test func aProfileCutInsideItsOutlineGougesThePart() throws {
        let p = try Self.overcut()
        let c = try DeviationTests.compare(p)
        #expect(!c.summary.gouges.isEmpty)
        let cutOut = p.operations[try Self.op(p, "Cut out sign")]
        let outline = p.shapes(for: cutOut).flatMap { $0.polylines(tolerance: 0.01) }
        var far = 0, named = 0, read = 0
        for i in c.map.values.indices where c.map.values[i] < -Float(c.map.tolerance) {
            let pt = c.map.center(i % c.map.columns, i / c.map.columns)
            let d = outline.map { $0.closestPoint(to: pt).distance }.min() ?? .infinity
            if d > 0.5 + 0.01 { far += 1 }
        }
        for s in c.report.gouges {
            read += 1
            if s.toolpath == "Cut out sign" { named += 1 }
        }
        #expect(far == 0)
        #expect(named == read && read > 0)
        // Through the material: the gouge is the sheet's whole thickness.
        #expect(abs(c.report.gouges[0].deviation + p.stock.thickness) < 0.01)
    }

    /// A plunge 0.5 mm below the plaque's floor: one gouge, at the plunge, about 0.5 mm deep, named for the pocket.
    @Test func aPocketCutBelowItsFloorShowsOnTheFloor() throws {
        let p = try Self.sign()
        let clean = try DeviationTests.compare(p)
        let k = try Self.op(p, "Pocket plaque")
        let index = try #require(clean.toolpaths.firstIndex { $0.id == p.operations[k].id })
        guard case let .pocket(pp) = p.operations[k].kind else { Issue.record("not a pocket"); return }
        let plaque = try #require(p.shapes(for: p.operations[k]).first).polylines(tolerance: 0.01).bounds
        let at = plaque.center + Vec2(13, 7)
        let (toolpaths, move) = DeviationTests.planted(clean.toolpaths, index: index, at: at, z: -(pp.depth.cutDepth + 0.5))
        let c = try DeviationTests.compare(p, toolpaths: toolpaths)
        #expect(c.summary.gouges.count == 1)
        let g = try #require(c.report.gouges.first)
        // The plunge's flat bottom is the bit's width, every cell of it as deep: the worst can be any of them.
        let r = p.operations[k].tool.radius
        #expect(Vec2(g.x, g.y).distance(to: at) < r + 2 * c.grid.cellSize)
        #expect(abs(g.deviation + 0.5) < 0.05)
        #expect(g.toolpath == "Pocket plaque" && g.move == move)
    }

    /// A pocket with a negative allowance cuts past its drawn wall into the material beside it.
    @Test func aPocketCutPastItsWallGougesTheMaterialBesideIt() throws {
        var p = try Self.sign()
        let k = try Self.op(p, "Pocket plaque")
        guard case var .pocket(pp) = p.operations[k].kind else { Issue.record("not a pocket"); return }
        pp.allowance = -0.5
        p.operations[k].kind = .pocket(pp)
        let c = try DeviationTests.compare(p)
        let g = try #require(c.report.gouges.first)
        #expect(g.toolpath == "Pocket plaque")
        // The plaque's depth: the material beside it is at the top, the pocket's floor 6.35 mm down.
        #expect(abs(g.deviation + pp.depth.cutDepth) < 0.05)
    }

    /// Only what nothing designs is refused: a job that's only fluted, with a flat end mill.
    @Test func aJobWithNoDesignToJudgeIsRefused() throws {
        let p = try DeviationTests.nothingToJudge()
        #expect(DeviationTarget.refusal(for: p) == .nothing)
        #expect(throws: DeviationTarget.Refusal.nothing) {
            try DeviationTarget.build(project: p, job: CAMEngine.generate(p), grid: HeightGrid(stock: p.stock))
        }
    }

    /// The map's own value at a part cell is never positive: material left by a 2.5D toolpath is the design's.
    @Test func partCellsCountGougesOnly() throws {
        var p = try Self.sign()
        let k = try Self.op(p, "Pocket plaque")
        guard case var .pocket(pp) = p.operations[k].kind else { Issue.record("not a pocket"); return }
        pp.allowance = 1 // leaves 1 mm on the walls
        p.operations[k].kind = .pocket(pp)
        let c = try DeviationTests.compare(p)
        var positive = 0
        for i in c.map.values.indices where c.target.kind[i] == .part && c.map.values[i] > 0 { positive += 1 }
        #expect(positive == 0)
        #expect(c.summary.gouges.isEmpty)
        let packed = c.target.packed()
        #expect(packed.indices.allSatisfy { c.target.kind[$0] != .part || packed[$0].y < 0 })
    }

    // MARK: The command line

    /// The posted sign, compared with its project: clean; with a plunge 0.02" below the plaque's floor written into the
    /// file, `--fail-on-gouge` exits 1 and names the plunge's line. The cut-out-inside-its-outline fixture fails too.
    @Test(.enabled(if: DeviationTests.cliBuilt)) func thePostedSignIsComparedWithItsDesign() throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("deviation2d-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let post = try CLIImportTests.run(["post", "deviation/sign-2d.nativecam", "-o", "<out>/sign.tap"], out: out)
        #expect(post.status == 0, "\(post.text)")
        let clean = try CLIImportTests.run(["sim", "<out>/sign.tap", "--project", "deviation/sign-2d.nativecam", "--fail-on-gouge"], out: out)
        #expect(clean.status == 0, "\(clean.text)")
        #expect(clean.text.contains("Deviation vs 2.5D design (gouges only)"))
        #expect(clean.text.contains("Gouge: none beyond tolerance"))

        var lines = try String(contentsOf: out.appendingPathComponent("sign.tap"), encoding: .utf8).components(separatedBy: "\n")
        let start = try #require(lines.firstIndex { $0.hasPrefix("(Toolpath: Pocket plaque") })
        let bottom = try #require(lines.indices.first { $0 > start && lines[$0].hasPrefix("G01 Z-0.2500") })
        let k = try #require(lines.indices.first { $0 > bottom && lines[$0].hasPrefix("G01 X") })
        lines.insert(contentsOf: ["G01 Z-0.2700", "G01 Z-0.2500"], at: k + 1)
        try lines.joined(separator: "\n").write(to: out.appendingPathComponent("planted.tap"), atomically: true, encoding: .utf8)
        let t = try CLIImportTests.run(["sim", "<out>/planted.tap", "--project", "deviation/sign-2d.nativecam", "--fail-on-gouge"], out: out)
        #expect(t.status == 1)
        #expect(t.text.contains("(line \(k + 2))"), "\(t.text)")
        #expect(t.text.contains("[error] 1 gouge(s) beyond the tolerance"))

        let overcut = try CLIImportTests.run(["sim", "deviation/overcut-2d.nativecam", "--fail-on-gouge"], out: out)
        #expect(overcut.status == 1)
        #expect(overcut.text.contains("cut deepest by \"Cut out sign\""))
    }
}
