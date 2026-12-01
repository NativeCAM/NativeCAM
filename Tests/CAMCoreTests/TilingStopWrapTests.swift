import Foundation
import Testing
@testable import CAMCore

/// #258: the stop at the start of each tile after the first (`TileSplitter.pinMessage`) names the holes to fit dowels in.
/// On a controller with a comment-length limit (Grbl's 80 characters, LinuxCNC's 255) it must be written whole, over
/// several comment lines, never cut short. Checked on every controller NativeCAM posts for, on the saved individual-tiles
/// job (`Fixtures/projects/tiled-grid-v9.nativecam`).
struct TilingStopWrapTests {
    static let families: [ControllerFamily] = [.mach4, .grbl, .grblHAL, .fluidNC, .carbideMotion, .linuxCNC, .uccnc, .masso,
                                               .centroid, .planetCNC, .buildbotics, .openSBP, .richAuto, .winCNC]

    /// A comment line's text, without its marks: "(…)", "'…" or "; …"; nil for a line that isn't a comment.
    static func comment(_ line: String) -> String? {
        if line.hasPrefix("("), line.hasSuffix(")") { return String(line.dropFirst().dropLast()) }
        if line.hasPrefix("'") { return String(line.dropFirst()) }
        if line.hasPrefix(";") { return String(line.dropFirst()).trimmingCharacters(in: .whitespaces) }
        return nil
    }

    @Test func tilingStopIsWrittenWholeWithinEachControllersLimit() throws {
        let saved = try GoldenPostTests.savedProject("tiled-grid-v9") { TilingRegistrationTests.gridSheet() }
        var checked = 0, limited = 0
        for family in Self.families {
            var p = saved
            p.machine.model = .custom
            p.machine.controller = ControllerProfile(family: family)
            guard PostProcessors.unavailableReason(for: p.machine) == nil, PostProcessors.post(for: p) != nil else { continue }
            let job = CAMEngine.generate(p)
            let stops = (job.tiling?.tiles ?? []).compactMap { $0.first?.spindleOffStop }
            #expect(stops.count == 3, "\(family.rawValue): \(stops)")
            let export = try #require(JobExport.files(p, job: job, date: GoldenPostTests.date), "\(family.rawValue)")
            let dialect = export.post.dialect
            checked += 1
            if dialect.maxLineLength != nil { limited += 1 }
            for file in export.files {
                let lines = FlipCatalogTests.lines(file.gcode)
                if let limit = dialect.maxLineLength {
                    let long = lines.filter { $0.count > limit }
                    #expect(long.isEmpty, "\(family.rawValue)\(file.suffix ?? ""): lines over \(limit): \(long)")
                }
                // Each tile's stop, whole, in its comments (wrapping breaks between words, so joined with spaces).
                guard dialect.writesComments, let tile = file.tile, tile > 0, let stop = file.toolpaths.first?.spindleOffStop else { continue }
                let text = lines.compactMap(Self.comment).map { $0.hasPrefix("MSG,") ? String($0.dropFirst(4)) : $0 }.joined(separator: " ")
                #expect(text.contains(stop), "\(family.rawValue) tile \(tile + 1): “\(stop)” not whole in its comments")
            }
        }
        #expect(checked >= 10)
        #expect(limited >= 2)   // Grbl's family and LinuxCNC have limits
    }
}
