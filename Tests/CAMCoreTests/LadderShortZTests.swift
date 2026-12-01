import Foundation
import Testing
@testable import CAMCore

/// The chip-load ladder on short Z axes (#253): fitted to the Z travel rather than failing its Z-travel check, which stays
/// as it is. The same fit as the acceptance test's (#237), `ShortZFit`.
@Suite struct LadderShortZTests {
    /// The starter 1/4" end mill, out 1-1/2", in hardwood.
    static let options = Calibration.LadderOptions(tool: ToolLibrary.starter.tool(number: 1)!, material: .hardwood)

    /// The catalogue machines too short in Z for the ladder parked an inch up with the bit out 1-1/2", and the stickout
    /// each is fitted to (whole millimetres, or sixteenths of an inch on an inch machine).
    static let shortZ: [String: Double] = [
        "foxalien-4040-xe": 32,
        "maslow-maslow-4": 27,
        "tormach-xstech": 1.4375.inch,
    ]

    static func fitted(_ program: Calibration.Program) -> Bool { program.setup.contains { $0.hasPrefix("Fitted to the machine's Z travel") } }

    /// No catalogue machine's ladder fails the Z-travel check; only the three short ones are fitted, and every other
    /// machine gets the ladder it always has. (Machines refused a ladder for other reasons, no post or too slow a feed,
    /// are left out.)
    @Test func catalogueLaddersFitTheirZTravel() {
        for entry in MachineCatalogue.builtIn.entries {
            let machine = entry.profile()
            guard let program = try? Calibration.ladder(machine: machine, options: Self.options) else { continue }
            #expect(!program.issues.contains { $0.severity == .error }, "\(entry.id): \(program.issues.map(\.text))")
            #expect(Self.fitted(program) == Self.shortZ.keys.contains(entry.id), "\(entry.id)")
            if !Self.fitted(program) {
                #expect(program.project.stock.homePosition.z == 1.inch, "\(entry.id)")
                #expect(program.toolpaths.allSatisfy { $0.tool.stickout == Self.options.tool.stickout }, "\(entry.id)")
            }
        }
    }

    /// Each of the three, posted for its catalogue controller with the date pinned: `calibration-ladder-short-<id>.tap`.
    @Test func shortZMachinesGetAFittedLadder() throws {
        for (id, stickout) in Self.shortZ.sorted(by: { $0.key < $1.key }) {
            let entry = try #require(MachineCatalogue.builtIn.entries.first { $0.id == id })
            let program = try Calibration.ladder(machine: entry.profile(), options: Self.options, date: GoldenPostTests.date,
                                                 timeZone: CalibrationTests.utc)
            #expect(program.issues.allSatisfy { $0.severity != .error }, "\(id): \(program.issues.map(\.text))")
            #expect(Self.fitted(program), "\(id)")
            let stock = program.project.stock
            #expect(stock.clearanceHeight == ShortZFit.shortClearance && stock.homePosition.z == ShortZFit.shortClearance, "\(id)")
            #expect(program.toolpaths.allSatisfy { abs($0.tool.stickout - stickout) < 1e-9 }, "\(id): \(program.toolpaths[0].tool.stickout)")
            // The scrap, the clearance and the bit fit under the Z travel.
            #expect(stock.thickness + ShortZFit.shortClearance + stickout <= entry.profile().travel.z + 1e-9, "\(id)")
            try GoldenPostTests.check(Data(program.gcode.utf8), golden: "calibration-ladder-short-\(id)")
        }
    }

    /// A Z axis too short even for the fitted ladder (25 mm: 5 mm up, 3.2 mm down and a 20 mm stickout) still fails the
    /// check, unchanged (`Fixtures/calibration/z-far-too-short.nativecam`).
    @Test func aZAxisFarTooShortStillFailsTheCheck() throws {
        let url = CalibrationTests.fixtures.appendingPathComponent("z-far-too-short.nativecam")
        let machine = try Project.decode(Data(contentsOf: url)).machine
        let program = try Calibration.ladder(machine: machine, options: Self.options)
        #expect(Self.fitted(program))
        #expect(program.toolpaths.allSatisfy { $0.tool.stickout == ShortZFit.shortestStickout })
        #expect(program.issues.contains { $0.severity == .error && $0.text.contains("Z travel") }, "\(program.issues.map(\.text))")
    }

    /// The ladder's fit stops at the slot: on a deep cut the stickout isn't set shorter than the depth and 6 mm.
    @Test func theStickoutKeepsTheNutAboveTheScrap() throws {
        var machine = MachineProfile(model: .custom, outputUnits: .mm)
        machine.travel = Vec3(600, 600, 50)
        var tool = Self.options.tool
        tool.fluteLength = 25
        let program = try Calibration.ladder(machine: machine, options: .init(tool: tool, material: .mdf, depth: 20))
        #expect(Self.fitted(program))
        #expect(program.toolpaths.allSatisfy { $0.tool.stickout >= 26 - 1e-9 })
    }
}
