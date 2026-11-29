import Foundation

// How the app presents the job's checks (#220): under the toolpath each belongs to, with the worst one's icon and a
// count on the row, open while there's something outstanding, and reviewed before any program is exported. This reads
// the checks only: what's checked, each check's wording and its severity are the engine's (`CAMEngine.validate`,
// `GCodeCheck`), and the command line is unchanged.

extension Severity {
    /// Errors first, then warnings, then information.
    public var rank: Int {
        switch self {
        case .error: 0
        case .warning: 1
        case .info: 2
        }
    }

    /// Warnings and errors: what export asks you to acknowledge. Information never needs it.
    public var isOutstanding: Bool { self != .info }

    /// The most severe of `severities`; nil when there are none.
    public static func worst(_ severities: some Sequence<Severity>) -> Severity? {
        severities.min { $0.rank < $1.rank }
    }
}

/// What a toolpath's row (or a group's, or the job's) shows for its checks: the worst one's icon, and how many are
/// outstanding. Information is never counted, so a toolpath with only notes shows the icon with no number.
public struct CheckBadge: Equatable, Sendable {
    public var severity: Severity
    public var errors: Int
    public var warnings: Int
    public var notes: Int

    public init?(_ issues: [JobIssue]) {
        guard let worst = Severity.worst(issues.map(\.severity)) else { return nil }
        severity = worst
        errors = issues.count { $0.severity == .error }
        warnings = issues.count { $0.severity == .warning }
        notes = issues.count { $0.severity == .info }
    }

    /// Warnings and errors.
    public var outstanding: Int { errors + warnings }

    /// "1 error, 2 warnings", or "1 note" when there's only information: for VoiceOver and the badge's help.
    public var spoken: String {
        func n(_ count: Int, _ word: String) -> String? { count == 0 ? nil : "\(count) \(word)\(count == 1 ? "" : "s")" }
        let parts = outstanding > 0 ? [n(errors, "error"), n(warnings, "warning")] : [n(notes, "note")]
        return parts.compactMap { $0 }.joined(separator: ", ")
    }
}

/// The job's checks sorted under the toolpaths they belong to.
///
/// A check names its toolpath by name (`JobIssue.operation`), and two toolpaths can share a name, so a check is shown
/// under each toolpath of that name rather than guessed at or hidden. A check that names no toolpath, or a name no
/// toolpath has, is job-wide. A check about two toolpaths (run order, a shared tool number) stays under the one the
/// engine gave it; its message names the other.
public struct CheckIndex: Equatable, Sendable {
    public private(set) var byOperation: [UUID: [JobIssue]] = [:]
    public private(set) var jobWide: [JobIssue] = []
    /// Names more than one toolpath has whose checks are shown under each of them.
    public private(set) var sharedNames: Set<String> = []
    /// Where each toolpath's checks are in the job's list, so checks shown under two toolpaths of one name count once.
    private var positions: [UUID: [Int]] = [:]

    public init() {}

    public init(issues: [JobIssue], operations: [CAMOperation]) {
        var ids: [String: [UUID]] = [:]
        for op in operations { ids[op.name, default: []].append(op.id) }
        var placed: [UUID: [(offset: Int, issue: JobIssue)]] = [:]
        for (offset, issue) in issues.enumerated() {
            guard let name = issue.operation, let owners = ids[name] else {
                jobWide.append(issue)
                continue
            }
            if owners.count > 1 { sharedNames.insert(name) }
            for id in owners { placed[id, default: []].append((offset, issue)) }
        }
        for (id, list) in placed {
            let sorted = Self.ordered(list) { $0.issue.severity }
            byOperation[id] = sorted.map(\.issue)
            positions[id] = sorted.map(\.offset)
        }
        jobWide = Self.ordered(jobWide)
    }

    /// Errors, then warnings, then information; the engine's order within each.
    public static func ordered<T>(_ items: [T], severity: (T) -> Severity) -> [T] {
        items.enumerated().sorted { a, b in
            let (ra, rb) = (severity(a.element).rank, severity(b.element).rank)
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
    }

    static func ordered(_ issues: [JobIssue]) -> [JobIssue] { ordered(issues) { $0.severity } }

    public func issues(for operation: UUID) -> [JobIssue] { byOperation[operation] ?? [] }

    public func badge(for operation: UUID) -> CheckBadge? { CheckBadge(issues(for: operation)) }

    /// The checks on any of `operations` (a group's members), each once.
    public func issues(forAny operations: [UUID]) -> [JobIssue] {
        var seen = Set<Int>()
        let all = operations.flatMap { id in zip(positions[id] ?? [], issues(for: id)).map { (offset: $0, issue: $1) } }
        return Self.ordered(all.filter { seen.insert($0.offset).inserted }.sorted { $0.offset < $1.offset }.map(\.issue))
    }

    public var jobBadge: CheckBadge? { CheckBadge(jobWide) }
}

/// Whether each toolpath's checks (and the job's) are open in the sidebar. Kept per window, never saved.
///
/// Checks with a warning or an error open by themselves. Closed by hand, they stay closed until a check appears that
/// wasn't there when they were closed: a new one, or one whose message changed (a deeper cut is a different finding).
/// Checks with only information stay closed unless opened by hand.
public struct CheckDisclosure: Equatable, Sendable {
    public enum Key: Hashable, Sendable {
        case job
        case operation(UUID)
    }

    /// The outstanding checks each was showing when it was closed by hand.
    private var closed: [Key: Set<String>] = [:]
    /// Opened by hand while it had only information.
    private var opened: Set<Key> = []

    public init() {}

    static func outstanding(_ issues: [JobIssue]) -> Set<String> { Set(issues.filter { $0.severity.isOutstanding }.map(\.id)) }

