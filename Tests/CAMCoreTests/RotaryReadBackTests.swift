import Foundation
import Testing
@testable import CAMCore

/// #342: a posted rotary file simulates round the blank, as its project does (`GCodeProgram.readBack`). Each job is
/// posted, the file read back with its project, and both simulated: the removed volume round the blank and on each face
/// must match. Fixtures in `Fixtures/rotary-readback` (listed in its README); the others are the rotary deviation and
/// indexing fixtures, posted as they are.
@Suite struct RotaryReadBackTests {
    static let dir = GoldenPostTests.fixtures.appendingPathComponent("rotary-readback")

    /// Loads a saved project. Update mode writes a missing one from `make`, but never replaces one.
    static func saved(_ name: String, make: () throws -> Project) throws -> Project {
        let url = dir.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    /// The demo pawn on an axis that turns the other way (the saved fixture, a valid job on A), here driven by B words:
    /// A flips back and the letter is read. B is set in code, not saved: `post`'s check refuses a B axis so far, so a
    /// saved B job would trip the invariant sweep with that error.
    static func pawnReversedB() throws -> Project {
        var p = try saved("pawn-reversed") {
            var p = try RotaryDeviationTests.pawn()
            p.name = "Pawn, reversed axis"
            p.machine.rotary?.reversed = true
            return p
        }
        p.machine.rotary?.letter = .b
        return p
    }

    /// What a simulation removed: round the blank, and on each face by its angle (0 ≤ angle < 360).
    struct Removed {
        var radial: Double?
        var faces: [Double: Double]
        var rapidCollisions: Int
        var wrapped: Int
        var indexed: Int
    }

    static func simulate(_ toolpaths: [Toolpath], _ p: Project) -> Removed {
        var s = SimulationSession(toolpaths: toolpaths, stock: p.stock, rapidRate: p.machine.rapidRateForEstimates,
                                  turnSpeed: p.machine.rotary?.drivenTurnSpeed)
        s.runToEnd()
        var faces: [Double: Double] = [:]
        for (i, a) in s.faceAngles.enumerated() where s.grid(face: i).removedVolume > 1 { faces[a] = s.grid(face: i).removedVolume }
        let cutting = toolpaths.filter { !$0.isEmpty }
        return Removed(radial: s.radialGrid?.removedVolume, faces: faces, rapidCollisions: s.rapidCollisions.count,
                       wrapped: cutting.filter { $0.wrapDiameter != nil }.count, indexed: cutting.filter { $0.wrapDiameter == nil }.count)
    }

    /// The project's own toolpaths simulated, and its posted file read back and simulated.
    static func both(_ p: Project, gcode: String? = nil) throws -> (project: Removed, file: Removed, read: GCodeProgram.ReadBack) {
        let job = CAMEngine.generate(p)
        let text = gcode ?? String(decoding: GoldenPostTests.post(p, job.toolpaths), as: UTF8.self)
        let letter = Character(p.machine.rotary?.letter.rawValue ?? "A")
        let program = try GCodeParser.parse(text, controller: Dialect.for(p.machine), rotaryLetter: letter)
        let read = program.readBack(tools: p.operations.map(\.tool) + ToolLibrary.starter.tools, project: p,
                                    fallback: ToolLibrary.starter.tools[0])
        return (simulate(job.toolpaths, p), simulate(read.toolpaths, p), read)
    }

    /// The file removes what the project does, round the blank and on every face, within 0.5% (the file's coordinates
    /// are rounded to its last decimal and its A to a thousandth of a degree).
    static func expectSame(_ name: String, _ r: (project: Removed, file: Removed, read: GCodeProgram.ReadBack),
                           sourceLocation: SourceLocation = #_sourceLocation) {
        func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= max(5, 0.005 * max(abs(a), abs(b))) }
        let (p, f) = (r.project, r.file)
        #expect((p.radial == nil) == (f.radial == nil), "\(name): round the blank \(String(describing: p.radial)) vs \(String(describing: f.radial))",
                sourceLocation: sourceLocation)
        if let a = p.radial, let b = f.radial {
            #expect(close(a, b), "\(name): removed round the blank \(a) mm³ by the project, \(b) mm³ by the file", sourceLocation: sourceLocation)
        }
        #expect(p.faces.keys.sorted() == f.faces.keys.sorted(), "\(name): faces \(p.faces.keys.sorted()) vs \(f.faces.keys.sorted())",
                sourceLocation: sourceLocation)
        for (angle, a) in p.faces {
            let b = f.faces[angle] ?? 0
            #expect(close(a, b), "\(name): removed on the face at \(angle)° \(a) mm³ by the project, \(b) mm³ by the file",
                    sourceLocation: sourceLocation)
        }
        #expect(f.rapidCollisions == p.rapidCollisions, "\(name): rapids through material \(p.rapidCollisions) vs \(f.rapidCollisions)",
                sourceLocation: sourceLocation)
        #expect(r.read.toolpaths.count == r.read.lines.count, sourceLocation: sourceLocation)
        #expect(zip(r.read.toolpaths, r.read.lines).allSatisfy { $0.motions.count == $1.count }, sourceLocation: sourceLocation)
    }

    static let fixtureCases = [
        "turned-profile/baluster-round",            // a Turned Profile: roughing and finish, wrapped
        "deviation/rotary/pawn",                    // a Rounding and a 3D rotary finish
        "deviation/rotary/pawn-along-y",            // the same on an axis along Y
        "deviation/rotary/baluster-pin-holes",      // a turning, then pin holes indexed on four faces
        "deviation/wrapped/wrapped-sign",           // a wrapped blank: profiles, pocket and holes round it
        "deviation/wrapped/profile-leads",          // wrapped profiles with leads
        "rotary-indexed/pockets-meet-at-corner",    // indexed pockets, the blank turned by hand
        "deviation/indexed/square-bar-faces",       // a square bar, four faces turned by hand
    ]

    @Test(arguments: fixtureCases)
    func aPostedRotaryFileSimulatesAsItsProjectDoes(_ name: String) throws {
        let p = try Project.decode(Data(contentsOf: GoldenPostTests.fixtures.appendingPathComponent(name + ".nativecam")))
        let r = try Self.both(p)
        Self.expectSame(name, r)
    }

    /// Wrapped toolpaths come back wrapped, and indexed ones on their faces at the angles they were cut.
    @Test func wrappedAndIndexedToolpathsAreToldApart() throws {
        let p = try Project.decode(Data(contentsOf: GoldenPostTests.fixtures.appendingPathComponent("deviation/rotary/baluster-pin-holes.nativecam")))
        let r = try Self.both(p)
        #expect(r.file.wrapped > 0 && r.file.indexed >= 4, "\(r.file)")
        #expect(r.file.faces.keys.sorted() == [0, 90, 180, 270])
        let angles = Set(r.read.toolpaths.compactMap { $0.indexAngle.map(RotaryIndex.normalized) })
        #expect(angles == [0, 90, 180, 270], "\(angles)")
        // Before #342 every move went on one face at A0, and nothing round the blank.
        let flat = Self.simulate(try GCodeParser.parse(String(decoding: GoldenPostTests.post(p), as: UTF8.self))
            .toolpaths(tools: p.operations.map(\.tool), frame: RotaryFrame(p), fallback: ToolLibrary.starter.tools[0]), p)
        #expect(flat.radial == nil && flat.faces.count == 1)
    }

    /// A reversed axis driven by B words: A flipped back, the letter read from the project.
    @Test func aReversedAxisOnBReadsBack() throws {
        let p = try Self.pawnReversedB()
        let r = try Self.both(p)
        let text = String(decoding: GoldenPostTests.post(p), as: UTF8.self)
        #expect(text.contains(" B") && !text.contains(" A-") && !text.contains(" A1"))
        Self.expectSame("pawn-reversed-b", r)
        // Read with the default letter, nothing turns: every cut lands on the face at 0°.
        let asA = try GCodeParser.parse(text).readBack(tools: p.operations.map(\.tool), project: p, fallback: ToolLibrary.starter.tools[0])
        #expect(asA.toolpaths.allSatisfy { $0.wrapDiameter == nil })
    }

    /// A controller without G93 (LinuxCNC with per-minute rotary feeds): the same moves, the same result.
    @Test func perMinuteRotaryFeedsReadBack() throws {
        let p = try RotaryDeviationTests.pawn()
        var dialect = Dialect.linuxCNC
        dialect.inverseTime = false
        dialect.rotaryFeed = .linearAxesOnly
        var post = GenericGCodePost(project: p, dialect: dialect, date: GoldenPostTests.date)
        post.timeZone = TimeZone(identifier: "UTC")!
        let text = post.post(CAMEngine.generate(p).toolpaths)
        #expect(!text.contains("G93"))
        Self.expectSame("pawn on LinuxCNC per minute", try Self.both(p, gcode: text))
    }

    /// A move in inverse time takes what its F word says round the blank: the file's job time is within a few percent
    /// of the project's own timing of the same moves (the project's adds the turns between toolpaths the same way).
    @Test func inverseTimeMovesAreTimedByTheirFWords() throws {
        let p = try RotaryDeviationTests.baluster()
        let job = CAMEngine.generate(p)
        let text = String(decoding: GoldenPostTests.post(p, job.toolpaths), as: UTF8.self)
        let read = try GCodeParser.parse(text, controller: .avidMach4).readBack(tools: p.operations.map(\.tool), project: p,
                                                                                fallback: ToolLibrary.starter.tools[0])
        func duration(_ tps: [Toolpath]) -> Double {
            SimulationSession(toolpaths: tps, stock: p.stock, rapidRate: p.machine.rapidRateForEstimates,
                              turnSpeed: p.machine.rotary?.drivenTurnSpeed).timeline.duration
        }
        let own = duration(job.toolpaths), file = duration(read.toolpaths)
        #expect(abs(own - file) < 0.03 * own, "project \(own) s, file \(file) s")
    }

    /// End to end: `sim` of the posted baluster with its project runs round the blank and compares clean, against the
    /// turned profile (#355); `--against allowance` is refused, the Turned Profile's finish having run.
    @Test(.enabled(if: CLIImportTests.cliBuilt)) func theCommandLineSimulatesAPostedRotaryFileRoundTheBlank() throws {
        _ = try RotaryDeviationTests.baluster()
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("rotary-readback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }
        let posted = try CLIImportTests.run(["post", "deviation/rotary/baluster.nativecam", "-o", "<out>/b.tap"], out: out)
        #expect(posted.status == 0, "\(posted.text)")
        let project = try CLIImportTests.run(["sim", "deviation/rotary/baluster.nativecam"], out: out)
        let t = try CLIImportTests.run(["sim", "<out>/b.tap", "--project", "deviation/rotary/baluster.nativecam", "--deviation",
                                        "--fail-on-gouge"], out: out)
        #expect(t.status == 0, "\(t.text)")
        #expect(!t.text.contains("Face at 0°"), "\(t.text)")
        func wrapped(_ text: String) -> String? { text.components(separatedBy: "\n").first { $0.contains("Wrapped toolpaths: removed") } }
        #expect(wrapped(t.text) != nil && wrapped(t.text) == wrapped(project.text), "\(t.text)\n\(project.text)")
        #expect(t.text.contains("Deviation vs the turned profile on"), "\(t.text)")
        #expect(t.text.contains("Gouge: none beyond tolerance"), "\(t.text)")
        #expect(!t.text.contains("rapid move(s) cut through material"), "\(t.text)")

        let allowance = try CLIImportTests.run(["sim", "<out>/b.tap", "--project", "deviation/rotary/baluster.nativecam", "--deviation",
                                                "--against", "allowance"], out: out)
        #expect(allowance.status == 1)
        #expect(allowance.text.contains("Turned Profile's, whose finish always runs with it"), "\(allowance.text)")

        // Without its project the file is flat, and says so.
        let bare = try CLIImportTests.run(["sim", "<out>/b.tap"], out: out)
        #expect(bare.text.contains("[warning] This program turns a rotary axis (A words), but no project is given"), "\(bare.text)")
    }
}
