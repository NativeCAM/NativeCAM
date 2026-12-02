import Foundation
import Testing
@testable import CAMCore

/// A job, side, sheet or tile with nothing to cut gets no file, and the job says so plainly (#305, #335).
struct NothingToCutTests {
    /// #305: a two-sided job with nothing on either side has a post, and no files: not "No post processor".
    @Test func aTwoSidedJobWithNothingToCutSaysSo() throws {
        let p = try InvariantSweep.project("flip/keepouts-not-mirrored.nativecam")
        let job = CAMEngine.generate(p)
        let export = try #require(JobExport.files(p, job: job, date: GoldenPostTests.date))
        #expect(export.files.isEmpty)
        #expect(JobExport.nothingToCut(job) == "Nothing to cut on either side, so there's no G-code to save.")
        #expect(job.issues.contains { $0.message == "Two sides, but neither has anything to cut, so Export saves no G-code." })
        #expect(!job.issues.contains { $0.message.contains("Export saves 0 files") })
        // A restart of it is refused for the same reason.
        #expect(throws: Restart.Refusal.self) { try Restart.make(p, job: job, request: Restart.Request(), date: GoldenPostTests.date) }
    }

    /// A one-sided job with every toolpath turned off writes no header-only file.
    @Test func aJobWithNothingEnabledHasNoFile() throws {
        let p = try InvariantSweep.project("nothing-to-cut/nothing-enabled.nativecam")
        let job = CAMEngine.generate(p)
        let export = try #require(JobExport.files(p, job: job, date: GoldenPostTests.date))
        #expect(export.files.isEmpty)
        #expect(JobExport.nothingToCut(job) == "Nothing to cut, so there's no G-code to save.")
        let air = try #require(JobExport.files(p, job: job, airCut: 25, date: GoldenPostTests.date))
        #expect(air.files.isEmpty)
    }

    /// A nested job whose sheets have nothing to cut: no files, and a post.
    @Test func sheetsWithNothingToCutHaveNoFiles() throws {
        var p = Project.demoNestingSheets()
        for i in p.operations.indices { p.operations[i].enabled = false }
        let job = CAMEngine.generate(p)
        let export = try #require(JobExport.files(p, job: job, date: GoldenPostTests.date))
        #expect(export.files.isEmpty)
        #expect(JobExport.nothingToCut(job).hasPrefix("Nothing to cut"))
    }

    /// #335: the last tile has nothing to cut, so it gets no file; the others keep their numbers, the job says which
    /// tile it is in one line, and the setup sheet's page for it says so.
    @Test func anEmptyTileGetsNoFile() throws {
        let p = try InvariantSweep.project("nothing-to-cut/tiled-last-tile-empty.nativecam")
        let job = CAMEngine.generate(p)
        let tiled = try #require(job.tiling)
        #expect(tiled.layout.count == 3)
        #expect(JobExport.emptyTiles(tiled) == [2])
        let export = try #require(JobExport.files(p, job: job, date: GoldenPostTests.date))
        #expect(export.files.map(\.tile) == [0, 1])
        #expect(export.files.map(\.suffix) == [" - tile 1 of 3", " - tile 2 of 3"])
        #expect(export.files.allSatisfy { $0.toolpaths.contains { !$0.isEmpty } })
        let lines = job.issues.filter { $0.message.hasPrefix("Cut in 3 tiles") }.map(\.message)
        #expect(lines.count == 1)
        #expect(lines.first?.contains("Export saves 2 files (tile 3 has nothing to cut, so no file)") == true, "\(lines)")
        let html = SetupSheet.html(project: p, job: job, date: GoldenPostTests.date)
        #expect(html.contains("<h2>Tile 3 of 3</h2>\n<dl>\n<dt>File</dt><dd>Nothing to cut: no file</dd>"))
        // A restart can pick each written file, and no more.
        #expect(throws: Restart.Refusal.self) {
            try Restart.make(p, job: job, request: Restart.Request(file: 2), date: GoldenPostTests.date)
        }
    }

    /// `post` on the command line: a job with nothing to cut is refused with that reason and writes nothing; one whose
    /// errors left it nothing to cut is refused for its errors, never for a missing post.
    @Test func postSaysThereIsNothingToCut() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nothing-to-cut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let empty = InvariantSweep.fixturesRoot.appendingPathComponent("nothing-to-cut/nothing-enabled.nativecam").path
        let run = try CommandLineTests.run(["post", empty, "-o", dir.appendingPathComponent("e.tap").path])
        #expect(run.status == 1)
        #expect(run.output.contains("Nothing to cut, so there's no G-code to save."), "\(run.output)")
        let flip = InvariantSweep.fixturesRoot.appendingPathComponent("flip/keepouts-not-mirrored.nativecam").path
        let two = try CommandLineTests.run(["post", flip, "-o", dir.appendingPathComponent("f.tap").path])
        #expect(two.status == 1)
        #expect(two.output.contains("Not written: the job has 1 error."), "\(two.output)")
        #expect(!two.output.contains("No post processor"), "\(two.output)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    /// The control: every tile cuts, so every tile has its file and nothing is said about empty tiles.
    @Test func everyTileThatCutsGetsAFile() throws {
        let p = try InvariantSweep.project("nothing-to-cut/tiled-every-tile-cuts.nativecam")
        let job = CAMEngine.generate(p)
        let tiled = try #require(job.tiling)
        #expect(JobExport.emptyTiles(tiled).isEmpty)
        let export = try #require(JobExport.files(p, job: job, date: GoldenPostTests.date))
        #expect(export.files.map(\.tile) == Array(0..<tiled.layout.count))
        #expect(!job.issues.contains { $0.message.contains("nothing to cut") })
    }
}
