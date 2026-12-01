import Foundation
import Testing
@testable import CAMCore

/// File ▸ Calibration Programs… saves through the same review as every program export (#234, `ExportReview`): an
/// error blocks the save and nothing is written; warnings have to be acknowledged first. Before, the sheet looked only
/// at errors and saved past warnings without showing them. The machines are in `Fixtures/calibration`.
struct CalibrationExportTests {
    static func machine(_ name: String) throws -> MachineProfile {
        try Project.decode(Data(contentsOf: CalibrationTests.fixtures.appendingPathComponent(name + ".nativecam"))).machine
    }

    static let ladder = Calibration.LadderOptions(tool: ToolLibrary.starter.tool(number: 1)!, material: .hardwood)

    static func files(in dir: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() }

    /// The default Avid machine: all three programs pass every check, so there's nothing to review and all eight files
    /// are written.
    @Test func cleanProgramsSaveStraightAway() throws {
        let export = CalibrationExport(machine: MachineProfile(), timing: .defaults(.inch), rotary: true, ladder: Self.ladder)
        #expect(export.refusals.isEmpty)
        #expect(export.programs.map(\.kind) == [.timing, .rotary, .ladder])
        #expect(export.review.decision == .clear, "\(export.review.sections)")
        #expect(export.what == "the timing suite, the rotary check and the chip-load ladder")
        let dir = try CommandLineTests.folder()
        let result = export.write(to: dir, acknowledged: false)
        #expect(result.problems.isEmpty)
        #expect(result.written.count == 8)
        #expect(try Self.files(in: dir) == result.written.sorted())
    }

    /// The issue's case: the ladder on a Shapeoko 4 on Grbl through gSender warns that whether M6 stops depends on the
    /// sender (`Fixtures/calibration/grbl-m6-ladder.nativecam`). The sheet used to save it without a word; that
    /// warning is now listed under the ladder's file, and the programs are saved only once it's acknowledged.
    @Test func warningsNeedAcknowledging() throws {
        let machine = try Self.catalogueFixture("grbl-m6-ladder", name: "Shapeoko 4 on Grbl via gSender", id: "carbide3d-shapeoko-4-standard",
                                              family: "grbl")
        let export = CalibrationExport(machine: machine, timing: nil, rotary: false, ladder: Self.ladder)
        let review = export.review
        #expect(review.decision == .needsAcknowledgement)
        #expect(review.errorCount == 0 && review.warningCount >= 1)
        let items = review.sections.flatMap(\.items)
        #expect(items.contains { $0.severity == .warning && $0.message.contains("M6") && $0.file?.contains("calibration-ladder") == true },
                "\(items)")

        let dir = try CommandLineTests.folder()
        let refused = export.write(to: dir, acknowledged: false)
        #expect(refused.written.isEmpty && refused.problems.contains { $0.contains("acknowledged") })
        #expect(try Self.files(in: dir).isEmpty, "nothing written before the warnings are acknowledged")
        let saved = export.write(to: dir, acknowledged: true)
        #expect(saved.problems.isEmpty)
        let ladder = try #require(export.programs.first)
        #expect(saved.written == [ladder.fileName, "calibration-ladder.html"], "\(saved.written)")
    }

    /// A program that can't be made (the 24" timing window on a 12" machine) is an error: nothing is saved, not even
    /// the ladder that could be, however the review is answered.
    @Test func aRefusalBlocksTheSave() throws {
        let export = CalibrationExport(machine: try Self.machine("small-machine"), timing: .defaults(.inch), rotary: false, ladder: Self.ladder)
        #expect(export.refusals.count == 1 && export.refusals[0].hasPrefix("Timing suite"))
        #expect(export.programs.map(\.kind) == [.ladder])
        #expect(export.what == "the calibration programs")
        #expect(export.review.decision == .blocked)
        #expect(!export.review.allowsExport(acknowledged: true))
        let dir = try CommandLineTests.folder()
        let result = export.write(to: dir, acknowledged: true)
        #expect(result.written.isEmpty && result.problems.contains { $0.contains("error") })
        #expect(try Self.files(in: dir).isEmpty)
    }

    /// A program made but failing its checks is an error too: the ladder on a 25 mm Z axis spans more Z than the machine
    /// has, even fitted to it with the bit out 20 mm (`Fixtures/calibration/z-far-too-short.nativecam`).
    @Test func failedChecksBlockTheSave() throws {
        let url = CalibrationTests.fixtures.appendingPathComponent("z-far-too-short.nativecam")
        let machine = try Project.decode(Data(contentsOf: url)).machine
        let export = CalibrationExport(machine: machine, timing: nil, rotary: false, ladder: Self.ladder)
        #expect(export.refusals.isEmpty)
        let ladder = try #require(export.programs.first)
        #expect(!ladder.passedChecks)
        let review = export.review
        #expect(review.decision == .blocked)
        #expect(review.sections.flatMap(\.items).contains { $0.severity == .error && $0.message.contains("Z travel") })
        let dir = try CommandLineTests.folder()
        #expect(export.write(to: dir, acknowledged: true).written.isEmpty)
        #expect(try Self.files(in: dir).isEmpty)
    }

    /// The ladder on a 55 mm Z axis (`Fixtures/calibration/short-z-ladder.nativecam`), which failed its Z-travel check
    /// with the 1/4" bit out 1-1/2" (#253), is fitted to it and saved; the stickout it expects is in its setup.
    @Test func aShortZLadderIsFittedAndSaved() throws {
        let machine = try Self.catalogueFixture("short-z-ladder", name: "Short Z axis, 55 mm (FoxAlien 4040-XE)", id: "foxalien-4040-xe")
        let export = CalibrationExport(machine: machine, timing: nil, rotary: false, ladder: Self.ladder)
        let ladder = try #require(export.programs.first)
        #expect(ladder.passedChecks)
        #expect(ladder.setup.contains { $0.contains("stick out 32 mm") }, "\(ladder.setup)")
        #expect(export.review.decision != .blocked)
        let dir = try CommandLineTests.folder()
        #expect(!export.write(to: dir, acknowledged: true).written.isEmpty)
    }

    /// A catalogue machine (on its `family` controller, else its default) saved as a project in `Fixtures/calibration`,
    /// written in update mode only when it's missing.
    static func catalogueFixture(_ file: String, name: String, id: String, family: String? = nil) throws -> MachineProfile {
        let url = CalibrationTests.fixtures.appendingPathComponent(file + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            var p = Project(name: name)
            let entry = try #require(MachineCatalogue.builtIn.entries.first { $0.id == id })
            p.machine = entry.profile(controller: entry.controllers.first { $0.family == family })
            try p.encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url)).machine
    }
}
