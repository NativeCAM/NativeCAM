import Foundation
import Testing
@testable import CAMCore

/// #317: an inverse-time (G93) move whose tip speed is over the machine's maximum feed is warned of. #318: a rotary job
/// refused for its controller doesn't also report its wrapped moves missing from the file.
struct RotaryFeedCheckTests {
    /// The demo pawn's files and every check `post` runs on them.
    static func checks(_ p: Project) throws -> [GCodeCheck.Issue] {
        let job = CAMEngine.generate(p)
        let output = try #require(JobExport.files(p, job: job))
        return output.files.flatMap { GCodeCheck.run($0.gcode, toolpaths: $0.toolpaths, project: $0.project, dialect: output.post.dialect) }
    }

    static let g93 = "inverse-time (G93) move"

    /// On Avid Mach4 with a 1000 mm/min maximum feed, the pawn's G93 moves are faster at the tip, and one warning says
    /// so, at the first, with the count and the fastest.
    @Test func aG93MoveOverTheMaximumFeedIsWarned() throws {
        var p = Project.demoPawn().heldAtJawFace()
        p.machine.maxFeedRate = 1000
        let found = try Self.checks(p).filter { $0.message.contains(Self.g93) }
        #expect(found.count == 1, "\(found.map(\.text))")
        let w = try #require(found.first)
        #expect(w.severity == .warning)
        #expect(w.line != nil)
        #expect(w.message.contains("faster than the machine's maximum feed of 39.3701 in/min"), "\(w.message)")
        #expect(w.message.contains("takes longer than the estimate"))
    }

    /// At the PRO6060's own maximum the pawn's G93 moves are within it: no warning.
    @Test func withinTheMaximumFeedThereIsNoWarning() throws {
        let found = try Self.checks(Project.demoPawn().heldAtJawFace()).filter { $0.message.contains(Self.g93) }
        #expect(found.isEmpty, "\(found.map(\.text))")
    }

    /// Hand-written G93 lines: a turn of 3.6° at radius 10 mm (0.628 mm at the tip) in 1/1000 min is 628 mm/min, under
    /// 1000; at F2000 it's 1257 mm/min, over.
    @Test func theTipSpeedIsWorkedOutFromTheMove() throws {
        var p = Project.demoPawn().heldAtJawFace()
        p.machine.maxFeedRate = 1000
        p.machine.outputUnits = .mm
        func warned(_ f: String) throws -> Bool {
            let gcode = "G21 G90\nM03 S18000\nG00 X0 Y0 Z30 A0\nG01 Z10 F500\nG93 G01 A3.6 F\(f)\nG94\nM05\nM30\n"
            let program = try GCodeParser.parse(gcode, dwellUnit: Dialect.avidMach4.dwell.parserUnit)
            return !GCodeCheck.inverseTimeSpeed(program, project: p, dialect: .avidMach4).isEmpty
        }
        #expect(try !warned("1000"))
        #expect(try warned("2000"))
    }

    /// The pawn on controllers that can't feed its wrapped moves (Centroid and Buildbotics have no G93; RichAuto has no
    /// A axis): the job's refusal says why, and the file check doesn't add "0 cutting moves".
    @Test(arguments: [ControllerFamily.centroid, .buildbotics, .richAuto])
    func aRefusedRotaryJobDoesntReportMissingMoves(_ family: ControllerFamily) throws {
        var p = Project.demoPawn().heldAtJawFace()
        ControllerPostTests.controller(family)(&p)
        let job = CAMEngine.generate(p)
        #expect(job.issues.contains { $0.severity == .error && ($0.message.contains("has no inverse-time feed (G93)")
            || $0.message.contains("has no A axis")) }, "\(job.issues.map(\.message))")
        let found = try Self.checks(p)
        #expect(!found.contains { $0.message.contains("cutting moves and dwells") }, "\(found.map(\.text))")
    }

    /// Where the controller does feed them, a wrapped move missing from the file is still caught.
    @Test func aMissingWrappedMoveIsStillCaught() throws {
        let p = Project.demoPawn().heldAtJawFace()
        let job = CAMEngine.generate(p)
        let output = try #require(JobExport.files(p, job: job))
        let file = try #require(output.files.first)
        var rows = file.gcode.components(separatedBy: "\n")
        let k = try #require(rows.firstIndex { $0.hasPrefix("G93") || $0.contains(" A") && $0.hasPrefix("G1") })
        rows.remove(at: k)
        let found = GCodeCheck.run(rows.joined(separator: "\n"), toolpaths: file.toolpaths, project: file.project,
                                   dialect: output.post.dialect)
        #expect(found.contains { $0.severity == .error }, "\(found.map(\.text))")
    }
}
