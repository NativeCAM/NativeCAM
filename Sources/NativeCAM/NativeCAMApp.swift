import CAMCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct NativeCAMApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var toolLibrary = ToolLibraryStore.shared
    @State private var templates = TemplateLibrary.shared

    init() {
        if let snap = DebugSnapshot.requested {
            DebugSnapshot.run(projectPath: snap.project, outDir: snap.outDir)
        }
        DebugCapture.install()
    }

    var body: some Scene {
        DocumentGroup(newDocument: NativeCAMDocument()) { file in
            ContentView(document: file.$document)
                .environment(toolLibrary)
                .frame(minWidth: 960, minHeight: 620)
        }
        .defaultSize(width: 1440, height: 900)
        .commands { AppCommands(templates: templates) }

        // Declared after the document scene, and not restorable: it opens from Toolpaths ▸ Tool Library only, never on
        // its own at launch (#217).
        Window("Tool Library", id: ToolLibraryWindow.id) {
            ToolLibraryView()
                .environment(toolLibrary)
                .background(NotRestorable())
                // Tool list (280) + editor (380) + preview (280): narrower and the split view pushes the list off the
                // window's left edge instead of shrinking it.
                .frame(minWidth: 960, minHeight: 520)
        }
        .defaultSize(width: 1120, height: 760)
        .keyboardShortcut("t", modifiers: [.command, .shift])

        Settings {
            AppSettingsView()
        }
    }
}

extension UTType {
    static let nativecamProject = UTType(exportedAs: Project.documentTypeIdentifier, conformingTo: .json)
    static let gcodeTap = UTType(filenameExtension: "tap", conformingTo: .plainText) ?? .plainText
}

/// The saved file: a JSON-encoded `Project`. Toolpaths are regenerated on open.
struct NativeCAMDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.nativecamProject] }

    /// Shapes derived from a 3D model are refreshed in the same write as the edit that moves them (#364), so an edit is
    /// one undo step, and undoing it brings back a project that needs no refresh.
    @RefreshingDerived var project: Project

    init(project: Project? = nil) {
        if let project {
            self.project = project
        } else {
            var p = Project()
            p.machine = AppDefaults.machine
            p.displayUnits = AppDefaults.displayUnits
            p.stock = AppDefaults.stock
            self.project = p
        }
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        project = try Project.decode(data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try project.encoded())
    }
}

/// Menu-bar commands routed to the focused document window.
struct AppCommands: Commands {
    let templates: TemplateLibrary
    @FocusedValue(\.workspaceActions) private var actions
    @Environment(\.openWindow) private var openWindow
    @Environment(\.newDocument) private var newDocument

