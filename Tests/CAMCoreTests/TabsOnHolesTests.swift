import Foundation
import Testing
@testable import CAMCore

/// Evenly spaced tabs go only on the loops that free a part, never on a part's holes, whose slugs are scrap; and loops
/// too short for their tabs get one warning with the count, not one each (#307). Fixtures in `Fixtures/tabs-holes`.
struct TabsOnHolesTests {
    static func profile(_ p: inout Project, _ change: (inout ProfileParams) -> Void) {
        guard case .profile(var params) = p.operations[0].kind else { Issue.record("not a profile"); return }
        change(&params)
        p.operations[0].kind = .profile(params)
    }

    static func cut(_ p: Project) throws -> Toolpath {
        let job = CAMEngine.generate(p)
        return try #require(job.toolpaths.first)
    }

    /// The bug: the sign cut out round four 16 mm holes and a 80 mm one. Its six tabs are all on the sign's outline;
    /// neither the small holes (too short for tabs, which used to warn once each) nor the big one (which used to be
    /// tabbed, leaving its slug held in the hole) get any.
    @Test(arguments: [false, true])
    func aPartsHolesGetNoTabs(finishingPass: Bool) throws {
        var p = try InvariantSweep.project("tabs-holes/part-with-holes.nativecam")
        if finishingPass { Self.profile(&p) { $0.finishPass = ProfileFinishPass(allowance: 0.5) } }
        let sign = try #require(p.operations[0].shapeIDs.first)
        let tp = try Self.cut(p)
        let marks = try #require(tp.tabMarks)
        #expect(marks.count == 6)
        #expect(marks.allSatisfy { $0.shapeID == sign }, "\(marks.map(\.shapeID))")
        #expect(!tp.warnings.contains { $0.contains("too short") }, "\(tp.warnings)")
    }

    /// The control: a part nested in the big hole. That hole's loop holds the slug the nested part is tabbed to, so it
    /// keeps its tabs (as a part nested close in a frame's hole is held across the overlapping kerfs: `tabs-start`'s
    /// surrounded-part cases). The empty small holes still get none.
    @Test func aHoleWithAPartInItKeepsItsTabs() throws {
        let p = try InvariantSweep.project("tabs-holes/part-in-hole.nativecam")
        let id = { (name: String) in p.shapes.first { $0.name == name }?.id }
        let marks = try #require(try Self.cut(p).tabMarks)
        let sign = try #require(p.operations[0].shapeIDs.first)
        #expect(marks.filter { $0.shapeID == sign }.count == 6)
        #expect(marks.filter { $0.shapeID == id("Big hole") }.count == 6)
        #expect(marks.filter { $0.shapeID == id("Nested part") }.count == 6)
        #expect(marks.count == 18, "\(marks.count)")
    }

    /// The same rule for a 3D cut-out's fixed even tabs (#173's `HoldingTabs.evenMarks`): none on the empty holes, so a
    /// small hole no longer makes it give up (nil, the whole-floor hold); a hole with a part in it keeps its tabs.
    @Test func threeDCutOutTabsSkipEmptyHoles() throws {
        for (name, count) in [("part-with-holes", 6), ("part-in-hole", 18)] {
            let p = try InvariantSweep.project("tabs-holes/\(name).nativecam")
            guard case .profile(let params) = p.operations[0].kind else { Issue.record("not a profile"); return }
            let marks = try #require(HoldingTabs.evenMarks(p.operations[0], params: params, in: p), "\(name)")
            #expect(marks.count == count, "\(name)")
            let small = Set(p.shapes.filter { $0.name.hasPrefix("Small hole") }.map(\.id))
            #expect(!marks.contains { small.contains($0.shapeID) }, "\(name)")
        }
    }

    /// Tabs placed by hand on a hole are the user's choice, so they stay.
    @Test func aTabPlacedOnAHoleByHandStays() throws {
        var p = try InvariantSweep.project("tabs-holes/part-with-holes.nativecam")
        let big = try #require(p.shapes.first { $0.name == "Big hole" }?.id)
        Self.profile(&p) { $0.tabs.placed = [ContourMark(shapeID: big, point: Vec2(40, 0))] }
        let marks = try #require(try Self.cut(p).tabMarks)
        #expect(marks.count == 1)
        #expect(marks.first?.shapeID == big)
    }

    /// An inside cut's loops each free the piece inside them, so they keep their tabs.
    @Test func anInsideCutStillTabsItsLoops() throws {
        var p = try InvariantSweep.project("tabs-holes/part-with-holes.nativecam")
        let big = try #require(p.shapes.first { $0.name == "Big hole" }?.id)
        p.operations[0].shapeIDs = [big]
        Self.profile(&p) { $0.side = .inside }
        let marks = try #require(try Self.cut(p).tabMarks)
        #expect(marks.count == 6)
        #expect(marks.allSatisfy { $0.shapeID == big })
    }

    /// Three parts each too small for their tabs: one warning with the count.
    @Test func smallPartsWarnOnce() throws {
        let tp = try Self.cut(try InvariantSweep.project("tabs-holes/small-parts.nativecam"))
        let short = tp.warnings.filter { $0.contains("too short") }
        #expect(short == ["3 contours are too short for 6 tabs; tabs were skipped on them."])
    }

    /// The control: one part too small for its tabs keeps the single-loop wording.
    @Test func oneSmallPartKeepsItsWording() throws {
        let tp = try Self.cut(try InvariantSweep.project("tabs-holes/one-small-part.nativecam"))
        #expect(tp.warnings.filter { $0.contains("too short") } == ["A contour is too short for 6 tabs; tabs were skipped on it."])
    }

    /// Tabs placed by hand that are too long for their loops: one warning with the count too.
    @Test func placedTabsTooLongWarnOnce() throws {
        var p = try InvariantSweep.project("tabs-holes/small-parts.nativecam")
        let ids = p.operations[0].shapeIDs
        // A 40 mm tab and the bit's width take more than 80% of a 10 mm washer's loop.
        Self.profile(&p) {
            $0.tabs.placed = ids.map { ContourMark(shapeID: $0, point: Vec2(5, 0)) }
            $0.tabs.width = 40
        }
        let short = try Self.cut(p).warnings.filter { $0.contains("too long") }
        #expect(short.count == 1)
        #expect(short.first?.hasPrefix("3 tabs placed by hand are too long") == true, "\(short)")
    }
}
