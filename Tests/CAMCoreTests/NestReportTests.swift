import Foundation
import Testing
@testable import CAMCore

/// Part IDs and the nest report (#179): each part cut free gets `<sheet>-<nn>`, numbered per sheet in reading order from
/// the sheet's front-left corner, the same every time. The report lists each sheet's parts, the yield, the leftover strip
/// and the closed shapes that aren't parts; `post --report`/`--csv` write it only with the G-code, never for an air cut,
/// a restart or part of the job. The projects are in `Fixtures/part-labels` (see its README).
struct NestReportTests {
    typealias L = PartLabelTests

    /// Compares text with `golden/<name>` (its extension included). Update mode writes it.
    static func check(_ actual: String, golden name: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let url = GoldenPostTests.goldens.appendingPathComponent(name)
        if GoldenPostTests.updating {
            if (try? String(contentsOf: url, encoding: .utf8)) != actual { try actual.write(to: url, atomically: true, encoding: .utf8) }
            return
        }
        guard let expected = try? String(contentsOf: url, encoding: .utf8) else {
            Issue.record("No golden file \(name). Run with NATIVECAM_UPDATE_GOLDENS=1 to create it.", sourceLocation: sourceLocation)
            return
        }
        guard expected != actual else { return }
        let e = expected.components(separatedBy: "\n"), a = actual.components(separatedBy: "\n")
        let i = (0..<min(e.count, a.count)).first { e[$0] != a[$0] } ?? min(e.count, a.count)
        let was = i < e.count ? e[i] : "end", now = i < a.count ? a[i] : "end"
        let message = "\(name) changed at line \(i + 1): expected “\(was)”, got “\(now)”. "
            + "If the change is intended, rerun with NATIVECAM_UPDATE_GOLDENS=1 and review the diff."
        Issue.record(Comment(rawValue: message), sourceLocation: sourceLocation)
    }

    // MARK: Fixtures

    /// Nests every part as `nativecam-cli nest --evaluations 200 --seed 1` does.
    static func nested(_ project: Project) throws -> Project {
        let job = try NestJob.prepare(project, selection: [])
        var settings = job.defaultSettings
        settings.seed = 1
        settings.maxEvaluations = 200
        settings.maxSheets = max(settings.maxSheets, NestJob.defaultSheetLimit)
        return job.apply(job.nest(settings), to: project, settings: settings).project
    }

    /// A free spot of `size` on sheet `k`, clear of every shape by 1/2 in, scanning from the front-left in 1/2 in steps.
    static func freeSpot(_ p: Project, sheet k: Int, size: Vec2) -> Vec2? {
        let sheet = p.sheetSize(k)
        let taken = p.shapes(onSheet: k).map { $0.bounds.insetBy(-0.5.inch) }
        let step = 0.5.inch
        var y = 1.inch
        while y + size.y < sheet.y - 1.inch {
            var x = 1.inch
            while x + size.x < sheet.x - 1.inch {
                let r = Rect2(x: x, y: y, width: size.x, height: size.y)
                if !taken.contains(where: { $0.intersects(r) }) { return r.center }
                x += step
            }
            y += step
        }
        return nil
    }

    /// The frames and coasters demo nested onto two sheets, plus a plaque on sheet 2 only pocketed and a part beside
    /// sheet 1 (in the cut-out profile): 19 parts, one not cut out, one off the sheet.
    static func shelfTwoSheets() throws -> Project {
        var p = try nested(Project.demoNestingSheets())
        p.name = "Shelf two sheets"
        let endMill = ToolLibrary.starter.tool(number: 1)!
        let spot = try #require(freeSpot(p, sheet: 1, size: Vec2(3.inch, 2.inch)))
        var plaque = DesignShape(id: L.id(900), name: "Plaque", kind: .rectangle(width: 3.inch, height: 2.inch, cornerRadius: 0), position: spot)
        plaque.sheet = 1
        p.shapes.append(plaque)
        p.operations.insert(CAMOperation(id: L.id(901), name: "Pocket plaque", kind: .pocket(PocketParams(depth: DepthSettings(cutDepth: 0.125.inch))),
                                         shapeIDs: [plaque.id], tool: endMill), at: 0)
        var aside = DesignShape(id: L.id(902), name: "Spare apron", kind: .rectangle(width: 3.inch, height: 12.inch, cornerRadius: 0),
                                position: Vec2(p.sheetSize(0).x + 4.inch, 8.inch))
        aside.sheet = 0
        p.shapes.append(aside)
        let cut = try #require(p.operations.firstIndex { $0.name == "Cut out parts" })
        p.operations[cut].shapeIDs.append(aside.id)
        return p
    }

