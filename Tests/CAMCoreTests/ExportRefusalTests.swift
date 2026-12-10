import Foundation
import Testing
@testable import CAMCore

/// #410: every G-code export of a job refuses exactly when plain `post` does. A restart (from the first toolpath, a
/// middle one or a line, air cut or not), part of the job (`--toolpaths`, `--group`) and an air cut of a job with a
/// toolpath error exit 1 and write nothing, and the app's restart review blocks it. Run through `nativecam-cli` as a
/// user runs it, numbering toolpaths from 1.
struct ExportRefusalTests {
    static let fixtures = GoldenPostTests.fixtures
    static var cliBuilt: Bool { FileManager.default.isExecutableFile(atPath: CommandLineTests.cli.path) }

    /// The ways to write part or all of a job, as `post` arguments.
    static let exports: [[String]] = [
        [],
        ["--restart-toolpath", "1"],
        ["--restart-toolpath", "2"],
        ["--restart-toolpath", "2", "--restart-pass", "1"],
        ["--restart-line", "20"],
        ["--restart-toolpath", "1", "--air-cut", "1"],
        ["--restart-toolpath", "2", "--restart-exact", "--restart-no-stop"],
        ["--toolpaths", "1"],
        ["--toolpaths", "2"],
        ["--group", "Both"],
        ["--air-cut", "1"],
    ]

    /// A copy of `fixture` in a fresh folder, with its first two toolpaths in a group called “Both”.
    static func copy(_ fixture: String, change: (inout Project) -> Void = { _ in }) throws -> (dir: URL, project: String) {
        var p = try Project.decode(Data(contentsOf: fixtures.appendingPathComponent(fixture + ".nativecam")))
        let group = ToolpathGroup(name: "Both")
        p.toolpathGroups = [group]
        for i in p.operations.indices.prefix(2) { p.operations[i].groupID = group.id }
        change(&p)
        let dir = try CommandLineTests.folder()
        let url = dir.appendingPathComponent("job.nativecam")
        try p.encoded().write(to: url)
        return (dir, url.path)
    }

    static func written(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0 != "job.nativecam" }.sorted()
    }

    /// Refused by `post`: a V-bit chamfer into a drawn part (flat and wrapped, #405), a profile into one (#190), a
    /// roundover into a cut-out part (#399), and a V-carve refused with no moves before a cut-out (#401, whose restart
    /// renumbered the toolpaths after it), and an engraving on a 3D model buried past the bit's stickout (#170). Every export exits 1 with post's message, and nothing is written.
    @Test(.enabled(if: cliBuilt), arguments: ["chamfer-parts/vbit-into-part-3", "chamfer-parts/vbit-into-part-3-wrapped",
                                             "drawn-parts/profile-into-drawn-part", "edge-profile/roundover-into-cut-out-part-20",
                                             "restart/refused-vcarve-then-cut-out", "project-onto-model/buried-past-stickout"])
    func everyExportOfARefusedJobIsRefused(_ fixture: String) throws {
        let (dir, project) = try Self.copy(fixture)
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("job.tap").path
        for args in Self.exports {
            let run = try CommandLineTests.run(["post", project, "-o", out] + args)
            #expect(run.status == 1, "\(fixture) \(args): \(run.output)")
            #expect(run.output.contains("Not written: the job has"), "\(fixture) \(args): \(run.output)")
            #expect(try Self.written(dir).isEmpty, "\(fixture) \(args)")
        }
    }

    /// fp4d (#411), which posts: every export is written, from the first toolpath and the second, in inch on Mach4 and
    /// in mm on Grbl and OpenSBP (one file per tool there).
    @Test(.enabled(if: cliBuilt), arguments: ["mach4", "grbl", "openSBP"])
    func everyExportOfAGoodJobIsWritten(_ family: String) throws {
        let (dir, project) = try Self.copy("drawn-parts/sign-border-inside-roundover") { p in
            guard family != "mach4" else { return }
            p.machine = p.machine.onController(family)
            p.machine.outputUnits = .mm
        }
        defer { try? FileManager.default.removeItem(at: dir) }
        for (n, given) in Self.exports.enumerated() {
            // Grbl and OpenSBP can't stop for a tool change, so each tool has its own file: toolpath 2 is file 2's first.
            var args = given
            if family != "mach4", let i = args.firstIndex(of: "--restart-toolpath"), args[i + 1] == "2" {
                args[i + 1] = "1"
                args += ["--restart-file", "2"]
            }
            let sub = dir.appendingPathComponent("\(n)")
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            let run = try CommandLineTests.run(["post", project, "-o", sub.appendingPathComponent("job.tap").path] + args)
            #expect(run.status == 0, "\(family) \(args): \(run.output)")
            #expect(!(try FileManager.default.contentsOfDirectory(atPath: sub.path)).isEmpty, "\(family) \(args)")
        }
    }

    /// `--force` stays the human's call on a restart as on `post`: it writes the restart, saying why. (Agents never pass
    /// it; this pins that the refusal above isn't a new kind that nothing overrides.)
    @Test(.enabled(if: cliBuilt))
    func forceStillWritesARestartAsItWritesPost() throws {
        let (dir, project) = try Self.copy("chamfer-parts/vbit-into-part-3")
        defer { try? FileManager.default.removeItem(at: dir) }
        let run = try CommandLineTests.run(["post", project, "-o", dir.appendingPathComponent("job.tap").path, "--restart-toolpath", "2", "--force"])
        #expect(run.status == 0, "\(run.output)")
        #expect(run.output.contains("Writing it anyway (--force): the job has 2 errors."), "\(run.output)")
        #expect(try Self.written(dir).count == 1)
    }

    /// The app's Export Restart reviews the job's checks scoped to the toolpaths the restart cuts, as `saveRestart` does:
    /// a restart at the Recess, after the refused Chamfer, is still blocked by the Chamfer's error. So are part of the job
    /// without the Chamfer, and the whole job.
    @Test func theAppsRestartReviewBlocksARefusedJob() throws {
        let p = try Project.decode(Data(contentsOf: Self.fixtures.appendingPathComponent("chamfer-parts/vbit-into-part-3.nativecam")))
        let job = CAMEngine.generate(p)
        #expect(job.hasErrors)
        let recess = try #require(p.operations.first { $0.name == "Recess" })
        for scope: Set<UUID>? in [[recess.id], nil] {
            let review = ExportReview(jobIssues: job.issues, fileIssues: [], operations: p.operations, scope: scope)
            #expect(review.decision == .blocked)
            #expect(!review.allowsExport(acknowledged: true))
        }
    }
}
