import Foundation
import Testing
@testable import CAMCore

/// #262: a restart that begins in side B's first toolpath of a two-sided job must not repeat the turn-over stop. The
/// board is already turned over and on its dowels; turned again it would still seat (the holes mirror across the turn)
/// and side B would be cut into side A's face. Checked on every controller NativeCAM posts for, from the start of the
/// toolpath and from a line inside it, on `Fixtures/flip/restart-side-b-thick-tabs.nativecam`.
struct FlipRestartTests {
    static let families: [ControllerFamily] = [.mach4, .grbl, .grblHAL, .fluidNC, .carbideMotion, .linuxCNC, .uccnc, .masso,
                                               .centroid, .planetCNC, .buildbotics, .openSBP, .richAuto, .winCNC]

    /// The shelf with tabs thick enough to stand under side A's chamfer (#272): `restart-side-b` as first saved cuts its
    /// tabs through, which is now refused.
    static func shelf() throws -> Project { try FlipCatalogTests.edgeCase("restart-side-b-thick-tabs") { FlipCatalogTests.shelf() } }

    /// The project on each controller with a post: Avid's Mach4 profile, then every family.
    static func machines() throws -> [(name: String, project: Project)] {
        let p = try shelf()
        var out = [("Avid Mach4", p)]
        for f in families {
            let q = FlipCatalogTests.on(f, units: .inch, p)
            guard PostProcessors.unavailableReason(for: q.machine) == nil, PostProcessors.post(for: q) != nil else { continue }
            out.append((f.rawValue, q))
        }
        return out
    }

    /// Whether a file still holds the turn-over stop's message.
    static func turnsOver(_ gcode: String) -> Bool {
        gcode.contains("Side B of 2, spindle off") || gcode.contains("turn the board over")
    }

    /// The program stops in a file (M0, M00, PAUSE), found without comments (RichAuto writes none). Only up to OpenSBP's
    /// END: the PAUSE in its units-error handler after it isn't one of the program's stops.
    static func stops(_ lines: [String]) -> [Int] {
        let end = lines.firstIndex { $0.trimmingCharacters(in: .whitespaces) == "END" } ?? lines.count
        return lines.indices.filter { $0 < end && ["M0", "M00", "PAUSE"].contains(lines[$0].trimmingCharacters(in: .whitespaces)) }
    }

    @Test func restartInSideBsFirstToolpathDropsTheTurnOverStop() throws {
        let machines = try Self.machines()
        #expect(machines.count >= 10, "\(machines.map(\.name))")
        for (name, p) in machines {
            let job = CAMEngine.generate(p)
            #expect(FlipCatalogTests.errors(job).isEmpty, "\(name): \(FlipCatalogTests.errors(job))")
            let export = try #require(JobExport.files(p, job: job, date: GoldenPostTests.date), "\(name)")
            let fileB = try #require(export.files.firstIndex { $0.side == .b }, "\(name)")
            // The full side B file has the stop; that's what a restart must leave out.
            let dialect = export.post.dialect
            let lines = FlipCatalogTests.lines(export.files[fileB].gcode)
            let stop = try #require(Self.stops(lines).first, "\(name): side B's file has no stop")
            if dialect.writesComments { #expect(Self.turnsOver(export.files[fileB].gcode), "\(name): side B's file lost its message") }

            // From the start of side B's first toolpath.
            let fromStart = try Restart.make(p, job: job, request: Restart.Request(file: fileB, toolpath: 0), date: GoldenPostTests.date)
            // From a line inside it (snapped back to the start of its pass, as the reported restart did).
            let cutting = try #require(lines.indices.first { $0 > stop && (lines[$0].hasPrefix("G1 ") || lines[$0].hasPrefix("G01 ")
                || lines[$0].hasPrefix("M3,") || lines[$0].hasPrefix("M2,")) }, "\(name)")
            let fromLine = try Restart.make(p, job: job, request: Restart.Request(file: fileB, start: .line(cutting + 1)),
                                            date: GoldenPostTests.date)
            #expect(fromLine.point.toolpath == 0, "\(name)")

            // Without the restart's own pause the file stops nowhere: the turn-over stop is gone, comments or not.
            let noPause = try Restart.make(p, job: job, request: Restart.Request(file: fileB, toolpath: 0, pauseAbove: false),
                                           date: GoldenPostTests.date)
            #expect(Self.stops(FlipCatalogTests.lines(noPause.file.gcode)).isEmpty, "\(name): a restart without its pause still stops")

            for (how, restart) in [("from the toolpath", fromStart), ("from a line", fromLine)] {
                let g = restart.file.gcode
                #expect(Self.stops(FlipCatalogTests.lines(g)).count == 1, "\(name) \(how): only the restart's own pause")
                #expect(!Self.turnsOver(g), "\(name) \(how): the restart repeats the turn-over stop")
                #expect(restart.header.contains("Side B up: the board must already be turned over and on its dowels"), "\(name) \(how)")
                #expect(restart.header.first == "RESTART of Flip shelf - side B of 2", "\(name) \(how): \(restart.header.first ?? "")")
                if dialect.writesComments {
                    #expect(g.contains("Side B up, don't turn it over: check the tool is over the restart point"), "\(name) \(how)")
                }
                let errors = restart.issues.filter { $0.severity == .error }
                #expect(errors.isEmpty, "\(name) \(how): \(errors.map(\.text))")
            }
        }
    }

    /// A restart on side A, and a restart of a one-sided job, keep the usual pause.
    @Test func otherRestartsKeepTheUsualPause() throws {
        let p = try Self.shelf()
        let job = CAMEngine.generate(p)
        let export = try #require(JobExport.files(p, job: job, date: GoldenPostTests.date))
        let fileA = try #require(export.files.firstIndex { $0.side == .a })
        let a = try Restart.make(p, job: job, request: Restart.Request(file: fileA, toolpath: 1), date: GoldenPostTests.date)
        #expect(a.file.gcode.contains(Restart.pauseMessage))
        #expect(!a.header.contains { $0.hasPrefix("Side B up") })
        #expect(a.header.first == "RESTART of Flip shelf - side A of 2")
    }

    /// The Mach4 restart from side B's first toolpath, as written: no turn-over stop, the side B pause, then the tool change.
    @Test func mach4RestartGolden() throws {
        let p = try Self.shelf()
        let job = CAMEngine.generate(p)
        let export = try #require(JobExport.files(p, job: job, date: GoldenPostTests.date))
        let fileB = try #require(export.files.firstIndex { $0.side == .b })
        let restart = try Restart.make(p, job: job, request: Restart.Request(file: fileB, toolpath: 0), date: GoldenPostTests.date)
        try FlipCatalogTests.check(restart.file.gcode, golden: "restart-side-b-first-toolpath.tap")
    }
}