    /// The shelf parts demo nested onto one sheet.
    static func oneSheetParts() throws -> Project {
        var p = try nested(Project.demoNesting())
        p.name = "One sheet parts"
        return p
    }

    /// The same in millimetres.
    static func metricShelf() throws -> Project {
        var p = try oneSheetParts()
        p.name = "Metric shelf"
        p.displayUnits = .mm
        return p
    }

    /// Five 10 in × 7 in parts down a 12 in × 96 in board, fed through in Y: the job is tiled, the parts cut across tiles.
    static func tiledParts() -> Project {
        let parts = (0..<5).map { i in L.rect(i + 1, "Rung \(i + 1)", 10, 7, at: 6, 8 + Double(i) * 18) }
        var p = Project(name: "Tiled parts", displayUnits: .inch,
                        stock: Stock(width: 12.inch, height: 96.inch, thickness: 0.75.inch, materialName: "Poplar"),
                        machine: .avidPRO6060, shapes: parts, operations: [L.cutOut(20, "Cut out rungs", parts)],
                        tiling: TilingSettings(enabled: true, mode: .feedThroughY))
        p.operations[0].kind = .profile(ProfileParams(side: .outside, depth: DepthSettings(cutDepth: 0.77.inch),
                                                      tabs: TabSettings(enabled: true, count: 4), entry: EntrySettings(kind: .plunge)))
        return p
    }

    static func rotaryNoReport() -> Project {
        var p = GoldenPostTests.rotaryJob().0
        p.name = "Rotary no report"
        return p
    }

    static func shelf() throws -> Project { try L.fixture("shelf-two-sheets", make: { try! Self.shelfTwoSheets() }) }

    /// The shelf with its two clamps taken out, saved in `dir` for the command line. Since #169 the collet-nut check
    /// finds the nested demo's left-hand parts pass a clamp closer than the default ER20 nut clears, an error `post`
    /// rightly refuses; these tests are about the report and labels, not the clamps, so they post it without them.
    /// Nest Parts now keeps the nut clear (#240, `NestClampTests`), but this fixture's layout, and the report and label
    /// goldens made from it, are frozen from before, so the clamps stay out here.
    static func unclampedShelf(in dir: URL) throws -> String {
        var p = try shelf()
        p.shapes.removeAll(where: \.isKeepOut)
        let url = dir.appendingPathComponent("shelf.nativecam")
        try p.encoded().write(to: url)
        return url.path
    }

    // MARK: IDs

    /// IDs run per sheet in reading order from the front-left corner (rows 1 in tall, left to right), are zero-padded to
    /// the sheet's count, and come out the same every time.
    @Test func idsRunPerSheetInReadingOrder() throws {
        let p = try Self.shelf()
        let job = CAMEngine.generate(p)
        let identity = PartIdentity.identify(p, job: job)
        #expect(identity.sheetCount == 2)
        #expect(identity.parts.count == 19)
        for k in 0..<2 {
            let mine = identity.parts(onSheet: k)
            #expect(mine.map(\.id) == mine.indices.map { String(format: "%d-%02d", k + 1, $0 + 1) })
            // Row by row from the front, each left to right.
            for (a, b) in zip(mine, mine.dropFirst()) {
                let ra = Int((a.labelPoint.y / PartIdentity.rowHeight).rounded(.down)), rb = Int((b.labelPoint.y / PartIdentity.rowHeight).rounded(.down))
                #expect(ra < rb || (ra == rb && a.labelPoint.x <= b.labelPoint.x), "\(a.id) before \(b.id)")
            }
        }
        // Deterministic: the same job numbers the same, and so does the job generated again.
        #expect(PartIdentity.identify(p, job: job).parts == identity.parts)
        #expect(PartIdentity.identify(p, job: CAMEngine.generate(p)).parts.map(\.id) == identity.parts.map(\.id))
        // Each part's label point is inside it, clear of its holes; a part in another's hole says whose.
        for part in identity.parts {
            #expect(part.outlines.contains { $0.contains(part.labelPoint) }, "\(part.id) \(part.name)")
            #expect(!part.holes.contains { $0.contains(part.labelPoint) }, "\(part.id) \(part.name)")
            #expect(part.labelRoom > 0)
        }
        let inHoles = identity.parts.filter { $0.insideOf != nil }
        #expect(inHoles.count == 5)
        for part in inHoles {
            let host = try #require(identity.parts.first { $0.id == part.insideOf })
            #expect(host.name.hasPrefix("Frame"), "\(part.name) in \(host.name)")
        }
        #expect(identity.uncounted.map(\.name).sorted() == ["Plaque", "Spare apron"])
    }

