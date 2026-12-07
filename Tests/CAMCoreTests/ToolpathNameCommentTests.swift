import Foundation
import Testing
@testable import CAMCore

/// #373: the invariant sweep finds where each toolpath starts in a posted file by its name in the toolpath's comment,
/// and the posts write a name cleaned (`PostComment.cleaned`: `"` as "in", parentheses as braces, non-ASCII dropped). A
/// name with a quote mark used to match nothing, so its moves were measured with the bit of the toolpath before it.
/// Fixture: `Fixtures/toolpath-names/quoted-names.nativecam` (a 1/4" rough, a 1/8" rest roughing, a ball finish, named
/// with an inch mark, parentheses, an apostrophe and curly quotes); the sweep runs it as one of its cases too.
@Suite struct ToolpathNameCommentTests {
    static func quoted() throws -> Project {
        try Project.decode(Data(contentsOf: GoldenPostTests.fixtures.appendingPathComponent("toolpath-names/quoted-names.nativecam")))
    }

    /// Every toolpath of the fixture is found where it starts, through every post, in the order it's cut.
    @Test func quotedNamesMatchTheirPostedComments() throws {
        let p = try Self.quoted()
        let job = CAMEngine.generate(p)
        let names = job.toolpaths.filter { !$0.isEmpty }.map(\.name)
        #expect(names.contains { $0.contains("\"") } && names.contains { $0.contains("'") } && names.contains { $0.contains("“") })
        var posts: [(String, String)] = [("Mach4", String(decoding: GoldenPostTests.post(p, job.toolpaths), as: UTF8.self))]
        for dialect in [Dialect.linuxCNC, Dialect.masso] {
            var post = GenericGCodePost(project: p, dialect: dialect, date: GoldenPostTests.date)
            post.timeZone = TimeZone(identifier: "UTC")!
            posts.append((dialect.name, post.post(job.toolpaths)))
        }
        for (label, gcode) in posts {
            let starts = InvariantSweep.toolpathStarts(gcode.components(separatedBy: "\n"), toolpaths: job.toolpaths)
            #expect(starts.map(\.name) == names, "\(label): \(starts.map(\.name)) vs \(names)")
        }
        // As the posts write it, the 1/8" rest roughing's name has no quote mark: matched as written before #373, it's lost.
        let rest = try #require(names.first { $0.hasPrefix("Rest rough") })
        #expect(!posts[0].1.lowercased().contains(rest.lowercased()))
        #expect(posts[0].1.contains("(Toolpath: Rest rough with 1/8in Upcut End Mill  Tool: T2"))
    }

    /// The gouge check measures the 1/8" rest roughing with its own bit: no false gouge from the 1/4" one (#372's case).
    @Test func theRestRoughingIsMeasuredWithItsOwnBit() throws {
        let p = try Self.quoted()
        let job = CAMEngine.generate(p)
        let output = try #require(JobExport.files(p, job: job))
        for f in output.files {
            let found = InvariantSweep.gouges(f.gcode, toolpaths: f.toolpaths, project: f.project, dialect: output.post.dialect)
            #expect(found.isEmpty, "\(found)")
        }
    }

    /// The tool number after the name is a whole word: T1 isn't T10, and a name inside another isn't taken for it.
    @Test func theToolNumberIsAWholeWord() {
        var a = Toolpath(id: UUID(), name: "Cut", tool: ToolLibrary.starter.tools[0], spindleRPM: 1, start: .zero, motions: [])
        a.tool.number = 1
        var b = a
        b.tool.number = 10
        let rows = ["(Toolpath: Cut  Tool: T10 1/4in End Mill)", "G1 X1", "(Cut T1)", "G1 X2"]
        let starts = InvariantSweep.toolpathStarts(rows, toolpaths: [a])
        #expect(starts.map(\.line) == [3], "\(starts)")
        #expect(InvariantSweep.toolpathStarts(rows, toolpaths: [b]).map(\.line) == [1])
    }

    /// One cleaner for the comments of both G-code posts: cleaning twice changes nothing.
    @Test func theCleanerIsIdempotentAndASCII() {
        let name = "Rough (1/4\" bit) – Joe's “ball” 90° × 2"
        let once = PostComment.cleaned(name)
        #expect(once == "Rough {1/4in bit} - Joe's ball 90deg x 2", "\(once)")
        #expect(PostComment.cleaned(once) == once)
        #expect(AvidMach4Post.Writer.comment(name) == "(\(once))")
    }
}
