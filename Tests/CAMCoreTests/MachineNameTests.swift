import Foundation
import Testing
@testable import CAMCore

/// Machines are named by what they are, and messages give lengths in the project's units (#319, #309).
struct MachineNameTests {
    /// #319: a catalogue machine is named in the work-area error, the G-code header and the setup sheet, not "Custom".
    @Test func aCatalogueMachineIsNamed() throws {
        let entry = try #require(MachineCatalogue.builtIn.entries.first { $0.id == "sainsmart-genmitsu-3018-prover-v2" })
        let m = entry.profile()
        #expect(m.model == .custom)
        #expect(m.displayName == entry.displayName)
        #expect(m.shortName == entry.displayName)
        #expect(m.workAreaName == "the \(entry.displayName) work area")
        // Every catalogue machine has a name of its own.
        for e in MachineCatalogue.builtIn.entries {
            #expect(e.profile().displayName != "Custom", "\(e.id)")
        }
    }

    /// An Avid model keeps its own name, and a machine set up by hand (no catalogue entry) is "the machine's".
    @Test func avidAndHandMadeMachines() {
        let avid = MachineProfile.avidPRO6060
        #expect(avid.displayName == "PRO6060 (5 × 5 ft)")
        #expect(avid.shortName == "PRO6060")
        #expect(avid.workAreaName == "the PRO6060 (5 × 5 ft) work area")
        var hand = MachineProfile()
        hand.model = .custom
        #expect(hand.displayName == "Custom")
        #expect(hand.shortName == "Custom machine")
        #expect(hand.workAreaName == "the machine's work area")
        hand.libraryID = "my-own-machine"
        #expect(hand.workAreaName == "the machine's work area")
    }

    /// The fixture pair: the error names the Shapeoko, and the same machine without its catalogue link says "the machine's".
    @Test func theWorkAreaErrorNamesTheMachine() throws {
        let named = try InvariantSweep.project("machine-names/catalogue-machine-too-small.nativecam")
        let errors = CAMEngine.generate(named).issues.filter { $0.severity == .error }.map(\.message)
        #expect(errors.contains("Toolpath is larger than the Carbide 3D Shapeoko 4 Standard work area."), "\(errors)")
        #expect(!errors.contains { $0.contains("Custom") })
        let hand = try InvariantSweep.project("machine-names/hand-made-machine-too-small.nativecam")
        let handErrors = CAMEngine.generate(hand).issues.filter { $0.severity == .error }.map(\.message)
        #expect(handErrors.contains("Toolpath is larger than the machine's work area."), "\(handErrors)")
        let gcode = try #require(JobExport.files(named, job: CAMEngine.generate(named), date: GoldenPostTests.date)?.files.first?.gcode)
        #expect(gcode.contains("Machine: Carbide 3D Shapeoko 4 Standard"))
    }

    /// #309: a size rule made in mm keeps its mm in the empty-selection warning, with the project's inches after it.
    @Test func theEmptySizeRuleWarningGivesTheProjectsUnits() throws {
        let mmCircles = VectorSelection.kind(.circles, size: .circles(7.5, 8.5))
        #expect(mmCircles.emptyMessage(.inch).hasPrefix("The design has no circles 7.5–8.5 mm (0.295–0.335 in) across."))
        #expect(mmCircles.emptyMessage(.mm).hasPrefix("The design has no circles 7.5–8.5 mm across."))
        let layer = VectorSelection.layers(["Pockets"], size: .box(width: SizeRange(min: 250, max: nil), height: nil))
        #expect(layer.emptyMessage(.inch).hasPrefix("No vectors on layer “Pockets” (at least 250 mm (9.843 in) wide)."), "\(layer.emptyMessage(.inch))")
        // The template editor's label stays in the rule's own units.
        #expect(mmCircles.label(.inch) == "Circles 7.5–8.5 mm across")
        let p = try InvariantSweep.project("template-filters/size-finds-nothing-inch.nativecam")
        let warnings = CAMEngine.generate(p).issues.filter { $0.severity == .warning }.map(\.message)
        #expect(warnings.contains { $0.contains("circles 7.5–8.5 mm (0.295–0.335 in) across") }, "\(warnings)")
    }
}
