import Foundation
import Testing
@testable import CAMCore

/// A V-carve's detail V-bit (#177, `VCarveParams.detailTool`): a second, finer V-bit, cut after the main bit at the main
/// bit's angle, that sharpens what the main bit's flat tip leaves without ever going below the walls it carved.
///
/// Fixtures in `Fixtures/vcarve-detail` (see its README), with their goldens beside them; the format pair is
/// `projects/vcarve-detail-v34.nativecam` and `golden/decoded-vcarve-detail-v34.tap`.
struct VCarveDetailTests {
    static let folder = GoldenPostTests.fixtures.appendingPathComponent("vcarve-detail")
    static let cutting = CuttingData(spindleRPM: 18000, feedRate: 2000, plungeRate: 500, stepdown: 3, stepoverFraction: 0.1)
    static let fine = CuttingData(spindleRPM: 18000, feedRate: 1200, plungeRate: 400, stepdown: 1, stepoverFraction: 0.1)
    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "177DE7A1-0000-0000-0000-%012d", n))! }

    // The main bits.
    static let ninety = Tool(id: id(901), number: 6, name: "1\" 90° V-bit, 0.8 mm flat", shape: .vBit, diameter: 25.4, fluteLength: 13,
                             includedAngle: 90, tipDiameter: 0.8, cutting: cutting)
    static let sixty = Tool(id: id(902), number: 5, name: "1/2\" 60° V-bit, 0.5 mm flat", shape: .vBit, diameter: 12.7, fluteLength: 12,
                            includedAngle: 60, tipDiameter: 0.5, cutting: cutting)
    static let pointed = Tool(id: id(903), number: 4, name: "1\" 90° V-bit, pointed", shape: .vBit, diameter: 25.4, fluteLength: 13,
                              includedAngle: 90, tipDiameter: 0, cutting: cutting)
    static let endMill = Tool(id: id(904), number: 1, name: "1/4\" end mill", shape: .flatEndMill, diameter: 6.35, fluteLength: 22,
                              cutting: cutting)
    /// The flats' clearance tool: small enough for the star's middle.
    static let smallEndMill = Tool(id: id(905), number: 2, name: "1/8\" end mill", shape: .flatEndMill, diameter: 3.175, fluteLength: 12,
                                   cutting: fine)
    // The detail bits.
    static let detail = Tool(id: id(911), number: 7, name: "1/4\" 60° V-bit, 0.1 mm tip", shape: .vBit, diameter: 6.35, fluteLength: 10,
                             includedAngle: 60, tipDiameter: 0.1, cutting: fine)
    static let longDetail = Tool(id: id(912), number: 8, name: "1/2\" 60° V-bit, 0.1 mm tip", shape: .vBit, diameter: 12.7,
                                 fluteLength: 12, includedAngle: 60, tipDiameter: 0.1, cutting: fine)
    static let nearly = Tool(id: id(913), number: 9, name: "1/4\" 88° V-bit, 0.1 mm tip", shape: .vBit, diameter: 6.35, fluteLength: 10,
                             includedAngle: 88, tipDiameter: 0.1, cutting: fine)
    static let blunt = Tool(id: id(914), number: 10, name: "1/2\" 90° V-bit, 0.1 mm tip", shape: .vBit, diameter: 12.7, fluteLength: 10,
                            includedAngle: 90, tipDiameter: 0.1, cutting: fine)
    static let zeroTip = Tool(id: id(915), number: 11, name: "1/4\" 60° V-bit, as pointed", shape: .vBit, diameter: 6.35, fluteLength: 10,
                              includedAngle: 60, tipDiameter: 0, cutting: fine)
    static let shallow = Tool(id: id(916), number: 12, name: "1/4\" 60° V-bit, short V", shape: .vBit, diameter: 6.35, fluteLength: 1,
                              includedAngle: 60, tipDiameter: 0.1, cutting: fine)
    /// The detail bit numbered as the main bit, but a different bit.
    static let sameNumber: Tool = { var t = detail; t.id = id(917); t.number = 6; return t }()
    static let endMillDetail: Tool = { var t = endMill; t.id = id(918); t.number = 13; t.name = "1/8\" end mill"; t.diameter = 3.175; return t }()

    static func machine() -> MachineProfile {
        var m = MachineProfile.avidPRO6060
        m.outputUnits = .mm
        m.outputArcs = false
        return m
    }

    /// A five-pointed star (points 36°) of outer radius `r` about `c`.
    static func star(_ c: Vec2, r: Double) -> Polyline {
        let inner = r * 0.381966
        return Polyline((0..<10).map { k in c + Vec2.fromAngle(.pi / 2 + .pi * Double(k) / 5) * (k % 2 == 0 ? r : inner) }, closed: true)
    }

    /// A serif-like point: a triangle `height` tall whose apex is 30°, its base centred on `base`.
    static func point(_ base: Vec2, height: Double) -> Polyline {
        let half = height * tan(15.0 * .pi / 180)
        return Polyline([base + Vec2(-half, 0), base + Vec2(half, 0), base + Vec2(0, height)], closed: true)
    }

    /// The sign's design: bold text, a 30° point and a star, `dx` across.
    static func design(_ n: Int, dx: Double = 0, dy: Double = 0) -> [DesignShape] {
        [
            DesignShape(id: id(n), name: "Text", kind: .text(TextSpec(string: "NC", fontName: "Helvetica-Bold", capHeight: 20)),
                        position: Vec2(30 + dx, 45 + dy)),
            DesignShape(id: id(n + 1), name: "Point", kind: .paths([point(Vec2(62 + dx, 8 + dy), height: 24)]), position: Vec2(0, 0)),
            DesignShape(id: id(n + 2), name: "Star", kind: .paths([star(Vec2(95 + dx, 22 + dy), r: 12)]), position: Vec2(0, 0)),
        ]
    }

    static func vcarve(_ n: Int, _ name: String, shapes: [DesignShape], tool: Tool = ninety, _ params: VCarveParams) -> CAMOperation {
        CAMOperation(id: id(n), name: name, kind: .vcarve(params), shapeIDs: shapes.map(\.id), tool: tool)
    }

    static func project(_ name: String, shapes: [DesignShape], operations: [CAMOperation], width: Double = 125) -> Project {
        Project(name: name, displayUnits: .mm, stock: Stock(width: width, height: 70, thickness: 19), machine: machine(),
                shapes: shapes, operations: operations)
    }

    /// The sign: the 90° bit with a 0.8 mm flat, and the 60° detail bit with a 0.1 mm tip. No flat depth.
    static func madeSign() -> Project {
        let s = design(1)
        return project("V-carve detail: sign", shapes: s,
                       operations: [vcarve(11, "V-carve sign", shapes: s, VCarveParams(detailTool: detail))])
    }

    /// The sign to a 1 mm flat cleared by a 1/8" end mill: all three tools, and the band short of the flat.
    static func madeFlatClear() -> Project {
        let s = design(1)
        return project("V-carve detail: flat clearing", shapes: s, operations: [
            vcarve(11, "V-carve sign", shapes: s, VCarveParams(flatDepth: 1, clearanceTool: smallEndMill, detailTool: detail)),
        ])
    }

    /// The point and the star carved inside a 6 mm pocket (start depth 6), with the longer detail bit. The pocket leaves
    /// room for the cone, which reaches 6 mm past the outline at the top.
    static func madeStartDepth() -> Project {
        let pocket = DesignShape(id: id(5), name: "Pocket", kind: .rectangle(width: 80, height: 50, cornerRadius: 0),
                                 position: Vec2(80, 32))
        let s = Array(design(1, dy: 10).dropFirst())
        let ops = [
            CAMOperation(id: id(10), name: "Pocket", kind: .pocket(PocketParams(depth: DepthSettings(cutDepth: 6))), shapeIDs: [pocket.id],
                         tool: endMill),
            vcarve(11, "V-carve in the pocket", shapes: s, VCarveParams(startDepth: 6, detailTool: longDetail)),
        ]
        return project("V-carve detail: start depth", shapes: [pocket] + s, operations: ops)
    }

    /// Three signs side by side sharing the 1/8" end mill, the 90° bit and the detail bit, to a 1 mm flat.
    static func madeThreeSigns() -> Project {
        let a = design(1), b = design(21, dx: 125), c = design(41, dx: 250)
        let params = VCarveParams(flatDepth: 1, clearanceTool: smallEndMill, detailTool: detail)
        return project("V-carve detail: three signs", shapes: a + b + c, operations: [
            vcarve(11, "Sign A", shapes: a, params), vcarve(12, "Sign B", shapes: b, params), vcarve(13, "Sign C", shapes: c, params),
        ], width: 375)
    }

    /// The sign on side B of a two-sided board turned about Y, centred on it with room for the registration holes, and
    /// a recess on side A.
    static func madeTwoSided() -> Project {
        let s = design(1, dx: 90, dy: 65).map { var d = $0; d.side = .b; return d }
        var sign = vcarve(11, "V-carve sign", shapes: s, VCarveParams(detailTool: detail))
        sign.side = .b
        let recess = DesignShape(id: id(6), name: "Recess", kind: .rectangle(width: 30, height: 20, cornerRadius: 3), position: Vec2(150, 100))
        let pocket = CAMOperation(id: id(9), name: "Recess", kind: .pocket(PocketParams(depth: DepthSettings(cutDepth: 3))),
                                  shapeIDs: [recess.id], tool: endMill)
        var p = Project(name: "V-carve detail: two sides", displayUnits: .mm, stock: Stock(width: 300, height: 200, thickness: 19),
                        machine: machine(), shapes: [recess] + s, operations: [pocket, sign])
        p.flip = FlipSetup(axis: .aboutY)
        return p
    }

    /// The sign split into two tiles feeding through in Y.
    static func madeTiled() -> Project {
        var p = madeSign()
        p.name = "V-carve detail: tiled"
        p.tiling = TilingSettings(enabled: true, mode: .feedThroughY, tileHeight: 40)
        return p
    }

    /// The sign with one thing changed, for the checks.
    static func variant(_ name: String, main: Tool = ninety, detail: Tool,
                        configure: @escaping @Sendable (inout Project) -> Void = { _ in }) -> @Sendable () -> Project {
        {
            let s = design(1)
            var p = project("V-carve detail: \(name)", shapes: s,
                            operations: [vcarve(11, "V-carve sign", shapes: s, tool: main, VCarveParams(detailTool: detail))])
            configure(&p)
            return p
        }
    }

    static let variants: [String: @Sendable () -> Project] = [
        "pointed-main": variant("pointed main bit", main: pointed, detail: detail),
        "same-angle": variant("same angle", detail: nearly),
        "blunter": variant("blunter detail bit", main: sixty, detail: blunt),
        "not-a-v-bit": variant("end mill as detail bit", detail: endMillDetail),
        "zero-tip": variant("detail tip entered as 0", detail: zeroTip),
        "shallow-v": variant("short detail V", detail: shallow),
        "shared-number": variant("shared tool number", detail: sameNumber),
        "inlay": variant("inlay pocket", detail: detail) { p in
            p.operations[0].kind = .vcarve(VCarveParams(flatDepth: 3, inlay: VCarveInlay(role: .pocket), detailTool: detail))
        },
        "rotary": variant("rotary stock", detail: detail) { p in
            p.stock.setRotary(RotaryStock(shape: .cylinder, diameter: 50, length: 125))
        },
    ]

    /// Loads a fixture from `Fixtures/vcarve-detail`; update mode writes a missing one, never replaces one.
    static func saved(_ name: String, make: () -> Project) throws -> Project {
        let url = folder.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    static let made: [String: @Sendable () -> Project] = [
        "sign": madeSign, "flat-clear": madeFlatClear, "start-depth": madeStartDepth, "three-signs": madeThreeSigns,
        "two-sided": madeTwoSided, "tiled": madeTiled,
    ].merging(variants) { a, _ in a }

    static func fixture(_ name: String) throws -> Project { try saved(name, make: made[name]!) }

    /// Checks `text` against the golden `name` (with its extension) in `Fixtures/vcarve-detail`; update mode writes it.
    static func check(_ text: String, golden name: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let actual = Data(FlipCatalogTests.pinned(text).utf8)
        let url = folder.appendingPathComponent(name)
        if GoldenPostTests.updating {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if (try? Data(contentsOf: url)) != actual { try actual.write(to: url) }
            return
        }
        guard let expected = try? Data(contentsOf: url) else {
            Issue.record("No golden file vcarve-detail/\(name). Run with NATIVECAM_UPDATE_GOLDENS=1 to create it.", sourceLocation: sourceLocation)
            return
        }
        guard expected != actual else { return }
        try FileManager.default.createDirectory(at: GoldenPostTests.actualOutput, withIntermediateDirectories: true)
        let saved = GoldenPostTests.actualOutput.appendingPathComponent("vcarve-detail-" + name)
        try actual.write(to: saved)
        let e = String(decoding: expected, as: UTF8.self).components(separatedBy: "\n")
        let a = String(decoding: actual, as: UTF8.self).components(separatedBy: "\n")
        let i = (0..<min(e.count, a.count)).first { e[$0] != a[$0] } ?? min(e.count, a.count)
        Issue.record(Comment(rawValue: "vcarve-detail/\(name) changed at line \(i + 1): expected “\(i < e.count ? e[i] : "end")”, got "
            + "“\(i < a.count ? a[i] : "end")”. New output: \(saved.path)."), sourceLocation: sourceLocation)
    }

    static func errors(_ job: JobResult) -> [String] { job.issues.filter { $0.severity == .error }.map(\.message) }
    static func warnings(_ job: JobResult) -> [String] { job.issues.filter { $0.severity == .warning }.map(\.message) }
    static func infos(_ job: JobResult) -> [String] { job.issues.filter { $0.severity == .info }.map(\.message) }

    static func detailID(_ op: CAMOperation) -> UUID { VCarveGenerator.deterministicID(op.id, salt: 2) }

    /// The job with its detail toolpaths left out: what the main bit alone cuts.
    static func withoutDetail(_ p: Project) -> Project {
        var q = p
        q.operations = q.operations.map { op in
            var o = op
            if case var .vcarve(v) = o.kind { v.detailTool = nil; o.kind = .vcarve(v) }
            return o
        }
        return q
    }

    /// What the surface check is given for a toolpath of a V-carve: its regions and the main bit's numbers, with `tip`
    /// the tip of the bit that cut it.
    static func violations(_ tp: Toolpath, of op: CAMOperation, in p: Project, tip: Double, tolerance: Double = 0,
                           step: Double = 0.02) -> [VCarveSurfaceCheck.Violation] {
        guard case let .vcarve(params) = op.kind else { return [] }
        let loops = p.shapes(for: op).flatMap { $0.polylines(tolerance: 0.01) }.filter(\.isClosed)
        let main = op.tool, t = main.halfAngleTangent
        let cap = min(params.carveFlatDepth ?? .infinity, min(main.taperHeight, main.fluteLength) - params.carveStartDepth)
        return VCarveSurfaceCheck.violations(tp, regions: Region.build(from: loops, fill: .evenOdd), start: params.carveStartDepth,
                                             tip: tip, tanHalfAngle: t, rCap: tip + cap * t, step: step, tolerance: tolerance)
    }

    // MARK: Fixtures and goldens

    @Test func theFixturesAreSavedAsMade() throws {
        for name in Self.made.keys.sorted() {
            #expect(try Self.fixture(name) == Self.made[name]!(), "\(name)")
        }
    }

    @Test func goldens() throws {
        let sign = try Self.fixture("sign")
        try Self.check(String(decoding: GoldenPostTests.post(sign), as: UTF8.self), golden: "sign-mach4.tap")
        try Self.check(String(decoding: GoldenPostTests.post(try Self.fixture("flat-clear")), as: UTF8.self), golden: "flat-clear-mach4.tap")
        let job = CAMEngine.generate(sign)
        try Self.check(SetupSheet.html(project: sign, job: job, gcodeFile: "Sign.tap", date: GoldenPostTests.date), golden: "sign-setup.html")
        // Other controllers, through Export, each file read back clean.
        for (family, units, name, start) in [(ControllerFamily.grbl, LengthUnit.mm, "sign-grbl", false),
                                              (.openSBP, .mm, "sign-sbp", false), (.linuxCNC, .mm, "start-depth-linuxcnc", true)] {
            let p = FlipCatalogTests.on(family, units: units, try Self.fixture(start ? "start-depth" : "sign"))
            let export = try #require(JobExport.files(p, job: CAMEngine.generate(p), date: GoldenPostTests.date))
            for (i, f) in export.files.enumerated() {
                let issues = GCodeCheck.run(f.gcode, toolpaths: f.toolpaths, project: f.project, dialect: export.post.dialect)
                    .filter { $0.severity != .info }
                #expect(issues.isEmpty, "\(name) \(i + 1): \(issues.map(\.text))")
                let suffix = export.files.count == 1 ? "" : "-\(i + 1)"
                try Self.check(f.gcode, golden: "\(name)\(suffix).\(export.post.fileExtension)")
            }
        }
    }

    /// The format pair: a detail bit saves the project as format 34, and only a detail bit does.
    @Test func aDetailBitIsFormat34() throws {
        let p = try GoldenPostTests.savedProject("vcarve-detail-v34", make: Self.madeFlatClear)
        #expect(p.formatVersion == VCarveParams.detailFormatVersion)
        #expect(try p.encoded() == Data(contentsOf: GoldenPostTests.projects.appendingPathComponent("vcarve-detail-v34.nativecam")))
        try GoldenPostTests.check(GoldenPostTests.post(p), golden: "decoded-vcarve-detail-v34")
        let plain = Self.withoutDetail(p)
        #expect(plain.formatVersion < VCarveParams.detailFormatVersion)
        #expect(!String(decoding: try plain.encoded(), as: UTF8.self).contains("detailTool"))
        #expect(Project.currentFormatVersion >= VCarveParams.detailFormatVersion)
        // A build that reads format 33 refuses it, as every build refuses a newer format than its own.
        let text = String(decoding: try p.encoded(), as: UTF8.self)
        let future = Data(text.replacingOccurrences(of: "\"formatVersion\" : 34", with: "\"formatVersion\" : \(Project.currentFormatVersion + 1)").utf8)
        #expect { try Project.decode(future) } throws: { ($0 as NSError).localizedDescription.contains("newer version") }
    }

    // MARK: Order

    /// Clearance end mill, then the main V-bit, then the detail bit, last; its tool change says where to zero.
    @Test func theDetailPassIsCutLast() throws {
        let p = try Self.fixture("flat-clear")
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(Self.errors(job))")
        let cutting = job.toolpaths.filter { !$0.isEmpty }
        #expect(cutting.map(\.tool.number) == [2, 6, 7])
        #expect(cutting.last?.id == Self.detailID(p.operations[0]))
        #expect(cutting.last?.name == "V-carve sign – detail")
        #expect(cutting.last?.toolChangeNote == VCarveGenerator.detailToolChangeNote)
        let g = String(decoding: GoldenPostTests.post(p), as: UTF8.self)
        let lines = FlipCatalogTests.lines(g)
        let change = try #require(lines.firstIndex { $0.hasPrefix("T7M6") })
        #expect(lines[change - 1] == "(\(VCarveGenerator.detailToolChangeNote))")
        // No other tool change carries it.
        #expect(lines.filter { $0.contains("Detail V-bit") }.count == 1)
    }

    /// Three signs sharing their tools cut all their clearing, then all their main passes, then all their detail passes:
    /// two tool changes, which the scheduler counts the same way.
    @Test func neighboursShareTheirDetailBit() throws {
        let p = try Self.fixture("three-signs")
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(Self.errors(job))")
        let tools = job.toolpaths.filter { !$0.isEmpty }.map(\.tool.number)
        #expect(tools == [2, 2, 2, 6, 6, 6, 7, 7, 7])
        #expect(OperationScheduler.optimize(p).toolChangesBefore == 2)
        // An operation between them with another bit splits the block; the scheduler moves it out, back to two blocks'
        // worth of changes and one for the drill's bit.
        var split = p
        let hole = DesignShape(id: Self.id(7), name: "Hole", kind: .circle(radius: 2), position: Vec2(62, 60))
        split.shapes.append(hole)
        split.operations.insert(CAMOperation(id: Self.id(15), name: "Drill", kind: .drill(DrillParams(depth: 5)),
                                             shapeIDs: [hole.id], tool: Self.sixty), at: 1)
        let r = OperationScheduler.optimize(split)
        #expect(r.toolChangesBefore == 6)
        #expect(r.toolChangesAfter == 3)
    }

    @Test func schedulerBlocksAndCounts() {
        typealias K = OperationScheduler.BlockKey
        let keys: [K?] = [K(clearance: 1, detail: 7), K(clearance: 1, detail: 7), K(clearance: 1, detail: nil), K(clearance: nil, detail: 7),
                          K(clearance: nil, detail: 7), nil]
        #expect(OperationScheduler.blocks(keys) == [[0, 1], [2], [3, 4], [5]])
        #expect(K(clearance: nil, detail: nil) == nil)
        typealias T = OperationScheduler.Tools
        // A detail block: main 6 then detail 7, closed at the end.
        #expect(OperationScheduler.changes([0], [T(clearance: nil, own: 6, detail: 7)]) == 1)
        #expect(OperationScheduler.changes([0, 1], [T(clearance: 1, own: 6, detail: 7), T(clearance: 1, own: 6, detail: 7)]) == 2)
        // Two blocks with different detail bits: 1, 6, 7, then 1, 6, 8.
        #expect(OperationScheduler.changes([0, 1], [T(clearance: 1, own: 6, detail: 7), T(clearance: 1, own: 6, detail: 8)]) == 5)
        // Without a detail bit, as before.
        #expect(OperationScheduler.changes([0, 1], [T(clearance: 1, own: 6), T(clearance: 1, own: 6)]) == 1)
    }

    /// The guard behind the run order: a detail pass moved before its main bit's is an error.
    @Test func aDetailPassBeforeItsMainIsAnError() throws {
        let p = try Self.fixture("sign")
        var toolpaths = CAMEngine.generate(p).toolpaths
        #expect(CAMEngine.detailOrderIssues(toolpaths, project: p).isEmpty)
        toolpaths.reverse()
        let issues = CAMEngine.detailOrderIssues(toolpaths, project: p)
        #expect(issues.count == 1 && issues[0].severity == .error)
        #expect(issues.first?.message.contains("comes before the main V-bit's") == true)
    }

    @Test func sideBKeepsTheOrder() throws {
        let p = try Self.fixture("two-sided")
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(Self.errors(job))")
        let b = try #require(job.sides?.first { $0.side == .b })
        let names = b.job.toolpaths.filter { !$0.isEmpty }.map(\.name)
        let main = try #require(names.firstIndex(of: "V-carve sign")), detail = try #require(names.firstIndex(of: "V-carve sign – detail"))
        #expect(main < detail)
    }

    @Test func everyTileKeepsTheOrder() throws {
        let p = try Self.fixture("tiled")
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(Self.errors(job))")
        let tiles = Set(job.toolpaths.compactMap(\.tile))
        #expect(tiles.count == 2)
        var detailTiles = 0
        for tile in tiles.sorted() {
            let mine = job.toolpaths.filter { $0.tile == tile && !$0.isEmpty }
            guard let d = mine.firstIndex(where: { $0.toolChangeNote == VCarveGenerator.detailToolChangeNote }) else { continue }
            detailTiles += 1
            #expect(mine[..<d].contains { $0.tool.number == 6 }, "tile \(tile)")
        }
        #expect(detailTiles >= 1)
    }

    // MARK: Gouge-free

    /// Every detail position, sampled finely, is on or above the main bit's surface, to within the generator's own error;
    /// and the main toolpath is exactly what it is without a detail bit.
    @Test(arguments: ["sign", "flat-clear", "start-depth"])
    func theDetailPassStaysOnTheWalls(fixture: String) throws {
        let p = try Self.fixture(fixture)
        let job = CAMEngine.generate(p)
        #expect(Self.errors(job).isEmpty, "\(Self.errors(job))")
        let op = try #require(p.operations.last)
        let tp = try #require(job.toolpaths.first { $0.id == Self.detailID(op) })
        #expect(!tp.isEmpty)
        let worst = Self.violations(tp, of: op, in: p, tip: tp.tool.tipDiameter / 2).map(\.excess).max() ?? 0
        #expect(worst <= VCarveSurfaceCheck.warningTolerance, "\(fixture): \(worst) mm below the walls")
        #expect(!job.issues.contains { $0.message.contains("below the carving") })
        let alone = CAMEngine.generate(Self.withoutDetail(p))
        #expect(job.toolpaths.first { $0.id == op.id }?.motions == alone.toolpaths.first { $0.id == op.id }?.motions)
    }

    /// The simulation of the whole job has no gouge cell against the main bit's pointed surface, and the detail pass
    /// leaves less material standing than the main bit alone.
    @Test(arguments: ["sign", "flat-clear", "start-depth"])
    func theSimulationHasNoGouge(fixture: String) throws {
        let p = try Self.fixture(fixture)
        let with = try DeviationTests.compare(p, cell: 0.1)
        #expect(with.summary.gouged == 0, "\(fixture): \(with.summary.gouges.prefix(3))")
        let without = try DeviationTests.compare(Self.withoutDetail(p), cell: 0.1)
        func left(_ c: DeviationTests.Compared) -> Double {
            var total = 0.0
            for i in c.target.z.indices where c.target.kind[i] != .none {
                total += max(0, Double(c.grid.heights[i] - c.target.z[i]))
            }
            return total * c.grid.cellSize * c.grid.cellSize
        }
        let a = left(with), b = left(without)
        // At least 5% less (the start-depth job's pocket leaves material of its own, which the detail bit doesn't touch).
        #expect(a < b * 0.95, "\(fixture): \(a) mm³ left with the detail pass, \(b) without")
    }

    /// The tip of the 30° point: the main bit's 0.8 mm flat leaves its last few mm at the surface, and the detail bit
    /// carves it down to the walls.
    @Test func itSharpensThePoint() throws {
        let p = try Self.fixture("sign")
        let with = try DeviationTests.compare(p, cell: 0.1)
        let without = try DeviationTests.compare(Self.withoutDetail(p), cell: 0.1)
        // 2 mm below the apex (62, 32), on the point's centre line: the inscribed radius there is 2·sin 15° ≈ 0.52 mm,
        // inside the main bit's 0.4 mm flat radius plus a little, so the main bit hardly gets down there.
        let q = Vec2(62, 30)
        let target = try #require(with.target.reading(at: q, grid: with.grid)?.target)
        let w = try #require(with.grid.height(at: q)), wo = try #require(without.grid.height(at: q))
        #expect(abs(Double(w - target)) < 0.12, "with the detail pass: \(w) against \(target)")
        #expect(Double(wo - target) > 0.2, "main bit alone: \(wo) against \(target)")
    }

    // MARK: Planted gouges

    /// The detail pass done the "obvious" way: its tip at the detail bit's own angle. It goes below the main bit's walls,
    /// and both the run-time check and the simulation say so.
    @Test func theNaiveDetailPassIsCaught() throws {
        let p = try Self.fixture("sign")
        let op = p.operations[0]
        let job = CAMEngine.generate(p)
        let naive = try Self.naiveDetail(p)
        let found = Self.violations(naive, of: op, in: p, tip: Self.detail.tipDiameter / 2, tolerance: VCarveSurfaceCheck.warningTolerance)
        let issue = try #require(VCarveSurfaceCheck.issue(found, units: .mm, spacing: 0.25))
        #expect(issue.severity == .error)
        // In the simulation: the job with the naive pass in place of the real one gouges.
        let toolpaths = job.toolpaths.map { $0.id == naive.id ? naive : $0 }
        let c = try DeviationTests.compare(p, toolpaths: toolpaths, cell: 0.1)
        #expect(c.summary.gouged > 0)
        // Saved once as the planted file, never replaced.
        let url = Self.folder.appendingPathComponent("naive-detail.tap")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try GoldenPostTests.post(p, toolpaths).write(to: url)
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    /// A 0.05 mm plunge written into one move of the real detail pass is caught by the check (as a warning; 0.15 mm is
    /// an error). The deviation map flags 0.4 mm: below that, what a 0.1 mm-tipped 60° bit cuts past its 0.1 mm tolerance
    /// is narrower than two cells, which it may not show (known limits).
    @Test func aPlungeIntoTheDetailPassIsCaught() throws {
        let p = try Self.fixture("sign")
        let op = p.operations[0]
        let job = CAMEngine.generate(p)
        let index = try #require(job.toolpaths.firstIndex { $0.id == Self.detailID(op) })
        let real = job.toolpaths[index]
        // The deepest feed move of the detail pass: plunge below it there.
        let deepest = try #require(real.motions.filter { $0.kind == .feed }.min { $0.end.z < $1.end.z })
        for (depth, severity) in [(0.05, Severity.warning), (0.15, .error)] {
            var tp = real
            tp.motions += [.rapid(Vec3(deepest.end.xy, 5)), .rapid(Vec3(deepest.end.xy, deepest.end.z + 0.5)),
                           .feed(Vec3(deepest.end.xy, deepest.end.z - depth), 300), .rapid(Vec3(deepest.end.xy, 5))]
            let found = Self.violations(tp, of: op, in: p, tip: tp.tool.tipDiameter / 2, tolerance: VCarveSurfaceCheck.warningTolerance)
            #expect(VCarveSurfaceCheck.issue(found, units: .mm, spacing: 0.25)?.severity == severity, "\(depth)")
        }
        var tp = real
        tp.motions += [.rapid(Vec3(deepest.end.xy, 5)), .rapid(Vec3(deepest.end.xy, deepest.end.z + 0.5)),
                       .feed(Vec3(deepest.end.xy, deepest.end.z - 0.4), 300), .rapid(Vec3(deepest.end.xy, 5))]
        var toolpaths = job.toolpaths
        toolpaths[index] = tp
        #expect(try DeviationTests.compare(p, toolpaths: toolpaths, cell: 0.05).summary.gouged > 0)
    }

    /// The sign's detail pass with each tip at the detail bit's own angle, h = (R − t₂) / tan α₂, which the issue first
    /// described: deeper than the main bit's walls wherever the detail bit is sharper.
    static func naiveDetail(_ p: Project) throws -> Toolpath {
        let op = p.operations[0]
        let d = Self.detail, main = op.tool
        let loops = p.shapes(for: op).flatMap { $0.polylines(tolerance: 0.01) }.filter(\.isClosed)
        let regions = Region.build(from: loops, fill: .evenOdd)
        let cap = min(main.taperHeight, main.fluteLength)
        let t2 = d.halfAngleTangent, tip = d.tipDiameter / 2
        var b = ToolpathBuilder(stock: p.stock, tool: d, startXY: nil)
        for region in regions {
            let segs = region.loops.flatMap { loop in (0..<loop.segmentCount).map { loop.segment($0) } }
            let grid = VCarveGenerator.SegmentGrid(segments: segs, cell: 4)
            for loop in region.loops {
                let pts = VCarveGenerator.carvePath(loop: loop, segments: segs, grid: grid, spacing: 0.25,
                                                    rCap: main.tipDiameter / 2 + cap * main.halfAngleTangent, tip: tip, t: t2)
                    .map { Vec3($0.x, $0.y, max($0.z, -min(cap, d.taperHeight))) }
                guard pts.count > 1 else { continue }
                b.enter(at: pts[0])
                b.follow(Array(pts.dropFirst()))
                b.retract()
            }
        }
        return b.build(id: detailID(op), name: "\(op.name) – detail", tool: d, rpm: d.cutting.spindleRPM, warnings: [])
    }

    // MARK: Checks

    @Test(arguments: [
        ("blunter", Severity.error, "is blunter than the main bit"),
        ("not-a-v-bit", .error, "a detail bit must be a V-bit or engraving bit"),
        ("inlay", .error, "An inlay can't have a detail bit"),
        ("rotary", .error, "can't be used on rotary stock yet (#281)"),
        ("same-angle", .warning, "is within 5° of the main bit"),
        ("zero-tip", .warning, "is entered as pointed, but a real V-bit's tip never is"),
        ("pointed-main", .info, "is entered as pointed, so the detail bit"),
        ("shallow-v", .info, "so the detail pass is held at that depth"),
        ("shared-number", .error, "T6"),
    ])
    func eachCheckSaysSo(fixture: String, severity: Severity, text: String) throws {
        let p = try Self.fixture(fixture)
        let job = CAMEngine.generate(p)
        let hits = job.issues.filter { $0.severity == severity && $0.message.contains(text) }
        #expect(!hits.isEmpty, "\(fixture): \(job.issues.map { "\($0.severity): \($0.message)" })")
        let detail = job.toolpaths.first { $0.id == Self.detailID(p.operations[0]) }
        switch fixture {
        case "blunter", "not-a-v-bit", "inlay", "rotary", "pointed-main":
            // Refused or nothing to cut: no detail toolpath at all.
            #expect(detail == nil, "\(fixture)")
        default:
            #expect(detail.map { !$0.isEmpty } == true, "\(fixture)")
        }
        if severity == .error { #expect(job.hasErrors) }
    }

    /// The detail toolpath is cut with the detail bit's own feeds and speed, and the chip-load check judges it on them.
    @Test func theDetailBitUsesItsOwnFeeds() throws {
        let p = try Self.fixture("sign")
        let job = CAMEngine.generate(p)
        let tp = try #require(job.toolpaths.first { $0.id == Self.detailID(p.operations[0]) })
        #expect(tp.tool == Self.detail)
        #expect(tp.spindleRPM == Self.fine.spindleRPM)
        let feeds = Set(tp.motions.filter { $0.kind == .feed }.map(\.feed))
        #expect(feeds.contains(Self.fine.feedRate))
        #expect(!feeds.contains(Self.cutting.feedRate))
        #expect(tp.sourceOperationID == p.operations[0].id)
    }

    /// A V-carve without a detail bit is untouched: its toolpaths and the setup sheet are as they were.
    @Test func withoutADetailBitNothingChanges() throws {
        let p = Self.withoutDetail(try Self.fixture("flat-clear"))
        let job = CAMEngine.generate(p)
        #expect(!job.toolpaths.contains { $0.toolChangeNote != nil })
        #expect(job.toolpaths.allSatisfy { CutPhase.of($0, operation: p.operations[0].id) != .detail })
        let html = SetupSheet.html(project: p, job: job, date: GoldenPostTests.date)
        #expect(!html.contains("Detail V-bits"))
    }

    @Test func theSetupSheetNamesTheDetailBit() throws {
        let p = try Self.fixture("sign")
        let html = SetupSheet.html(project: p, job: CAMEngine.generate(p), date: GoldenPostTests.date)
        #expect(html.contains("<h2>Detail V-bits</h2>"))
        #expect(html.contains("detail V-bit T7"))
        #expect(html.contains("Measure its tip. Re-zero Z on the uncut top"))
        #expect(html.contains("Change to T7") && html.contains(VCarveGenerator.detailToolChangeNote))
    }

    // MARK: Runs

    @Test func runsBridgeShortGapsAndSplitLongOnes() {
        func line(_ n: Int) -> [Vec3] { (0..<n).map { Vec3(Double($0) * 0.25, 0, -1) } }
        let pts = line(41)  // 10 mm long, 0.25 mm apart
        var gains = [Double](repeating: 0, count: 41)
        // Worth cutting at 0–4 and 10–14 (a 1.5 mm gap: bridged) and 36–40 (a 5 mm gap: split).
        for i in [0, 1, 2, 3, 4, 10, 11, 12, 13, 14, 36, 37, 38, 39, 40] { gains[i] = 0.1 }
        let runs = VCarveGenerator.detailRuns(pts, gains: gains)
        #expect(runs == [0...15, 35...40])
        #expect(VCarveGenerator.detailRuns(pts, gains: [Double](repeating: 0, count: 41)).isEmpty)
        #expect(VCarveGenerator.detailRuns(pts, gains: [Double](repeating: 1, count: 41)) == [0...40])
    }
}