    var body: some Commands {
        // The launch window is AppKit, outside every scene, so it borrows this action for its demo projects.
        let _ = NewDocumentBridge.capture(newDocument)
        CommandGroup(after: .newItem) {
            Button("New Demo Sign Project") { newDocument(NativeCAMDocument(project: .demoSign())) }
            Button("New Demo Relief Project (3D)") { newDocument(NativeCAMDocument(project: .demoRelief())) }
            Button("New Demo Rotary Project (3D)") { newDocument(NativeCAMDocument(project: .demoPawn())) }
            Button("New Demo Table Leg (Rotary 3D)") { newDocument(NativeCAMDocument(project: .demoTableLeg())) }
            Button("New Demo Shelf Parts (Nesting)") { newDocument(NativeCAMDocument(project: .demoNesting())) }
            Button("New Demo Frames and Coasters (Nesting on Sheets)") { newDocument(NativeCAMDocument(project: .demoNestingSheets())) }
            Divider()
            Button("Import…") { actions?.importVectors() }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(actions == nil)
            Button("Simulate G-code File…") { actions?.simulateGCodeFile() }
                .disabled(actions == nil)
        }
        CommandGroup(after: .saveItem) {
            Button("Export G-code…") { actions?.exportGCode() }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(actions == nil)
            Button("Export Air Cut…") { actions?.exportAirCut() }
                .keyboardShortcut("e", modifiers: [.command, .option])
                .disabled(actions == nil)
            Button("Export Restart…") { actions?.exportRestart() }
                .keyboardShortcut("e", modifiers: [.command, .option, .shift])
                .disabled(actions == nil)
                .help("Save the rest of the job from part way through, after a broken bit, a power cut or an E-stop")
            Button("Export Selected Toolpaths…") { actions?.exportSelected() }
                .disabled(!(actions?.hasSelectedToolpaths ?? false))
                .help("Save a file for the selected toolpaths or group only, cut down from the whole job")
            Button("Export Setup Sheet…") { actions?.exportSetupSheet() }
                .disabled(actions == nil)
            Button("Export Nest Report…") { actions?.exportNestReport() }
                .disabled(actions == nil)
                .help("Save each sheet's parts with their IDs, the yield and the leftover strip, with a parts list (CSV) if you like")
            Button("Export Part Labels…") { actions?.exportPartLabels() }
                .disabled(actions == nil)
                .help("Save a page of labels to print, one per part, with its ID, name, size and where it was on the sheet")
            Divider()
            Button("Calibration Programs…") { actions?.calibrate() }
                .disabled(actions == nil)
                .help("Optional programs that time the machine and test its rotary axis and feeds, and fit the times into its settings")
            Button("Surface Spoilboard…") { actions?.surfaceSpoilboard() }
                .disabled(actions == nil)
                .help("Save a program that flattens the spoilboard across the whole bed or a board, with an air-cut copy")
        }
        CommandMenu("Toolpaths") {
            Button("Recalculate All") { actions?.regenerate() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Simulate") { actions?.simulate() }
                .keyboardShortcut("r", modifiers: .command)
            Button("Stop Simulation") { actions?.stopSimulation() }
                .keyboardShortcut(".", modifiers: .command)
            Divider()
            Button("Optimize Run Order") { actions?.optimizeOrder() }
                .disabled(actions == nil)
                .help("Reorder toolpaths for the fewest tool changes, keeping inside work before cut-outs, inside each group")
            // ⌥⌘G and ⌥⇧⌘G, as Keynote and Pages group: ⌘G is Find Next in the inspector's text fields.
            Button("Group Selected") { actions?.groupSelected() }
                .keyboardShortcut("g", modifiers: [.command, .option])
                .disabled(!(actions?.hasSelectedToolpaths ?? false))
            Button("Ungroup") { actions?.ungroupSelected() }
                .keyboardShortcut("g", modifiers: [.command, .option, .shift])
                .disabled(!(actions?.hasSelectedGroup ?? false))
            Button("Nest Parts…") { actions?.nestParts() }
                .disabled(!(actions?.canNest ?? false))
                .help("Arrange the selected parts (or every part) on the sheet to use as little of it as possible")
            Button("2.5D from 3D Model…") { actions?.fromModel() }
                .disabled(!(actions?.canFromModel ?? false))
                .help(actions?.fromModelUnavailable ?? WorkspaceActions.fromModelHelp)
            Divider()
            Button("Save Toolpaths as Template…") { actions?.saveTemplate() }
                .disabled(!(actions?.hasToolpaths ?? false))
            Menu("Apply Template") {
                TemplateMenuItems(templates: templates, apply: { actions?.applyTemplate($0) }, choose: { actions?.chooseTemplate() })
            }
            .disabled(actions == nil)
            Divider()
            Button("Tool Library") { openWindow(id: ToolLibraryWindow.id) }
        }
        CommandGroup(after: .pasteboard) {
            Button("Duplicate") { actions?.duplicate() }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(!(actions?.canDuplicate ?? false))
            // Two-sided jobs (#175): a copy of the selected shapes that lines up through the board.
            Button("Copy to Side \(actions?.otherSide?.label ?? "B")") { actions?.copyToOtherSide(.readable) }
                .disabled(actions?.otherSide == nil)
                .help("Copy the selected shapes to the other side of a two-sided job, where they line up through the board. Text reads correctly from that side.")
            if actions?.textSelected == true, actions?.otherSide != nil {
                Button("Copy to Side \(actions?.otherSide?.label ?? "B"), Text Mirrored") { actions?.copyToOtherSide(.mirrorImage) }
                    .help("Copy the selected shapes to the other side, with text mirrored as seen through the board. The copy is labelled “mirrored”.")
            }
        }
        // View items go in the system View menu (above Show/Customize Toolbar), not a second View menu.
        CommandGroup(before: .toolbar) {
            Button("Top View") { actions?.setView(.top) }.keyboardShortcut("1", modifiers: .command)
            Button("Front View") { actions?.setView(.front) }.keyboardShortcut("2", modifiers: .command)
            Button("Iso View") { actions?.setView(.iso) }.keyboardShortcut("3", modifiers: .command)
            Button("Zoom to Fit") { actions?.fit() }.keyboardShortcut("0", modifiers: .command)
            if let shown = actions?.sideShown {
                Divider()
                // Keys 1 and 2 on the canvas do the same.
                Toggle("Side A (top)", isOn: Binding(get: { shown == .a }, set: { if $0 { actions?.showSide(.a) } }))
                Toggle("Side B (turned over)", isOn: Binding(get: { shown == .b }, set: { if $0 { actions?.showSide(.b) } }))
            }
            Divider()
            Button("Show All Toolpaths") { actions?.showAllToolpaths() }
                .disabled(!(actions?.hasHiddenToolpaths ?? false))
            Button("Show Only Selected Toolpaths") { actions?.showOnlySelected() }
                .disabled(!(actions?.hasSelectedToolpaths ?? false))
            Button(actions?.partLabelsShown == true ? "Hide Part Labels" : "Show Part Labels") { actions?.togglePartLabels() }
                .disabled(actions == nil)
                .help("Draw each part's ID on it, as the setup sheet, the nest report and the labels number it")
            Divider()
            Button(actions?.inspectorShown == false ? "Show Inspector" : "Hide Inspector") { actions?.toggleInspector() }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Divider()
        }
    }
}

/// Closures the focused window exposes to menu commands.
struct WorkspaceActions {
    var importVectors: () -> Void
    var simulateGCodeFile: () -> Void
    var exportGCode: () -> Void
    var exportAirCut: () -> Void
    var exportRestart: () -> Void
    var exportSetupSheet: () -> Void
    var exportSelected: () -> Void
    var groupSelected: () -> Void
    var ungroupSelected: () -> Void
    var showAllToolpaths: () -> Void
    var showOnlySelected: () -> Void
    var hasSelectedToolpaths: Bool
    var hasSelectedGroup: Bool
    var hasHiddenToolpaths: Bool
    var calibrate: () -> Void
    var surfaceSpoilboard: () -> Void
    var regenerate: () -> Void
    var simulate: () -> Void
    var stopSimulation: () -> Void
    var optimizeOrder: () -> Void
    var nestParts: () -> Void
    var canNest: Bool
    var fromModel: () -> Void
    var canFromModel: Bool
    /// Why 2.5D from 3D Model… is off, for its help; nil when it's on.
    var fromModelUnavailable: String?
    /// 2.5D from 3D Model…'s help when it's on.
    static let fromModelHelp = "Make vectors that follow the selected flat 3D model (its outline, floors, holes and slices) and toolpaths on them"
    var saveTemplate: () -> Void
    var applyTemplate: (URL) -> Void
    var chooseTemplate: () -> Void
    var hasToolpaths: Bool
    var setView: (ViewPreset) -> Void
    var fit: () -> Void
    var duplicate: () -> Void
    var canDuplicate: Bool
    var copyToOtherSide: (DesignShape.MirroredText) -> Void
    /// The side Copy to Other Side copies to: nil unless the job is two-sided and shapes are selected.
    var otherSide: FlipSide?
    var textSelected: Bool
    var showSide: (FlipSide) -> Void
    /// The side shown, on a two-sided job.
    var sideShown: FlipSide?
    var toggleInspector: () -> Void
    var inspectorShown: Bool
    var exportNestReport: () -> Void
    var exportPartLabels: () -> Void
    var togglePartLabels: () -> Void
    var partLabelsShown: Bool
}

struct WorkspaceActionsKey: FocusedValueKey { typealias Value = WorkspaceActions }

extension FocusedValues {
    var workspaceActions: WorkspaceActions? {
        get { self[WorkspaceActionsKey.self] }
        set { self[WorkspaceActionsKey.self] = newValue }
    }
}
