import Foundation
import Testing
@testable import CAMCore

/// Parts that come off the sheet (#179, #225): a closed part counts only when its own toolpaths cut its outer outline
/// free all the way round (`NestJob.cutFree`). Shapes drawn but not cut out, only pocketed or V-carved, moved beside the
/// sheet, or cut round but not through (an onion skin) are listed with why, never counted. The projects are in
/// `Fixtures/part-labels` (see its README).
struct PartLabelTests {
    static let folder = GoldenPostTests.fixtures.appendingPathComponent("part-labels")

    /// Loads a project from `Fixtures/part-labels`. Update mode writes a missing one from `make`, but never replaces one.
    static func fixture(_ name: String, make: () -> Project) throws -> Project {
        let url = folder.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "1790AB00-0000-4000-8000-%012d", n))! }

    static let endMill = ToolLibrary.starter.tool(number: 1)!   // 1/4" upcut
    static let vBit = ToolLibrary.starter.tool(number: 5)!      // 60° V-bit
    static let through = DepthSettings(cutDepth: 0.75.inch + 0.5)

    static func rect(_ n: Int, _ name: String, _ w: Double, _ h: Double, at x: Double, _ y: Double, sheet: Int? = nil) -> DesignShape {
        var s = DesignShape(id: id(n), name: name, kind: .rectangle(width: w.inch, height: h.inch, cornerRadius: 0),
                            position: Vec2(x.inch, y.inch))
        s.sheet = sheet
        return s
    }

    static func cutOut(_ n: Int, _ name: String, _ shapes: [DesignShape], depth: DepthSettings = through,
                       tabs: TabSettings = TabSettings(enabled: false)) -> CAMOperation {
        CAMOperation(id: id(n), name: name,
                     kind: .profile(ProfileParams(side: .outside, depth: depth, tabs: tabs, entry: EntrySettings(kind: .plunge))),
                     shapeIDs: shapes.map(\.id), tool: endMill)
    }

    static func job(_ name: String, shapes: [DesignShape], ops: [CAMOperation], sheets: Int = 1, size: Double = 24) -> Project {
        let stock = Stock(width: size.inch, height: size.inch, thickness: 0.75.inch, materialName: "Plywood", clearanceHeight: 10,
                          plungeHeight: 2, materialKind: .plywood)
        var p = Project(name: name, displayUnits: .inch, stock: stock, machine: .avidPRO6060, shapes: shapes, operations: ops)
        p.additionalSheets = (1..<max(1, sheets)).map { _ in MaterialSheet(width: size.inch, height: size.inch) }
        return p
    }

    // MARK: Fixtures

    /// Two 24" sheets. Sheet 1: three profiled parts, a closed shape no toolpath cuts, a plaque only pocketed, a text
    /// shape only V-carved, and a part moved beside the sheet (past its right edge, still profiled). Sheet 2: two profiled
    /// parts and one whose only toolpath is turned off.
    static func uncutShapes() -> Project {
        let a = rect(1, "Shelf 1", 8, 6, at: 5, 4), b = rect(2, "Shelf 2", 8, 6, at: 15, 4), c = rect(3, "Side", 6, 10, at: 5, 15)
        let drawn = rect(4, "Spare outline", 4, 4, at: 14, 13)
        let plaque = rect(5, "Plaque", 4, 3, at: 20, 13)
        let text = DesignShape(id: id(6), name: "Label text", kind: .text(TextSpec(string: "TOP", capHeight: 1.5.inch)),
                               position: Vec2(16.inch, 20.inch))
        let aside = rect(7, "Apron", 6, 3, at: 28, 5)
        let d = rect(8, "Door", 8, 10, at: 6, 7, sheet: 1), e = rect(9, "Drawer front", 8, 4, at: 17, 4, sheet: 1)
        let off = rect(10, "Back", 8, 8, at: 17, 16, sheet: 1)
        var skipped = cutOut(23, "Cut out back", [off])
        skipped.enabled = false
        let ops = [
            CAMOperation(id: id(20), name: "Pocket plaque", kind: .pocket(PocketParams(depth: DepthSettings(cutDepth: 0.25.inch))),
                         shapeIDs: [plaque.id], tool: endMill),
            CAMOperation(id: id(21), name: "V-carve text", kind: .vcarve(VCarveParams()), shapeIDs: [text.id], tool: vBit),
            cutOut(22, "Cut out parts", [a, b, c, aside, d, e]),
            skipped,
        ]
        return job("Uncut shapes", shapes: [a, b, c, drawn, plaque, text, aside, d, e, off], ops: ops, sheets: 2)
    }

    /// A 10" × 6" panel cut round 0.020" short of through: an onion skin, finished by hand.
    static func onionSkin() -> Project {
        let panel = rect(1, "Panel", 10, 6, at: 8, 6)
        return job("Onion skin", shapes: [panel], ops: [cutOut(20, "Cut out panel", [panel], depth: DepthSettings(cutDepth: 0.73.inch))],
                   size: 16)
    }

    /// A tabbed part (four tabs), and #188's lid and divider cut by one tabbed profile a bit width apart, where the
    /// kerfs meet and the tabs move along their loops.
    static func tabbed() -> Project {
        let panel = rect(1, "Panel", 10, 6, at: 7, 12)
        var p = KerfsTouchTabsTests.project(gap: 0.25.inch)
        p.name = "Tabbed"
        p.stock.width = 20.inch
        p.stock.height = 16.inch
        p.shapes.append(panel)
        p.operations.append(cutOut(20, "Cut out panel", [panel], tabs: TabSettings(enabled: true, count: 4)))
        return p
    }

    /// A 12" × 9" frame whose 8" × 5" window is cut free by the same outside profile (from inside), with a 3" coaster
    /// in the window: two parts.
    static func partInHole() -> Project {
        func box(_ w: Double, _ h: Double) -> Polyline {
            Polyline([Vec2(-w / 2, -h / 2), Vec2(w / 2, -h / 2), Vec2(w / 2, h / 2), Vec2(-w / 2, h / 2)], closed: true)
        }
        let frame = DesignShape(id: id(1), name: "Frame", kind: .paths([box(12.inch, 9.inch), box(8.inch, 5.inch)]),
                                position: Vec2(8.inch, 7.inch))
        let coaster = DesignShape(id: id(2), name: "Coaster", kind: .circle(radius: 1.5.inch), position: Vec2(8.inch, 7.inch))
        return job("Part in hole", shapes: [frame, coaster], ops: [cutOut(20, "Cut out", [coaster, frame])], size: 16)
    }

    static func statuses(_ p: Project) -> [(sheet: Int, name: String, status: NestJob.CutOut)] {
        let job = CAMEngine.generate(p)
        if let sheets = job.sheets {
            return sheets.flatMap { s in NestJob.cutOut(of: s.project, toolpaths: s.job.toolpaths).map { (s.index, $0.part.name, $0.status) } }
        }
        return NestJob.cutOut(of: p, toolpaths: job.toolpaths).map { (0, $0.part.name, $0.status) }
    }

    /// The Sheets table's Parts column on the setup sheet's cover.
    static func coverCounts(_ html: String) throws -> [Int] {
        let table = try #require(html.components(separatedBy: "<h2>Sheets</h2>").dropFirst().first?.components(separatedBy: "</table>").first)
        let counts = try Regex(#"class="num">(\d+)</td>"#)
        return table.matches(of: counts).compactMap { Int($0.output[1].substring ?? "") }
    }

    // MARK: Tests

    /// #225: the cover counts only parts cut free (it counted every closed shape), and lists the others with why.
    @Test func theSetupSheetCountsOnlyPartsCutFree() throws {
        let p = try Self.fixture("uncut-shapes", make: Self.uncutShapes)
        #expect(p.sheetCount == 2)
        let found = Self.statuses(p)
        let counted = found.filter { $0.status == .cutFree }
        #expect(counted.filter { $0.sheet == 0 }.map(\.name).sorted() == ["Shelf 1", "Shelf 2", "Side"])
        #expect(counted.filter { $0.sheet == 1 }.map(\.name).sorted() == ["Door", "Drawer front"])
        let others = Dictionary(found.filter { $0.status != .cutFree }.map { ($0.name, $0.status) }, uniquingKeysWith: { a, _ in a })
        #expect(others == ["Spare outline": .notCutOut, "Plaque": .notCutOut, "Label text": .notCutOut, "Apron": .offSheet,
                           "Back": .notCutOut])
        let job = CAMEngine.generate(p)
        let html = SetupSheet.html(project: p, job: job, gcodeFile: "Uncut.tap", date: GoldenPostTests.date)
        #expect(try Self.coverCounts(html) == [3, 2])
        #expect(html.contains("<h2>Not counted as parts</h2>"))
        for line in ["Sheet 1: Spare outline: drawn but not cut out", "Sheet 1: Plaque: drawn but not cut out",
                     "Sheet 1: Label text: drawn but not cut out", "Sheet 1: Apron: off the sheet",
                     "Sheet 2: Back: drawn but not cut out"] {
            #expect(html.contains("<li>\(line)</li>"), "\(line)")
        }
        // The fix changes no G-code: the job still posts as before, the apron's warning about the edges included.
        #expect(job.issues.contains { $0.message.contains("off the material") })
    }

    /// A profile 0.020" short of through goes all the way round but frees nothing: listed as partly cut free, a warning.
    @Test func anOnionSkinIsPartlyCutFreeNotCounted() throws {
        let p = try Self.fixture("onion-skin", make: Self.onionSkin)
        let found = Self.statuses(p)
        #expect(found.count == 1)
        guard case let .partlyFreed(through) = found.first?.status else {
            Issue.record("expected partly cut free, got \(String(describing: found.first?.status))")
            return
        }
        #expect(through < 0.8)
        // On a nested job the cover warns about it.
        var two = p
        two.additionalSheets = [MaterialSheet(width: 16.inch, height: 16.inch)]
        let html = SetupSheet.html(project: two, job: CAMEngine.generate(two), date: GoldenPostTests.date)
        #expect(try Self.coverCounts(html) == [0, 0])
        #expect(html.contains("<li class=\"warning\">Sheet 1: Panel: partly cut free"))
    }

    /// Tabs hold a part but it's still cut free: a four-tab panel, and #188's lid and divider whose kerfs meet.
    @Test func tabbedPartsAreCutFree() throws {
        let p = try Self.fixture("tabbed", make: Self.tabbed)
        let found = Self.statuses(p)
        #expect(found.map(\.name).sorted() == ["Divider", "Lid", "Panel"])
        #expect(found.allSatisfy { $0.status == .cutFree }, "\(found.map(\.status))")
        // Each reaches the whole outline and cuts through all but the tabs.
        let job = CAMEngine.generate(p)
        for part in NestJob.cutOut(of: p, toolpaths: job.toolpaths).map(\.part) {
            let cut = NestJob.cutFree(part.outlines[0], toolpaths: job.toolpaths, thickness: p.stock.thickness)
            #expect(cut.reached > 0.99 && cut.through > 0.8 && cut.through < 1, "\(part.name): \(cut)")
        }
    }

    /// A coaster in a frame's freed window is a part of its own: two parts, both cut free, the coaster inside the
    /// frame's hole.
    @Test func aPartInAFreedHoleIsAPartOfItsOwn() throws {
        let p = try Self.fixture("part-in-hole", make: Self.partInHole)
        let job = CAMEngine.generate(p)
        let found = NestJob.cutOut(of: p, toolpaths: job.toolpaths)
        #expect(found.map(\.part.name).sorted() == ["Coaster", "Frame"])
        #expect(found.allSatisfy { $0.status == .cutFree })
        let frame = try #require(found.first { $0.part.name == "Frame" }?.part)
        let coaster = try #require(found.first { $0.part.name == "Coaster" }?.part)
        let window = try #require(NestJob.holeLoops(frame, in: p).first)
        #expect(window.contains(coaster.bounds.center))
    }

    /// Only a cut from outside or on the line frees a part: the same outline pocketed through, or carved from inside,
    /// isn't cut out, and a cut that misses part of the outline frees nothing.
    @Test func onlyACutFromOutsideFreesAPart() throws {
        let panel = Self.rect(1, "Panel", 6, 4, at: 6, 6)
        let outline = try #require(NestJob.parts(of: Self.job("x", shapes: [panel], ops: [], size: 12)).first?.outlines.first)
        func cut(_ kind: OperationKind, tool: Tool = Self.endMill) -> (reached: Double, through: Double) {
            let p = Self.job("x", shapes: [panel], ops: [CAMOperation(id: Self.id(20), name: "op", kind: kind, shapeIDs: [panel.id], tool: tool)],
                             size: 12)
            return NestJob.cutFree(outline, toolpaths: CAMEngine.generate(p).toolpaths, thickness: p.stock.thickness)
        }
        let outside = cut(.profile(ProfileParams(side: .outside, depth: Self.through)))
        #expect(outside.reached > 0.99 && outside.through > 0.99)
        let on = cut(.profile(ProfileParams(side: .on, depth: Self.through)))
        #expect(on.reached > 0.99 && on.through > 0.99)
        let inside = cut(.profile(ProfileParams(side: .inside, depth: Self.through)))
        #expect(inside.reached < 0.05, "\(inside)")
        let pocket = cut(.pocket(PocketParams(depth: Self.through)))
        #expect(pocket.reached < 0.05, "\(pocket)")
        #expect(NestJob.cutFree(outline, toolpaths: [], thickness: 0.75.inch) == (0, 0))
    }
}
