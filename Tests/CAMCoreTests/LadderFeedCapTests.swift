import Foundation
import Testing
@testable import CAMCore

/// The chip-load ladder on machines whose highest feed is too slow for its thickest rungs (#260): the top rung is held
/// to that feed and the rungs are spread up to it, rather than dropped, so the ladder still reaches into the chart where
/// the machine allows. A machine too slow for three rungs is still refused, with the reason.
@Suite struct LadderFeedCapTests {
    /// The starter 1/4" end mill in hardwood.
    static let options = Calibration.LadderOptions(tool: ToolLibrary.starter.tool(number: 1)!, material: .hardwood)

    /// The catalogue machines whose ladder in hardwood is capped, and the chart the capped top rung lands in.
    static let capped: [String: Calibration.Rung.Chart] = [
        "bobscnc-kl744": .above,
        "foxalien-4040-xe": .below,
        "maslow-maslow-4": .inside,
        "shopbot-desktop": .above,
        "shopbot-desktop-max": .above,
        "sienci-longmill-mk2-30x30": .above,
        "tormach-24r": .inside,
    ]
    /// The ones too slow for a ladder: under 60% of the chart's thinnest chip at the spindle's lowest speed.
    static let refused = ["sainsmart-genmitsu-3018-prover-v2", "twotrees-ttc450-pro"]

    /// No catalogue ladder writes a feed over the machine's highest, and only the machines above are capped, each with
    /// its top rung at exactly the highest feed (as written) and the cap named for the operator.
    @Test func catalogueLaddersStayUnderTheTopFeed() throws {
        for entry in MachineCatalogue.builtIn.entries where Calibration.noPost(entry.profile()) == nil {
            let machine = entry.profile()
            guard !Self.refused.contains(entry.id) else {
                #expect(throws: Calibration.Refused.self, "\(entry.id)") { try Calibration.ladder(machine: machine, options: Self.options) }
                continue
            }
            let program = try Calibration.ladder(machine: machine, options: Self.options)
            #expect(program.rungs.allSatisfy { $0.feed <= machine.maxFeedRate + 1e-6 }, "\(entry.id)")
            let tops = program.rungs.filter(\.capped)
            #expect(!tops.isEmpty == Self.capped.keys.contains(entry.id), "\(entry.id)")
            guard let top = tops.first, let want = Self.capped[entry.id] else {
                #expect(program.rungs.count == Self.options.rungs, "\(entry.id): an uncapped ladder keeps every rung")
                continue
            }
            #expect(top.number == program.rungs.count && top.chart == want, "\(entry.id): \(top)")
            #expect(abs(top.feed - Calibration.flooredFeed(machine.maxFeedRate, machine.outputUnits)) < 1e-9, "\(entry.id)")
            #expect(program.rungs.count >= 3, "\(entry.id)")
            // At least 10% apart, from the same bottom rung as an uncapped ladder.
            let chips = program.rungs.map(\.chipLoad)
            #expect(zip(chips, chips.dropFirst()).allSatisfy { $1 / $0 > 1.09 }, "\(entry.id): \(chips)")
            #expect(program.fit.contains { $0.hasPrefix("The top rung is capped at the machine's highest feed") }, "\(entry.id)")
            #expect(program.setup.contains { $0.hasPrefix("The top rung is capped") }, "\(entry.id)")
            #expect(program.issues.allSatisfy { $0.severity != .error }, "\(entry.id): \(program.issues.map(\.text))")
        }
    }

    /// Each capped machine with no ladder golden of its own, posted for its catalogue controller with the date pinned:
    /// `calibration-ladder-capped-<id>.tap`. (The FoxAlien's and Maslow's are their short-Z goldens.)
    @Test func cappedGoldens() throws {
        for id in ["bobscnc-kl744", "shopbot-desktop", "sienci-longmill-mk2-30x30", "tormach-24r"] {
            let entry = try #require(MachineCatalogue.builtIn.entries.first { $0.id == id })
            let program = try Calibration.ladder(machine: entry.profile(), options: Self.options, date: GoldenPostTests.date,
                                                 timeZone: CalibrationTests.utc)
            try GoldenPostTests.check(Data(program.gcode.utf8), golden: "calibration-ladder-capped-\(id)")
        }
    }

    /// The 3018-PROVer's 1000 mm/min at 6000 RPM is 0.083 mm/tooth with a two-flute bit, under 60% of the chart's
    /// thinnest: refused, saying why and what would help.
    @Test func aMachineTooSlowForALadderIsRefusedWithTheReason() throws {
        let entry = try #require(MachineCatalogue.builtIn.entries.first { $0.id == "sainsmart-genmitsu-3018-prover-v2" })
        do {
            _ = try Calibration.ladder(machine: entry.profile(), options: Self.options)
            Issue.record("not refused")
        } catch let refused as Calibration.Refused {
            #expect(refused.reason.contains("6000 RPM, the spindle's lowest speed"), "\(refused.reason)")
            #expect(refused.reason.contains("1000 mm/min is 0.083 mm/tooth"), "\(refused.reason)")
            #expect(refused.reason.contains("fewer flutes"), "\(refused.reason)")
        }
    }

    /// Stepping the speed too: a row the cap leaves too little room for is left out and named; the others are cut.
    @Test func aRowWithoutRoomIsLeftOut() throws {
        var machine = MachineProfile(model: .custom, outputUnits: .mm)
        machine.travel = Vec3(1000, 600, 150)
        // 2050 mm/min at 6000 RPM is 0.171 mm/tooth, room for four rungs from 0.122; at 7500 RPM it's 0.137, too little.
        machine.maxFeedRate = 2050
        machine.minRPM = 6000
        var options = Self.options
        options.stepRPM = true
        let program = try Calibration.ladder(machine: machine, options: options)
        #expect(program.rungs.allSatisfy { $0.feed <= 2050 + 1e-9 && $0.rpm == 6000 }, "\(program.rungs)")
        #expect(program.rungs.count == 4 && program.rungs.last?.capped == true)
        #expect(program.setup.contains { $0.hasPrefix("Left out: At 7500 RPM, the machine's highest feed of 2050 mm/min is 0.137 mm/tooth") },
                "\(program.setup)")
        #expect(program.fit.contains { $0.hasPrefix("Left out: At 7500 RPM") })
    }

    /// `calibrate ladder` names the cap on the command line, as the header and the recording sheet do.
    @Test func theCommandLineAndSheetNameTheCap() throws {
        let dir = try CommandLineTests.folder()
        let short = CalibrationTests.fixtures.appendingPathComponent("short-z-ladder.nativecam").path
        let stem = dir.appendingPathComponent("ladder").path
        let run = try CommandLineTests.run(["calibrate", "ladder", short, "--material", "plywood", "-o", stem])
        #expect(run.status == 0, "\(run.output)")
        #expect(run.output.contains("[info] The top rung is capped at the machine's highest feed of 2000 mm/min: 0.167 mm/tooth at "
            + "6000 RPM, the spindle's lowest speed, inside the chart's"), "\(run.output)")
        let sheet = try String(contentsOfFile: stem + ".html", encoding: .utf8)
        #expect(sheet.contains("capped at the machine's highest feed"))
        let full = try CommandLineTests.run(["calibrate", "ladder", "-o", dir.appendingPathComponent("full").path])
        #expect(!full.output.contains("capped"), "\(full.output)")
    }
}
