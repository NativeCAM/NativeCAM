import Foundation
import Testing
@testable import CAMCore

/// #404: a gouge made by a toolpath cutting to its own design, below another toolpath's design, is worded as a design
/// conflict naming both. It stays a gouge, so `--fail-on-gouge` still exits 1.
struct DesignConflictTests {
    /// A 1-1/2" roundover round a panel, then a correct 3 mm profile round it: the roundover cuts below the profile's part.
    @Test func aRoundoverBelowAProfilesPartIsADesignConflict() throws {
        let flat = try DeviationTests.compare(try RotaryDeviationTests.copy("deviation/edge-roundover-then-profile-2d"))
        let wrapped = try RotaryDeviationTests.compare(try RotaryDeviationTests.copy("deviation/wrapped/edge-roundover-then-profile"))
        for (name, report) in [("flat", flat.report), ("wrapped", wrapped.report)] {
            let g = try #require(report.gouges.first, "\(name): \(report.lines(units: .mm))")
            #expect(report.hasGouge && g.toolpath == "Roundover" && g.conflict == "Cut out panel", "\(name): \(g)")
            let text = report.lines(units: .mm).joined(separator: "\n")
            #expect(text.contains("a design conflict, \"Roundover\" cuts to its own design here, below what \"Cut out panel\" designs"),
                    "\(name): \(text)")
        }
    }

    /// A gouge a toolpath makes below its own design isn't a conflict: the panel cut at a −0.5 mm allowance, flat and
    /// wrapped, and the edge profile run too deep.
    @Test func aGougeBelowItsOwnDesignIsNotAConflict() throws {
        let wrapped = try RotaryDeviationTests.compare(try RotaryDeviationTests.copy("deviation/wrapped/panel-cut-into"))
        let flat = try DeviationTests.compare(try RotaryDeviationTests.copy("deviation/overcut-2d"))
        for (name, report) in [("wrapped", wrapped.report), ("flat", flat.report)] {
            let g = try #require(report.gouges.first, "\(name): \(report.lines(units: .mm))")
            #expect(g.conflict == nil && !report.gouges.contains { $0.conflict != nil }, "\(name): \(report.gouges)")
        }
    }

    /// The command line: a conflict still fails `--fail-on-gouge`, and the JSON names the other toolpath.
    @Test func theCommandLineStillFailsOnAConflict() throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("design-conflict-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let t = try CLIImportTests.run(["sim", "deviation/edge-roundover-then-profile-2d.nativecam", "--deviation", "--fail-on-gouge",
                                        "--deviation-report", "<out>/r.json"], out: out)
        #expect(t.status == 1 && t.text.contains("a design conflict"), "\(t.text)")
        let json = try String(contentsOf: out.appendingPathComponent("r.json"), encoding: .utf8)
        #expect(json.contains("\"conflict\"") && json.contains("Cut out panel"), "\(json)")
    }
}
