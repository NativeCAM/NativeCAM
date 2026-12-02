import Foundation
import Testing
@testable import CAMCore

/// #295: Offset 3D rotary roughing left the square bar's corners standing at the table leg's shoulder (moved an inch
/// along the bar), up to 11.8 mm above what Along leaves there, and the finish then took 0.36 in in one pass with a
/// 1/4" ball nose whose stepdown is 0.125 in. Offset now clears only the floor of each layer with rings and the ground
/// where the tool rides over the model with lines along the blank, so the finish takes no more than its stepdown.
struct RotaryOffsetShoulderTests {
    /// Both of #293's moved-leg fixtures (an inch held in the chuck, and none), and the demo leg itself, roughed in each
    /// pattern.
    static func cases() throws -> [(name: String, project: Project)] {
        var out: [(name: String, project: Project)] = []
        for name in ["table-leg-moved-offset", "table-leg-moved-offset-held"] {
            let url = RotaryStartAndF0Tests.fixtures.appendingPathComponent(name + ".nativecam")
            out.append((name, try Project.decode(Data(contentsOf: url))))
        }
        out.append(("demo table leg, offset", Self.pattern(.offset, Project.demoTableLeg().heldAtJawFace())))
        // (Every other pattern too: the same shoulder, met by lines rather than rings, #295's search for the same bug.)
        return out + [RotaryRoughParams.Pattern.along, .around, .auto].flatMap { pattern in
            out.map { ($0.name + ", \(pattern.rawValue)", Self.pattern(pattern, $0.project)) }
        }
    }

    static func pattern(_ pattern: RotaryRoughParams.Pattern, _ p: Project) -> Project {
        var p = p
        for i in p.operations.indices {
            if case var .rotaryRough(r) = p.operations[i].kind { r.pattern = pattern; p.operations[i].kind = .rotaryRough(r) }
        }
        return p
    }

    static func overload(_ job: JobResult) -> [String] {
        job.toolpaths.flatMap(\.warnings).filter { $0.contains("deep in one pass") }
    }

    /// The finish's own measure of the most it takes in one pass (what the roughing left over the model), held to its
    /// ball nose's stepdown. The finish warns only past 1.5 × its tool's stepdown, so here its pass depth is pinned at
    /// the stepdown and the tool's stepdown set to two thirds of it: then it warns exactly when it takes more than its
    /// stepdown, and cuts as it did. On c569c84 the moved leg's finish took 9.15 mm (0.36 in); Along leaves 3.00 mm.
    @Test func theFinishAfterOffsetRoughingTakesNoMoreThanItsStepdown() throws {
        for (name, original) in try Self.cases() {
            var p = original
            var stepdown = 0.0
            for i in p.operations.indices {
                guard case var .rotaryFinish(f) = p.operations[i].kind else { continue }
                stepdown = p.operations[i].tool.cutting.stepdown
                f.passDepth = f.passDepth ?? stepdown
                p.operations[i].kind = .rotaryFinish(f)
                p.operations[i].tool.cutting.stepdown = stepdown / 1.5
            }
            #expect(stepdown > 0, "\(name) has a 3D rotary finish")
            let job = CAMEngine.generate(p)
            #expect(!job.hasErrors, "\(name): \(job.issues.filter { $0.severity == .error }.map(\.message))")
            #expect(Self.overload(job).isEmpty, "\(name): \(Self.overload(job))")
        }
    }

    /// As posted, neither moved-leg fixture warns of an overloaded finish any more.
    @Test func theMovedLegPostsWithoutAnOverloadWarning() throws {
        for (name, p) in try Self.cases().prefix(2) {
            let job = CAMEngine.generate(p)
            #expect(Self.overload(job).isEmpty, "\(name): \(Self.overload(job))")
        }
    }
}
