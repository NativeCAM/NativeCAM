import CAMCore
import SwiftUI

// The checks under each toolpath in the sidebar, and the job's under Material & Machine (#220): a badge with the worst
// check's symbol and how many are outstanding, which opens and closes them, and the checks themselves.

extension Severity {
    /// The SF Symbol for a check: shape tells them apart, not colour alone.
    var symbol: String {
        switch self {
        case .error: "xmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .info: "info.circle"
        }
    }

    var tint: Color {
        switch self {
        case .error: .red
        case .warning: .orange
        case .info: .secondary
        }
    }

    /// What VoiceOver says before the check's message.
    var spokenName: String {
        switch self {
        case .error: "Error"
        case .warning: "Warning"
        case .info: "Note"
        }
    }
}

/// A row's badge: the worst check's symbol, the number outstanding (none for information alone), and a chevron. Clicking
/// it shows or hides the row's checks.
struct CheckBadgeButton: View {
    let badge: CheckBadge
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 3) {
                Image(systemName: badge.severity.symbol).foregroundStyle(badge.severity.tint)
                if badge.outstanding > 0 {
                    Text("\(badge.outstanding)").monospacedDigit().foregroundStyle(badge.severity.tint)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }
            .font(.caption)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help("\(badge.spoken.prefix(1).uppercased() + badge.spoken.dropFirst()): click to \(expanded ? "hide" : "show") \(badge.errors + badge.warnings + badge.notes == 1 ? "it" : "them")")
        .accessibilityLabel(badge.spoken)
        .accessibilityValue(expanded ? "Checks shown" : "Checks hidden")
        .accessibilityHint(expanded ? "Hides the checks" : "Shows the checks")
    }
}

/// A row's checks, worst first, each with its symbol and message. Past `limit`, the rest wait behind "Show n more".
struct CheckLines: View {
    let issues: [JobIssue]
    /// The toolpath's name is shared: its checks also show under the other toolpaths of that name.
    var sharedName: String?
    /// Show the toolpath each check names (the job's checks).
    var showOperation = false
    @Binding var showAll: Bool
    /// For a check's one-click fix (#169): the units its button shows, and what applies it.
    var units: LengthUnit?
    var applyFix: (JobIssue.Fix) -> Void = { _ in }
    static let limit = 20

    var body: some View {
        let shown = showAll ? issues : Array(issues.prefix(Self.limit))
        VStack(alignment: .leading, spacing: 4) {
            if let sharedName {
                Text("Another toolpath is also named “\(sharedName)”: these checks show under each.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            // Offsets: two toolpaths of one name can bring identical checks.
            ForEach(Array(shown.enumerated()), id: \.offset) { _, issue in
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        if showOperation, let op = issue.operation { Text(op).font(.caption).foregroundStyle(.secondary) }
                        Text(issue.message).font(.callout).lineLimit(1...6).fixedSize(horizontal: false, vertical: true)
                        if let units, let fix = issue.fix, case let .setStickout(_, number, mm) = fix {
                            // The human's click sets it: nothing else writes a stickout (#169).
                            Button("Set stickout to \(units.format(mm)) \(units.symbol)") { applyFix(fix) }
                                .controlSize(.small)
                                .help("Sets T\(number)'s stickout in every toolpath that uses it. Let the bit out this far in the collet before running.")
                        }
                    }
                } icon: {
                    Image(systemName: issue.severity.symbol).foregroundStyle(issue.severity.tint)
                }
                .accessibilityElement(children: issue.fix == nil ? .ignore : .contain)
                .accessibilityLabel("\(issue.severity.spokenName): \(showOperation ? issue.operation.map { "\($0), " } ?? "" : "")\(issue.message)")
                .contextMenu {
                    Button("Copy Check") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(issue.message, forType: .string)
                    }
                }
            }
            if issues.count > Self.limit {
                Button(showAll ? "Show fewer" : "Show \(issues.count - Self.limit) more") { showAll.toggle() }
                    .buttonStyle(.link).font(.caption)
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 4)
    }
}