    // MARK: Report

    /// The shelf's report and parts list, frozen: each sheet's parts, sizes and counts, the yield and leftover strip,
    /// and the two shapes not counted.
    @Test func theShelfReportAndPartsList() throws {
        let p = try Self.shelf()
        let job = CAMEngine.generate(p)
        let report = NestReport(project: p, job: job, gcodeFile: "Shelf.tap", date: GoldenPostTests.date)
        #expect(report.summaryLine() == "Parts: 19 on 2 sheets (yield \(NestReport.percent(report.totalYield))); not cut out: 1; off the sheet: 1")
        let page = report.page(date: GoldenPostTests.date, timeZone: TimeZone(identifier: "UTC")!)
        #expect(page.contains("<li>Sheet 2: Plaque: drawn but not cut out</li>"))
        #expect(page.contains("<li>Sheet 1: Spare apron: off the sheet</li>"))
        try Self.check(page, golden: "part-labels-shelf-report.html")
        let csv = report.csv()
        #expect(csv.hasPrefix("sheet,id,name,width_in,height_in,area_in2,inside_of,file,status\n"))
        #expect(csv.contains(",Shelf - sheet 1 of 2.tap,cut free\n"))
        try Self.check(csv, golden: "part-labels-shelf-parts.csv")
        // The yield is the counted parts' area, less their through holes, over the sheets'.
        let area = report.parts.reduce(0) { $0 + $1.area }
        let sheets = (0..<2).reduce(0.0) { let s = p.sheetSize($1); return $0 + s.x * s.y }
        #expect(abs(report.totalYield - area / sheets) < 1e-9)
        // The setup sheet carries the same IDs: per-sheet tables, and the IDs on each sheet's map.
        let setup = SetupSheet.html(project: p, job: job, gcodeFile: "Shelf.tap", date: GoldenPostTests.date)
        #expect(setup.contains("<th class=\"num\">Yield</th><th>Leftover strip</th>"))
        for part in report.parts {
            #expect(setup.contains("<tr><td><b>\(part.id)</b></td><td>\(part.name)</td>"), "\(part.id)")
            #expect(setup.contains(">\(part.id)</text>"), "\(part.id)")
        }
        #expect(try L.coverCounts(setup) == [report.sheets[0].parts.count, report.sheets[1].parts.count])
    }

    /// One sheet: IDs "1-nn", and the setup sheet gets its parts section before the tools.
    @Test func oneSheetHasPartsOnItsSetupSheet() throws {
        let p = try L.fixture("one-sheet-parts", make: { try! Self.oneSheetParts() })
        #expect(p.sheetCount == 1)
        let job = CAMEngine.generate(p)
        let report = NestReport(project: p, job: job, gcodeFile: "Shelf.tap", date: GoldenPostTests.date)
        #expect(report.parts.count >= 2)
        #expect(report.parts.allSatisfy { $0.id.hasPrefix("1-") && $0.sheet == 0 })
        let setup = SetupSheet.html(project: p, job: job, gcodeFile: "Shelf.tap", date: GoldenPostTests.date)
        let parts = try #require(setup.range(of: "<h2>Parts</h2>")), tools = try #require(setup.range(of: "<h2>Tools</h2>"))
        #expect(parts.lowerBound < tools.lowerBound)
        #expect(setup.contains(">1-01</text>"))
        // Not on a file that cuts only part of the job.
        let subset = SetupSheet.html(project: p, job: job, date: GoldenPostTests.date, part: ["Assumes the pocket was cut"])
        #expect(!subset.contains("<h2>Parts</h2>"))
    }

    /// Millimetres: sizes in mm, areas in m², the CSV's columns named so.
    @Test func aMetricReportIsInMillimetres() throws {
        let p = try L.fixture("metric-shelf", make: { try! Self.metricShelf() })
        let report = NestReport(project: p, job: CAMEngine.generate(p), date: GoldenPostTests.date)
        #expect(report.csv().hasPrefix("sheet,id,name,width_mm,height_mm,area_m2,inside_of,file,status\n"))
        #expect(report.html().contains(" mm</td>") && report.html().contains(" m²</td>"))
    }

