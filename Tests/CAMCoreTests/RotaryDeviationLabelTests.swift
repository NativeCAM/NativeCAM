import Foundation
import Testing
@testable import CAMCore

/// #355: round the blank, the deviation map says what it compared with (a Turned Profile is its own design, not a
/// model), and `--against allowance` never grows a Turned Profile: its finish always runs with its roughing, so the
/// simulated stock is finished and the allowance would read as a gouge all along it.
@Suite struct RotaryDeviationLabelTests {
    static func fixture(_ name: String) throws -> Project {
        try Project.decode(Data(contentsOf: GoldenPostTests.fixtures.appendingPathComponent("deviation/rotary/\(name).nativecam")))
    }

    /// Each design compared is named, the summary's first line in words.
    @Test(arguments: [
        ("baluster", "turned profile", "Deviation vs the turned profile on"),
        ("table-leg", "turned profile", "Deviation vs the turned profile on"),
        ("baluster-round-40", "turned profile and rounding", "Deviation vs the turned profile and the rounding's diameter on"),
        ("pawn-round-30", "model and rounding", "Deviation vs model and the rounding's diameter on"),
        ("pawn-rounding-only", "rounding", "Deviation vs the rounding's diameter on"),
    ])
    func theReportNamesWhatItComparedWith(_ name: String, _ against: String, _ line: String) throws {
        let c = try RotaryDeviationTests.compare(try Self.fixture(name))
        #expect(c.report.against == against, "\(name): \(c.report.against)")
        let first = c.report.lines(units: .inch)[0]
        #expect(first.hasPrefix(line), "\(name): \(first)")
        let json = String(decoding: try c.report.json(), as: UTF8.self)
        #expect(json.contains("\"against\" : \"\(against)\"") || json.contains("\"against\":\"\(against)\""), "\(name): \(json.prefix(200))")
    }

    /// A job whose only roughing is a Turned Profile's has no allowance to compare with: refused, and the refusal says why.
    @Test func aTurnedProfilesRoughingHasNoAllowanceToCompareWith() throws {
        let p = try Self.fixture("table-leg")
        #expect(p.operations.contains { if case let .turning(t) = $0.kind { t.roughing != nil } else { false } })
        #expect(DeviationTarget.roughingAllowance(p) == nil)
        let why = try #require(DeviationTarget.allowanceRefusal(p))
        #expect(why.contains("Turned Profile's, whose finish always runs with it"), "\(why)")
        // A flat job without 3D roughing keeps its own reason.
        #expect(DeviationTarget.allowanceRefusal(Project.demoSign())?.contains("no 3D roughing toolpath") == true)
        #expect(DeviationTarget.allowanceRefusal(Project.demoRelief()) == nil)
    }

    /// Against an allowance, a Turned Profile's cells keep the drawn profile: the target is the same cell for cell as
    /// against the profile itself, so the finished turning reads clean (before #355 table-leg read 47.8% gouged, every
    /// gouge the 0.020" allowance).
    @Test func aTurnedProfileIsNeverGrownByTheAllowance() throws {
        let p = try Self.fixture("table-leg")
        let plain = try RotaryDeviationTests.compare(p)
        let grown = try RotaryDeviationTests.compare(p, against: .allowance(0.508))
        #expect(plain.target.z == grown.target.z)
        #expect(grown.summary.gouges.isEmpty, "\(grown.report.lines(units: .inch))")
    }

    /// A Rounding and a 3D model with the allowance: the label marks the allowance on the model only.
    @Test func theAllowanceIsNamedOnTheModel() throws {
        let p = try Self.fixture("pawn-round-30")
        let c = try RotaryDeviationTests.compare(p, against: .allowance(0.5))
        #expect(c.report.against == "model + allowance and rounding")
        #expect(c.report.lines(units: .mm)[0].hasPrefix("Deviation vs model + 0.500 mm allowance and the rounding's diameter on"),
                "\(c.report.lines(units: .mm)[0])")
    }

    /// The words for a report over several grids: each section's own, joined.
    @Test func describingSectionedAndFlatLabels() {
        #expect(DeviationReport.describe(against: "turned profile; 2.5D design", allowance: "x") == "the turned profile; 2.5D design (gouges only)")
        #expect(DeviationReport.describe(against: "model and 2.5D design", allowance: "x") == "model and 2.5D design")
        #expect(DeviationReport.describe(against: "model + allowance and 2.5D design", allowance: "0.02 in")
                == "model + 0.02 in allowance and 2.5D design")
        #expect(DeviationReport.describe(against: "rounding and 2.5D design", allowance: "x") == "the rounding's diameter and 2.5D design")
    }

    /// The command line's refusal, as a golden (`deviation-rotary-table-leg-allowance-cli.txt`).
    @Test(.enabled(if: CLIImportTests.cliBuilt)) func theCommandLineRefusesTheAllowanceOnATurning() throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("rotary-label-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let t = try CLIImportTests.run(["sim", "deviation/rotary/table-leg.nativecam", "--deviation", "--against", "allowance"], out: out)
        #expect(t.status == 1)
        try CLIImportTests.checkText(DeviationTests.scrubbed(t.text), golden: "deviation-rotary-table-leg-allowance-cli.txt")
    }
}
