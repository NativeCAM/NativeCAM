import Foundation
import Testing
@testable import CAMCore

/// How checks are presented (#220): sorted under their toolpaths, badged by the worst, opened while something is
/// outstanding, and reviewed before export, where errors block and warnings need acknowledging. Saved projects in
/// `Fixtures/checks` (written by NativeCAM with `NATIVECAM_UPDATE_GOLDENS=1` when missing, never replaced) give real
/// jobs' checks; the rest use made-up checks to pin the rules down.
struct CheckPresentationTests {
    static let folder = GoldenPostTests.fixtures.appendingPathComponent("checks")

    static func saved(_ name: String, make: () -> Project) throws -> Project {
        let url = folder.appendingPathComponent(name + ".nativecam")
        if GoldenPostTests.updating, !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try make().encoded().write(to: url)
        }
        return try Project.decode(Data(contentsOf: url))
    }

    // MARK: The saved projects

    /// The demo sign with the pocket's spindle set to 30,000 RPM (a warning: past the spindle's range) and the cut-out's
    /// end mill given 1/2" flutes (a warning: deeper than its cutting length), beside the demo's notes.
    static func mixed() -> Project {
        var p = Project.demoSign()
        p.name = "Mixed checks"
        p.operations[1].tool.cutting.spindleRPM = 30_000
        p.operations[3].tool.fluteLength = 0.5.inch
        return p
    }

    /// Two V-carves of the title round a pocket: no toolpath has a check, and the job notes that another run order
    /// saves a tool change.
    static func jobWideOnly() -> Project {
        var p = Project.demoSign()
        p.name = "Job-wide checks only"
        var again = p.operations[0]
        again.id = UUID(uuidString: "C4EC0220-0000-4000-8000-000000000001")!
        again.name = "V-carve title again"
        p.operations = [p.operations[0], p.operations[1], again]
        return p
    }

    /// The demo sign with the V-bit renumbered T1: the pocket, just after it, uses T1 for a different bit, so the tool
    /// change would be skipped. An error under the pocket that names the V-carve.
    static func error() -> Project {
        var p = Project.demoSign()
        p.name = "Error"
        p.operations[0].tool.number = 1
        return p
    }

    /// The demo sign with the drill named like the cut-out.
    static func duplicateNames() -> Project {
        var p = Project.demoSign()
        p.name = "Duplicate names"
        p.operations[2].name = "Cut out sign"
        return p
    }

    @Test func mixedChecksSortUnderTheirToolpaths() throws {
        let p = try Self.saved("mixed-checks", make: Self.mixed)
        let job = CAMEngine.generate(p)
        let index = CheckIndex(issues: job.issues, operations: p.operations)
        // Every check is somewhere, once (no shared names here).
        #expect(index.byOperation.values.map(\.count).reduce(0, +) + index.jobWide.count == job.issues.count)
        let cutOut = p.operations[3].id
        let badge = try #require(index.badge(for: cutOut), "\(job.issues)")
        #expect(badge.severity == .warning)
        #expect(badge.warnings >= 1 && badge.notes >= 1)
        // Warnings before information under a toolpath.
        let ranks = index.issues(for: cutOut).map(\.severity.rank)
        #expect(ranks == ranks.sorted())
        #expect(index.badge(for: p.operations[1].id)?.severity == .warning, "\(job.issues)")
        // The drill has information only: an icon, no count.
        let drill = try #require(index.badge(for: p.operations[2].id))
        #expect(drill.severity == .info && drill.outstanding == 0 && drill.spoken == "1 note")
        #expect(ExportReview(jobIssues: job.issues, fileIssues: [], operations: p.operations).decision == .needsAcknowledgement)
    }

    @Test func jobWideChecksGoToTheJob() throws {
        let p = try Self.saved("job-wide-only", make: Self.jobWideOnly)
        let job = CAMEngine.generate(p)
        let index = CheckIndex(issues: job.issues, operations: p.operations)
        #expect(!job.issues.isEmpty)
        #expect(index.byOperation.isEmpty, "\(job.issues)")
        #expect(index.jobWide.count == job.issues.count)
        #expect(index.jobBadge?.severity == .info)
        // Information only: nothing to review.
        let review = ExportReview(jobIssues: job.issues, fileIssues: [], operations: p.operations)
        #expect(review.decision == .clear && review.sections.isEmpty && review.noteCount == job.issues.count)
        #expect(review.information.map(\.title) == ["Job"])
    }

    @Test func anErrorBlocksExport() throws {
        let p = try Self.saved("error", make: Self.error)
        let job = CAMEngine.generate(p)
        #expect(job.hasErrors)
        let index = CheckIndex(issues: job.issues, operations: p.operations)
        // Under the pocket, naming the V-carve.
        let pocket = p.operations[1]
        let error = try #require(index.issues(for: pocket.id).first, "\(job.issues)")
        #expect(error.severity == .error && error.message.contains("“V-carve title”"), "\(error)")
        #expect(index.badge(for: pocket.id)?.severity == .error)
        let review = ExportReview(jobIssues: job.issues, fileIssues: [], operations: p.operations)
        #expect(review.decision == .blocked)
        #expect(!review.allowsExport(acknowledged: true))
        #expect(review.sections.first?.items.first?.severity == .error)
        // Exporting only the V-carve: the error under the pocket still blocks, and only it is listed from outside.
        let subset = ExportReview(jobIssues: job.issues, fileIssues: [], operations: p.operations, scope: [p.operations[0].id])
        #expect(subset.decision == .blocked)
        #expect(subset.sections.flatMap(\.items).allSatisfy { $0.severity == .error })
    }

    @Test func aSharedNameShowsUnderEachToolpath() throws {
        let p = try Self.saved("duplicate-names", make: Self.duplicateNames)
        let job = CAMEngine.generate(p)
        let index = CheckIndex(issues: job.issues, operations: p.operations)
        #expect(index.sharedNames == ["Cut out sign"])
        let drill = index.issues(for: p.operations[2].id), cutOut = index.issues(for: p.operations[3].id)
        #expect(!drill.isEmpty && drill == cutOut)
        // A group of both counts each check once.
        #expect(index.issues(forAny: [p.operations[2].id, p.operations[3].id]).count == drill.count)
    }

    // MARK: The rules

    static let a = CAMOperation(id: UUID(), name: "A", kind: .pocket(PocketParams(depth: DepthSettings(cutDepth: 1))),
                                shapeIDs: [], tool: ToolLibrary.starter.tool(number: 1)!)
    static var b: CAMOperation { var o = a; o.id = UUID(uuidString: "C4EC0220-0000-4000-8000-0000000000B0")!; o.name = "B"; return o }

    @Test func orderIsErrorsThenWarningsThenInformationKeepingTheEnginesOrder() {
        let issues = [JobIssue(.info, "i1", operation: "A"), JobIssue(.warning, "w1", operation: "A"),
                      JobIssue(.error, "e1", operation: "A"), JobIssue(.warning, "w2", operation: "A"),
                      JobIssue(.info, "elsewhere", operation: "Gone"), JobIssue(.warning, "job")]
        let index = CheckIndex(issues: issues, operations: [Self.a])
        #expect(index.issues(for: Self.a.id).map(\.message) == ["e1", "w1", "w2", "i1"])
        // A name no toolpath has, and no name, are the job's.
        #expect(index.jobWide.map(\.message) == ["job", "elsewhere"])
        let badge = index.badge(for: Self.a.id)
        #expect(badge?.severity == .error && badge?.outstanding == 3 && badge?.spoken == "1 error, 2 warnings")
        #expect(Severity.worst([]) == nil)
    }

    @Test func disclosureOpensOnOutstandingAndReopensOnANewCheck() {
        let key = CheckDisclosure.Key.operation(Self.a.id)
        var d = CheckDisclosure()
        let note = [JobIssue(.info, "n", operation: "A")]
        let warn = [JobIssue(.warning, "w", operation: "A")]
        #expect(!d.isExpanded(key, issues: []))
        #expect(!d.isExpanded(key, issues: note))
        #expect(d.isExpanded(key, issues: warn))
        // Closed by hand: stays closed while it shows the same checks, or fewer.
        d.setExpanded(false, key, issues: warn + note)
        #expect(!d.isExpanded(key, issues: warn))
        // A new check, or a changed message, opens it again.
        #expect(d.isExpanded(key, issues: warn + [JobIssue(.warning, "w2", operation: "A")]))
        #expect(d.isExpanded(key, issues: [JobIssue(.warning, "w (changed)", operation: "A")]))
        // Information alone never reopens it.
        #expect(!d.isExpanded(key, issues: warn + [JobIssue(.info, "n2", operation: "A")]))
        // Once nothing is outstanding the closing is forgotten, so the same warning coming back opens it.
        d.update(CheckIndex(issues: note, operations: [Self.a]), operations: [Self.a.id])
        #expect(d.isExpanded(key, issues: warn))
        // Information opened by hand stays open; closed, it closes.
        d.setExpanded(true, key, issues: note)
        #expect(d.isExpanded(key, issues: note))
        d.setExpanded(false, key, issues: note)
        #expect(!d.isExpanded(key, issues: note))
        // The job's checks follow the same rule.
        #expect(d.isExpanded(.job, issues: [JobIssue(.error, "post")]))
    }

    @Test func reviewGroupsByToolpathThenJobThenFile() {
        let issues = [JobIssue(.warning, "b warns", operation: "B"), JobIssue(.info, "a note", operation: "A"),
                      JobIssue(.warning, "a warns", operation: "A"), JobIssue(.warning, "job warns")]
        let file: [(file: String?, issue: GCodeCheck.Issue)] = [(" - tile 2 of 2", GCodeCheck.Issue(.warning, line: 12, "slow")),
                                                                (nil, GCodeCheck.Issue(.info, "unchecked"))]
        let r = ExportReview(jobIssues: issues, fileIssues: file, operations: [Self.a, Self.b])
        #expect(r.sections.map(\.title) == ["A", "B", "Job", "Exported file"])
        #expect(r.sections.last?.items.first?.text == "Line 12: slow")
        #expect(r.sections.last?.items.first?.file == " - tile 2 of 2")
        #expect(r.information.map(\.title) == ["A", "Exported file"])
        #expect(r.decision == .needsAcknowledgement && r.warningCount == 4 && r.noteCount == 2)
        #expect(!r.allowsExport(acknowledged: false) && r.allowsExport(acknowledged: true))
        // A subset of B leaves A's warning out, keeps the job's.
        let subset = ExportReview(jobIssues: issues, fileIssues: [], operations: [Self.a, Self.b], scope: [Self.b.id])
        #expect(subset.sections.map(\.title) == ["B", "Job"])
        // An error in the file blocks, however it's answered.
        let bad = ExportReview(jobIssues: [], fileIssues: [(nil, GCodeCheck.Issue(.error, line: 3, "units"))], operations: [Self.a])
        #expect(bad.decision == .blocked && !bad.allowsExport(acknowledged: true) && !bad.allowsExport(acknowledged: false))
        #expect(ExportReview(jobIssues: [], fileIssues: [], operations: []).allowsExport(acknowledged: false))
    }
}