    /// A tiled job: IDs 1-nn over the whole board, each with the tiles it touches and their files.
    @Test func aTiledJobNamesEachPartsTiles() throws {
        let p = try L.fixture("tiled-parts", make: Self.tiledParts)
        let job = CAMEngine.generate(p)
        let layout = try #require(job.tiling?.layout)
        #expect(layout.count >= 2)
        let report = NestReport(project: p, job: job, gcodeFile: "Rungs.tap", date: GoldenPostTests.date)
        let ids = report.parts.map { $0.id }, names = report.parts.map { $0.name }
        #expect(ids == ["1-01", "1-02", "1-03", "1-04", "1-05"])
        #expect(names == (1...5).map { "Rung \($0)" })
        #expect(report.parts.allSatisfy { !$0.tiles.isEmpty })
        #expect(report.parts.contains { $0.tiles.count > 1 }, "a rung across a tile line")
        #expect(report.html().contains("<th>Tiles</th>"))
        // Each row's files are its tiles'.
        for line in report.csv().split(separator: "\n").dropFirst() {
            #expect(line.contains("Rungs - tile "), "\(line)")
        }
    }

    /// A rotary job gets no report.
    @Test func aRotaryJobHasNoReport() throws {
        let p = try L.fixture("rotary-no-report", make: Self.rotaryNoReport)
        let report = NestReport(project: p, job: CAMEngine.generate(p), date: GoldenPostTests.date)
        #expect(report.isRotary && report.parts.isEmpty && report.sheets.isEmpty)
        #expect(report.summaryLine() == "No parts on a rotary job")
        #expect(report.html().isEmpty)
        #expect(!SetupSheet.html(project: p, job: CAMEngine.generate(p), date: GoldenPostTests.date).contains("<h2>Parts</h2>"))
    }

    // MARK: Edge cases

    /// A sheet with nothing on it, and a sheet whose only part isn't counted: no rows, no IDs, still a sheet.
    @Test func emptySheetsAndSheetsOfUncountedParts() throws {
        var p = L.uncutShapes()
        // Sheet 2 keeps only the back, whose toolpath is off; a third sheet is empty.
        p.shapes.removeAll { $0.sheet == 1 && $0.name != "Back" }
        p.operations = p.operations.map { var o = $0; o.shapeIDs.removeAll { id in !p.shapes.contains { $0.id == id } }; return o }
        p.additionalSheets.append(MaterialSheet(width: 24.inch, height: 24.inch))
        let report = NestReport(project: p, job: CAMEngine.generate(p), date: GoldenPostTests.date)
        #expect(report.sheets.count == 3)
        #expect(report.sheets[1].parts.isEmpty && report.sheets[1].uncounted.map(\.name) == ["Back"])
        #expect(report.sheets[2].parts.isEmpty && report.sheets[2].uncounted.isEmpty && report.sheets[2].yield == 0)
        #expect(report.parts.map(\.id) == ["1-01", "1-02", "1-03"])
        #expect(!report.csv().contains("\n3,"))
        #expect(report.sheetHTML(1).isEmpty && report.sheetHTML(2).isEmpty)
        #expect(report.summaryLine().hasPrefix("Parts: 3 on 3 sheets"))
    }

    /// Parts of the same name are counted together and told apart by ID; default names ask to be renamed.
    @Test func duplicateAndDefaultNames() throws {
        let shapes = (0..<4).map { L.rect($0 + 1, $0 < 3 ? "Shelf" : "Rectangle 1", 4, 3, at: 4 + Double($0) * 5, 6) }
        let p = L.job("Shelves", shapes: shapes, ops: [L.cutOut(20, "Cut out", shapes)])
        let report = NestReport(project: p, job: CAMEngine.generate(p), date: GoldenPostTests.date)
        #expect(report.parts.map(\.id) == ["1-01", "1-02", "1-03", "1-04"])
        #expect(Set(report.parts.map(\.id)).count == 4)
        #expect(NestReport.countsText(report.parts) == "Shelf × 3, Rectangle 1 × 1")
        #expect(report.identity.hasDefaultNames)
        #expect(report.html().contains("Rename shapes to name the parts."))
        let named = L.job("Shelves", shapes: Array(shapes.prefix(3)), ops: [L.cutOut(20, "Cut out", Array(shapes.prefix(3)))])
        #expect(!NestReport(project: named, job: CAMEngine.generate(named)).identity.hasDefaultNames)
    }

