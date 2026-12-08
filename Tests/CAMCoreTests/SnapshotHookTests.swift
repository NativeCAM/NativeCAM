import Foundation
import Testing
@testable import CAMCore

/// The engine side of snapshot mode's tutorial hooks: a place part way through a simulation (#363), the toolpath a
/// person names (#384), and the states that turn 2.5D from 3D Model… off (#370).
struct SnapshotHookTests {
    static func fixture(_ path: String) throws -> Project {
        try Project.decode(Data(contentsOf: GoldenPostTests.fixtures.appendingPathComponent(path)))
    }

    static func timeline(_ p: Project, estimated: Bool = true) -> (SimulationTimeline, JobResult) {
        let job = CAMEngine.generate(p)
        return (SimulationTimeline(toolpaths: job.toolpaths, rapidRate: p.machine.rapidRateForEstimates,
                                   estimate: estimated ? job.estimate : nil,
                                   turnSpeed: p.machine.rotary?.drivenTurnSpeed), job)
    }

    // MARK: #363, part way through a simulation

    @Test func aPointIsAFractionOrAMove() {
        typealias P = SimulationTimeline.Point
        #expect(P("0.4") == .fraction(0.4))
        #expect(P(" 40% ") == .fraction(0.4))
        #expect(P("0") == .fraction(0) && P("1") == .fraction(1) && P("100%") == .fraction(1))
        #expect(P("move:120") == .move(120) && P("move 3") == .move(3) && P("Move=7") == .move(7))
        // Nothing else: past the end, before the start, not a number, or a move that isn't one.
        for bad in ["1.5", "-0.1", "150%", "abc", "", "move:", "move:x", "nan", "inf"] { #expect(P(bad) == nil, "\(bad)") }
    }

    /// Moves are the job's motions in run order, from 1; the estimate's pauses between toolpaths aren't moves.
    @Test func movesCountEveryToolpathsMotionsAndNothingElse() throws {
        let p = try Self.fixture("projects/rest-pocket-v1.nativecam")
        let (timeline, job) = Self.timeline(p)
        var motions = 0
        for tp in job.toolpaths { tp.forEachMotion { _, _ in motions += 1 } }
        #expect(motions > 0 && timeline.moveCount == motions)
        let numbered = timeline.steps.compactMap(\.move)
        #expect(numbered == Array(1...motions))
        // The estimate adds pauses (tool changes, the spindle, rapids between toolpaths): steps that aren't moves.
        let pauses = timeline.steps.filter { $0.move == nil }
        #expect(!pauses.isEmpty && pauses.allSatisfy { $0.motion.kind == .dwell })
        // Without the estimate there are no pauses, and the moves are the same.
        let (bare, _) = Self.timeline(p, estimated: false)
        #expect(bare.steps.allSatisfy { $0.move != nil } && bare.moveCount == motions)
    }

    @Test func aPointIsATimeInTheSimulation() throws {
        let p = try Self.fixture("projects/rest-pocket-v1.nativecam")
        let (timeline, _) = Self.timeline(p)
        #expect(try timeline.time(at: .fraction(0)) == 0)
        #expect(abs(try timeline.time(at: .fraction(0.4)) - 0.4 * timeline.duration) < 1e-9)
        #expect(try timeline.time(at: .fraction(1)) == timeline.duration)
        // A move: the time it ends, so the picture shows it cut.
        let first = try #require(timeline.steps.first { $0.move == 1 })
        #expect(try timeline.time(at: .move(1)) == first.startTime + first.duration)
        let n = timeline.moveCount
        let last = try #require(timeline.steps.last { $0.move != nil })
        #expect(try timeline.time(at: .move(n)) == last.startTime + last.duration)
        // Later moves end later.
        #expect(try timeline.time(at: .move(n / 2)) <= timeline.time(at: .move(n / 2 + 1)))
        // A move the job hasn't got is refused, and says how many it has.
        for bad in [0, -1, n + 1] {
            #expect(throws: SimulationTimeline.PointRefusal(message: "The job has \(n) moves; there's no move \(bad)")) {
                try timeline.time(at: .move(bad))
            }
        }
    }

    /// On a rotary job the blank's turns between toolpaths aren't moves either.
    @Test func turnsOfTheBlankArentMoves() throws {
        var turned = 0
        for name in ["projects/rotary-by-hand-v4", "projects/rotary-finish-v7", "projects/rotary-rough-v12", "vcarve-detail/rotary"] {
            let p = try Self.fixture("\(name).nativecam")
            let job = CAMEngine.generate(p)
            // The nominal turn speed, as the app's simulation turns the blank on a machine with no rotary set up.
            let timeline = SimulationTimeline(toolpaths: job.toolpaths, rapidRate: p.machine.rapidRateForEstimates, estimate: job.estimate,
                                              turnSpeed: p.machine.rotary?.drivenTurnSpeed ?? RotaryAxis.nominalTurnSpeed / 60)
            var motions = 0
            for tp in job.toolpaths { tp.forEachMotion { _, _ in motions += 1 } }
            let turns = timeline.steps.filter { $0.turn != nil }
            turned += turns.count
            #expect(turns.allSatisfy { $0.move == nil }, "\(name)")
            #expect(timeline.moveCount == motions && timeline.steps.compactMap(\.move) == Array(1...motions), "\(name)")
        }
        #expect(turned > 0)
    }

    // MARK: #384, the toolpath a person names

    @Test func aToolpathIsNamedByNumberIdOrItsOwnName() throws {
        let p = try Self.fixture("checks/duplicate-names.nativecam")
        #expect(try p.operationIndex(matching: "1") == 0)
        #expect(try p.operationIndex(matching: "\(p.operations.count)") == p.operations.count - 1)
        #expect(try p.operationIndex(matching: "Pocket plaque") == 1)
        #expect(try p.operationIndex(matching: p.operations[3].id.uuidString.lowercased()) == 3)
        let refusals: [(String, String)] = [
            ("0", "The project has 4 toolpaths; there's no 0"),
            ("5", "The project has 4 toolpaths; there's no 5"),
            ("Engrave", "No toolpath “Engrave”"),
            ("Cut out sign", "2 toolpaths are called “Cut out sign”: give its number"),
        ]
        for (item, message) in refusals {
            #expect(throws: Project.OperationLookupRefusal(message: message)) { try p.operationIndex(matching: item) }
        }
    }

    // MARK: #370, why 2.5D from 3D Model… is off

    @Test func eachStateThatTurnsTheMenuItemOffSaysWhy() throws {
        let p = try Self.fixture("projects/from-model-rerun-364.nativecam")
        #expect(p.fromModelUnavailable(selected: []) == nil)
        let cases = p.fromModelUnavailableCases()
        #expect(cases.map(\.name) == ["no-model", "rotary", "several"])
        let reasons = cases.map { $0.project.fromModelUnavailable(selected: []) }
        #expect(reasons[0] == "The job has no 3D model: import one first.")
        #expect(reasons[1] == "“Block” is on the rotary blank: 2.5D from a 3D model works on flat jobs.")
        #expect(reasons[2] == "The job has 2 flat 3D models: select the one to work on.")
        // No model leaves no shape derived from one; the others leave the job's shapes as they were.
        #expect(!cases[0].project.shapes.contains { $0.modelSpec != nil || $0.derived != nil })
        #expect(cases[2].project.shapes.count == p.shapes.count + 1)
        // A job with no model can only be drawn with none.
        #expect(cases[0].project.fromModelUnavailableCases().map(\.name) == ["no-model"])
    }
}
