import Foundation
import Testing
@testable import CAMCore

/// #325: a rotary job's restart header told the operator to re-zero Z with the touch plate, a flat job's instruction,
/// while the same file said Z zero is the centre of rotation. Following it set Z on top of the blank: too high. A rotary
/// restart now says to re-zero Z on the rotation axis, as the full program's tool change does; a flat one keeps the
/// touch plate.
struct RotaryRestartHeaderTests {
    static func header(_ r: Restart.Output) -> [String] {
        r.file.gcode.split(whereSeparator: \.isNewline).prefix(20).map(String.init)
    }

    static func turnedBaluster(_ configure: (inout Project) -> Void = { _ in }) throws -> Project {
        var p = try Project.decode(Data(contentsOf: GoldenPostTests.fixtures.appendingPathComponent("turned-profile/baluster-round.nativecam")))
        configure(&p)
        return p
    }

    @Test(arguments: ["mach4", "grblHAL"])
    func aRotaryRestartSaysToReZeroOnTheAxis(_ post: String) throws {
        let grblHAL: (inout Project) -> Void = ControllerPostTests.controller(.grblHAL)
        let configure: (inout Project) -> Void = post == "mach4" ? { (_: inout Project) in } : grblHAL
        for (name, p) in [("wrapped-rounding", try RestartTests.fixture("wrapped-rounding", configure)),
                          ("turned baluster", try Self.turnedBaluster(configure))] {
            let r = try RestartTests.restart(p, Restart.Request(toolpath: 0))
            let lines = Self.header(r)
            #expect(!lines.contains { $0.contains("touch plate") }, "\(name), \(post): \(lines)")
            let rezero = lines.first { $0.contains("Re-zero Z on the rotation axis at the tool change, not on the blank") }
            #expect(rezero != nil, "\(name), \(post): \(lines)")
            // Avid's Mach4 profile names where that is; other controllers don't get Avid's menu.
            #expect((rezero?.contains("Avid: Rotary tab > Z Axis Touch") ?? false) == (post == "mach4"), "\(name), \(post): \(rezero ?? "")")
        }
    }

    @Test func aFlatRestartKeepsTheTouchPlate() throws {
        let r = try RestartTests.restart(Project.demoSign(), Restart.Request(toolpath: 1))
        #expect(Self.header(r).contains { $0.contains("Re-zero Z with the touch plate at the tool change") }, "\(Self.header(r))")
    }
}
