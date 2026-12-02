import Foundation
import Testing
@testable import CAMCore

/// Every toolpath a job generates belongs to an operation (#311): its `sourceOperationID` is one of the project's
/// operations' IDs, or a registration toolpath's own (tiling's, two sides' dowels). A toolpath a generator builds beside
/// the operation's own (a V-carve's flat clearing, a pocket's rest clearing, a detail pass, a 3D rough, a moulding's or
/// turning's roughing) must carry the operation's ID: exporting part of the job (`JobSubset`), nesting's clamp margins,
/// the collision checks, the setup sheet and the app's inspector, hiding and colours all find a toolpath's operation by it.
/// Before #311 a V-carve's flat clearing carried its own ID, so `post --toolpaths` left it out.
struct ToolpathOperationIDTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    static let repo = root.deletingLastPathComponent().deletingLastPathComponent()

    /// Every project in the fixture catalog and the examples.
    static let projects: [URL] = {
        let fm = FileManager.default
        var out: [URL] = []
        for dir in [root.appendingPathComponent("Fixtures"), repo.appendingPathComponent("examples")] {
            guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in e where url.pathExtension == "nativecam" { out.append(url) }
        }
        return out.sorted { $0.path < $1.path }
    }()

    static let synthetic: Set<UUID> = [TileSplitter.registrationOperation, FlipRegistration.operation]

    @Test func everyGeneratedToolpathBelongsToAnOperation() throws {
        #expect(Self.projects.count > 100)
        var orphans: [String] = []
        for url in Self.projects {
            guard let data = try? Data(contentsOf: url), let p = try? Project.decode(data) else { continue }
            let ids = Set(p.operations.map(\.id)).union(Self.synthetic)
            let job = CAMEngine.generate(p)
            let all = job.toolpaths
            for tp in all where !ids.contains(tp.sourceOperationID) {
                orphans.append("\(url.path.replacingOccurrences(of: Self.repo.path + "/", with: "")): “\(tp.name)”")
            }
        }
        let list = orphans.joined(separator: "\n")
        #expect(orphans.isEmpty, "\(orphans.count) toolpaths with no operation:\n\(list)")
    }

    // MARK: The fixtures (`Fixtures/operation-id-311`, see its README)

    static let folder = GoldenPostTests.fixtures.appendingPathComponent("operation-id-311")
    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "311D0000-0000-4000-8000-%012d", n))! }

    /// Loads a fixture; update mode writes a missing one from `make`, but never replaces one.
    static func fixture(_ name: String, make: () throws -> Project) throws -> Project {
        let url = folder.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    /// `vcarve-detail/flat-clear` (the sign to a 1 mm flat cleared by a 1/8" end mill, T2; T6 carves, T7 sharpens) on a
    /// 125 × 70 mm board cut out through 19 mm stock with a 1/4" end mill (T1), on a 600 × 400 mm sheet.
    static func board() throws -> Project {
        var p = try VCarveDetailTests.fixture("flat-clear")
        p.name = "Sign board"
        p.stock.width = 600
        p.stock.height = 400
        let board = DesignShape(id: Self.id(1), name: "Board", kind: .rectangle(width: 125, height: 70, cornerRadius: 0),
                                position: Vec2(62.5, 35))
        p.shapes.append(board)
        var cut = CutFixture.profile([board], depth: DepthSettings(cutDepth: 19.4, passDepth: 6.5))
        cut.id = Self.id(2)
        cut.name = "Cut out board"
        cut.tool = VCarveDetailTests.endMill
        p.operations.append(cut)
        return p
    }

    /// The board with its V-carve in a group, "Sign", and the cut-out outside it.
    static func grouped() throws -> Project {
        var p = try board()
        p.name = "Sign board, grouped"
        let group = ToolpathGroup(id: Self.id(3), name: "Sign")
        p.toolpathGroups = [group]
        p.operations[0].groupID = group.id
        return p
    }

    /// The board beside a 40 mm clamp (safe Z 50 mm), every bit out 1-1/2" in the default ER20 nut. The 1/8" end mill clearing the
    /// flat reaches the clamp's top with the nut furthest past its edge (17.5 + 2 − 1.5875 mm, more than the cut-out
    /// bit's 17.5 + 2 − 3.175), so it sets the clamp's margin.
    static func clamped() throws -> Project {
        var p = try board()
        p.name = "Sign board, clamped"
        var clamp = DesignShape(id: Self.id(4), name: "Clamp", kind: .rectangle(width: 40, height: 40, cornerRadius: 0),
                                position: Vec2(400, 200))
        clamp.keepOutHeight = 40
        p.shapes.append(clamp)
        p.stock.clearanceHeight = 50  // above the clamp
        let out = 1.5.inch
        for i in p.operations.indices {
            p.operations[i].tool.stickout = out
            if case var .vcarve(v) = p.operations[i].kind {
                v.clearanceTool?.stickout = out
                v.detailTool?.stickout = out
                p.operations[i].kind = .vcarve(v)
            }
        }
        return p
    }

    /// Exporting the V-carve's group writes its flat clearing too: T2, then T6, then T7, and nothing of the cut-out.
    /// Before #311 the file had no T2 and no flat clearing, with no warning.
    @Test func aGroupExportOfAVCarveCutsItsFlatClearing() throws {
        let p = try Self.fixture("vcarve-group", make: Self.grouped)
        let group = try #require(p.toolpathGroups.first)
        let out = try ToolpathGroupsTests.subset(p, try #require(JobSubset.Request.group(group.id, in: p)))
        #expect(out.included.map(\.name) == ["V-carve sign"])
        #expect(out.job.toolpaths.map(\.name) == ["V-carve sign – flat clearing", "V-carve sign", "V-carve sign – detail"])
        let gcode = try #require(out.files.first).gcode
        #expect(ToolpathGroupsTests.lines(gcode).filter { $0.hasSuffix("M6") } == ["T2M6", "T6M6", "T7M6"])
        #expect(!out.issues.contains { $0.severity == .error }, "\(out.issues.map(\.text))")
        // The same as exporting the V-carve by itself, as `post --toolpaths 1` does.
        let chosen = try ToolpathGroupsTests.subset(p, JobSubset.Request.toolpaths([p.operations[0].id], in: p))
        #expect(chosen.job.toolpaths.map(\.motions) == out.job.toolpaths.map(\.motions))
        // Its moves are the full job's.
        let full = CAMEngine.generate(p)
        #expect(out.job.toolpaths.map(\.motions) == full.toolpaths.filter { $0.sourceOperationID == p.operations[0].id }.map(\.motions))
        try ToolpathGroupsTests.golden(gcode, "operation-id-311-vcarve-group")
    }

    /// Nest Parts grows the clamp by what the flat clearing's 1/8" end mill brings down near it, the largest margin of
    /// the board's bits. Before #311 the flat clearing wasn't counted, and the clamp grew only by the cut-out bit's.
    @Test func nestingCountsTheFlatClearingAgainstAClamp() throws {
        let p = try Self.fixture("vcarve-clamp", make: Self.clamped)
        let job = try NestJob.prepare(p, selection: [])
        #expect(job.keepOutMargins.count == 1)
        let m = p.machine
        let clearing = try #require(p.operations[0].clearanceTool)
        let byClearing = CollisionCheck.clampMargin(clearing, machine: m, lowestTip: -1, clampHeight: 40)
        let byCutOut = CollisionCheck.clampMargin(p.operations[1].tool, machine: m, lowestTip: -19.4, clampHeight: 40)
        #expect(byClearing > byCutOut + 1, "\(byClearing) vs \(byCutOut)")
        #expect(abs(job.keepOutMargins[0] - byClearing) < 1e-6, "\(job.keepOutMargins) vs \(byClearing)")
        #expect(abs(byClearing - (35.0 / 2 + m.collisionClearance - clearing.radius)) < 1e-6)
    }

    /// The toolpath inspector's Result section lists an operation's toolpaths, and adds up their run time, by
    /// `sourceOperationID == op.id` (`OperationInspector`). A V-carve's lists its flat clearing first, and the times add
    /// up to the whole job's. Before #311 it showed only T6 and T7, and its estimated time left the flat clearing out
    /// (the #312 tryout). A moulding lists its roughing the same way.
    @Test(arguments: ["vcarve-detail/flat-clear", "moulding/tight-inside-curve"])
    func theInspectorsResultCountsEveryToolpathOfTheOperation(fixture: String) throws {
        let url = GoldenPostTests.fixtures.appendingPathComponent(fixture + ".nativecam")
        let p = try Project.decode(Data(contentsOf: url))
        let op = try #require(p.operations.first { $0.enabled })
        let job = CAMEngine.generate(p)
        let mine = job.toolpaths.filter { $0.sourceOperationID == op.id }
        #expect(mine.count == 2 + (op.detailTool == nil ? 0 : 1), "\(mine.map(\.name))")
        #expect(mine.first.map { $0.name.hasSuffix("– flat clearing") || $0.name.hasSuffix("– roughing") } == true, "\(mine.map(\.name))")
        #expect(mine.map(\.tool.number) == [op.clearanceTool, op.tool, op.detailTool].compactMap { $0?.number })
        if p.operations.filter(\.enabled).count == 1 {
            let seconds = mine.compactMap { job.estimatedSeconds(toolpath: $0.id) }
            #expect(seconds.count == mine.count)
            let all = job.estimate?.toolpathSeconds.reduce(0, +) ?? -1
            #expect(abs(seconds.reduce(0, +) - all) < 1e-9, "\(seconds) vs \(all)")
        }
    }
}