    public func isExpanded(_ key: Key, issues: [JobIssue]) -> Bool {
        let now = Self.outstanding(issues)
        guard !now.isEmpty else { return opened.contains(key) && !issues.isEmpty }
        guard let wasShowing = closed[key] else { return true }
        return !now.isSubset(of: wasShowing)
    }

    public mutating func setExpanded(_ expanded: Bool, _ key: Key, issues: [JobIssue]) {
        if expanded {
            closed[key] = nil
            opened.insert(key)
        } else {
            closed[key] = Self.outstanding(issues)
            opened.remove(key)
        }
    }

    /// After the checks change: forgets what was closed by hand where nothing is outstanding now, so a check that
    /// comes back later opens again, and forgets toolpaths that are gone.
    public mutating func update(_ index: CheckIndex, operations: [UUID]) {
        let live = Set(operations)
        for key in closed.keys {
            let issues: [JobIssue]
            switch key {
            case .job: issues = index.jobWide
            case let .operation(id):
                guard live.contains(id) else { closed[key] = nil; continue }
                issues = index.issues(for: id)
            }
            if Self.outstanding(issues).isEmpty { closed[key] = nil }
        }
        opened = opened.filter { if case let .operation(id) = $0 { live.contains(id) } else { true } }
    }
}

/// What export shows before a program is written: every check that remains, grouped by toolpath, then the job's, then
/// the file's own (read back against the controller, the toolpaths and the machine).
///
/// - Errors block: the file isn't written, as `nativecam-cli post` refuses it. Every job error blocks every export, a
///   subset or a restart too, since a check about one toolpath can concern another.
/// - Warnings have to be acknowledged, on every export; nothing is remembered.
/// - Information is listed but needs nothing; with only information there's nothing to review.
public struct ExportReview: Sendable {
    public struct Item: Hashable, Sendable, Identifiable {
        public var severity: Severity
        public var message: String
        /// The file's line, for a check on the file.
        public var line: Int?
        /// The file, when the export writes several ("G-code - tile 1 of 2").
        public var file: String?
        public var id: String { "\(severity.rawValue):\(file ?? ""):\(line ?? 0):\(message)" }
        /// "Line 12: …" for a check on the file.
        public var text: String { (line.map { "Line \($0): " } ?? "") + message }
    }

    public struct Section: Hashable, Sendable, Identifiable {
        public enum Kind: Hashable, Sendable {
            case operation(UUID)
            case job
            case file
        }
        public var kind: Kind
        public var title: String
        public var items: [Item]
        public var id: Kind { kind }
    }

    public enum Decision: Equatable, Sendable {
        /// Nothing outstanding: export straight away.
        case clear
        /// Warnings: export once they're acknowledged.
        case needsAcknowledgement
        /// Errors: the file isn't written.
        case blocked
    }

    /// Warnings and errors, in sections: the toolpaths in run order, then the job, then the file.
    public private(set) var sections: [Section] = []
    /// Information, in the same sections.
    public private(set) var information: [Section] = []

    /// - Parameters:
    ///   - jobIssues: the job's checks (`JobResult.issues`), for the job actually exported.
    ///   - fileIssues: `GCodeCheck` on each file to be written, with the file's label when there are several.
    ///   - operations: the project's toolpaths, in run order.
    ///   - scope: for a subset or a restart, the toolpaths it writes. The others' warnings and information are left
    ///     out; their errors still block.
    public init(jobIssues: [JobIssue], fileIssues: [(file: String?, issue: GCodeCheck.Issue)], operations: [CAMOperation],
                scope: Set<UUID>? = nil) {
        let index = CheckIndex(issues: jobIssues, operations: operations)
        var all: [Section] = []
        for op in operations {
            let inScope = scope?.contains(op.id) ?? true
            let items = index.issues(for: op.id)
                .filter { inScope || $0.severity == .error }
                .map { Item(severity: $0.severity, message: $0.message) }
            if !items.isEmpty { all.append(Section(kind: .operation(op.id), title: op.name, items: items)) }
        }
        let job = index.jobWide.map { i in
            Item(severity: i.severity, message: i.operation.map { "\($0): \(i.message)" } ?? i.message)
        }
        if !job.isEmpty { all.append(Section(kind: .job, title: "Job", items: job)) }
        let file = CheckIndex.ordered(fileIssues.map { Item(severity: $0.issue.severity, message: $0.issue.message,
                                                            line: $0.issue.line, file: $0.file) }) { $0.severity }
        if !file.isEmpty { all.append(Section(kind: .file, title: "Exported file", items: file)) }
        for s in all {
            let outstanding = s.items.filter { $0.severity.isOutstanding }
            let notes = s.items.filter { !$0.severity.isOutstanding }
            if !outstanding.isEmpty { sections.append(Section(kind: s.kind, title: s.title, items: outstanding)) }
            if !notes.isEmpty { information.append(Section(kind: s.kind, title: s.title, items: notes)) }
        }
    }

    public var errorCount: Int { sections.reduce(0) { $0 + $1.items.count { $0.severity == .error } } }
    public var warningCount: Int { sections.reduce(0) { $0 + $1.items.count { $0.severity == .warning } } }
    public var noteCount: Int { information.reduce(0) { $0 + $1.items.count } }

    public var decision: Decision {
        if errorCount > 0 { return .blocked }
        return warningCount > 0 ? .needsAcknowledgement : .clear
    }

    /// Whether the file may be written once the review has been answered with `acknowledged`. Errors never pass.
    public func allowsExport(acknowledged: Bool) -> Bool {
        switch decision {
        case .clear: true
        case .needsAcknowledgement: acknowledged
        case .blocked: false
        }
    }
}
