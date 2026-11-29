import AppKit
import CAMCore
import SwiftUI
import UniformTypeIdentifiers

/// The app delegate behind `NativeCAMApp`: what shows at launch, and when the Dock icon is clicked with nothing open.
///
/// SwiftUI's `DocumentGroup` on macOS 14 has no launch window of its own. Left alone it shows the app-centric Open panel
/// at launch, or an untitled project when that's turned off. Instead, with no project to open (from Finder, or restored
/// from the last session), the app shows `LaunchView` in a small AppKit window. Opening a project from Finder skips it,
/// and it closes as soon as a project window comes up (#217).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static weak var current: AppDelegate?
    private var launchWindow: NSWindow?
    private var observers: [NSObjectProtocol] = []
    /// Whether the document controller's "open an untitled document?" question reaches `answerOpenUntitled()`.
    private var untitledHooked = false

    override init() {
        super.init()
        Self.current = self
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard DebugSnapshot.requested == nil else { return }
        // The document controller asks whether to open an untitled document at launch with nothing to open, and when
        // the Dock icon is clicked with no window. With the app-centric Open panel on (the default), it shows that panel
        // without asking.
        UserDefaults.standard.register(defaults: ["NSShowAppCentricOpenPanelInsteadOfUntitledFile": false])
        hookOpenUntitled()
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil,
                                                                queue: .main) { note in
            MainActor.assumeIsolated {
                guard let window = note.object as? NSWindow, NSDocumentController.shared.document(for: window) != nil else { return }
                Self.current?.closeLaunchWindow()
            }
        })
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard DebugSnapshot.requested == nil else { return }
        // The Tool Library opens from its menu item only. Its window isn't restorable now, but one an earlier build
        // saved in the last session's state mustn't be what the app launches into.
        for window in NSApp.windows where ToolLibraryWindow.isToolLibrary(window) { window.close() }
        if !untitledHooked {
            // A SwiftUI that no longer asks its delegate: after the run loop turns, so Finder's opens and restored
            // projects have arrived, show the launch window if nothing else is up (an untitled project may be).
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let visible = NSApp.windows.contains { $0.isVisible && !($0 is NSPanel) && $0.level == .normal }
                    if NSDocumentController.shared.documents.isEmpty && !visible { self.showLaunchWindow() }
                }
            }
        }
    }

    /// SwiftUI's own app delegate answers `applicationShouldOpenUntitledFile(_:)` itself and doesn't pass it to this
    /// adaptor, so the answer is replaced on its class: no untitled project, the launch window instead.
    private func hookOpenUntitled() {
        guard let delegate = NSApp.delegate else { return }
        let selector = #selector(NSApplicationDelegate.applicationShouldOpenUntitledFile(_:))
        let answer: @convention(block) (AnyObject, NSApplication) -> Bool = { _, _ in
            MainActor.assumeIsolated { Self.current?.showLaunchWindow() }
            return false
        }
        class_replaceMethod(type(of: delegate), selector, imp_implementationWithBlock(answer), "c@:@")
        untitledHooked = true
    }

    func showLaunchWindow() {
        let view = LaunchView(recents: NSDocumentController.shared.recentDocumentURLs, actions: .live)
        if let launchWindow {
            // Closed with its close button and shown again: with the recent projects as they are now.
            (launchWindow.contentViewController as? NSHostingController<LaunchView>)?.rootView = view
            launchWindow.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: LaunchView.size),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Welcome to NativeCAM"
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        // Shown fresh at each launch with nothing open, never restored.
        window.isRestorable = false
        window.contentViewController = NSHostingController(rootView: view)
        window.center()
        launchWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func closeLaunchWindow() {
        launchWindow?.close()
        launchWindow = nil
    }
}

/// The Tool Library window's identity and restoration: it opens from Toolpaths ▸ Tool Library only.
enum ToolLibraryWindow {
    static let id = "tool-library"

    static func isToolLibrary(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue.hasPrefix(id) == true
    }
}

/// Marks its window as not restorable, so quitting with it open doesn't bring it back on its own at the next launch.
struct NotRestorable: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.isRestorable = false
        }
    }
}

