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

    /// 100 mm of X travel: even at its smallest (40%) the program moves 116 mm in X, so it's refused.
    @Test func travelFarTooSmallIsBlocked() throws {
        let machine = try Self.machine("travel-far-too-small")
        #expect(AcceptanceTest.Fit.best(for: machine).scale == AcceptanceTest.Fit.scales.last)
        let program = try #require(AcceptanceTest.program(machine: machine))
        #expect(program.blocked)
        #expect(program.fileIssues.contains { $0.issue.severity == .error && $0.issue.message.contains("of X travel") })
        #expect(program.lines.first?.hasPrefix("[error]") == true, "errors are listed first: \(program.lines)")
    }

    /// 200 mm of X travel, refused the full-size program before #237, gets it at 60%: the square 24 mm, the circles
    /// 1, 5, 6, 15 and 30 mm, and an info line saying so.
    @Test func travelTooSmallIsScaledToFit() throws {
        let program = try #require(AcceptanceTest.program(machine: Self.machine("travel-too-small")))
        #expect(!program.blocked, "\(program.lines)")
        #expect(program.toolpaths[0].name == "Square and circles 1-30 mm")
        #expect(program.jobIssues.contains { $0.severity == .info && $0.message.contains("scaled to 60%") })
        let circles = program.toolpaths[0].motions.compactMap { m -> Double? in
            guard m.kind.isArc else { return nil }
            let c = m.center
            return ((m.end.xy - c).length * 1000).rounded() / 1000
        }
        #expect(Array(Set(circles)).sorted() == [1, 5, 6, 15, 30])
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

    /// Every catalogue machine gets its acceptance test (#237): the five desktop machines the full-size program doesn't
    /// fit are given one fitted to their travel, and every other one the full-size program, unchanged.
    @Test func catalogueMachinesAreRefusedOnlyForTravel() {
        var refused: [String] = []
        for entry in MachineCatalogue.builtIn.entries {
            let machine = entry.profile()
            if !Self.small.keys.contains(entry.id) {
                #expect(AcceptanceTest.Fit.best(for: machine).isFullSize, "\(entry.id)")
            }
            guard let program = AcceptanceTest.program(machine: machine), program.blocked else { continue }
            refused.append(entry.id)
        }
        #expect(refused.isEmpty, "\(refused)")
    }

    /// The five machines and how each is fitted: the layout's scale, and on a short Z axis the stickout it expects
    /// (whole millimetres, or sixteenths of an inch on an inch machine) and the scrap's thickness.
    static let small: [String: (scale: Double, stickout: Double?, thickness: Double)] = [
        "carbide3d-nomad-3": (0.6, nil, 19),
        "tormach-xstech": (0.6, 1.4375.inch, 19),
        "sainsmart-genmitsu-3018-prover-v2": (1, 20, 15),
        "foxalien-4040-xe": (1, 31, 19),
        "maslow-maslow-4": (1, 26, 19),
    ]

    /// Each of the five, posted for its catalogue controller, with the date pinned: `acceptance-small-<id>.tap`.
    @Test func smallMachinesGetAFittedProgram() throws {
        for (id, want) in Self.small.sorted(by: { $0.key < $1.key }) {
            let entry = try #require(MachineCatalogue.builtIn.entries.first { $0.id == id })
            let machine = entry.profile()
            let fit = AcceptanceTest.Fit.best(for: machine)
            #expect(fit.scale == want.scale, "\(id): \(fit)")
            #expect(fit.stickout.map { ($0 * 1e6).rounded() } == want.stickout.map { ($0 * 1e6).rounded() }, "\(id): \(fit)")
            #expect(fit.thickness == want.thickness, "\(id): \(fit)")
            #expect((fit.park, fit.clearance) == (want.stickout == nil ? (25, 10) : (5, 5)), "\(id): \(fit)")
            let program = try #require(AcceptanceTest.program(machine: machine))
            // No error. The only warnings are the program's fixed 16,000-18,000 RPM against these slower spindles, as on
            // any machine with one (`slowSpindleWarnsButIsWritten`): nothing about travel.
            #expect(program.errorCount == 0, "\(id): \(program.lines)")
            #expect(program.jobIssues.allSatisfy { $0.severity != .warning || $0.message.contains("outside the spindle's") }, "\(id): \(program.lines)")
            #expect(program.fileIssues.allSatisfy { $0.issue.severity == .info }, "\(id): \(program.lines)")
            #expect(program.jobIssues.filter { $0.severity == .info }.count == (fit.scale < 1 ? 1 : 0) + (fit.stickout == nil ? 0 : 1))
            if let s = fit.stickout { #expect(program.toolpaths.allSatisfy { $0.tool.stickout <= s + 1e-9 }) }

            var post = try #require(PostProcessors.post(for: program.project, date: GoldenPostTests.date))
            if var g = post as? GenericGCodePost {
                g.timeZone = TimeZone(identifier: "UTC")!
                post = g
            }
            let files = post.files(program.toolpaths)
            for (i, f) in files.enumerated() {
                try GoldenPostTests.check(Data(f.gcode.utf8), golden: "acceptance-small-\(id)" + (files.count == 1 ? "" : "-\(i + 1)"))
            }
        }
    }

    /// The fitted program is only for machines that need it: every controller's golden on the default-sized machine
    /// is the full-size program.
    @Test func fullSizeMachinesKeepTheFullSizeProgram() {
        #expect(AcceptanceTest.Fit.best(for: MachineProfile()).isFullSize)
        var desktop = MachineProfile(model: .custom, outputUnits: .mm)
        desktop.travel = Vec3(290, 200, 63.6)
        #expect(AcceptanceTest.Fit.best(for: desktop).isFullSize, "exactly the full-size program's span fits")
        desktop.travel = Vec3(289, 200, 63.6)
        #expect(AcceptanceTest.Fit.best(for: desktop).scale == 0.8, "a millimetre short of its 290 mm in X scales it down a step")
        desktop.travel = Vec3(300, 200, 63.5)
        #expect(AcceptanceTest.Fit.best(for: desktop).stickout != nil, "a tenth short of its Z span shortens the stickout")
    }

    @Test func cliRefusesAnErrorAndWritesNothing() throws {
        let dir = try CommandLineTests.folder()
        let fixture = try #require(Bundle.module.url(forResource: "travel-far-too-small", withExtension: "nativecam",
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
