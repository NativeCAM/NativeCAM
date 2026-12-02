import Foundation
import Testing
@testable import CAMCore

/// #326: `flip --axis` turned two sides on for a rotary job, printed "Two sides on …" and wrote the file, and only `post`
/// refused it. It now refuses up front, with the job's own reason and nothing written, for each thing two sides can't
/// be combined with: a rotary blank, tiling, several sheets.
struct FlipRefusalCommandTests {
    static func refused(_ project: Project, saying text: String) throws {
        let dir = try CommandLineTests.folder()
        let src = dir.appendingPathComponent("in.nativecam"), out = dir.appendingPathComponent("out.nativecam")
        try project.encoded().write(to: src)
        let r = try CommandLineTests.run(["flip", src.path, "--axis", "x", "-o", out.path])
        #expect(r.status == 1, "\(r.output)")
        #expect(r.output.contains("Not written: \(text)"), "\(r.output)")
        #expect(!r.output.contains("Two sides on"), "\(r.output)")
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    @Test func aRotaryJobIsRefused() throws {
        let p = try Project.decode(Data(contentsOf: GoldenPostTests.fixtures.appendingPathComponent("turned-profile/baluster-round.nativecam")))
        try Self.refused(p, saying: "Two sides can't be combined with a rotary blank")
        try Self.refused(Project.demoTableLeg(), saying: "Two sides can't be combined with a rotary blank")
    }

    @Test func aTiledJobIsRefused() throws {
        var p = Project.demoSign()
        p.tiling = TilingSettings(enabled: true, mode: .feedThroughY, tileHeight: 40)
        try Self.refused(p, saying: "Two sides can't be combined with tiling")
    }

    /// The flat demo sign still turns two sides on.
    @Test func aFlatJobStillTurnsTwoSidesOn() throws {
        let dir = try CommandLineTests.folder()
        let src = dir.appendingPathComponent("in.nativecam"), out = dir.appendingPathComponent("out.nativecam")
        try Project.demoSign().encoded().write(to: src)
        let r = try CommandLineTests.run(["flip", src.path, "--axis", "x", "-o", out.path])
        #expect(r.status == 0, "\(r.output)")
        #expect(r.output.contains("Two sides on"), "\(r.output)")
        #expect(try Project.decode(Data(contentsOf: out)).flip != nil)
    }
}
