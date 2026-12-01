import Foundation
import Testing
@testable import CAMCore

/// The registration-hole checks shared by tiling and two-sided jobs (#175), called directly, with no tile lines. Tiling's
/// own use of them is covered by its goldens and checks (`TilingTests`), which this move leaves unchanged.
struct RegistrationTests {
    /// A 300 × 200 board with a 40 mm circle cut out at (150, 100), and a clamp at its lower left corner.
    static func job() -> (Project, [Toolpath], [KeepOut]) {
        let circle = DesignShape(name: "Disc", kind: .circle(radius: 20), position: Vec2(150, 100))
        let op = CAMOperation(name: "Cut out disc", kind: .profile(ProfileParams(depth: DepthSettings(cutDepth: 19))),
                              shapeIDs: [circle.id], tool: ToolLibrary.starter.tool(number: 1)!)
        let stock = Stock(width: 300, height: 200, thickness: 19, materialName: "Plywood", clearanceHeight: 10, plungeHeight: 2)
        let project = Project(name: "Registration", stock: stock, machine: .avidPRO6060, shapes: [circle], operations: [op])
        let toolpaths = CAMEngine.generate(project).toolpaths
        let clamp = KeepOut(outline: Polyline([Vec2(0, 0), Vec2(30, 0), Vec2(30, 30), Vec2(0, 30)], closed: true), height: 0)
        return (project, toolpaths, [clamp])
    }

    @Test func blockerNamesWhatAHoleWouldGoOn() throws {
        let (project, toolpaths, clamps) = Self.job()
        #expect(!toolpaths.isEmpty)
        let blocked = Registration.blocker(project, toolpaths: toolpaths, radius: 3, keepOuts: clamps)
        #expect(blocked(Vec2(10, 10)) == "a clamp or keep-out area")
        #expect(blocked(Vec2(150, 100)) == "the design (“Disc”)")
        // Just outside the circle, where the bit runs round it.
        #expect(blocked(Vec2(150, 124))?.hasPrefix("where") == true)
        #expect(blocked(Vec2(260, 170)) == nil)
        // Off the board, nothing but clamps counts.
        #expect(blocked(Vec2(-50, 100)) == nil)
    }

    @Test func blockerOnlyLooksAtTheCutsItsToldTo() {
        let (project, toolpaths, clamps) = Self.job()
        let none = Registration.blocker(project, toolpaths: toolpaths, radius: 3, keepOuts: clamps, near: { _, _ in false })
        #expect(none(Vec2(150, 124)) == nil)
    }

    @Test func holeIssues() {
        let (project, toolpaths, clamps) = Self.job()
        let holes = [Registration.Hole(point: Vec2(150, 100), place: "Hole 1", dowel: ", and a dowel stands in it"),
                     Registration.Hole(point: Vec2(3, 100), place: "Hole 2"),
                     Registration.Hole(point: Vec2(260, 170), place: "Hole 3")]
        let issues = Registration.holeIssues(holes, radius: 3, cuts: toolpaths, project: project, fix: "Move it.")
        #expect(issues.allSatisfy { $0.operation == Registration.name })
        #expect(issues.contains { $0.severity == .error && $0.message == "Hole 1 drills through the design (“Disc”). Move it." })
        #expect(issues.contains { $0.severity == .warning && $0.message.hasPrefix("Hole 2 is ") && $0.message.contains("edge") })
        #expect(!issues.contains { $0.message.hasPrefix("Hole 3") })
        let clamped = Registration.keepOutIssues([Vec2(10, 10), Vec2(260, 170)], radius: 3, keepOuts: clamps, project: project)
        #expect(clamped.count == 1 && clamped[0].severity == .error)
    }

    @Test func toolChecks() throws {
        let (project, _, _) = Self.job()
        var issues: [JobIssue] = []
        var settings = RegistrationHoles()
        settings.diameter = 0.01
        #expect(Registration.tool(settings, depth: 25, project: project, setup: "Job Setup ▸ Two sides", issues: &issues) == nil)
        #expect(issues.count == 1 && issues[0].severity == .error && issues[0].message.hasSuffix("in Job Setup ▸ Two sides."))
    }
}
