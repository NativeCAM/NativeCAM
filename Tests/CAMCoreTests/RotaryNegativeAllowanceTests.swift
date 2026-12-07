import Foundation
import Testing
@testable import CAMCore

/// #350: a negative allowance on a rotary toolpath (a Turned Profile's finish or roughing, 3D rotary finishing, 3D rotary
/// roughing) would cut inside the part, which none of them ever do. It was taken as 0 with nothing said: the drop cutter
/// clamps it, and a turning's exact guard lifts anything inside the drawing. Now it's taken as 0 and said, once, in the
/// job's unit, and the toolpath is exactly the one an allowance of 0 gives. The guard is untouched.
struct RotaryNegativeAllowanceTests {
    static func warnings(_ job: JobResult) -> [String] { job.issues.filter { $0.severity == .warning }.map(\.message) }

    /// The saved baluster with its finish allowance at −0.020" and its roughing allowance at −0.010"
    /// (`Fixtures/turned-profile/negative-allowance.nativecam`): one warning for each, in inches, and the same moves as
    /// with both at 0. The finish stays outside the drawn profile.
    @Test func aTurnedProfilesNegativeAllowancesAreTakenAsZeroAndSaid() throws {
        let p = try TurnedProfileMessageTests.fixture("negative-allowance")
        guard case let .turning(params) = p.operations[0].kind, let rough = params.roughing else {
            Issue.record("not a roughed turning"); return
        }
        #expect(params.finish.allowance < 0 && rough.params.allowance < 0)
        let job = CAMEngine.generate(p)
        #expect(TurnedProfileTests.errors(job).isEmpty, "\(job.issues.map(\.message))")
        let w = Self.warnings(job)
        let finish = w.filter { $0.hasPrefix("The finish allowance is") }
        let roughing = w.filter { $0.hasPrefix("The roughing allowance is") }
        #expect(finish == ["The finish allowance is -0.0200 in, inside the drawn profile: a Turned Profile never cuts inside "
            + "the drawn profile, so it's taken as 0 and leaves nothing on the surface. Set it to 0, or to a positive amount to "
            + "leave material."], "\(w)")
        #expect(roughing.count == 1 && roughing[0].hasPrefix("The roughing allowance is -0.0100 in, inside"), "\(w)")
        // Not said again by the 3D rotary generators the turning hands its passes to.
        #expect(!w.contains { $0.hasPrefix("The allowance is") }, "\(w)")
        // Each on its own toolpath.
        let byPath = job.issues.filter { $0.severity == .warning }
        #expect(byPath.contains { $0.message.hasPrefix("The roughing allowance") && $0.operation == "Baluster – roughing" })
        #expect(byPath.contains { $0.message.hasPrefix("The finish allowance") && $0.operation == "Baluster" })

        var zero = p
        var q = params
        q.finish.allowance = 0
        q.roughing?.params.allowance = 0
        zero.operations[0].kind = .turning(q)
        let atZero = CAMEngine.generate(zero)
        #expect(job.toolpaths.map(\.motions) == atZero.toolpaths.map(\.motions))
        #expect(!Self.warnings(atZero).contains { $0.contains("allowance is") })

        // The finish never goes inside the drawn profile.
        let blank = try #require(p.stock.rotary)
        let s = try TurnedProfileTests.surface(p)
        let tp = try #require(job.toolpaths.last)
        let gouge = TurnedProfileTests.worstGouge(TurnedProfileTests.tipSamples(tp, sheetRadius: blank.topRadius), profile: s.profile,
                                                  R: tp.tool.radius, flat: false, allowance: 0, blank: blank)
        #expect(gouge.depth >= -0.001, "finish \(gouge.depth) mm at X \(gouge.x)")
    }

    /// 3D rotary finishing: a negative allowance is said and gives the moves of 0 (its sampling, which reads the model's
    /// radius plus the allowance, included).
    @Test func aRotaryFinishsNegativeAllowanceIsTakenAsZeroAndSaid() {
        let negative = CAMEngine.generate(Rotary3DTests.waveJob(RotaryFinishParams(allowance: -0.25), segments: 64))
        let zero = CAMEngine.generate(Rotary3DTests.waveJob(RotaryFinishParams(allowance: 0), segments: 64))
        let w = Self.warnings(negative)
        #expect(w.filter { $0.hasPrefix("The allowance is -0.250 mm, inside the model: 3D rotary finishing never cuts inside the model") }.count == 1, "\(w)")
        #expect(!Self.warnings(zero).contains { $0.hasPrefix("The allowance is") })
        #expect(negative.toolpaths.map(\.motions) == zero.toolpaths.map(\.motions))
    }

    /// 3D rotary roughing: the same.
    @Test func aRotaryRoughingsNegativeAllowanceIsTakenAsZeroAndSaid() {
        let negative = CAMEngine.generate(Rotary3DRoughingTests.legJob(params: RotaryRoughParams(allowance: -0.5)))
        let zero = CAMEngine.generate(Rotary3DRoughingTests.legJob(params: RotaryRoughParams(allowance: 0)))
        let w = Self.warnings(negative)
        #expect(w.filter { $0.hasPrefix("The allowance is -0.500 mm, inside the model: 3D rotary roughing never cuts inside the model") }.count == 1, "\(w)")
        #expect(negative.toolpaths.map(\.motions) == zero.toolpaths.map(\.motions))
    }

    /// Compare's `--against allowance` (#250) takes a negative rotary roughing allowance as 0, as it's cut: a target inside
    /// the part would read a gouge as material left. A Turned Profile's roughing has none to compare with (#355): its
    /// finish always runs with it, so the stock is finished, and the refusal says so.
    @Test func compareAgainstTheAllowanceTakesANegativeRotaryOneAsZero() throws {
        let turning = try TurnedProfileMessageTests.fixture("negative-allowance")
        #expect(DeviationTarget.roughingAllowance(turning) == nil)
        #expect(DeviationTarget.allowanceRefusal(turning)?.contains("Turned Profile's, whose finish always runs with it") == true)
        #expect(DeviationTarget.roughingAllowance(Rotary3DRoughingTests.legJob(params: RotaryRoughParams(allowance: -0.5))) == 0)
        #expect(DeviationTarget.roughingAllowance(Rotary3DRoughingTests.legJob(params: RotaryRoughParams(allowance: 0.75))) == 0.75)
    }

    /// The warning is in the job's unit, and a value that shows as 0 there isn't warned about.
    @Test func theWarningIsInTheJobsUnitAndSkipsWhatShowsAsZero() {
        let inch = Rotary3DGenerator.negativeAllowanceWarning(-0.508, what: "x", inside: "y", length: { "\(LengthUnit.inch.format($0)) in" })
        #expect(inch?.hasPrefix("The allowance is -0.0200 in, inside y: x never cuts inside y") == true, "\(inch ?? "nil")")
        #expect(Rotary3DGenerator.negativeAllowanceWarning(-0.0001, what: "x", inside: "y", length: { "\(LengthUnit.mm.format($0)) mm" }) == nil)
        #expect(Rotary3DGenerator.negativeAllowanceWarning(0, what: "x", inside: "y", length: { "\(LengthUnit.mm.format($0)) mm" }) == nil)
        #expect(Rotary3DGenerator.negativeAllowanceWarning(0.5, what: "x", inside: "y", length: { "\(LengthUnit.mm.format($0)) mm" }) == nil)
    }
}
