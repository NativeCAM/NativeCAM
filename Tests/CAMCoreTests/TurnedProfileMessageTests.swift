import Foundation
import Testing
@testable import CAMCore

/// #297: chip loads in the job's unit, the "shorter than the bit" refusal with its lengths, and a ball nose's chip
/// warned about below its range as an end mill's is. Uses the saved Turned Profile fixtures (`Fixtures/turned-profile/`).
struct TurnedProfileMessageTests {
    static func fixture(_ name: String) throws -> Project {
        try Project.decode(Data(contentsOf: TurnedProfileTests.edgeCases.appendingPathComponent(name + ".nativecam")))
    }

    static func chipMessages(_ job: JobResult) -> [String] {
        job.issues.map(\.message).filter { $0.contains("Chip load") || $0.contains("chip") }
    }

    // MARK: Chip load in the job's unit

    /// The mm candlestick's chip-load warnings are in mm: the set feed's (its 1/4" ball nose at 83% of the range's thin
    /// end, which #297 found shown green) together with the thinner chip near the axis, and the near-axis one alone
    /// with the feed raised into range.
    @Test func anMMJobsChipLoadWarningIsInMM() throws {
        var p = try Self.fixture("candlestick-mm")
        #expect(p.displayUnits == .mm)
        let both = Self.chipMessages(CAMEngine.generate(p))
        let set = try #require(both.first { $0.hasPrefix("Chip load ") && $0.contains("is below") }, "\(both)")
        // The thinner chip near the axis, where the turn limit slows the feed, is said too, not hidden by the set
        // feed's warning: it has its own cause and its own fix.
        #expect(both.contains { $0.hasPrefix("Chip load comes down to") && $0.contains("near the axis") }, "\(both)")
        #expect(set.range(of: #"^Chip load \d+\.\d{3} mm is below the \d+\.\d{3} mm–\d+\.\d{3} mm range"#,
                          options: .regularExpression) != nil, "\(set)")
        #expect(set.range(of: #"\d in\b"#, options: .regularExpression) == nil, "\(set)")

        p.operations[0].tool.cutting.feedRate *= 1.4
        let chips = Self.chipMessages(CAMEngine.generate(p))
        let thin = try #require(chips.first { $0.contains("Chip load comes down to") }, "\(chips)")
        #expect(thin.range(of: #"\d in\b"#, options: .regularExpression) == nil, "\(thin)")
        #expect(thin.range(of: #"Chip load comes down to \d+\.\d{3} mm"#, options: .regularExpression) != nil, "\(thin)")
        #expect(thin.range(of: #"the \d+\.\d{3} mm–\d+\.\d{3} mm range"#, options: .regularExpression) != nil, "\(thin)")
        #expect(thin.contains(" mm from the axis"), "\(thin)")
    }

    /// An inch job still reads in inches, to four places.
    @Test func anInchJobsChipLoadStaysInInches() {
        #expect(ChipLoad.chipText(0.0083.inch, .inch) == "0.0083 in")
        #expect(ChipLoad.chipText(0.0083.inch, .mm) == "0.211 mm")
        var p = TurnedProfileTests.baluster()
        p.operations[0].tool.cutting.feedRate = 40.inch
        let chips = Self.chipMessages(CAMEngine.generate(p))
        #expect(!chips.isEmpty)
        for m in chips where m.contains("Chip load") {
            #expect(m.range(of: #"Chip load (comes down to )?\d+\.\d{4} in"#, options: .regularExpression) != nil, "\(m)")
            #expect(!m.contains(" mm–"), "\(m)")
        }
    }

    /// Automatic spindle speed's warning gives its chips in the job's unit too.
    @Test func automaticSpindlesWarningIsInTheJobsUnit() {
        let auto = AutomaticSpindle(rpm: 10000, toolRPM: 18000, feed: 1000, feedCapped: false, wanted: 5000, limit: .spindleMinimum, chip: 0.05,
                                    rangeLow: 0.1, rangeHigh: 0.15, target: 0.11, floorShare: 0.9, depthShare: 1)
        let mm = auto.warning(.mm) ?? ""
        #expect(mm.contains("0.100 mm–0.150 mm") && mm.contains("the chip is 0.050 mm"), "\(mm)")
        let inch = auto.warning(.inch) ?? ""
        #expect(inch.contains("0.0039 in–0.0059 in") && inch.contains("the chip is 0.0020 in"), "\(inch)")
        #expect(auto.reason(.mm).contains("puts the chip at 0.050 mm"))
    }

    // MARK: "Shorter than the bit"

    /// The refusal gives the room between the clearances and the roughing bit's width, in the job's unit and the other.
    @Test func theShorterThanTheBitRefusalGivesTheLengths() throws {
        let p = try Self.fixture("shorter-than-bit")
        let errors = CAMEngine.generate(p).issues.filter { $0.severity == .error }.map(\.message)
        let refusal = try #require(errors.first { $0.contains("shorter than the roughing bit") }, "\(errors)")
        // The profile runs from 1.5" to 1.6", all of it past the 1.5" jaw-face clearance: 0.1" of room for a 1/4" bit.
        #expect(refusal.contains("The profile is 0.1000 in (2.540 mm) long between the clearances"), "\(refusal)")
        #expect(refusal.contains("the roughing bit's 0.2500 in (6.350 mm) width"), "\(refusal)")
        #expect(TurningGenerator.bothUnits(6.35, .mm) == "6.350 mm (0.2500 in)")
    }

    // MARK: A ball nose below its range

    /// A ball nose gets the end mill's floor, 90% of the range's thin end; form and dovetail bits keep 80%.
    @Test func everyKindOfBitHasItsFloor() {
        for shape in ToolShape.allCases {
            let want = shape == .form || shape == .dovetail ? 0.8 : 0.9
            #expect(ChipLoad.floorShare(shape) == want, "\(shape)")
        }
        #expect(abs(ChipLoad.chipFloor(0.25...0.30, shape: .ballNose) - 0.225) < 1e-12)
    }

    /// The baluster's 1/4" ball nose finish set to a chip 83% of the range's thin end (0.0083 in against softwood's
    /// 0.0100 in, as #297 found it): a warning now, as the end mill's is. Before, ball noses were let down to 80%.
    @Test func aBallNoseBelowItsRangeIsWarned() throws {
        var p = TurnedProfileTests.baluster()
        let ball = p.operations[0].tool
        #expect(ball.shape == .ballNose)
        let range = ChipLoad.reading(ball, material: p.stock.material, depth: nil).range
        // Feed for a chip 83% of the thin end at the tool's speed.
        p.operations[0].tool.cutting.feedRate = 0.83 * range.lowerBound * ball.cutting.spindleRPM * Double(ball.fluteCount)
        let job = CAMEngine.generate(p)
        let finish = try #require(job.toolpaths.first { $0.tool.shape == .ballNose })
        let issues = CAMEngine.chipLoadIssues(finish, project: p, operation: p.operations[0])
        #expect(issues.contains { $0.severity == .warning && $0.message.contains("thin chips rub, burn and dull the bit") },
                "\(issues.map(\.message))")

        // At 92% it's within the margin.
        p.operations[0].tool.cutting.feedRate = 0.92 * range.lowerBound * ball.cutting.spindleRPM * Double(ball.fluteCount)
        let ok = try #require(CAMEngine.generate(p).toolpaths.first { $0.tool.shape == .ballNose })
        let set = CAMEngine.chipLoadIssues(ok, project: p, operation: p.operations[0])
        #expect(!set.contains { $0.message.hasPrefix("Chip load") && $0.message.contains("is below") }, "\(set.map(\.message))")
    }

    /// Automatic spindle speed holds a ball nose to the same floor, so it can't call in range a chip the check warns of.
    @Test func automaticSpindleUsesTheSameFloor() throws {
        let ball = TurnedProfileTests.ball
        let auto = try #require(ChipLoad.automaticSpindle(for: ball, material: .softwood, machine: .avidPRO6060,
                                                          feed: ball.cutting.feedRate, thinning: 1, depth: nil,
                                                          crossSection: nil, passDepth: nil))
        #expect(auto.floorShare == 0.9)
    }
}
