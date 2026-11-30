import AppKit
import CAMCore
import SwiftUI

/// The checks that remain when a program is exported (#220), reviewed before the save panel: grouped by toolpath, then
/// the job, then the file itself. Errors block, and the sheet says so; warnings have to be acknowledged, every export;
/// information is listed, folded, and needs nothing. Return never acknowledges: the sheet has no default button.
struct ExportChecksView: View {
    let review: ExportReview
    /// "3 files and a setup sheet", "an air cut", "the restart": what will be written.
    let what: String
    let finish: (_ acknowledged: Bool) -> Void
    @State private var showNotes = false

    static let size = NSSize(width: 580, height: 560)

    var body: some View {
        let blocked = review.decision == .blocked
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: blocked ? Severity.error.symbol : Severity.warning.symbol)
                    .font(.system(size: 28)).foregroundStyle(blocked ? Severity.error.tint : Severity.warning.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(blocked ? "Can't Export" : "Review Checks Before Exporting").font(.headline)
                    Text(summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 12)
            List {
                ForEach(review.sections) { section in
                    Section(section.title) { ForEach(section.items) { item in row(item) } }
                }
                if !review.information.isEmpty {
                    Section {
                        DisclosureGroup(isExpanded: $showNotes) {
                            ForEach(review.information) { section in
                                Text(section.title).font(.caption).foregroundStyle(.secondary).padding(.top, 4)
                                ForEach(section.items) { item in row(item) }
                            }
                        } label: {
                            Text("\(review.noteCount) note\(review.noteCount == 1 ? "" : "s"), for information").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: false))
            Divider()
            HStack {
                if !blocked {
                    Text("Acknowledging changes no check: they're all asked again next time.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                // No default button: Return must not acknowledge by accident. Esc cancels.
                Button(blocked ? "OK" : "Cancel") { finish(false) }
                    .keyboardShortcut(.cancelAction)
                if !blocked {
                    Button("Acknowledge and Export…") { finish(true) }
                        .buttonStyle(.borderedProminent)
                        .help("Export with these warnings. Return doesn't do this: click it.")
                }
            }
            .padding(16)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    private var summary: String {
        func n(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }
        if review.decision == .blocked {
            return "\(n(review.errorCount, "error")) must be fixed before \(what) can be exported."
                + (review.warningCount > 0 ? " There \(review.warningCount == 1 ? "is" : "are") also \(n(review.warningCount, "warning"))." : "")
        }
        return "Before \(what) is saved, read \(review.warningCount == 1 ? "this warning" : "these \(review.warningCount) warnings") "
            + "and acknowledge \(review.warningCount == 1 ? "it" : "them")."
    }

    private func row(_ item: ExportReview.Item) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                if let file = item.file {
                    Text(file.trimmingCharacters(in: CharacterSet(charactersIn: " -"))).font(.caption).foregroundStyle(.secondary)
                }
                Text(item.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        } icon: {
            Image(systemName: item.severity.symbol).foregroundStyle(item.severity.tint)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.severity.spokenName): \(item.file.map { "\($0), " } ?? "")\(item.text)")
    }
}

@MainActor
enum ExportChecks {
    /// Shows `review` and returns whether to go on to the save panel: at once with nothing outstanding, after Acknowledge
    /// with warnings, never with an error. The sheet is attached to the key window when it can be, as a modal sheet;
    /// otherwise (another sheet is still closing) it's an app-modal panel, as an alert is.
    static func confirm(_ review: ExportReview, what: String) -> Bool {
        guard review.decision != .clear else { return true }
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: ExportChecksView.size), styleMask: [.titled, .docModalWindow],
                            backing: .buffered, defer: false)
        panel.title = "Review Checks"
        panel.contentViewController = NSHostingController(rootView: ExportChecksView(review: review, what: what) { acknowledged in
            NSApp.stopModal(withCode: acknowledged ? .OK : .cancel)
        })
        let parent = NSApp.keyWindow.flatMap { $0.attachedSheet == nil && !$0.isSheet ? $0 : nil }
        let response: NSApplication.ModalResponse
        if let parent {
            parent.beginSheet(panel)
            response = NSApp.runModal(for: panel)
            parent.endSheet(panel)
        } else {
            panel.center()
            response = NSApp.runModal(for: panel)
        }
        panel.orderOut(nil)
        return review.allowsExport(acknowledged: response == .OK)
    }
}
