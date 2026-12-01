import Foundation
import Testing
@testable import CAMCore

/// `examples/Demo Shelf Parts.nativecam` stands for the app's shelf demo (File ▸ New Demo Shelf Parts, `demonest`), and
/// the frames-and-coasters demo (`demosheets`) uses the same bit. Its stickout decides how far Nest Parts keeps the parts
/// from the clamps (#240), so a copy that drifts from the demo nests differently (#254).
@Suite struct ShelfExampleTests {
    static let example = GoldenPostTests.fixtures.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("examples/Demo Shelf Parts.nativecam")

    @Test func theExampleHasTheDemosStickout() throws {
        let project = try Project.decode(Data(contentsOf: Self.example))
        let stickouts = Set(project.operations.map(\.tool.stickout))
        #expect(stickouts.count == 1, "\(stickouts)")
        for demo in [Project.demoNesting(), Project.demoNestingSheets()] {
            #expect(Set(demo.operations.map(\.tool.stickout)) == stickouts, "\(demo.name)")
        }
        #expect(abs((stickouts.first ?? 0) - 1.625.inch) < 1e-9)
    }
}