/// What the launch window's buttons do. `.live` goes through the app's document controller, so a project opened here
/// opens exactly as File ▸ New, File ▸ Open… and File ▸ Open Recent open it.
struct LaunchActions {
    var newProject: () -> Void
    var openProject: () -> Void
    var openRecent: (URL) -> Void
    var newDemo: (Project) -> Void

    @MainActor static let live = LaunchActions(
        newProject: { NSDocumentController.shared.newDocument(nil) },
        openProject: {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.nativecamProject]
            panel.allowsMultipleSelection = true
            panel.canChooseDirectories = false
            panel.message = "Choose a NativeCAM project"
            guard panel.runModal() == .OK else { return }
            for url in panel.urls { open(url) }
        },
        openRecent: { open($0) },
        newDemo: { project in
            // SwiftUI's own New Document action, captured from the menu commands, makes an untitled project with this
            // content as File ▸ New Demo … does.
            NewDocumentBridge.action?(NativeCAMDocument(project: project))
        })

    @MainActor private static func open(_ url: URL) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error { NSApp.presentError(error) }
        }
    }
}

/// SwiftUI's `newDocument` action, which only views and commands inside the app's scenes can read; `AppCommands` hands
/// it over so the AppKit launch window can make demo projects.
@MainActor
enum NewDocumentBridge {
    static var action: ((NativeCAMDocument) -> Void)?

    static func capture(_ newDocument: NewDocumentAction) {
        action = { newDocument($0) }
    }
}

/// The window NativeCAM shows at launch when no project is being opened: New Project, Open…, the demo projects and the
/// recent projects, as Mac document apps' welcome windows offer.
struct LaunchView: View {
    static let size = CGSize(width: 720, height: 440)

    let recents: [URL]
    let actions: LaunchActions

    private static let demos: [(String, String, () -> Project)] = [
        ("Sign", "V-carve, pocket, drill and profile", { .demoSign() }),
        ("Relief (3D)", "3D roughing and finishing", { .demoRelief() }),
        ("Rotary Pawn (3D)", "A turned part on the rotary axis", { .demoPawn() }),
        ("Table Leg (Rotary 3D)", "A long rotary part", { .demoTableLeg() }),
        ("Shelf Parts (Nesting)", "Parts nested on one sheet", { .demoNesting() }),
        ("Frames and Coasters (Nesting on Sheets)", "Parts nested across sheets", { .demoNestingSheets() }),
    ]

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 14) {
                Spacer()
                Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                    .resizable()
                    .frame(width: 112, height: 112)
                Text("NativeCAM").font(.largeTitle.weight(.semibold))
                Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")")
                    .foregroundStyle(.secondary)
                Spacer().frame(height: 10)
                VStack(alignment: .leading, spacing: 6) {
                    LaunchButton(title: "New Project", systemImage: "plus.square", action: actions.newProject)
                        .keyboardShortcut("n", modifiers: .command)
                    LaunchButton(title: "Open…", systemImage: "folder", action: actions.openProject)
                        .keyboardShortcut("o", modifiers: .command)
                    Menu {
                        ForEach(Self.demos, id: \.0) { demo in
                            Button(demo.0) { actions.newDemo(demo.2()) }.help(demo.1)
                        }
                    } label: {
                        Label("Demo Projects", systemImage: "sparkles")
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 180, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
                }
                Spacer()
            }
            .frame(width: 340)
            .frame(maxHeight: .infinity)

            Divider()

            VStack(alignment: .leading, spacing: 0) {
                Text("Recent Projects")
                    .font(.headline)
                    .padding(.horizontal, 16)
                    .padding(.top, 36)
                    .padding(.bottom, 8)
                if recents.isEmpty {
                    Text("Projects you open appear here.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(recents, id: \.self) { url in
                        Button { actions.openRecent(url) } label: { RecentRow(url: url) }
                            .buttonStyle(.plain)
                    }
                    .listStyle(.sidebar)
                    .scrollContentBackground(.hidden)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.quaternary.opacity(0.4))
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }
}

private struct LaunchButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(width: 180, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
    }
}

private struct RecentRow: View {
    let url: URL

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(url.deletingPathExtension().lastPathComponent).lineLimit(1)
                Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .help(url.path)
    }
}
