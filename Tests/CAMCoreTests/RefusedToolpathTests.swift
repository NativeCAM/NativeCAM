import Foundation
import Testing
@testable import CAMCore

/// #401: a setting a toolpath can't cut is an error, so `post` refuses the job rather than writing it without that
/// toolpath. Before, the refusal was a warning and the file was written with the toolpath silently missing.
struct RefusedToolpathTests {
    /// The issue's case: a form-bit chamfer on both sides of a slot's bottom edge, beside a pocket that cuts. `post`
    /// refuses (exit 1) and writes nothing.
    @Test func postRefusesAJobWithARefusedChamfer() throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("refused-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let t = try CLIImportTests.run(["post", "deviation/wrapped/chamfer-form-bottom-both.nativecam", "-o", "<out>/x.tap"], out: out)
        #expect(t.status == 1 && t.text.contains("[error] Cove both: A form bit can't rise on both sides"), "\(t.text)")
        #expect(!FileManager.default.fileExists(atPath: out.appendingPathComponent("x.tap").path))
    }

    /// A V-carve whose start depth is past the bit's cutting length.
    @Test func aVCarveStartedPastTheBitIsAnError() throws {
        var p = try RotaryDeviationTests.copy("deviation/sign-2d")
        let k = try #require(p.operations.firstIndex { if case .vcarve = $0.kind { true } else { false } })
        guard case var .vcarve(v) = p.operations[k].kind else { return }
        v.startDepth = p.operations[k].tool.fluteLength + 5
        p.operations[k].kind = .vcarve(v)
        let job = CAMEngine.generate(p)
        let tp = try #require(job.toolpaths.first { $0.id == p.operations[k].id })
        #expect(tp.motions.isEmpty && tp.errors?.contains { $0.contains("start depth is deeper") } == true && job.hasErrors,
                "\(job.issues)")
    }

    /// Pencil cleanup with a flat end mill.
    @Test func pencilCleanupWithoutABallIsAnError() throws {
        var p = try RotaryDeviationTests.copy("deviation/relief")
        let k = try #require(p.operations.firstIndex { $0.name == "Finish relief" })
        guard case var .finish3D(f) = p.operations[k].kind else { return }
        f.strategy = .pencil
        p.operations[k].kind = .finish3D(f)
        p.operations[k].tool = try #require(p.operations.first { $0.name == "Rough relief" }).tool
        let job = CAMEngine.generate(p)
        let tp = try #require(job.toolpaths.first { $0.name == "Finish relief" })
        #expect(tp.errors?.contains { $0.contains("Pencil cleanup needs a ball-nose bit") } == true && job.hasErrors, "\(job.issues)")
    }
}
