import Foundation
import Testing
@testable import CAMCore

/// #233: the acceptance test program is checked as every other export is. An error stops it being written (in the
/// app's Save Acceptance Test… and in `nativecam-cli acceptance`, exit 1); warnings are reported with it.
struct AcceptanceCheckTests {
    static func machine(_ name: String) throws -> MachineProfile {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "nativecam", subdirectory: "Fixtures/acceptance-checks"),
                               "missing fixture \(name)")
        return try Project.decode(Data(contentsOf: url)).machine
    }

    @Test func travelTooSmallIsBlocked() throws {
        let program = try #require(AcceptanceTest.program(machine: Self.machine("travel-too-small")))
        #expect(program.blocked)
        #expect(program.jobIssues.contains { $0.severity == .error && $0.message.contains("larger than the") && $0.message.contains("work area") })
        #expect(program.fileIssues.contains { $0.issue.severity == .error && $0.issue.message.contains("of X travel") })
        #expect(program.lines.first?.hasPrefix("[error]") == true, "errors are listed first: \(program.lines)")
    }

    @Test func slowSpindleWarnsButIsWritten() throws {
        let program = try #require(AcceptanceTest.program(machine: Self.machine("slow-spindle")))
        #expect(!program.blocked)
        #expect(program.errorCount == 0)
        #expect(program.warningCount == 3, "\(program.lines)")
        #expect(program.jobIssues.allSatisfy { $0.severity != .warning || $0.message.contains("outside the spindle's") })
        #expect(!program.files.isEmpty)
    }

    /// The default machine, and every controller on it, passes clean: the checks don't block or nag a sound machine.
    @Test func defaultMachineOnEveryControllerPassesClean() throws {
        var families = [MachineProfile()]
        for family in ["grbl", "grblHAL", "fluidNC", "carbideMotion", "masso", "centroid", "buildbotics"] {
            families.append(MachineProfile().onController(family, sender: nil))
        }
        for machine in families {
            let program = try #require(AcceptanceTest.program(machine: machine))
            #expect(program.errorCount == 0 && program.warningCount == 0, "\(machine.displayName): \(program.lines)")
        }
    }

    /// The catalogue machines refused an acceptance test are refused only because it doesn't fit their travel: the
    /// program is 300 × 200 mm and parks 25 mm up, which some desktop machines can't reach. Those errors are real
    /// (the program would hit the limits), so they stay errors; every other catalogue machine gets its program.
    @Test func catalogueMachinesAreRefusedOnlyForTravel() {
        var refused: [String] = []
        for entry in MachineCatalogue.builtIn.entries {
            guard let program = AcceptanceTest.program(machine: entry.profile()), program.blocked else { continue }
            refused.append(entry.id)
            let errors = program.lines.filter { $0.hasPrefix("[error]") }
            #expect(errors.allSatisfy { $0.contains("travel") || $0.contains("work area") }, "\(entry.id): \(errors)")
        }
        #expect(Set(refused) == ["carbide3d-nomad-3", "sainsmart-genmitsu-3018-prover-v2", "foxalien-4040-xe", "tormach-xstech",
                                 "maslow-maslow-4"], "\(refused)")
    }

    @Test func cliRefusesAnErrorAndWritesNothing() throws {
        let dir = try CommandLineTests.folder()
        let fixture = try #require(Bundle.module.url(forResource: "travel-too-small", withExtension: "nativecam",
                                                     subdirectory: "Fixtures/acceptance-checks"))
        let stem = dir.appendingPathComponent("acceptance").path
        let run = try CommandLineTests.run(["acceptance", fixture.path, "-o", stem])
        #expect(run.status == 1, "\(run.output)")
        #expect(run.output.contains("[error]") && run.output.contains("Not written"), "\(run.output)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty, "nothing written")
    }

    @Test func cliWritesWarningsWithTheFile() throws {
        let dir = try CommandLineTests.folder()
        let fixture = try #require(Bundle.module.url(forResource: "slow-spindle", withExtension: "nativecam",
                                                     subdirectory: "Fixtures/acceptance-checks"))
        let stem = dir.appendingPathComponent("acceptance").path
        let run = try CommandLineTests.run(["acceptance", fixture.path, "-o", stem])
        #expect(run.status == 0, "\(run.output)")
        #expect(run.output.contains("[warning]") && run.output.contains("outside the spindle's"), "\(run.output)")
        #expect(FileManager.default.fileExists(atPath: stem + ".tap"))
    }
}
