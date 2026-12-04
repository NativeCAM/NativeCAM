import Foundation
import Testing
@testable import CAMCore

/// Every note that says one toolpath relies on another prints in the setup sheet's “Depends on other toolpaths” section, whatever its severity and
/// on every layout (#374): since #372 the first roughing's dropped-spot message is an info note, and the sheet left all
/// info out, so the printed sheet no longer said it relies on the rest roughing after it. The sweep holds every fixture
/// to it (`sheet-depends`); these pin the section on each layout with goldens in `Fixtures/sheet-depends-on`.
struct SheetDependsOnTests {
    static let folder = GoldenPostTests.fixtures.appendingPathComponent("sheet-depends-on")

    /// Loads a fixture from `Fixtures/sheet-depends-on`. Update mode writes a missing one from `make`, but never replaces one.
    static func fixture(_ name: String, make: () throws -> Project) throws -> Project {
        let url = folder.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    /// Checks `html` against the golden `name` in `Fixtures/sheet-depends-on`; update mode writes it.
    static func check(_ html: String, golden name: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let actual = Data(FlipCatalogTests.pinned(html).utf8)
        let url = folder.appendingPathComponent(name)
        if GoldenPostTests.updating {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if (try? Data(contentsOf: url)) != actual { try actual.write(to: url) }
            return
        }
        guard let expected = try? Data(contentsOf: url) else {
            Issue.record("No golden file sheet-depends-on/\(name). Run with NATIVECAM_UPDATE_GOLDENS=1 to create it.", sourceLocation: sourceLocation)
            return
        }
        guard expected != actual else { return }
        try FileManager.default.createDirectory(at: GoldenPostTests.actualOutput, withIntermediateDirectories: true)
        let saved = GoldenPostTests.actualOutput.appendingPathComponent("sheet-depends-on-" + name)
        try actual.write(to: saved)
        let e = String(decoding: expected, as: UTF8.self).components(separatedBy: "\n")
        let a = String(decoding: actual, as: UTF8.self).components(separatedBy: "\n")
        let i = (0..<min(e.count, a.count)).first { e[$0] != a[$0] } ?? min(e.count, a.count)
        Issue.record(Comment(rawValue: "sheet-depends-on/\(name) changed at line \(i + 1): expected “\(i < e.count ? e[i] : "end")”, got "
            + "“\(i < a.count ? a[i] : "end")”. New output: \(saved.path)."), sourceLocation: sourceLocation)
    }

    /// The sheet's “Depends on other toolpaths” section, from its heading to the end of its list; nil without one.
    static func runOrder(_ html: String) -> String? {
        html.components(separatedBy: "<h2>Depends on other toolpaths</h2>").dropFirst().first?.components(separatedBy: "</ul>").first
    }

    static func sheet(_ p: Project, job: JobResult? = nil) -> String {
        SetupSheet.html(project: p, job: job ?? CAMEngine.generate(p), gcodeFile: "Job.tap", date: GoldenPostTests.date)
    }

    /// A 1/4" pocket and a 1/8" rest pocket after it on `shapeIDs`: the rest says it cuts only what the pocket left.
    static func withRestPocket(_ p: Project, on shapeIDs: [UUID], depth: Double, id: (Int) -> UUID) -> Project {
        var p = p
        let quarter = ToolLibrary.starter.tool(number: 1)!, eighth = ToolLibrary.starter.tool(number: 2)!
        p.operations.insert(contentsOf: [
            CAMOperation(id: id(1), name: "Pocket 1/4\"", kind: .pocket(PocketParams(depth: DepthSettings(cutDepth: depth))),
                         shapeIDs: shapeIDs, tool: quarter),
            CAMOperation(id: id(2), name: "Rest 1/8\"", kind: .pocket(PocketParams(depth: DepthSettings(cutDepth: depth), restFromEarlier: true)),
                         shapeIDs: shapeIDs, tool: eighth),
        ], at: 0)
        return p
    }

    // MARK: One side

    /// The #374 case: the 1/4" roughing's dropped-spot note is info since #372, and the sheet says the roughing relies
    /// on the rest roughing after it.
    @Test func theDroppedSpotNotePrintsWithTheRestRoughingItReliesOn() throws {
        let p = try InvariantSweep.project("rough3d-dropped/trench-rest.nativecam")
        let job = CAMEngine.generate(p)
        let note = try #require(job.issues.first { (i: JobIssue) in i.message.contains("doesn't fit at every layer") })
        #expect(note.severity == .info && note.dependsOn == "Rest roughing", "\(note)")
        let html = Self.sheet(p, job: job)
        let section = try #require(Self.runOrder(html))
        #expect(section.contains("Rough the trench: " + SetupSheet.esc(note.message) + " <b>Depends on Rest roughing</b>."), "\(section)")
        try Self.check(html, golden: "trench-rest-setup.html")
    }

    /// A rest pocket relies on the larger pocket before it.
    @Test func aRestPocketPrintsWithThePocketItRestsOn() throws {
        let p = try InvariantSweep.project("toolpath-groups/rest-across-groups.nativecam")
        let job = CAMEngine.generate(p)
        let note = try #require(job.issues.first { $0.operation == "Rest 1/8\"" && $0.dependsOn != nil })
        #expect(note.message == "Cuts only what “Pocket 1/4\"” left, so “Pocket 1/4\"” has to run first.", "\(note.message)")
        #expect(note.dependsOn == "Pocket 1/4\"")
        #expect(try #require(Self.runOrder(Self.sheet(p, job: job))).contains("<b>Depends on Pocket 1/4&quot;</b>"))
    }

    /// 3D toolpaths leave strips for a cut-out's tabs: they rely on that cut-out to free the part.
    @Test func stripsUnderTabsPrintWithTheCutOut() throws {
        let p = try InvariantSweep.project("projects/3d-tabs-v30.nativecam")
        let html = Self.sheet(p)
        let section = try #require(Self.runOrder(html))
        #expect(section.contains("Rough medallion: Leaves a strip under each of the 3 tabs"), "\(section)")
        #expect(section.components(separatedBy: "<b>Depends on Cut out medallion</b>").count - 1 == 2, "\(section)")
        try Self.check(html, golden: "3d-tabs-setup.html")
    }

    /// A from-model cut-out leaves out the holes a through-drill cuts (#346): it relies on that drilling. Silent before.
    @Test func aCutOutLeavingDrilledHolesPrintsWithTheDrill() throws {
        let p = try InvariantSweep.project("projects/from-model-drilled-holes-346.nativecam")
        let job = CAMEngine.generate(p)
        let note = try #require(job.issues.first { $0.operation == "Cut out Block" && $0.dependsOn != nil })
        #expect(note.severity == .info)
        #expect(note.message.hasPrefix("Leaves out the through hole “Bore holes Ø7.961 mm through” cuts"), "\(note.message)")
        // The toolpath, not "drilling": it may bore (#383).
        #expect(note.message.hasSuffix("so that toolpath must run too."), "\(note.message)")
        #expect(note.dependsOn == "Bore holes Ø7.961 mm through")
        #expect(try #require(Self.runOrder(Self.sheet(p, job: job))).contains("<b>Depends on Bore holes Ø7.961 mm through</b>"))
    }

    /// A V-carve's detail pass, held where the detail bit's V can't reach, relies on the main pass.
    @Test func aDetailPassPrintsWithTheMainPass() throws {
        let p = try InvariantSweep.project("vcarve-detail/shallow-v.nativecam")
        let section = try #require(Self.runOrder(Self.sheet(p)))
        #expect(section.contains("V-carve sign – detail: The detail bit's V is"), "\(section)")
        #expect(section.contains("<b>Depends on V-carve sign</b>"))
    }

    /// A job with no dependency prints no such section.
    @Test func aJobWithNoDependencyHasNoSection() {
        #expect(Self.runOrder(Self.sheet(.demoSign())) == nil)
    }

    // MARK: Every layout

    /// Two sides: side B's cut through where side A cut through relies on side A, and prints on the cover.
    @Test func twoSidesPrintTheDependenciesOnTheCover() throws {
        let p = try InvariantSweep.project("flip/meet-through-holes.nativecam")
        let job = CAMEngine.generate(p)
        #expect(job.sides != nil)
        let html = Self.sheet(p, job: job)
        let cover = try #require(html.components(separatedBy: "<section class=\"tile\">").first)
        let section = try #require(Self.runOrder(cover))
        #expect(section.contains("Back hole: Side B: cuts through where side A's “Front hole” cut through"), "\(section)")
        #expect(section.contains("<b>Depends on side A's “Front hole”</b>"), "\(section)")
        try Self.check(html, golden: "flip-meet-through-holes-setup.html")
    }

    static func flipID(_ n: Int) -> UUID { UUID(uuidString: String(format: "374F0000-0000-4000-8001-%012d", n))! }

    /// Two sides, with the dependency inside one side: a rest pocket on side B, after a larger pocket there, prints on the
    /// cover with the "Side B:" its message gets. From `projects/flip-shelf-v33b` with a square recess on side B.
    @Test func aDependencyInsideOneSidePrintsOnTheCover() throws {
        let p = try Self.fixture("two-sided-rest-pocket") {
            var base = try InvariantSweep.project("projects/flip-shelf-v33b.nativecam")
            var recess = DesignShape(id: Self.flipID(10), name: "Recess", kind: .rectangle(width: 60, height: 40, cornerRadius: 0),
                                     position: Vec2(400, 150))
            recess.side = .b
            base.shapes.append(recess)
            var p = Self.withRestPocket(base, on: [recess.id], depth: 6, id: Self.flipID)
            for i in 0..<2 { p.operations[i].side = .b }
            p.name = "Two sides with a rest pocket on side B"
            return p
        }
        let job = CAMEngine.generate(p)
        #expect(job.sides != nil)
        let note = try #require(job.issues.first { $0.operation == "Rest 1/8\"" && $0.dependsOn != nil })
        #expect(note.message.hasPrefix("Side B: Cuts only what “Pocket 1/4\"” left"), "\(note.message)")
        let html = Self.sheet(p, job: job)
        let cover = try #require(html.components(separatedBy: "<section class=\"tile\">").first)
        let section = try #require(Self.runOrder(cover))
        #expect(section.contains("Rest 1/8&quot;: Side B: Cuts only what “Pocket 1/4&quot;” left"), "\(section)")
        #expect(section.contains("<b>Depends on Pocket 1/4&quot;</b>"))
        try Self.check(html, golden: "two-sided-rest-pocket-setup.html")
    }

    static func nestID(_ n: Int) -> UUID { UUID(uuidString: String(format: "374D0000-0000-4000-8001-%012d", n))! }

    /// Nested sheets: a rest pocket on the shelf's hand hold prints on the cover, once. From
    /// `projects/nesting-multisheet-v16` without its clamps (whose collet-nut errors aren't this test's), with the hand hold's
    /// corners squared.
    @Test func nestedSheetsPrintTheDependenciesOnTheCover() throws {
        let p = try Self.fixture("nested-rest-pocket") {
            var base = try InvariantSweep.project("projects/nesting-multisheet-v16.nativecam")
            base.shapes.removeAll { $0.name.hasPrefix("Clamp") }
            let i = try #require(base.shapes.firstIndex { $0.name == "Hand hold" })
            // Square corners, so the 1/8" rest pocket has corners to clean up after the 1/4" pocket.
            base.shapes[i].kind = .rectangle(width: 4.inch, height: 1.inch, cornerRadius: 0)
            let hold = base.shapes[i].id
            var p = Self.withRestPocket(base, on: [hold], depth: 0.25.inch, id: Self.nestID)
            p.name = "Nested sheets with a rest pocket"
            return p
        }
        let job = CAMEngine.generate(p)
        #expect(job.sheets != nil)
        let html = Self.sheet(p, job: job)
        let cover = try #require(html.components(separatedBy: "<section class=\"tile\">").first)
        let section = try #require(Self.runOrder(cover))
        #expect(section.components(separatedBy: "<b>Depends on Pocket 1/4&quot;</b>").count - 1 == 1, "\(section)")
        #expect(html.components(separatedBy: "<h2>Depends on other toolpaths</h2>").count - 1 == 1)
        try Self.check(html, golden: "nested-rest-pocket-setup.html")
    }

    static func tileID(_ n: Int) -> UUID { UUID(uuidString: String(format: "374E0000-0000-4000-8001-%012d", n))! }

    /// Tiles: a rest pocket on the slot prints in the job's section, before the tile pages.
    @Test func tilesPrintTheDependencies() throws {
        let p = try Self.fixture("tiled-rest-pocket") {
            let tiled = try InvariantSweep.project("projects/tiled-v9.nativecam")
            let slot = try #require(tiled.operations.first { $0.name == "Slot" }).shapeIDs
            var p = Self.withRestPocket(tiled, on: slot, depth: 0.125.inch, id: Self.tileID)
            p.name = "Tiles with a rest pocket"
            return p
        }
        let job = CAMEngine.generate(p)
        #expect(job.tiling != nil)
        let html = Self.sheet(p, job: job)
        let section = try #require(Self.runOrder(html))
        #expect(section.contains("Rest 1/8&quot;: Cuts only what “Pocket 1/4&quot;” left"), "\(section)")
        #expect(html.components(separatedBy: "<h2>Depends on other toolpaths</h2>").count - 1 == 1)
        try Self.check(html, golden: "tiled-rest-pocket-setup.html")
    }

    /// A file that cuts part of the job lists what it assumes was already cut, with the Depends on marker.
    @Test func aPartFilePrintsWhatItAssumesWasCut() {
        let checks = [GCodeCheck.Issue(.info, "This file assumes these were already cut: “Pocket”.", dependsOn: "“Pocket”")]
        let html = SetupSheet.runOrder([], checks: checks)
        #expect(html.contains("G-code: This file assumes these were already cut: “Pocket”. <b>Depends on “Pocket”</b>."), "\(html)")
    }

    // MARK: Files for part of the job (#383)

    /// The setup sheet of a file for part of the job, as Export Group… and `post --group` / `--toolpaths` write it.
    static func partSheet(_ p: Project, _ request: JobSubset.Request) throws -> String {
        let out = try JobSubset.make(p, request: request, date: GoldenPostTests.date)
        return SetupSheet.html(project: out.project, job: out.job, gcodeFile: "Part.tap", checks: out.issues,
                               date: GoldenPostTests.date, part: out.setupSheetLines)
    }

    static func group(_ name: String, in p: Project) throws -> JobSubset.Request {
        let id = try #require(p.toolpathGroups.first { $0.name == name }).id
        return try #require(JobSubset.Request.group(id, in: p))
    }

    static func ops(_ names: [String], in p: Project) -> JobSubset.Request {
        .toolpaths(Set(p.operations.filter { names.contains($0.name) }.map(\.id)), in: p)
    }

    /// `toolpath-groups/rest-across-groups`: group “Rough” is the 1/4" pocket, group “Rest” the 1/8" rest pocket that
    /// relies on it and a deeper 1/4" pocket.
    static let groups = "toolpath-groups/rest-across-groups.nativecam"

    /// The rest pocket's file says the pocket it relies on is in another file, cut first.
    @Test func aPartFileSaysWhereTheToolpathItReliesOnIs() throws {
        let p = try InvariantSweep.project(Self.groups)
        let html = try Self.partSheet(p, Self.group("Rest", in: p))
        let section = try #require(Self.runOrder(html))
        #expect(section.contains("Rest 1/8&quot;: Cuts only what “Pocket 1/4&quot;” left, so “Pocket 1/4&quot;” has to run first. "
            + "<b>Depends on Pocket 1/4&quot; (in another file: cut it first)</b>."), "\(section)")
        try Self.check(html, golden: "part-rest-group-setup.html")
    }

    /// The pocket's file says a toolpath in another file relies on it, and to run this file first.
    @Test func aPartFileSaysWhatAnotherFileReliesOnInIt() throws {
        let p = try InvariantSweep.project(Self.groups)
        let html = try Self.partSheet(p, Self.group("Rough", in: p))
        let section = try #require(Self.runOrder(html))
        #expect(section.contains("Rest 1/8&quot; (in another file): Cuts only what “Pocket 1/4&quot;” left"), "\(section)")
        #expect(section.contains("<b>Depends on Pocket 1/4&quot; in this file: run this file first</b>."), "\(section)")
        #expect(section.components(separatedBy: "<li").count - 1 == 1, "\(section)")
        try Self.check(html, golden: "part-rough-group-setup.html")
    }

    /// A file with neither toolpath of a dependency doesn't list it (Lettering's sheet showed Plaque corners' note).
    @Test func aPartFileLeavesOutOtherFilesDependencies() throws {
        let p = try InvariantSweep.project(Self.groups)
        let html = try Self.partSheet(p, Self.ops(["Deepen 1/4\""], in: p))
        #expect(!html.contains("Cuts only what"), "\(Self.runOrder(html) ?? "")")
        // The whole job's sheet still lists it.
        #expect(try #require(Self.runOrder(Self.sheet(p))).contains("Rest 1/8&quot;: Cuts only what"))
    }

    /// The order follows the job: a 3D roughing leaving strips relies on the cut-out after it, so each file says the
    /// other runs after (the roughing's file) or that this one runs after (the cut-out's).
    @Test func aPartFileSaysWhichFileRunsFirst() throws {
        let p = try InvariantSweep.project("projects/3d-tabs-v30.nativecam")
        let rough = try #require(Self.runOrder(Self.partSheet(p, Self.ops(["Rough medallion"], in: p))))
        #expect(rough.contains("Rough medallion: Leaves a strip under each of the 3 tabs"), "\(rough)")
        #expect(rough.contains("<b>Depends on Cut out medallion (in another file: cut it after this file)</b>."), "\(rough)")
        #expect(!rough.contains("Finish medallion"), "\(rough)")
        let html = try Self.partSheet(p, Self.ops(["Cut out medallion"], in: p))
        let cut = try #require(Self.runOrder(html))
        #expect(cut.contains("Rough medallion (in another file): Leaves a strip"), "\(cut)")
        #expect(cut.contains("<b>Depends on Cut out medallion in this file: run this file after the one with Rough medallion</b>."), "\(cut)")
        #expect(cut.contains("Finish medallion (in another file): Leaves a strip"), "\(cut)")
        try Self.check(html, golden: "part-cut-out-setup.html")
    }
}