    /// The leftover strip: past the farthest cut along the sheet's longer side, reported when it's 6 in or more across.
    @Test func theLeftoverStripIsReportedFromSixInches() throws {
        let a = L.rect(1, "Shelf", 4, 3, at: 4, 6), b = L.rect(2, "Shelf", 4, 3, at: 4, 12)
        let p = L.job("Strip", shapes: [a, b], ops: [L.cutOut(20, "Cut out", [a, b])])
        let report = NestReport(project: p, job: CAMEngine.generate(p), date: GoldenPostTests.date)
        let strip = try #require(report.sheets.first?.leftover)
        // The parts end at 6 in (rectangles are placed by their centres) and the 1/4" bit's kerf reaches 1/4" past
        // that: 24 − 6.25 = 17.75 in by the sheet's 24 in.
        #expect(abs(strip.y - 24.inch) < 1e-6)
        #expect(abs(strip.x - (24 - 6.25).inch) < 0.02.inch, "\(strip.x / 25.4)")
        #expect(report.html().contains("leftover strip "))
        // Parts out to within 6 in of the far edge leave no strip worth reporting.
        let c = L.rect(3, "Side", 3, 3, at: 17, 6)
        let q = L.job("Strip", shapes: [a, b, c], ops: [L.cutOut(20, "Cut out", [a, b, c])])
        #expect(NestReport(project: q, job: CAMEngine.generate(q), date: GoldenPostTests.date).sheets.first?.leftover == nil)
    }

    /// More than 99 parts on a sheet: three digits, "1-001" to "1-110", in reading order.
    @Test func moreThan99PartsPadToThreeDigits() throws {
        var shapes: [DesignShape] = []
        for row in 0..<10 { for col in 0..<11 { shapes.append(L.rect(row * 11 + col + 1, "Chip", 1.25, 1.25, at: 1.5 + Double(col) * 2, 1.5 + Double(row) * 2.25)) } }
        let p = L.job("Chips", shapes: shapes, ops: [L.cutOut(500, "Cut out", shapes)])
        let identity = PartIdentity.identify(p, job: CAMEngine.generate(p))
        #expect(identity.parts.count == 110)
        #expect(identity.parts.first?.id == "1-001" && identity.parts.last?.id == "1-110")
        // Front row first, left to right.
        #expect(identity.parts.prefix(11).map(\.shapeIDs) == shapes.prefix(11).map { [$0.id] })
    }

    // MARK: Command line

    /// `post --report`/`--csv` write the report beside the G-code and print its summary; refused with an air cut, a
    /// restart or part of the job, and not written when the G-code isn't.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: CommandLineTests.cli.path)))
    func postWritesTheReportOnlyWithTheGCode() throws {
        let dir = try CommandLineTests.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let project = try Self.unclampedShelf(in: dir)
        let html = dir.appendingPathComponent("report.html").path, csv = dir.appendingPathComponent("parts.csv").path
        let run = try CommandLineTests.run(["post", project, "-o", dir.appendingPathComponent("Shelf.tap").path, "--report", html, "--csv", csv])
        #expect(run.status == 0, "\(run.output)")
        #expect(FileManager.default.fileExists(atPath: html) && FileManager.default.fileExists(atPath: csv))
        var lines = run.output.split(separator: "\n").map(String.init).filter { $0.hasPrefix("Parts: ") }
        // The refusals, each exit 1 with nothing written.
        for extra in [["--air-cut", "1"], ["--restart-toolpath", "2"], ["--group", "Cut"], ["--toolpaths", "1"]] {
            let out = dir.appendingPathComponent("refused.html").path
            let refused = try CommandLineTests.run(["post", project, "-o", dir.appendingPathComponent("r.tap").path, "--report", out] + extra)
            #expect(refused.status == 1, "\(extra): \(refused.output)")
            #expect(!FileManager.default.fileExists(atPath: out))
            lines += refused.output.split(separator: "\n").map(String.init).filter { $0.hasPrefix("--report") }
        }
        // A job with errors writes no G-code, and so no report.
        let demo = dir.appendingPathComponent("frames.nativecam").path
        #expect(try CommandLineTests.run(["demosheets", demo]).status == 0)
        let failed = dir.appendingPathComponent("failed.html").path
        #expect(try CommandLineTests.run(["post", demo, "--report", failed]).status == 1)
        #expect(!FileManager.default.fileExists(atPath: failed))
        // A rotary job: says so, and writes its G-code but no report. (A rotary job that cuts: one with nothing to cut
        // writes no G-code either since #305.)
        let rotary = L.folder.appendingPathComponent("rotary-cuts-no-report.nativecam").path
        let turned = try CommandLineTests.run(["post", rotary, "-o", dir.appendingPathComponent("rot.tap").path, "--report", html + ".rot"])
        #expect(turned.status == 0, "\(turned.output)")
        #expect(!FileManager.default.fileExists(atPath: html + ".rot"))
        lines += turned.output.split(separator: "\n").map(String.init).filter { $0.hasPrefix("No parts") }
        try Self.check(lines.joined(separator: "\n") + "\n", golden: "cli-post-report-summary.txt")
    }
}
